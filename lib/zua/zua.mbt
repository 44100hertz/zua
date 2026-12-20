///|
/// Compile Zua source text into bytecode, formatting compile diagnostics as `file:line: reason`.
pub fn compile(
  file : String,
  source : String,
) -> Result[@bytecode.Proto, String] {
  try {
    let tokens = @lexer.lex(source)
    let block = @parser.parse(tokens)
    let proto = @compiler.compile(block, file)
    Ok(proto)
  } catch {
    @token.LexError(line, msg) => Err("\{file}:\{line}: \{msg}")
    @ast.ParseError(line, msg) => Err("\{file}:\{line}: \{msg}")
    @bytecode.CompileError(line, msg) => Err("\{file}:\{line}: \{msg}")
    err => Err("\{file}:1: \{err}")
  }
}

///|
/// Compile Zua source text without executing it.
pub fn check(file : String, source : String) -> Result[Unit, String] {
  match compile(file, source) {
    Ok(_) => Ok(())
    Err(msg) => Err(msg)
  }
}

///|
/// Build a VM Host wired to the Zua lexer/parser/compiler pipeline.
pub fn make_host(
  print_line : (String) -> Unit,
  resolve_module : (String) -> @vm.ModuleTarget,
) -> @vm.Host {
  {
    print_line,
    resolve_module,
    compile_source: fn(file, src) raise @vm.ZuaErr {
      match compile(file, src) {
        Ok(proto) => proto
        Err(msg) => raise @vm.err_str(msg)
      }
    },
  }
}

///|
/// Compile and execute a Zua program with the given host callbacks.
pub fn run(
  file : String,
  source : String,
  print_line : (String) -> Unit,
  resolve_module : (String) -> @vm.ModuleTarget,
) -> Result[Array[@vm.Value], String] {
  match compile(file, source) {
    Err(msg) => Err(msg)
    Ok(proto) => {
      let host = make_host(print_line, resolve_module)
      let vm = @vm.VM::new(host)
      vm.run_proto(proto)
    }
  }
}

///|
/// Format a result array as a tab-separated line (or None if empty / all trailing nils).
pub fn format_results(values : Array[@vm.Value]) -> String? {
  let trimmed = @vm.trim_nils(values)
  if trimmed.is_empty() {
    return None
  }
  let buf = StringBuilder()
  for i = 0; i < trimmed.length(); i = i + 1 {
    if i > 0 {
      buf.write_char('\t')
    }
    buf.write_string(@vm.format_value(trimmed[i]))
  }
  Some(buf.to_string())
}
