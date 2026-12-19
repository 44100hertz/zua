# Zua language design

This working specification supersedes the [initial proposal](README.md#initial-proposal). Zua is a small embeddable language built around lexical bindings, closures, sparse tables and multiple results. See the [grammar](GRAMMAR.md) for syntax, the [library notes](LIBRARY.md) for standard modules and the [work plan](TASKS.md) for implementation decisions still to make.

## Absence, results and tables

`nil` is absence **at a particular position or key**. Storing `nil` removes a key. Reading a missing key or a missing result gives `nil`. Only `nil` and `false` are falsy; `0`, `0.0`, `""` and `{}` are truthy. No hook changes truthiness. Use `false` when an explicit falsy value must survive storage or argument binding.

There are two kinds of lists:

- A **result list** has positions but no names. Interior gaps matter; trailing absence is unobservable. Returning `1, nil` is indistinguishable from returning `1`, but `1, nil, 3` has a third result.
- A **table** is a mutable, sparse mapping. Its **raw span** is one more than its largest stored non-negative integer key, or zero if none exists. A key holding `false` counts. Structural operations use stored entries and raw span, never `__index` or `__len`.

A scalar context takes the first result or `nil`. In a result list (declaration or assignment right side, `return`, `=>`, `break`), evaluate expressions left to right. All but the last supply one position each. A final call or control-flow expression (`if`, `do`, loop) supplies all its results, omitting trailing absence. Any other final expression supplies one position. Parentheses force one position even for a call with no results. The same adjustment applies to positional entries in a constructor, with expansion only if the entry is last in the whole constructor.

```lua
const {:unpack} = require("std.table")
const pair = fn() => 1, 2 end
const a, b = pair()         -- receive results
const t = {pair()}          -- capture results as a table
const {x, y} = t            -- destructure a table
const first = {(pair())}    -- {1}
return unpack(t)            -- expand raw positions into results
```

`...e` is a **table-building operation**, not an expression or a splice in a result list. `return ...t` and `const a, b = ...t` are syntax errors. Use `unpack` when results are needed. `...name` in a signature or pattern does the converse: it collects rest entries into a table.

## Bodies and control flow

A body is a lexical scope containing statements and an optional final exit or tail value. Newlines and indentation do not decide statement boundaries. `;` forces a boundary: `f(); (g)()` is two calls, unlike `f()(g)()`. Calls require parentheses.

**Every body follows the same rule.** Normal completion produces zero results unless the body ends in `=> list`, which supplies its results without jumping. A statement discards its results, even when it is last. There is no implicit passthrough.

- `return [list]` exits the enclosing function or file.
- `break [@name] [list]` exits the nearest loop, or the named loop or `do`, with optional results.
- `continue [@name]` advances the nearest loop or a named loop. It carries no results.

`=>`, `return`, `break` and `continue` must each be last in their immediate body. `if`, `do` and loops can be statements or expressions. The same program text computes the same results either way; only the consumer differs.

| Construct | Results |
| --- | --- |
| Function or file | Its body's results or an explicit `return` |
| `if` | The taken branch's results, or none if no branch is taken |
| `do` | Its body's results or those of a labeled `break` |
| `while`, `for`, `repeat` | The exiting `break`'s results, or none on exhaustion; each iteration's normal body results are discarded |

```lua
const abs = fn(x)
    if x < 0 then return -x end
    => x
end

const choose = fn(c, x, y)
    => if c then => x else => y end
end

const discard = fn(x)
    if x then => 1 end       -- legal, but the statement discards 1
end                         -- zero results

const find = fn(items, limit = 10)
    => for i = 0, #items do
        if items[i] > limit then break i, items[i] end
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

Labels are `@name:` before a loop or `do`. Unlabeled `break` and `continue` pass through `if` and `do`. Missing targets, unknown labels, overlapping duplicate labels, `continue` to a non-loop and jumps across function boundaries are compile errors. There is no `goto`.

An exit abandons the surrounding computation, not side effects already performed. In `f(a(), if c then return 1 end)`, `a` runs first; if `c` is truthy the function returns `1` without calling `f`.

A call is a **proper tail call** when all its results pass directly to the enclosing function's or file's caller with no work or cleanup left. This includes both calls in `=> if c then => f() else => g() end` at the end of a function. It excludes `const x = do => f() end`, `return (f())`, and calls with pending cleanup, including an implicit iterator handle.

### Loops

Numeric `for` includes the start and excludes the stop. `for i = 0, n do … end` visits `0` through `n-1` for positive integer `n`. A positive step continues while `i < stop`; a negative step while `i > stop`. The default step is `1`; zero is an error. Integer stepping avoids overflow at the bounds.

Generic `for a, b in expr do … end` evaluates `expr` once for up to two results: a zero-argument iterator callable and an optional closing handle. Each iteration calls the iterator. A first result of `nil` stops the loop; otherwise its results bind the loop targets (names, `_` or patterns). The handle follows the `const close` rules for the lifetime of the loop, not just one iteration.

Loop variables are `const` within each iteration. In `repeat`, `continue` goes to the `until` test and cannot skip initialization of a binding in scope there. The test consumes a full expression; parenthesize the loop to apply an outer operator: `(repeat break 1 until true) and false`.

## Tables and calls

### One construction algorithm

Table constructors and argument lists have exactly the same entries. Evaluate them left to right, beginning with a fresh table and a positional cursor at `0`:

1. A positional entry writes its adjusted results at successive cursor positions. Each position advances the cursor, even when writing `nil`.
2. `k: value`, `:k` (short for `k: k`) and `[key]: value` write one key without advancing the cursor. Evaluate a computed key before its value. Both are scalar contexts.
3. `...e` evaluates `e` in scalar context and snapshots the resulting table's raw entries and span. Copy every stored entry, adding the cursor to non-negative integer keys and leaving other keys unchanged. Advance by the source's raw span. Holes are not writes.

Later writes to a key win, including deletion by `nil`. The cursor is temporary; the completed table remembers only stored entries. If `f` returns nothing (or just `nil`), `{[0]: 1, f()}` retains the `1`, while `{[0]: 1, (f())}` deletes it.

```lua
{1, nil, 3}                     -- keys 0 and 2; span 3
{1, ...{nil}, 3}                -- keys 0 and 1; the spread has span 0
{1, ...{[0]: 2, [2]: 4}, 5}    -- {1, 2, nil, 4, 5}
{[0]: 1, 2}                     -- {2}; a keyed write does not move the cursor
```

`#t` defaults to raw span but may be overridden by `__len`. Strings use byte lengths. Nonrepresentable spans and out-of-range shifted keys have unspecified language behavior; implementations must still preserve host memory safety and avoid C undefined behavior. Copying sparse entries does not inherently require allocating their gaps. Dense expansion is subject to VM limits; see [library notes](LIBRARY.md#tables-and-results).

### Binding a signature

Functions have ordered, unique, named parameters, optional defaults and an optional final rest parameter `...rest`. Names are part of the public API, retained even without debug information. C functions exposed to Zua declare the same metadata. `obj.f(x)` passes only `x`; there is no `:` call or implicit `self`.

Evaluate the callee first. Then `f(entries)` binds exactly as `f(...{entries})` would; the implementation need not allocate the intermediate table.

1. Keep string keys and non-negative integer keys; ignore other keys.
2. Bind positional keys to fixed parameters by index and string keys by name. A parameter supplied through both routes is an error. Repeated writes to the same key were already resolved during construction.
3. Collect excess positional entries and unknown names in a fresh rest table. Subtract the number of fixed parameters from excess positional keys, preserving gaps. Without a rest parameter, any leftover is an error. Complete these checks before evaluating defaults.
4. Missing parameters take their defaults, evaluated once in declaration order in the defining scope with earlier parameters visible. A parameter without a default receives `nil`.
5. Enter the body with parameters as mutable locals.

```lua
const pair = fn(x, y = x) => x, y end
const wrap = fn(...rest) => pair(...rest) end

pair(3)                     -- 3, 3
pair(3, y: nil)             -- 3, 3
pair(3, y: false)           -- 3, false
pair(nil, 4)                -- nil, 4
pair(...{nil}, 4)           -- 4, 4
pair([1]: 4)                -- nil, 4
pair(x: 1, ...{x: 2})       -- 2, 2
pair(x: 1, x: nil)          -- nil, nil
pair(1, x: 2)               -- error: positional and named binding of x
```

## Names, patterns and evaluation

Names resolve lexically. Unresolved reads or writes are compile errors. There is no global environment or `_ENV`. The six built-ins `require`, `error`, `pcall`, `type`, `tostring` and `setmetatable` are first-class lexical bindings that cannot be rebound. Their spellings are valid field and argument keys. Everything else comes from modules or values passed to the code.

- `local` binds mutable names. `const` forbids rebinding, not mutation of contents. Both require initialization. Initializer expressions see the outer scope; missing results bind `nil` and excess results are dropped.
- A declaration introduces names, `_` wildcards or patterns. Duplicate names anywhere in one declaration or loop target list are compile errors. Separate declarations may shadow earlier bindings.
- `_` consumes a position or field without introducing a readable name. It may repeat. Function parameters, including rest parameters, must be real names.
- `const rec f = fn(…) … end` puts `f` in scope inside its own function. This is the only recursive declaration. `local rec f` is a compile error. There is no named function or method declaration syntax.
- `rec` and `close` are modifiers only between `const` and a single name (or `_` for `close`). `local rec = 1` and `const close = api.close` are ordinary declarations.

### Destructuring

Evaluate the source once. Read fields in source order using **ordinary indexing**, including `__index`. Positional and keyed fields may mix. Only positional fields advance the pattern cursor, starting at `0`. `:x` means `x: x`; `key: target` renames or nests. A missing field takes a lazy `= default` or `nil`. Defaults in declarations can see bindings already introduced by earlier fields.

A final `...rest` collects unconsumed raw entries of a table into a fresh table. Exclude consumed keys, including wildcards. Shift remaining non-negative integer keys down by the number of positional fields, preserving gaps. Virtual entries from `__index` cannot be enumerated. Collecting rest requires a table even when ordinary indexing works on other objects.

```lua
const {user: {:name}, port: p = 80, ...rest} = config
const {first, :tag, second = first, ...tail} = items
const {_, ...suffix} = {[0]: 1, [4]: 5}    -- suffix is {[3]: 5}
```

### Evaluation and assignment

Evaluate subexpressions left to right, subject to short-circuiting, branch selection and lazy defaults. Assignment is a statement. It uses the same patterns with assignable destinations:

1. Evaluate destination bases and keys once, left to right. Save their values even if a later expression rebinds their names.
2. Evaluate all right-hand expressions left to right.
3. Destructure in source order, including ordinary reads and any needed defaults.
4. Write destinations from right to left, reversing the source order of the individual destinations within patterns too. Writes are not transactional; a failing hook need not undo earlier writes.

Reject statically identifiable duplicate destinations, including `x, x = 1, 2` and `{:x, y: x} = t`. No runtime alias check is required for `a[i], a[j] = 1, 2`. Rebinding a constant by any means is a compile error.

A read-modify-write update (`+=`, `-=`, `*=`, `/=`, `//=`, `%=`, `^=`, `..=`, `&=`, `|=`, `<<=`, `>>=`) has one destination. Evaluate it once, read once, evaluate the right side once, then write. In `a[nextKey()] += delta()`, `nextKey` runs before `delta`.

## Scope cleanup and coroutines

`const close file = open(path)` or `const close _ = acquire()` registers a non-reassignable resource. Accept a value with `__close`, ignore `nil` and `false`, and reject anything else at binding time. Evaluate outgoing values before closing. Close in reverse declaration order when scopes unwind, including on `continue`, `break`, `return`, normal completion and error unwinding. In `repeat`, resources in scope at the `until` test remain open through the test.

The hook receives the resource and the pending error or `nil`. A hook error replaces the pending error or normal exit; remaining resources still close. Follow [Lua's closing and coroutine lifecycle](https://www.lua.org/manual/5.5/manual.html#3.3.8), including restrictions on yielding from hooks. Yield suspends a scope. Abandoning a suspended coroutine does not guarantee cleanup. An unhandled error reported by `coroutine.resume` leaves its stack intact; `coroutine.close` unwinds it. `coroutine.wrap` closes on error.

## Files, modules and authority

Files are parameterless functions. A module that needs inputs can return a function:

```lua
-- car.lua
return fn(lemon = false)
    if lemon then return "lemon" end
    return "good one"
end

-- elsewhere
const lemonCar = require("car")(lemon: true)
```

`require(name)` resolves and authorizes the request through the host **before consulting the cache**, even on a hit. The host determines module identity, so identical spellings need not resolve to the same module. A `require` value retains its defining file's authority when passed elsewhere. Code can delegate capabilities by passing that value or any other object it holds.

The cache is keyed by resolved identity. On a miss, mark the module loading and invoke its loader with no arguments. Reentering a loading module is an error. Failure clears the loading entry and propagates the error, allowing a retry. Success caches the whole result list, including `false` or zero results, and returns it unchanged on this and subsequent calls. Mutable results are shared. There is no synthetic `true`, extra loader-data result, public `package.loaded` or ambient filesystem or native-library search.

## Operators

- No automatic conversion between strings and numbers. `"2" == 2` is false; `"2" + 1` and `"n=" .. 2` are type errors. `!=` replaces `~=`. Lua's bitwise operators remain; XOR (`~`) has no update form.
- Arithmetic, bitwise, concat and length metamethods may return any type. Comparisons coerce hook results by truthiness and always yield booleans; `!=` is `not (a == b)`. Write hook results are ignored.
- Operator hooks receive exact operands, without Lua's duplicate operand for `__unm` and `__len`. `__call` receives the called object first, followed by the supplied arguments under normal binding rules.
- Primitive types have no shared metatables.

## Deferred

`match`, pipes, immutable collections and structured error chaining are not part of the current language. Keep the Lua machinery needed for embedding, lexical captures, multiple results and proper tail calls while removing displaced features. The [Lua base audit](LUA-AUDIT.md) records implementation constraints and the choice of Lua 5.5.1.
