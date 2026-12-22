///|
/// Compile Zua source text into bytecode, stopping at the first error.
pub fn compile(
  file : String,
  source : String,
) -> Result[@bytecode.Proto, @diagnostic.Diagnostic] {
  let proto = @compiler.compile(@parser.parse(@lexer.lex(source)), file) catch {
    @diagnostic.SyntaxError(line, message) =>
      return Err({ source: file, line, message, })
  }
  Ok(proto)
}

///|
/// Compile Zua source text without executing it.
pub fn check(
  file : String,
  source : String,
) -> Result[Unit, @diagnostic.Diagnostic] {
  match compile(file, source) {
    Ok(_) => Ok(())
    Err(d) => Err(d)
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
        Err(d) => raise @vm.err_str(d.render())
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
) -> Result[@vm.Value, @diagnostic.Diagnostic] {
  match compile(file, source) {
    Err(d) => Err(d)
    Ok(proto) => {
      let host = make_host(print_line, resolve_module)
      let vm = @vm.VM::new(host)
      vm.run_proto(proto)
    }
  }
}

///|
/// Format a top-level result value (or None if `nil`).
pub fn format_result(value : @vm.Value) -> String? {
  match value {
    Nil => None
    v => Some(@vm.format_value(v))
  }
}
