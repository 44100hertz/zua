///|
/// Fixed demo program for the WasmGC and JS targets. It takes no input; see
/// "Embedding" in docs/roadmap.md for the planned entry point.
fn main {
  let code =
    #|const find = fn(items, limit = 10)
    #|  => for i = 0, #items do
    #|    if items[i] > limit then break {i, items[i]} end
    #|  end
    #|end
    #|const {idx, val} = find({4, 13, 21}, limit: 10)
    #|=> tostring(idx) .. ":" .. tostring(val)
  let resolve = fn(name : String) -> @vm.ModuleTarget {
    if @vm.is_std_module(name) {
      @vm.ModuleTarget::Std(name)
    } else {
      @vm.ModuleTarget::Denied(name)
    }
  }
  match @zua.run("<wasm>", code, println, resolve) {
    Ok(val) =>
      match @zua.format_result(val) {
        Some(line) => println(line)
        None => ()
      }
    Err(error) => println("error: \{error.render()}")
  }
}
