///|
fn ZTable::require_mutable(self : ZTable) -> Unit raise ZuaErr {
  if self.frozen {
    raise err_str("cannot modify immutable table")
  }
}

///|
/// Host mutation follows the same guard as raw writes. The language builtin
/// returns a new root when asked to change an immutable receiver instead.
pub fn ZTable::set_metatable(self : ZTable, mt : ZTable?) -> Unit raise ZuaErr {
  self.require_mutable()
  self.metatable = mt
}

///|
/// Copy the completed table graph, including metatables, without invoking hooks.
/// Register an empty destination before scanning edges so cycles and aliases
/// resolve to the same node. Nothing is published until every node is frozen.
fn VM::snapshot(self : VM, root : ZTable) -> ZTable raise ZuaErr {
  if root.frozen {
    return root
  }
  let copies : Map[Int64, ZTable] = Map([])
  let pending : Array[(ZTable, ZTable)] = []
  fn visit(src : ZTable) -> ZTable {
    if src.frozen {
      return src
    }
    match copies.get(src.id) {
      Some(dst) => dst
      None => {
        let dst = self.new_table()
        copies[src.id] = dst
        pending.push((src, dst))
        dst
      }
    }
  }
  let result = visit(root)
  while pending.pop() is Some((src, dst)) {
    for entry in src.raw_entries() {
      let (key, value) = entry
      if key is Table(k) && !k.frozen {
        raise err_str("mutable table key in immutable table")
      }
      let v = match value {
        Table(t) => Value::Table(visit(t))
        _ => value
      }
      dst.raw_set(key, v)
    }
    dst.metatable = src.metatable.map(visit)
    dst.frozen = true
  }
  result
}
