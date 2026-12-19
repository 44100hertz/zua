# Zua language design

This is the working specification, not an implementation. It supersedes the [initial proposal](README.md#initial-proposal) where they differ. Zua starts as "more ergonomic Lua": statement-oriented bodies, tables as the one data structure, closures and multiple results, with dependencies, argument binding and control flow made explicit. Features that do not yet fit cleanly are listed under [deferred](#deferred) rather than half-specified.

## `nil` is absence

`nil` is not `null` or `undefined`. It is the same as nothing, and no construct may need to tell the two apart:

- Storing `nil` removes a key, so `{y: nil}` is `{}` and `{1, nil, 3}` has a gap at index `1`.
- Passing `nil` for an argument is the same as not passing it.
- A missing result reads as `nil`, and the number of results carries no meaning a program can observe.
- **Only `false` and `nil` are falsy.** Everything else, including `0`, `0.0`, `""` and `{}`, is truthy, in conditions, `not`, short-circuit `and`/`or`, comparison coercion and library predicates. No hook can change this.

Use `false` when an explicit falsy value must be stored or passed.

## Statements, values and exits

A body is a lexical scope containing a sequence of statements: declarations (`local`, `const`), assignments and updates, control flow (`if`, `while`, `for`, `repeat`, `do`), calls, and a final exit or tail value. Spaces, newlines and indentation never decide where statements end; `;` is an optional separator that forces a boundary (for example, `f(); (g)()` rather than the chained call `f()(g)()`). Calls require parentheses; Lua's bare string and table argument forms are gone.

An expression produces results. A scalar context, such as an operand or condition, takes the first result or `nil`. In any list (call arguments, constructor entries, `return`/`=>`/`break` lists, and declaration or assignment right sides), a **final entry that is a call or a value construct** (`if`, `do`, loop) contributes all its results, as in Lua; every other entry contributes one. Parentheses truncate to one result: `f((g()))` passes only `g`'s first result.

### Tail values and exits

A body produces a value only explicitly:

- **`=> list`** is a *tail value*: it may appear only as the last statement of a body and gives that body its results. It is not a jump.
- **`return list`** exits the enclosing function or file.
- **`break`** exits the nearest loop. **`break @name list`** exits the loop or block labeled `@name:` with results.
- **`continue`** advances the nearest loop (or `continue @name` a labeled loop) and carries no values.

`return`, `break`, `continue` and `=>` must each be the last statement of their body, as Lua requires of `return`. A following expression is therefore always part of the exit, never a new statement.

```lua
const val = if ready then => x else => y end

const dupref = do
    const x = {}
    => {x, x}
end

const double = fn(x) => x * 2 end

const answer = @search: do
    while more() do
        const item = read()
        if accepts(item) then break @search item end
    end
    => fallback()
end
```

| Construct | In value position yields | Unlabeled `break` |
| --- | --- | --- |
| File or `fn` body | `=>` or `return` results; zero results at the end | Compile error (no loop) |
| `do … end` | Its `=>` tail, or a labeled `break` | Passes through to the enclosing loop |
| `if … end` | The taken branch's `=>` tail; nothing if no branch is taken | Passes through |
| `while`, `for`, `repeat` | Values carried by its `break`; nothing on exhaustion | Caught |

- `if`, `do` and loops may appear anywhere an expression may.
- **Tail position.** A *value body* is a file or `fn` body, a value-position `do`, or a branch of a value-position `if`. An `if` or `do` that is the last statement of a value body is itself in value position, and its results become that body's. This applies recursively, so `fn(x) if x then => 1 else => 2 end end` needs no outer `=>`, and `=> f()` there is still a proper tail call. Elsewhere, a statement's results are discarded, and an `if` or `do` statement ending in `=>` is a compile error, since the value would be lost silently.
- An exit inside an expression abandons operands already evaluated: `f(a(), if c then return 1 end)` calls `a`, then returns `1` without calling `f`.
- In a `fn` body, a final `=> list` is the same as `return list`. `return f(...)` and `=> f(...)` are proper tail calls unless a `const close` resource is in scope.
- Labels are written `@name:` before a block or loop. Unknown, missing or overlapping duplicate labels, and jumps across function boundaries, are compile errors. There is no `goto`.

### Loops

Numeric `for` loops include the start and exclude the stop: `for i = 0, n do … end` visits `0` through `n-1` for positive `n`. A positive step continues while `i < stop`; a negative step while `i > stop`. The default step is `1`; zero is an error. Integer steps use overflow-safe arithmetic near integer bounds.

Generic `for` loops (`for a, b in expr do … end`) evaluate `expr` once for up to two results: a zero-argument iterator callable and an optional to-be-closed handle. Each iteration calls the iterator; **a first result of `nil` stops the loop**, as in Lua. Otherwise the results bind the loop targets (names, `_` or destructuring patterns). The closing handle is closed on every loop exit under the `const close` rules.

`continue` in `repeat` goes to the `until` test and cannot skip initialization of a binding in scope at that test. Loop variables are `const` within each iteration.

## Names and bindings

- Names resolve lexically. An unresolved read or write is a compile error. There is no global environment, `_ENV` or implicit prelude.
- A small fixed set of built-ins are keywords available in every file, such as `require`, `error`, `pcall`, `type`, `tostring` and `setmetatable`. The exact set is chosen during the Lua audit. Everything else, including the standard library, is a module: `const table = require("std.table")`.
- `local` binds mutable names; `const` forbids rebinding, not mutation of contents. Both require initialization.
- A declaration binds a comma-separated list of targets: names, `_` wildcards, array patterns (`{a, b, ...rest}`) or object patterns (`{:a, k: p, ...rest}`). Missing values bind `nil`; excess values are dropped. Initializers see the outer scope.
- `_` is a wildcard in bindings, destructuring and assignments. It never introduces a readable name. Function parameters must be real names.
- `const rec f = fn(…) … end` puts `f` in scope inside its own function without allowing reassignment. It is the only recursive declaration; `local rec f` is a compile error. There is no `function`, `fn f(…)` declaration or method declaration syntax.
- `rec` and `close` are modifiers only between `const` and a single name (or `_` for `close`). `local rec = 1` and `const close = api.close` remain ordinary declarations.
- Assignments (`a, b = b, a`, `{a, b} = arr`, `{:a, b: x} = obj`) are statements. They use the same patterns with assignable destinations, and evaluate all destination bases and keys and all right-side values before writing.
- Read-modify-write updates (`+=`, `-=`, `*=`, `/=`, `//=`, `%=`, `^=`, `..=`, `&=`, `|=`, `<<=`, `>>=`) take a single target. The destination is evaluated once, read once, the right side evaluated once, then written: `a[nextKey()] += delta()` calls `nextKey` before `delta`. Rebinding a constant by any means is a compile error.

### Destructuring

Destructuring evaluates its source once and reads it with **ordinary indexing**, so `__index` applies and host objects and class-style tables destructure naturally.

- **Array patterns** (`{a, b, ...rest}`) read indices `0, 1, …`.
- **Object patterns** (`{:x, key: pattern, ...rest}`) read string keys. `:x` means `x: x`; `key: pattern` renames or nests.
- Missing (`nil`) entries take a lazy `= default` or `nil`.
- A final `...rest` collects the raw entries not already bound into a fresh table, with array indices renumbered from `0`. Since `__index` cannot be enumerated, `rest` sees only stored entries.
- Binding the same name twice in one pattern (other than `_`) is a compile error.

```lua
const {user: {:name}, port: p = 80, ...rest} = config
const {first, second, ...tail} = items
```

### Scope cleanup

`const close file = open(path)` (or `const close _ = acquire()`) binds a non-reassignable resource. Following [Lua's to-be-closed variables](https://www.lua.org/manual/5.5/manual.html#3.3.8), it accepts a value with `__close` or ignores `nil` and `false`, and rejects anything else at binding time. After evaluating any outgoing values, resources close in reverse declaration order on every scope exit, including `continue`, `break`, `return` and error unwinding (in `repeat`, after the `until` test). The hook receives the resource and the pending error or `nil`. An error raised by a hook replaces the pending error while the remaining resources continue closing. A coroutine yield suspends the scope rather than exiting it.

## Tables

Constructors start positional entries at key `0`. Keys use `:`, with `:name` short for `name: name` and `[expr]: value` for computed keys:

```lua
const arr = {a, b}              -- {[0]: a, [1]: b}
const obj = {:a, :b, c: 3}      -- {a: a, b: b, c: 3}
```

- **Length.** `#t` is one more than the largest non-negative integer key, or `0` if there is none, unless `__len` handles it. So `#{[0]: true, [2]: false}` is `3`. Gaps are `nil` like any absent key. Implementations track the largest integer key so that `#` stays cheap. Strings use byte lengths.
- **Spread.** `...e` copies every entry of table `e`. Non-negative integer keys shift by the constructor's current positional index, which then advances by `#e`. All other keys are copied unchanged, and later entries overwrite earlier ones. So `{...{«entries»}}` equals `{«entries»}`, and `{a, ...{[0]: x, [2]: y}, z}` is `{a, x, nil, y, z}`.
- **Multiple results.** By the final-entry rule, `{f()}` captures everything `f` returns.
- Standard sequence operations, iterator indices and byte offsets start at zero. Ranges in library APIs are half-open `[start, stop)` and reject negative or out-of-order bounds.

## One call convention

A function has ordered, unique, named parameters, optional defaults, and an optional final rest parameter `...rest`. Names are kept without debug information, and C functions exposed to Zua declare the same metadata, so names are part of the public API. `obj.f(x)` passes only `x`; there is no `:` call or injected `self`.

**An argument list is written like a table constructor's entries**: `f(x, size: 2, ...opts)`. Calling `f(entries)` behaves as if those entries formed a table `A`, which is then bound:

1. Evaluate the callee, then entries left to right. `...e` snapshots table `e` at that point. Entries may be written in any order; positional entries are numbered in the order written. Computed keys (`[k]: v`) are not allowed in argument lists; spread a table instead: `f(...{[2]: x})`.
2. *Strip* `A`: keep string keys and non-negative integer keys. Other keys are skipped. If the positional span `#A` contains more than `SPREAD_GAP_LIMIT` gaps (default `256`, adjustable by a compiler flag), raise an error.
3. Bind positional keys to parameters in order, and string keys to parameters by name. Binding a non-`nil` value to a parameter twice is an error: `fn(color)` called with `f("blue", color: "red")` fails.
4. Leftovers go into the rest parameter as a fresh table: excess positional values renumbered from `0`, plus unknown names. Without a rest parameter, any leftover is an error. These checks run before any default is evaluated.
5. Parameters still `nil` take their defaults, evaluated once in declaration order, in the defining scope with earlier parameters visible. A parameter without a default is simply `nil`; a linter may warn about missing arguments.
6. Enter the body with parameters as mutable locals.

So `f(entries)` and `f(...{entries})` bind identically, and a rest parameter forwards exactly what it received:

```lua
const pair = fn(x, y = x) => x, y end
const wrap = fn(...rest) => g(...rest) end

pair(...{3, 4})            -- 3, 4
pair(...{y: 4, x: 3})      -- 3, 4
pair(3)                    -- 3, 3
pair(3, y: nil)            -- 3, 3 (nil is absence, so the default applies)
pair(3, y: false)          -- 3, false
pair(...{[1]: 4})          -- nil, 4
```

In result lists (`return`, `=>`, `break`), `...t` expands the positional span of `t` with gaps as `nil`. Results have no names, so string keys are skipped.

**Files are functions with no parameters.** A file's results are what `require` returns for it. A module that needs inputs returns a function taking them:

```lua
-- car.lua
return fn(lemon = false)
    if lemon then return "lemon" end
    return "good one"
end

-- elsewhere
const lemonCar = require("car")(lemon: true)
```

The host decides which module names `require` can resolve, per file or state. That is how capabilities are granted: a file can use only what it can require plus the built-in keywords.

## Operators and library boundaries

- No automatic conversion between strings and numbers. `"2" == 2` is false; `"2" + 1` and `"n=" .. 2` are type errors. `!=` replaces `~=`; the old spelling is invalid, not an update operator.
- Bitwise operators (`&`, `|`, `~`, `<<`, `>>`) and their update forms are retained from Lua.
- Arithmetic, bitwise, concat and length metamethods may yield any type. Comparisons (`==`, `!=`, `<`, `<=`, `>`, `>=`) coerce metamethod results by truthiness and always yield a boolean; `!=` is `not (a == b)`. A write hook's results are ignored. Operator hooks receive exact operands, without Lua's duplicate second operand for `__unm` and `__len`. `__call` receives the called object as its first positional argument, followed by the supplied arguments under the normal call convention.
- Primitive types have no shared metatables, so no capability leaks between files through them.
- Coroutines are retained.
- Regular expressions use [POSIX ERE](https://pubs.opengroup.org/onlinepubs/9799919799/basedefs/V1_chap09.html#tag_09_04)-style literals, escapes, `.`, bracket sets and ranges, anchors, grouping, alternation and `* + ?`, with leftmost-longest matching over UTF-8 scalar values and [Unicode properties](https://www.unicode.org/reports/tr18/) such as `\p{L}` and `\p{Greek}`. Invalid UTF-8 and unsupported syntax are rejected. There are no Lua patterns. `regex.find(text, pattern)` yields zero-based, half-open byte offsets, or nothing if there is no match; `regex.find("é!", "^")` yields `0, 0`, which is truthy.

## Deferred

- **`match`** and multi-result patterns such as `case nil, err`. Revisit once the grammar is stable; arms are expected to use the same `=>` tail values.
- **Pipe operator (`|>`).** With argument lists defined as tables, `a |> f(b)` may reduce to `f(...{a}, b)`, but this waits on `match` and the grammar.
- **Immutable data structures** (vectors, records, persistent `put`, `map`/`filter`/`fold`).
- **Structured errors and cleanup cause chaining.** Lua's error values and `__close` replacement behavior apply for now.
- **Regex details:** capture groups (POSIX submatch rules are hard to implement), a start offset for iterating matches, and the size cost of Unicode script tables.

The compatibility cuts are intentional. When auditing upstream Lua, keep machinery needed for a specified behavior or for embedding: removing global lookup must not remove lexical captures, and removing Lua's anonymous `...` varargs must not remove multiple results or proper tail calls.
