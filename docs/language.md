# Zua language reference

Zua is a small language built around lexical bindings, closures, zero-based sparse tables, and single-valued expressions with destructuring.

## Absence, values, and tables

`nil` represents absence at a position or key. Assigning `nil` deletes a key; reading a missing key produces `nil`. Only `nil` and `false` are falsy—`0`, `0.0`, `""`, and `{}` are truthy, and metamethods cannot alter truthiness. Use `false` when a falsy value must survive table storage or argument binding.

Every expression, function call, control-flow construct, and body in Zua evaluates to a **single value** (defaulting to `nil`). There are no multi-value result lists. To return multiple values from a function, return a table—conventionally a positional table like `{a, b}` for values callers always destructure, with named keys for optional or extra properties—and destructure it at the call site with `const {a, b} = f(...)` or spread it into another table or call with `...f(...)`.

Zua has a single number representation: IEEE 754 64-bit `Double` (53-bit exact integer mantissa, exact safe integers in `[-9007199254740991, 9007199254740991]`, i.e., `±(2^53 - 1)`). There is no integer/float subtype split. `tostring` prints exact safe integers without `.0` (`1` and `1.0` both format as `"1"`, `-0.0` as `"0"`), non-integers as decimal floats (`2.5`), and specials as `inf`, `-inf`, and `nan`.

**Tables** are sparse maps (mutable by default) whose positional integer keys are non-negative safe integers in `[0, 2^53 - 1]`. A table's *raw span* is `1 + max_key` over its stored non-negative safe integer keys, or `0` if it has none. A key storing `false` counts toward the span. Structural operations inspect raw entries and raw span directly, bypassing `__index` and `__len`.

Parentheses `(e)` are purely for grouping—there is no result-clamping rule, and `return (f())` is a proper tail call just like `return f()`. In table constructors and call argument lists, every positional entry evaluates to exactly one value and advances the cursor by `1` (including `nil`, which deletes any prior entry at that index). There is no "last expression expands" rule.

```lua
const pair = fn() => {1, 2} end
const {a, b} = pair()       -- a = 1, b = 2
const t = {...pair()}       -- {1, 2}
const {x, y} = t            -- x = 1, y = 2
const nested = {pair()}     -- {{1, 2}}
return {a, b}
```

`...e` is valid only inside table constructors `{...e}` and call argument lists `f(...e)`. `return ...t` and `const a = ...t` are syntax errors. In parameter lists and destructuring patterns, `...name` collects leftover entries into a table.

## Bodies and control flow

A body is a lexical scope containing zero or more statements and an optional final exit or tail value. Newlines are whitespace. Use `;` to separate statements when an expression would otherwise continue onto the next line (for example, `f(); (g)()` vs `f()(g)()`). Calls always require parentheses. Literals and block expressions take the same suffixes as names: `{x: 1}.x`, `fn(x) => x end(42)` and `if ok then => a else => b end.name`. Suffixes bind across newlines even after a literal: write `const x = 1; (f)()` for two statements.

Normal completion of a body evaluates to `nil` unless it ends with `=> expr`, which yields that single value without jumping. Statements always discard their value, even when written last in a body.

- `return [expr]` exits the enclosing function or file with `expr` (default `nil`).
- `break [@name] [expr]` exits the nearest loop, or the named loop or `do` block, with optional `expr` (default `nil`).
- `continue [@name]` jumps to the next iteration of the nearest or named loop.

`=>`, `return`, `break`, and `continue` must appear last in their immediate body. `if`, `do`, and loops work identically as statements or expressions; as statements their values are simply discarded.

| Construct | Produced value |
| --- | --- |
| Function or file | Body's `=>` value, explicit `return` value, or `nil` |
| `if` | Taken branch's value, or `nil` if no branch runs |
| `do` | Body's `=>` value, a labeled `break`'s value, or `nil` |
| `while`, `for`, `repeat` | Exiting `break`'s value, or `nil` on normal termination |

