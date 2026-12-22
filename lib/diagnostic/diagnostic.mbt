///|
/// A lexer, parser or compiler error at a 1-based source line. These stages do
/// not know which file they are reading; the facade adds it to make a
/// `Diagnostic`.
#derive(Eq, @debug.Debug)
pub(all) suberror SyntaxError {
  SyntaxError(Int32, String)
}

///|
/// An error with its location, as reported to an embedder. `line` is 1-based.
#derive(Eq, @debug.Debug)
pub(all) struct Diagnostic {
  source : String
  line : Int32
  message : String
}

///|
/// Render as `source:line: message`.
pub fn Diagnostic::render(self : Diagnostic) -> String {
  "\{self.source}:\{self.line}: \{self.message}"
}
