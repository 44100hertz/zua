///|
test "pattern guards include empty, nested, assignment and generic loops" {
  for
    src in [
      "const {} = 17", "{} = false", "const {child: {}} = {}", "{child: {}} = {child: 1}",
      "for {} in fn() => 3 end do break end",
    ] {
    match eval_zua(src) {
      Err(e) => assert_true(e.contains("destructure"), msg=e)
      Ok(v) => fail("expected pattern error in " + src + ", got " + v)
    }
  }
  let src =
    #|const {} = {}
    #|const {child: {:x} = {x: 2}, :missing} = {}
    #|local closed = false
    #|const iter = setmetatable({}, {
    #|  __call: fn(self) => false end,
    #|  __close: fn(self, err) closed = err != nil end,
    #|})
    #|const {ok} = pcall(fn() for {} in iter do break end end)
    #|=> not ok and closed and x == 2 and missing == nil
  assert_eq(eval_zua(src), Ok("true"))
}

///|
test "immutable constructor snapshots the completed graph once" {
  let src =
    #|const child = {x: 1}
    #|child.self = child
    #|const sym = const {}
    #|const t = const {
    #|  a: child, b: do child.x = 2 => child end,
    #|  [sym]: false, sym: sym, [1000000000]: 42,
    #|}
    #|child.x = 3
    #|const copy = {...t}
    #|copy.a = nil
    #|local rebind = const {t}
    #|const {same} = rebind
    #|rebind = nil
    #|=> t.a == t.b and t.a != child and t.a.self == t.a and t.a.x == 2
    #|   and t.sym == sym and t[sym] == false and sym != const {}
    #|   and #t == 1000000001 and copy.b == t.b and same == t
  assert_eq(eval_zua(src), Ok("true"))
}

///|
test "deep snapshots use a worklist and do not recurse on the host stack" {
  let src =
    #|local chain = {}
    #|for i = 0, 5000 do chain = {chain} end
    #|local {copy} = const {chain}
    #|for i = 0, 5000 do copy = copy[0] end
    #|=> #copy == 0 and not pcall(fn() copy.x = 1 end)[0]
  assert_eq(eval_zua(src), Ok("true"))
}

///|
test "immutable graphs reject surviving mutable keys and do not freeze inputs" {
  let src =
    #|const k = {}
    #|const original = {[k]: 2}
    #|const {ok, err} = pcall(fn() => const {original} end)
    #|original[k] = 3
    #|const t = const {...original, [k]: nil, x: 4}
    #|=> not ok and err == "mutable table key in immutable table" and t.x == 4 and original[k] == 3
  assert_eq(eval_zua(src), Ok("true"))
}

///|
test "immutable writes fail before hooks and through forwarding tables" {
  let src =
    #|local calls = 0
    #|const mt = {__newindex: fn(t, k, v) calls += 1 end}
    #|const child = setmetatable({x: 1}, mt)
    #|const {t} = const {child}
    #|const proxy = setmetatable({}, {__newindex: t})
    #|const fails = fn(f)
    #|  const {ok, err} = pcall(f)
    #|  => not ok and err == "cannot modify immutable table"
    #|end
    #|=> fails(fn() t.x = 2 end) and fails(fn() t.x += 1 end)
    #|   and fails(fn() t.x = nil end) and fails(fn() t.y = nil end)
    #|   and fails(fn() {t.x} = {2} end) and fails(fn() proxy.x = 3 end)
    #|   and calls == 0 and t.x == 1
  assert_eq(eval_zua(src), Ok("true"))
}

///|
test "immutable Vector2 methods return new vectors without changing the prototype" {
  let src =
    #|local methods = {}
    #|const vector = fn(x, y) => setmetatable(const {:x, :y}, methods) end
    #|methods = const {__index: {
    #|  scaled: fn(v, n) => vector(v.x * n, v.y * n) end,
    #|}}
    #|const a = vector(1, 2)
    #|const b = a.scaled(a, 3)
    #|const plain = setmetatable(b, nil)
    #|=> a.x == 1 and b.x == 3 and b.y == 6 and b.scaled == a.scaled
    #|   and plain != b and plain.scaled == nil and not pcall(fn() b.y = 4 end)[0]
  assert_eq(eval_zua(src), Ok("true"))
}

///|
test "immutable snapshot follows metatable edges and preserves shared nodes" {
  let src =
    #|const proto = {x: 2}
    #|const mt = {__index: proto}
    #|const t = setmetatable({proto: proto}, mt)
    #|proto.owner = t
    #|const {snap} = const {t}
    #|mt.__index = {}
    #|proto.x = 9
    #|=> snap.x == 2 and snap.owner == snap and snap.proto.owner == snap and t.x == nil
  assert_eq(eval_zua(src), Ok("true"))
}

///|
test "standard modules require explicit host authorization" {
  for name in ["std.iter", "std.string"] {
    let source = "return require(\"" + name + "\")"
    let result = @zua.run("<test>", source, fn(_) { () }, fn(request) {
      @vm.ModuleTarget::Denied(request)
    })
    match result {
      Err(e) =>
        assert_true(e.message.contains("module not authorized: " + name))
      Ok(_) => fail(name + " bypassed authorization")
    }
  }
}

///|
test "entries snapshots raw associations once and terminates permanently" {
  let src =
    #|const {:entries} = require("std.iter")
    #|const k = {}
    #|const t = setmetatable({[k]: false, [1000000000]: 2}, {
    #|  __len: fn(t) => 0 end, __index: fn(t, k) => 8 end,
    #|})
    #|const iter = entries(t)
    #|t[k] = nil
    #|t.new = 1
    #|const out = {}
    #|local n = 0
    #|for {key, value} in iter do
    #|  out[key] = value
    #|  n += 1
    #|end
    #|const first = entries(const {x: 3})()
    #|=> n == 2 and out[k] == false and out[1000000000] == 2 and iter() == nil
    #|   and first[0] == "x" and first[1] == 3 and entries({})() == nil
  assert_eq(eval_zua(src), Ok("true"))
}