```lua
const abs = fn(x)
    if x < 0 then return -x end
    => x
end

const choose = fn(c, x, y)
    => if c then => x else => y end
end

const find = fn(items, limit = 10)
    => for i = 0, #items do
        if items[i] > limit then break {i, items[i]} end
    end
end

const answer = @search: do
    while more() do
        const item = read()
        if accepts(item) then break @search item end
    end
    => fallback()
end
```

Labels have the form `@name:` before a loop or `do`. Unlabeled `break` and `continue` skip past enclosing `if` and `do` blocks to reach the nearest loop. Missing targets, unknown labels, nested duplicate labels, `continue` targeting a `do` block, and jumps across function boundaries are compile errors. There is no `goto`.

An exit abandons any enclosing expression after earlier side effects have already run. In `f(a(), if c then return 1 end)`, `a()` runs first; if `c` is truthy, the function returns `1` without calling `f`.

A call is a proper tail call when its value passes straight to the enclosing function's caller with no remaining work or cleanup. Both branches in `=> if c then => f() else => g() end` at the end of a function, as well as `return (f())`, are tail calls. `return obj?.handler(x)` is also a proper tail call when `obj` is a table (with no active close handlers). `const x = do => f() end` and calls inside scopes with pending `const close` or iterator handles are not.

### Loops

Numeric `for` is half-open `[start, stop)`: `for i = 0, n do ... end` visits `0` through `n - 1` for positive integer `n`. Positive steps run while `i < stop`, negative steps while `i > stop`, and the default step is `1`. A zero step raises an error. Stepping stops when floating-point rounding prevents progress toward `stop`.

Generic `for target in expr do ... end` accepts a single target (name, `_`, or destructuring pattern such as `for {k, v} in iter do`). `expr` evaluates once to a single zero-argument callable iterator; if the iterator is a table with a `__close` metamethod, `for` automatically registers it for scope cleanup when the loop exits. Each iteration calls the iterator with no arguments; returning `nil` ends the loop, and otherwise the returned value binds `target`.

Loop variables are `const` within each iteration. In `repeat ... until expr`, `continue` jumps to the `until` test and may not skip over the declaration of a local visible in that test. The test parses a full expression, so parenthesize the loop when applying an outer operator: `(repeat break 1 until true) and false`.

## Tables and calls

### Construction

Table constructors and call argument lists share one syntax and evaluation order. Evaluation starts with an empty table and a positional cursor at `0`, moving left to right:

1. A positional entry evaluates to a single value, writes it at the current cursor index, and advances the cursor by `1` (even when the value is `nil`).
2. `k: value`, `:k` (shorthand for `k: k`), and `[key]: value` write a single key without moving the cursor. Computed keys evaluate before their values.
3. `...e` evaluates `e` and copies its stored raw entries, shifting non-negative integer keys by the current cursor and leaving other keys as-is. The cursor advances by the source's raw span. Holes in `e` do not overwrite existing keys.

Later writes to the same key win, including writing `nil` to delete an earlier entry. If `f()` returns `nil`, `{[0]: 1, f()}` deletes key `0` and leaves an empty table; `{[0]: 1, ...{}}` keeps `1` because spreading an empty table copies no entries.

```lua
{1, nil, 3}                    -- keys 0 and 2; span 3
{1, ...{nil}, 3}               -- keys 0 and 1; spread has span 0
{1, ...{[0]: 2, [2]: 4}, 5}    -- {1, 2, nil, 4, 5}
{[0]: 1, 2}                    -- {2}; keyed write leaves cursor at 0
```

`#t` returns raw span unless overridden by `__len`. For a string, `#s` counts Unicode scalar values. Nonrepresentable spans or shifted key overflows raise runtime errors rather than corrupting memory.

Field names can be reserved words. `{end: 10}.end` evaluates to `10`, and `const {end: stop} = t` binds `stop`. Neither `const end = 10` nor `{:end}` is legal. `true:` writes the string key `"true"`; `[true]:` writes the boolean key.

### Immutable tables

A `const` declaration fixes a binding. A `const {...}` expression instead creates an immutable table. They are independent:

```lua
const child = {port: 80}
const sym = const {}
local config = const {server: child, backup: child, [sym]: false}
child.port = 443
-- config.server.port is 80; config.server == config.backup
config = const {...config, debug: true}
-- config[sym] is still false
```

