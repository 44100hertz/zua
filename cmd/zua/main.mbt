///|
#borrow(data)
extern "c" fn zua_write_stdout(data : Bytes) -> Unit = "zua_write_stdout"

///|
#borrow(data)
extern "c" fn zua_write_stderr(data : Bytes) -> Unit = "zua_write_stderr"

///|
#borrow(ok)
extern "c" fn zua_read_stdin(ok : @ref.Ref[Int32]) -> Bytes = "zua_read_stdin"

///|
#borrow(path, ok)
extern "c" fn zua_read_file(path : Bytes, ok : @ref.Ref[Int32]) -> Bytes = "zua_read_file"

///|
fn write_stdout_line(s : String) -> Unit {
  zua_write_stdout(@utf8.encode(s + "\n"))
}

///|
fn write_stderr_line(s : String) -> Unit {
  zua_write_stderr(@utf8.encode(s + "\n"))
}

///|
fn read_source(file : String) -> Result[String, String] {
  let ok = @ref.Ref(0)
  let raw = if file == "-" {
    zua_read_stdin(ok)
  } else {
    zua_read_file(@utf8.encode(file), ok)
  }
  let text = @utf8.decode_lossy(raw)
  if ok.val == 0 {
    Err("\{file}: \{text}")
  } else {
    Ok(text)
  }
}

///|
let usage : String =
  #|usage: zua [--check] [--module NAME=FILE ...] (FILE | - | -e SOURCE)
  #|  -             read Zua source from stdin
  #|  -e SOURCE     execute a snippet
  #|  --check       compile without executing
  #|  --module      grant the program and its imports access to a named Zua file
  #|Non-empty top-level results are printed, separated by tabs.

///|
fn fail_usage() -> Unit {
  write_stderr_line(usage)
  @env.exit(1)
}

///|
fn split_module_arg(s : String) -> (String, String)? {
  let len = s.length()
  let mut eq = -1
  for i = 0; i < len; i = i + 1 {
    if s[i] == '=' {
      eq = i
      break
    }
  }
  if eq <= 0 || eq + 1 >= len {
    return None
  }
  let name = s[:eq].to_owned()
  let file = s[eq + 1:].to_owned()
  Some((name, file))
}

///|
fn is_std_module(name : String) -> Bool {
  name == "std.io" ||
  name == "std.table" ||
  name == "std.math" ||
  name == "std.coroutine"
}

///|
fn main {
  let all_args = @env.args()
  let files : Map[String, String] = Map([])
  let mut check_only = false
  let mut path : String? = None
  let mut inline_code : String? = None

  let mut i = 1
  while i < all_args.length() {
    let arg = all_args[i]
    if arg == "--help" || arg == "-h" {
      write_stdout_line(usage)
      return
    } else if arg == "--module" {
      i = i + 1
      if i >= all_args.length() {
        fail_usage()
      }
      match split_module_arg(all_args[i]) {
        None => fail_usage()
        Some((name, file)) => {
          if files.contains(name) {
            fail_usage()
          }
          files[name] = file
        }
      }
    } else if arg == "--check" {
      check_only = true
    } else if path is Some(_) {
      fail_usage()
    } else if arg == "-e" {
      i = i + 1
      if i >= all_args.length() {
        fail_usage()
      }
      path = Some("<command>")
      inline_code = Some(all_args[i])
    } else if arg == "-" || !arg.has_prefix("-") {
      path = Some(arg)
    } else {
      fail_usage()
    }
    i = i + 1
  }

  let file = match path {
    Some(p) => p
    None => {
      fail_usage()
      ""
    }
  }

  let source = match inline_code {
    Some(code) => code
    None =>
      match read_source(file) {
        Ok(src) => src
        Err(msg) => {
          write_stderr_line(msg)
          @env.exit(1)
        }
      }
  }

  if check_only {
    match @engine.check(file, source) {
      Ok(_) => return
      Err(msg) => {
        write_stderr_line(msg)
        @env.exit(1)
      }
    }
  }

  let resolve = fn(name : String) -> @vm.ModuleTarget {
    match files.get(name) {
      Some(target_file) =>
        @vm.ModuleTarget::Authorized(target_file, fn() raise @vm.ZuaErr {
          match read_source(target_file) {
            Ok(src) => src
            Err(msg) => raise @vm.err_str(msg)
          }
        })
      None =>
        if is_std_module(name) {
          @vm.ModuleTarget::Std(name)
        } else {
          @vm.ModuleTarget::Denied(name)
        }
    }
  }

  match @engine.run(file, source, write_stdout_line, resolve) {
    Ok(values) =>
      match @engine.format_results(values) {
        Some(line) => write_stdout_line(line)
        None => ()
      }
    Err(msg) => {
      write_stderr_line(msg)
      @env.exit(1)
    }
  }
}
