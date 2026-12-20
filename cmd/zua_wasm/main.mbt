///|
/// Pure WasmGC/JS/Native target entrypoint demonstrating host-embeddable execution.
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
    if name == "std.io" || name == "std.math" || name == "std.coroutine" {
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
    Err(msg) => println("error: \{msg}")
  }
}