Fields evaluate normally, left to right. Only after the last write does the constructor snapshot the surviving raw entries and metatables. Mutable tables are copied, preserving cycles and shared references within the snapshot. Already immutable tables are reused. Every reachable table key must already be immutable: copying a mutable key would change its identity. Each `const {}` creates a distinct identity and can serve as a unique key.

All writes to immutable tables fail before `__newindex`, including deletion and writing `nil` to a missing key. Spread still creates a new root: `{...config}` is mutable at the top level but shares the frozen children. Spread copies neither the original metatable nor the original root identity. Function captures, thread state and values computed by hooks are not frozen.

`setmetatable(t, mt)` mutates and returns a mutable `t`. For an immutable `t` it returns a **new immutable root** with the same raw entries and a snapshot of `mt` (or no metatable for `nil`). The original is unchanged. Use the return value. For example:

```lua
const rec Vector2 = fn(x, y)
    => setmetatable(const {:x, :y}, {
        __index: {scaled: fn(v, n) => Vector2(v.x * n, v.y * n) end},
        __add: fn(a, b) => Vector2(a.x + b.x, a.y + b.y) end,
    })
end

const a = Vector2(2, 3)
const b = a.scaled(a, 4) + a  -- (10, 15); a is still (2, 3)
```

### Conditional indexing

`?.` (conditional field access) and `?[expr]` (conditional key access) guard table lookups and trailing chains. Bare `?` is not a valid token.

If the base is **not** a table (`nil`, booleans, numbers, strings, functions, threads—tables are the only indexable type in Zua), the entire remaining suffix chain (`.field`, `[key]`, `?.field`, `?[key]`, `(args)`) short-circuits immediately to `nil` without evaluating subsequent keys or call arguments. This handles both nil-guarding and table-guarding in `if`/`elseif` chains:

```lua
if x?.tag == "ok" then
    print(x.value)
end
```

If the base **is** a table, indexing proceeds normally (respecting `__index` metamethods). If a table lookup yields `nil`, a subsequent unconditional `.field` or `[key]` still errors—use `?.` or `?[` again to guard nested levels.

Parentheses delimit the short-circuit chain: `(a?.b).c` evaluates `a?.b` first and then unconditionally indexes `.c`. Call chains starting with conditional indexing (`obj?.on_done(val)`) are valid call statements, and `return obj?.handler(x)` is a proper tail call when `obj` is a table (with no active close handlers).

Conditional indexing cannot be used as an assignment or compound-update destination (`a?.b = 1`, `a?.b.c = 1`, and `a?.b += 1` are parse errors).

### Signatures and binding

Functions declare ordered, unique parameter names, optional defaults, and an optional final rest parameter `...rest`. Parameter names are part of the function's callable interface and are retained at runtime. There is no `:` method call syntax or implicit `self`; `obj.f(x)` passes only `x`.

The callee evaluates first. Then `f(entries)` binds arguments as if constructed into a table and passed via `f(...{entries})`:

1. All raw argument entries participate. Only non-negative safe integer positions and string names can bind fixed parameters.
2. Positional keys bind fixed parameters by index and string keys bind them by name. Supplying the same parameter both positionally and by name is an error.
3. All unconsumed entries go into a fresh rest table. Only excess positions shift down by the number of fixed parameters (preserving gaps); all other keys, including booleans and table identities, are unchanged. If the function has no rest parameter, leftover arguments are ignored. Standard library functions follow the same rule.
4. Missing parameters evaluate their defaults once, left to right, in the defining scope with earlier parameters already bound. Parameters without defaults receive `nil`.
5. Inside the body, parameters are mutable locals.

```lua
const pair = fn(x, y = x) => {x, y} end
const wrap = fn(...rest) => pair(...rest) end

pair(3)                    -- {3, 3}
pair(3, y: nil)            -- {3, 3}
pair(3, y: false)          -- {3, false}
pair(nil, 4)               -- {nil, 4}
pair(...{nil}, 4)          -- {4, 4}
pair([1]: 4)               -- {nil, 4}
pair(1, 2, 3, z: 4)        -- {1, 2}; leftovers are ignored
pair(x: 1, ...{x: 2})      -- {2, 2}
pair(x: 1, x: nil)         -- {nil, nil}
pair(1, x: 2)              -- error: bound positionally and by name
```

