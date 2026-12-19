# Zua language design

This is the working specification, not an implementation. It supersedes the [initial proposal](README.md#initial-proposal) where they differ. Zua is a **statement-oriented** language with `do … break … end` (and loops) plus `match` for computing `const` values without nested IIFEs. The key data distinction is between **results** (ordered values flowing out of an expression) and **tables** (one value containing keyed data). Only explicit spread (`...`) inspects keys or expands collections.

## Statements, expressions and exits

An expression produces zero or more results. Zero results and one `nil` are different. A scalar context, such as an operand, condition, field initializer or ordinary call argument, takes the first result or `nil` if there is none. Parentheses group without changing the result count.

**Only `false` and `nil` are falsy.** Everything else, including `0`, `0.0`, `""` and `{}`, is truthy. This rule applies to conditions, `not`, short-circuit `and` and `or`, comparison coercion, and library predicates. A condition receiving zero results tests `nil`; one receiving two results tests only the first. No truthiness hook can override this.

A body is a lexical scope containing a sequence of statements: declarations (`local`, `const`), assignments and updates, control flow (`if`, `while`, `for`, `repeat`, `do`, `match`), exits (`return`, `break`, `continue`), and calls. Parse each statement as far as the grammar allows, then start the next. Spaces, newlines and indentation never decide where statements end. Use `;` only as an optional separator to force a boundary (for example, `f(); (g)()` rather than chained `f() (g)()`). Calls require parentheses; Lua's bare string and table argument forms are gone. There is no implicit expansion of the last call argument as in Lua.

Bodies do **not** implicitly return their last expression. Reaching the end of a body yields zero results, and `;` never changes what a body produces.

| Construct | Normal completion | Value production | Catches `break`? |
| --- | --- | --- | --- |
| File or `fn` | Zero results | `return` | No; catches `return` |
| Standalone `do … end` | Zero results | `break` | Yes |
| `while`, `for`, `repeat` | Zero results on exhaustion | `break` | Yes |
| `if` | Zero results | Transparent to `break` / `return` | No |
| `match` | Selected arm results | Arms yield values directly or exit | No |

- `return` exits the current function or file, even from inside a loop. `return f(...)` is a proper tail call unless a `const close` resource is active in scope.
- `break` exits the nearest loop or standalone `do … end` block. The `do` in a loop or `match` header is not another target.
- `continue` advances the nearest loop to its next step or condition, carrying no values. In `repeat`, it goes to the `until` test; it cannot skip initialization of a binding in scope at that test.
- Prefix a block or loop with `@name:` to target it with `break @name` or, for loops only, `continue @name`. Unknown, missing or overlapping duplicate targets and jumps across function boundaries are compile errors. There is no `goto`. For arbitrary control flow, use a `while` loop with a `match` on an explicit state variable.

Declarations, assignments, and exits (`return`, `break`, `continue`) are statements, not subexpressions (they cannot appear inside operands, conditions, table constructors, or call arguments). Bare `return` and `break` carry zero results. With one expression they forward all its results. With a comma list they take one scalar per expression, left to right. Positional spread (`...xs`) expands a pure array or dense vector into results (`return ...xs`, `return a, ...xs`, `break ...xs`). A following expression is an exit value even across a newline unless separated by `;`.

```lua
const answer = @search: do
    while ready() do
        const item = read()
        if accepts(item) then break @search item end
    end
    break fallback()
end

const dupref = do
    const x = {}
    break {x, x}
end
```

Here `break item` without the label would finish only the loop and still run `fallback()`. Making `if` transparent keeps ordinary loop exits useful. Using `@name:` on declarations avoids any ambiguity between `break @b expr` and `break @b: do … end`.

### Loops

Numeric `for` loops include the start and exclude the stop. `for i = 0, n do … end` visits `0` through `n-1` for positive `n`. A positive step continues while `i < stop`; a negative step continues while `i > stop`. The default step is `1`; zero is an error. Integer steps use overflow-safe arithmetic near integer bounds.

Generic `for` loops (`for a, b in expr do … end`) evaluate `expr` once for up to two results: a zero-argument iterator callable `iter` and an optional to-be-closed handle. Each iteration calls `iter()` with no arguments. **Zero results** stops the loop; one or more results bind the loop targets (names, `_`, or destructuring patterns, padding with `nil` and dropping excess), so `nil` can be yielded as a normal element. The optional closing handle is closed on every loop exit under the `const close` rules.

All loop variables in both numeric and generic `for` are `const` within each iteration.

## Names and updates

- Names resolve lexically. An unresolved read or write is a compile error. There is no global environment, implicit prelude, `_ENV` fallback or ambient module loader.
- `local` binds mutable names; `const` forbids rebinding, not mutation of a value's contents. Both require initialization.
- A `local` or `const` declaration binds a comma-separated list of targets: plain names, `_` wildcards, array patterns (`{a, b, ...rest}`), or object patterns (`{:a, k: p, ...rest}`), e.g., `const {:a}, {:b} = pair(x)` or `const _, value = firstAbove(samples)`. The initializer uses the same multi-result rule as `return` and `break`: one expression forwards all its results; a comma list takes one scalar per expression, left to right, with `...xs` expanding pure arrays or dense vectors. Excess results are dropped; missing slots take `nil`. Initializers see the outer scope.
- `_` is a wildcard discard in bindings, destructuring, assignments, `match` patterns, and function parameters; it never introduces a readable name and may appear multiple times.
- `const rec f = fn(...) … end` puts `f` in scope inside its own function without ever allowing reassignment. This is the only recursive declaration. It requires a single name and a function literal. `local rec f = …` is a compile error. There is no `function`, `fn f(...)` declaration or method declaration syntax.
- `rec` and `close` are modifiers only between `const` and a single binding name (or `_` for `close`). Thus `local rec = 1` and `const close = api.close` remain ordinary declarations. No angle brackets or stacked modifiers.
- Assignments (`a, b = b, a`, `a, b = pair(x)`, `{a, b} = arr`, `{:a, b: x} = obj`) are statements yielding zero results. They support multi-target and destructuring LHS using the same patterns (with assignable destinations and `_`) and the same multi-result RHS rules as `local`/`const`. Evaluate all destination bases/keys and RHS values before writing, so `a, b = b, a` swaps without a temporary.
- Read-modify-write updates (`+=`, `-=`, `*=`, `/=`, `//=`, `%=`, `^=`, `..=`, `&=`, `|=`, `<<=`, `>>=`) are single-target statements yielding zero results. Evaluate the destination once, read once, evaluate the right side once, then write. Thus `a[nextKey()] += delta()` calls `nextKey` once, before `delta`. Rebinding a constant, including by destructuring assignment or update, is a compile error.

### Scope cleanup

Use `const close file = open(path)` (or `const close _ = acquire()`) for a single non-reassignable resource. Following [Lua's to-be-closed variables](https://www.lua.org/manual/5.5/manual.html#3.3.8), accept a value with `__close` or ignore `nil` and `false`; reject anything else at binding time. After evaluating any outgoing values, close resources in reverse declaration order on every scope exit, including `continue`, `break`, `return` and error unwinding (in `repeat`, after evaluating the `until` test). Pass the resource and the pending error (or `nil`) to the hook; hooks must accept both arguments (or default the second). If a hook raises an error, it replaces the pending error while remaining resources continue closing, matching Lua's current error model. A yield suspends the scope rather than exiting it.

## Tables, patterns and indexing

List constructors start at key `0`: `{10, 20, 30}`. Object constructors use `:` with explicit keys, `:name` as shorthand for `name: name`, and `{[expr]: val}` for computed keys:

```lua
const arr = {a, b}              -- {[0]: a, [1]: b}
const obj = {:a, :b, c: 3}      -- {a: a, b: b, c: 3}
```

Table literals also support spread (`{...xs, 4}`, `{...defaults, port: 8080}`), expanding pure arrays/vectors in index order and objects/records by key left to right (later entries overwrite earlier keys).

A pure array has exactly the raw keys `0` through `n-1`; the empty table qualifies. Its length is `n`. An object has only string keys. Other tables remain legal maps, but a hole, mixed keys or a nonzero starting index never silently turns into a positional list. Built-in `#` on a table requires a pure array unless a `__len` hook handles the operation. Strings use byte lengths. Standard sequence operations, iterator indices and byte offsets start at zero; ranges in library APIs are half-open `[start, stop)` and reject negative or out-of-order bounds.

Shape checks, patterns and spread inspect stored entries only, never `#`, `__index` or iterator hooks, and work uniformly across mutable tables and immutable vectors/records. In both mutable tables and immutable records, `nil` means absent: storing `nil` removes or omits a key, so `{y: nil}` is `{}` (use `false` when an explicit falsy value is needed). A hole in `{1, nil, 3}` therefore prevents pure-array spread on a mutable table, and a trailing absent key carries no length information.

```lua
const {user: {:name}, port: p = 80, ...rest} = config
const {first, second, ...tail} = items

const destination = match rest do
    case {kind: "local", :path} => path
    case {kind: "remote", :host} if isAllowed(host) => connect(host, port: p)
    case {kind: "none"} | nil => nil
    case _ => return nil
end
```

Destructuring evaluates its source once and uses the same syntax distinction as literals:
- **Array patterns** (`{a, b, ...rest}`) match pure arrays and dense vectors by index `0, 1, ...`, with an optional final `...rest` capturing remaining elements as a fresh immutable dense vector (or `..._` to ignore extras).
- **Object patterns** (`{:x, key: pattern, ...rest}`) match objects and immutable records by string key; `:x` means `x: x`, `key: pattern` renames or nests, and an optional final `...rest` captures extra fields as a fresh immutable record.
- **In declarations and assignments**, missing (`nil`) elements or fields take their lazy `= default` or `nil`, and extra elements/fields are ignored unless captured by `...rest`. Destructuring a value of the wrong shape fails. `local` or `const` applies to every bound name. Binding the same name twice in one pattern (other than `_`), including through aliases, nesting or rest, is a compile error in declarations, assignments and `match` arms.

`match` evaluates one scalar once and takes the first matching arm:
- **Patterns:** Literals (including signed numeric literals like `-1` and Lua's integer-float equality `0 == 0.0`) use primitive equality; `_` ignores a value; a name binds an arm-local constant; array patterns `{p0, p1}` require exact length unless `...rest` / `..._` is present; object patterns `{:x, k: p, ...rest}` require listed fields to be present (non-`nil`), allow extras and have no defaults; `{}` matches an empty pure array, object, vector or record; OR-patterns (`p1 | p2`) match left to right and must bind the exact same set of names on every branch; `p as name` binds the matched value alongside a subpattern.
- **Guards:** An optional `if cond` after the pattern is evaluated only if the pattern matches, with pattern bindings in scope; if falsy, matching continues with the next arm.
- **Arms:** After `=>`, an arm may yield one expression (forwarding all its results), a comma list (one scalar per expression, left to right, supporting `...xs` positional spread), or execute an explicit exit (`return`, `break`, `continue`). Use `do … break … end` for multi-step arms.
- Shape mismatch tries the next arm; no match raises an error. Pattern testing itself never invokes user-defined comparisons or field lookups; `...rest` is allocated only if the arm's pattern succeeds.

## One call convention

A function retains its ordered, unique parameter names even without debug information (except `_` placeholders, which are positional-only and unaddressable by name). C functions exposed to Zua declare the same signature metadata. Names are thus part of the public API. `obj.f(x)` passes only `x`; pass `obj` explicitly if needed. There is no `:` call or injected `self`.

Functions may optionally end their parameter list with a positional rest parameter (`...args`, binding excess positional arguments as an immutable dense vector) and/or a named rest parameter (`...:kwargs`, binding extra named arguments as an immutable record).

1. Evaluate the callee, then arguments left to right. `e` contributes one positional value, `key: e` one named value. `...e` evaluates one table, vector or record and snapshots its entries at that point.
2. Expand a pure array or vector in index order; expand an object or record by name. `{}` adds nothing. Reject every other spread. Positional values must precede named ones, including after expansion. Object iteration order cannot affect binding.
3. Fill named parameter slots from the left, then by exact name. Excess positional arguments go into `...args` if present, otherwise error; unknown named arguments go into `...:kwargs` if present, otherwise error. Reject duplicate slots and missing required arguments **before evaluating any defaults**.
4. For missing or `nil` optional slots, evaluate defaults once in declaration order, in the defining lexical environment with earlier parameters in scope. (Use `false` when an explicit falsy override is desired.)
5. Enter the body with mutable parameter locals (except `_` and `const` rest/implicit bindings) and an implicit `const arguments`: a shallow immutable record of all non-`nil` initial named bindings (including positional, defaulted, and named-rest entries). Reassigning a parameter does not change the record.

`arguments` is reserved and unavailable in parameter defaults. Each function gets its own record; capture an outer one under another name. A file is simply a top-level function with an open named-only signature (`...:arguments`) and no positional parameters; its `arguments` contains the host-supplied inputs, including any C APIs and libraries.

```lua
const pair = fn(x, y = x) return x, y end
const vector = fn(...xs) return xs end

pair(...{3, 4})            -- 3, 4
pair(...{y: 4, x: 3})      -- 3, 4
pair(3)                    -- 3, 3
pair(3, y: nil)            -- 3, 3 (nil triggers default)
pair(3, y: false)          -- 3, false
```

`pair(3, ...{x: 4})` fails for duplicate `x`. `pair(...{[1]: 4})` fails for shape. Named arguments handle skipping optional positional parameters cleanly (`f(10, c: 20)`). Positional `...` is uniform across calls (`f(...xs)`), literals (`{...xs}`), and results (`return ...xs`, `break ...xs`), so no separate `unpack` helper is needed.

## Operators and library boundaries

- No automatic conversion in either direction between strings and numbers. `"2" == 2` is false; `"2" + 1` and `"n=" .. 2` are type errors. Use explicit conversion functions. `!=` replaces `~=`; the old spelling is invalid, not an update operator.
- Bitwise operators (`&`, `|`, `~`, `<<`, `>>`) and their update forms (`&=`, `|=`, `<<=`, `>>=`) are retained from Lua (with no `~=` update form).
- Arithmetic, bitwise, concat and length metamethods may yield any type without casting. Comparison operators (`==`, `!=`, `<`, `<=`, `>`, `>=`) coerce metamethod results by truthiness and always yield a boolean; `!=` is `not (a == b)`. A write hook's results are ignored. Operator hooks receive exact operands (stripping Lua's historical duplicate second operand from `__unm` and `__len`). `__call` receives the called object as its first positional operand followed by the supplied arguments, using the normal call convention and full results.
- Primitive types (strings, numbers, booleans, `nil`, functions) have no shared ambient metatables, preserving capability isolation across files and keeping operations like string indexing cleanly reserved.
- Start with immutable dense vectors (fixed-length `0..n-1` sequences that track length `n` even when slots hold `nil`, preserving variadic `...args` and `(nil, err)` forwarding) and immutable string-keyed records (`nil` means absent, matching tables). `put` returns an updated collection without changing the original. Vector `map`, `filter` and `fold` traverse in ascending index order; callbacks receive `value` or `accumulator, value` for `fold`. Use the first callback result.
- Use [POSIX ERE](https://pubs.opengroup.org/onlinepubs/9799919799/basedefs/V1_chap09.html#tag_09_04)-style literals, escapes, `.`, bracket sets/ranges, anchors, grouping, alternation and `* + ?`, with leftmost-longest matching. Match UTF-8 by Unicode scalar value, with [Unicode properties](https://www.unicode.org/reports/tr18/) for categories such as `\p{L}` and scripts such as `\p{Greek}`. Reject invalid UTF-8 and unsupported syntax. No implicit normalization, grapheme clustering or Lua patterns.
- `regex.find(text, pattern)` yields zero-based, half-open **byte** offsets or zero results. A match at byte zero succeeds even if it consumes no bytes:

| Expression | Results | As a condition |
| --- | --- | --- |
| `regex.find("é!", ".")` | `0, 2` (one scalar, two bytes) | True |
| `regex.find("é!", "^")` | `0, 0` (empty match at the start) | True |
| `regex.find("é!", "x")` | No results | False |

## Future / deferred

- **Pipe operator (`|>`):** Deferred to keep the core semantics clean while evaluating how piping should interact with named arguments, table spreading, and unknown-arity result forwarding.
- **Structured errors and cleanup cause chaining:** Deferred in favor of Lua's existing error values and `__close` replacement behavior for v1.

The compatibility cuts above are intentional. When auditing upstream, keep machinery needed for a specified behavior or for embedding. For example, removing global lookup must not remove lexical captures, and removing Lua's anonymous `...` varargs must not remove multiple results or proper tail calls.