## Bindings, patterns, and assignment

All names resolve lexically; unresolved names are compile errors. There is no global table or `_ENV`. Six built-ins—`require`, `error`, `pcall`, `type`, `tostring`, and `setmetatable`—are lexical constants that cannot be rebound, though their names remain valid as table keys and named arguments.

- `local` declares a mutable binding; `const` prevents rebinding (the referenced value may still be mutable). Both take a single target (`local target = expr` or `const target = expr`) and require an initializer, which sees the outer scope.
- Declarations accept a single name, `_` wildcard, or destructuring pattern (there are no comma-separated multi-target declarations). Duplicate names within a single pattern are compile errors; later declarations may shadow outer ones.
- `_` discards a position or field without introducing a readable name and may appear multiple times. Function parameters must be real names.
- `const rec f = fn(...) ... end` puts `f` in scope inside its own body. `local rec` is rejected, and there is no `function f()` declaration shorthand.
- `rec` and `close` act as modifiers only between `const` and a single binding name (or `_` for `close`). `local rec = 1` and `const close = api.close` are ordinary declarations.

### Destructuring

Each pattern, even `{}` or a nested pattern, requires a table. A missing leaf yields `nil`, but a missing nested table needs a default such as `const {child: {:x} = {}} = t`. A pattern evaluates its source once and reads fields in source order using ordinary indexing (so `__index` applies). Positional and keyed fields may mix; only positional fields advance the pattern's cursor from `0`. `:x` is shorthand for `x: x`, and `key: target` renames or nests. Missing fields evaluate a lazy `= default` or yield `nil`. In declarations, defaults can reference earlier bindings from the same pattern.

A trailing `...rest` collects unconsumed raw entries of a table into a new table, excluding consumed keys (including `_`) and shifting remaining non-negative integer keys down by the number of positional fields. Virtual fields from `__index` are skipped, and collecting rest requires a table value.

```lua
const {user: {:name}, port: p = 80, ...rest} = config
const {first, :tag, second = first, ...tail} = items
const {_, ...suffix} = {[0]: 1, [4]: 5}    -- suffix is {[3]: 5}
```

### Evaluation order and assignment

Subexpressions evaluate left to right, subject to short-circuiting, branch selection, and lazy defaults. Assignment takes a single destination target (`desttarget = expr`, no comma-separated multi-target assignments). Use destructuring assignment to swap or update multiple bindings, e.g., `{a, b} = {b, a}`:

1. Evaluate destination bases and keys once, left to right, saving them before later expressions can rebind their names.
2. Evaluate the right-hand expression.
3. Destructure in source order, performing field reads and lazy defaults.
4. Write destinations from right to left (reversing individual destinations inside patterns as well). Writes are non-transactional.

Statically duplicate destinations (such as `{:x, y: x} = t` or `{x, x} = {1, 2}`) and assignments to `const` bindings are compile errors. Runtime aliasing (`{a[i], a[j]} = {1, 2}`) is allowed.

Compound assignments (`+=`, `-=`, `*=`, `/=`, `//=`, `%=`, `^=`, `..=`, `&=`, `|=`, `<<=`, `>>=`) take a single destination. The destination is evaluated once, read once, combined with the evaluated RHS, and written back.

## Scope cleanup and coroutines

`const close handle = open(path)` (or `const close _ = acquire()`) registers a non-reassignable resource. Values with a `__close` metamethod are registered, `nil` and `false` are ignored, and any other value raises an error at binding time.

Outgoing values are computed before resources close. Resources close in reverse declaration order on normal exit, `continue`, `break`, `return`, and error unwinding. In `repeat`, resources declared in the body remain open during the `until` test.

`__close(resource, err)` receives the resource and the pending error (or `nil`). If a `__close` hook raises an error, it replaces the pending error while remaining resources still close. Coroutine suspension and closing follow [Lua 5.5's rules](https://www.lua.org/manual/5.5/manual.html#3.3.8): yielding suspends open scopes, an error from `coroutine.resume` leaves the coroutine stack intact until `coroutine.close` unwinds it, and `coroutine.wrap` closes on error. Yielding works across Zua function calls, `pcall`, and `__call` metamethods; attempting to yield across synchronous operator/access/cleanup metamethods (`__add`, `__index`, `__newindex`, `__close`, etc.) or `require` raises a runtime error.

## Modules

Files compile as parameterless functions. Modules that take configuration return a function:

```lua
-- car.zua
return fn(lemon = false)
    if lemon then return "lemon" end
    return "good one"
end

-- caller
const lemonCar = require("car")(lemon: true)
```

`require(name)` asks the host to authorize and resolve `name` before consulting the module cache, even on cache hits. A name resolves the same way for every caller. The host supplies the module's cache identity, so two names may map to the same module.

On a cache miss, the module is marked as loading and invoked with no arguments. Re-entering a loading module raises an error. If loading fails, the loading marker is cleared so later calls may retry. On success, the module's single return value (including `false` or `nil`) is cached and replayed on subsequent calls.

A returned table is frozen before it is cached, exactly as `const {...}` would freeze it: importers share one immutable snapshot. The standard modules are frozen too. A module can still have private state, but it must live in local variables that its functions capture, not in the exported table:

```lua
-- counter.zua
local count = 0
return {bump: fn() count += 1 => count end}
```

Because the snapshot is a copy, a function that writes to the original export table changes nothing that importers can see.

### Reloading

`require(name, reload: true)` runs the module again and replaces the cached result, which later `require(name)` calls return. If the new version fails to load, the error propagates and the previous result stays cached, so a running program survives a broken edit.

Reloading does not alter values that were already imported. Code that should pick up new versions calls `require` where it uses the module, which is a cache lookup, instead of keeping the result:

```lua
const update = fn(dt) => require("game").update(dt) end  -- always the current version
```

Only the named module runs again; reload its changed dependencies first. A host can also replace a module without the program's help by resolving its name to a new cache identity.

## Operators

- Strings and numbers never coerce automatically: `"2" == 2` is `false`, and `"2" + 1` and `"n=" .. 2` are type errors.
- Arithmetic (`+`, `-`, `*`, `/`, `//` floor division `floor(a / b)`, `%` Lua floor modulo, `^`, unary `-`) operates on IEEE 754 `Double`s (for example, `1 / 0` and `1 // 0` produce `inf`, and `0 / 0` produces `nan`).
- `!=` replaces `~=`. Bitwise operators (`&`, `|`, `~` binary XOR, `~` unary NOT, `<<`, `>>`) follow JS 32-bit signed integer (`ToInt32`) semantics: finite operands truncate toward zero and wrap modulo `2^32` into signed 32-bit ints (`NaN`/`±inf` become `0`), shift counts are masked by `& 31`, and `>>` is arithmetic (sign-extending) right shift. Non-number operands fall back to metamethods (`__band`, `__bor`, `__bxor`, `__bnot`, `__shl`, `__shr`) or raise a type error. XOR has no compound assignment form.
- Arithmetic, bitwise, concatenation, and length metamethods may return any type. Comparisons coerce metamethod results by truthiness and always return booleans; `!=` evaluates `not (a == b)`.
- Unary metamethods (`__unm`, `__bnot`, `__len`) receive a single operand.
- `__call` receives the called object first, followed by the call's arguments under normal parameter binding.
- `__tostring` receives the value and must return a string. `tostring` and `print` both use it.
- The remaining operator metamethods are `__add`, `__sub`, `__mul`, `__div`, `__idiv`, `__mod`, `__pow`, `__concat`, `__eq`, `__lt` and `__le`.
- Primitive types have no shared metatables (strings have no method lookup).

## Standard library

Standard modules are loaded via `require`. Sequence indices and byte offsets are zero-based.

### Strings and iteration

Source text and string values must be valid UTF-8. Byte escapes are validated together at the end of a literal: `"\xC3\xA9"` equals `"é"`, but `"\xFF"` is rejected. No normalization occurs: `#"é"` is 1, `#"e\u{301}"` is 2, and these strings are distinct keys. A scalar is not necessarily a grapheme or display cell. Strings do not support field or numeric indexing.

`std.string` uses zero-based, half-open ranges. Offsets must be safe integers. Both slicing and searching reject negative or out-of-range bounds; slices also reject reversed ranges.

| Unicode scalars | UTF-8 bytes | Result |
| --- | --- | --- |
| `#s` | `byteLength(s)` | Length in the specified units |
| `slice(s, start, stop)` | `byteSlice(s, start, stop)` | Substring, defaulting to the whole string. Byte endpoints must be scalar boundaries. |
| `find(s, needle, start)` | `byteFind(s, needle, start)` | First literal match at or after `start` (default 0), as a positional pair `{start, stop}`, or `nil`. An empty needle matches at the first scalar boundary at or after the start. |
| `chars(s)` | `bytes(s)` | Iterator of single-scalar strings or byte numbers (0–255) |
| `slice(s, i, i + 1)` | `byte(s, index)` | One scalar or byte. Unlike slicing, `byte` returns `nil` outside the string. |

`std.iter.entries(t)` takes a shallow snapshot of the stored key/value pairs at call time, ignoring `__index` and `__len`. It visits each pair once in unspecified order, not holes. Later replacements and deletions do not change the snapshot; referenced objects are still shared. All three iterators return `nil` on exhaustion and on subsequent calls.

```lua
const text = require("std.string")
const {:entries} = require("std.iter")
const s = "aé😀"
const matchRange = text.find(s, "😀")      -- {2, 3}; byteFind gives {3, 7}
const face = text.slice(s, ...matchRange) -- "😀"
const counts = {}
for ch in text.chars(s) do counts[ch] = (counts[ch] or 0) + 1 end
for {ch, count} in entries(counts) do
    -- process each stored pair
end
```

### Lexical built-ins

`require(name, reload)`, `error(message)`, `pcall(f, ...args)` (returns `{true, result}` on success or `{false, err}` on error), `type(value)`, `tostring(value)`, and `setmetatable(t, mt)`.

### Modules

- `std.io`: `print(...values)` converts positional arguments as `tostring` does and writes them separated by tabs, with a trailing newline.
- `std.math`: single-argument `abs`, `floor`, `ceil`, `sqrt`, `exp`, `sin`, `cos`, `tan` (parameter `x`), variadic positional `min` and `max`, and constants `pi`, `huge`, `mininteger` (`-(2^53 - 1)`), and `maxinteger` (`2^53 - 1`).
- `std.coroutine`:
  - `create(f)` — returns a new coroutine thread.
  - `resume(thread, ...args)` — first resume forwards `...args` (positional and/or named) to `f`; subsequent resumes use one value (default `nil`). Returns `{true, value}` on yield or return, or `{false, err}` on error.
  - `yield(value)` — yields an optional single value (default `nil`) and returns the single value passed to the next `resume`.
  - `status(thread)` — returns `"suspended"`, `"running"`, `"normal"`, or `"dead"`.
  - `running()` — returns `{thread, is_main}`.
  - `close(thread)` — closes a suspended or dead coroutine and returns `{true}` or `{false, err}`.
  - `wrap(f)` — returns a wrapper function that resumes `f` and returns the yielded/returned value directly (closing and re-raising on error).

## Limits

Exceeding any of these raises an ordinary error rather than crashing. Only the first happens while compiling; `pcall` can catch the others as `"stack overflow"`.

| Limit | Value |
| --- | --- |
| Nested syntax (blocks, parentheses, chained suffixes, right-associative operators) | 200 levels |
| Registers in one coroutine's call stack | 1,000,000 |
| Nested metamethods, `__close` hooks, `require` and coroutine resumes | 100 |

Tail calls to Zua functions use no stack. A tail call to a native function or `pcall` is an ordinary call.

## Language development

See the [roadmap](roadmap.md) for proposed changes and [rejected features](rejected-features.md) for decisions about what to leave out.
