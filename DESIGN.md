# Zua language design

This is the working specification, not an implementation. It supersedes the [initial proposal](README.md#initial-proposal) where they differ. The key distinction here is between **results** (ordered values flowing out of an expression) and **tables** (one value containing keyed data). A pipe forwards results. Only explicit spread inspects keys.

## Expressions and exits

An expression produces zero or more results. Zero results and one `nil` are different. A scalar context, such as an operand, condition, field initializer or ordinary call argument, takes the first result or `nil` if there is none. Parentheses group without changing the result count.

**Only `false` and `nil` are falsy.** Everything else, including `0`, `0.0`, `""` and `{}`, is truthy. This rule applies to conditions, `not`, short-circuit `and` and `or`, and library predicates. A condition receiving zero results tests `nil`; one receiving two results tests only the first. No truthiness hook can override this.

A body is a lexical scope. Parse each expression as far as the grammar allows, then start the next. Spaces, newlines and indentation never decide where expressions end. A body yields its last expression's results. An empty body yields zero results.

Use `;` only to force a boundary or discard the final results. For example, `log(x) -y` subtracts, even with a newline before `-`. Write `log(x); -y` for two expressions. Likewise, `f() (g)()` is a call chain, not two calls. Calls require parentheses; Lua's bare string and table argument forms are gone. A trailing `;` discards the results of normal completion. It does not undo an explicit exit.

| Function | Results when called |
| --- | --- |
| `fn() work() end` | All results of `work()` |
| `fn() work(); end` | Zero, after calling `work()` |
| `fn() nil end` | One `nil` |
| `fn() return 0; end` | One `0`; the exit takes effect before the separator |

| Construct | Normal completion | Catches `break`? |
| --- | --- | --- |
| File or `fn` | Body results | No; catches `return` instead |
| Standalone `do … end` | Body results | Yes |
| `while`, `for`, `repeat` | Discard iteration results; yield zero on exhaustion | Yes |
| `if`, `match` | Selected branch results | No |

Numeric `for` loops include the start and exclude the stop. `for i = 0, n do … end` visits `0` through `n-1` for positive `n`. A positive step continues while `i < stop`; a negative step continues while `i > stop`. The default step is `1`; zero is an error.

- `return` exits the current function or file, even from inside a loop.
- `break` exits the nearest loop or standalone block. The `do` in a loop header is not another target.
- `continue` advances the nearest loop to its next step or condition, carrying no values. In `repeat`, it goes to the `until` test; it cannot skip initialization of a binding in scope at that test.
- Prefix a block or loop with `@name` to target it with `break @name` or, for loops only, `continue @name`. Unknown, missing or overlapping duplicate targets and jumps across function boundaries are compile errors. There is no `goto`. For arbitrary control flow, use a `while` loop with a `match` on an explicit state variable.

Bare `return` and `break` carry zero results. With one expression they forward all its results. With a comma list they take one scalar per expression, left to right. A following expression is an exit value even across a newline unless separated by `;`. An `if` without a selected branch yields zero results.

```lua
const answer = @search do
    while ready() do
        const item = read()
        if accepts(item) then break @search item end
    end
    fallback()
end
```

Here `break item` without the label would finish only the loop and still run `fallback()`. Making `if` transparent keeps ordinary loop exits useful.

## Names and updates

- Names resolve lexically. An unresolved read or write is a compile error. There is no global environment, implicit prelude, `_ENV` fallback or ambient module loader.
- `local x = e` binds a mutable name; `const x = e` forbids rebinding, not mutation of `x`'s contents. Both require initialization and yield zero results. `local x, y = e` and its `const` counterpart take successive results, padding with `nil` and dropping excess. Initializers see the outer scope.
- `const rec f = fn(...) … end` puts `f` in scope inside its own function without ever allowing reassignment. This is the only recursive declaration. It requires a single name and a function literal. `local rec f = …` is a compile error. There is no `function`, `fn f(...)` declaration or method declaration syntax.
- `rec` and `close` are modifiers only between `const` and a single binding name. Thus `local rec = 1` and `const close = api.close` remain ordinary declarations. No angle brackets or stacked modifiers.
- `x = e` writes and yields one value. `+=`, `-=`, `*=`, `/=`, `//=`, `%=`, `^=` and `..=` use the corresponding binary operation. Evaluate the destination once, read once, evaluate the right side once, then write and yield the computed value. Thus `a[nextKey()] += delta()` calls `nextKey` once, before `delta`. Rebinding a constant, including by update, is a compile error.

### Scope cleanup

Use `const close file = open(path)` for a single non-reassignable resource. Following [Lua's to-be-closed variables](https://www.lua.org/manual/5.5/manual.html#3.3.8), accept a value with `__close` or ignore `nil` and `false`; reject anything else at binding time. After evaluating any outgoing values, close resources in reverse declaration order on every scope exit, including `continue`, `break`, `return` and error unwinding. Pass the resource and the pending error (or `nil`) to the hook. If a hook raises an error, chain the pending error as its cause and continue closing the remaining resources with the new error. Propagate the final error after cleanup. A yield suspends the scope rather than exiting it.

## Tables, patterns and indexing

List constructors start at key `0`. A pure array has exactly the raw keys `0` through `n-1`; the empty table qualifies. Its length is `n`. An object has only string keys. Other tables remain legal maps, but a hole, mixed keys or a nonzero starting index never silently turns into a positional list. Built-in `#` on a table requires a pure array unless a `__len` hook handles the operation. Strings use byte lengths. Standard sequence operations, iterator indices and byte offsets start at zero; ranges in library APIs are half-open `[start, stop)`.

Shape checks, patterns and spread inspect stored entries only, never `#`, `__index` or iterator hooks. As in Lua, storing `nil` in a mutable table removes a key. A hole in `{1, nil, 3}` therefore prevents spread. A trailing absent key carries no length information.

```lua
const {user: {name}, port: p = 80, ...rest} = config
const destination = match rest do
    case {kind: "local", path} => path
    case {kind: "remote", host} => connect(host, port: p)
    case _ => nil
end
```

Destructuring evaluates its source once. `{x}` means `{x: x}`; `key: pattern` renames or nests. Extra fields are ignored or captured in a fresh immutable record by a final `...rest`. In declarations a missing field takes its lazy `= default` or `nil`. A present `nil` is not missing. Destructuring a non-object fails. `const` applies to every bound name. Binding the same name twice in one pattern, including through aliases, nesting or rest, is a compile error in both declarations and `match` arms. As in Lua, `{x = e}` constructs a field named `x`; write `{(x = e)}` to put an assignment result in a list.

`match` evaluates one scalar once and takes the first matching arm. An arm yields results like `return` or `break` without exiting the surrounding function or block: `case p => f()` forwards all results, while `case p => a, b` yields one scalar from each expression, left to right. Literals use primitive equality, `_` ignores a value, and a name binds it as an arm-local constant. Object patterns require the listed fields, allow extras and have no defaults. Shape mismatch tries the next arm; no match raises an error. These rules keep testing a pattern free of user-defined comparisons and field lookups.

## One call convention

A function retains its ordered, unique parameter names even without debug information. C functions exposed to Zua declare the same signature metadata. Names are thus part of the public API. `obj.f(x)` passes only `x`; pass `obj` explicitly if needed. There is no `:` call or injected `self`.

1. Evaluate the callee, then arguments left to right. `e` contributes one positional value, `key: e` one named value. `...e` evaluates one table and snapshots its entries at that point.
2. Expand a pure array in index order; expand an object by name. `{}` adds nothing. Reject every other spread. Positional values must precede named ones, including after expansion. Object iteration order cannot affect binding.
3. Fill parameter slots from the left, then by exact name. Reject excess positional values, unknown names, duplicate slots and missing required arguments **before evaluating any defaults**. Explicit `nil` fills a slot and suppresses its default.
4. For missing optional slots evaluate defaults once in declaration order, in the defining lexical environment with earlier parameters in scope.
5. Enter the body with mutable parameter locals and an implicit `const arguments`: a shallow immutable record of **all** initial bindings by name, including positional, defaulted and `nil` values. Reassigning a parameter does not change the record.

`arguments` is reserved. It is unavailable in parameter defaults. Each function gets its own record; capture an outer one under another name. A file is the one open signature: it accepts arbitrary **named** host inputs and no positional ones. Its `arguments` contains exactly those inputs, including any C APIs. Libraries below are supplied this way, never installed as globals.

```lua
const pair = fn(x, y = x) return x, y end
pair(...{3, 4})            -- 3, 4
pair(...{y = 4, x = 3})    -- 3, 4
pair(3)                    -- 3, 3
pair(3, y: nil)            -- 3, nil
```

`pair(x: 3)` names a slot; `pair(x = 3)` assigns to a local `x` and passes the result positionally. `pair(3, ...{x = 4})` fails for duplicate `x`. `pair(...{[1] = 4})` fails for shape. `...` is a call spread or a pattern rest, not Lua's anonymous varargs.

### Piping results

`source |> f(args)` evaluates `source` first, then the call, prepending **all** source results as positional arguments. Pipes chain left to right, binding more loosely than arithmetic and logic but more tightly than assignment. The right side must be a call. There is no implicit expansion of the last call argument as in Lua.

| Expression | What reaches `f` before binding |
| --- | --- |
| `f(pair(3))` | One value: `3` |
| `pair(3) \|> f()` | Two values: `3, 3` |
| `{3, 4} \|> f()` | One table |
| `f(...{3, 4})` | Two values: `3, 4` |
| `do end \|> f()` | No values |
| `nil \|> f()` | One value: `nil` |

This matters even without a result-count operator. With `const pick = fn(x = 42) x end`, `do end |> pick()` yields `42` but `nil |> pick()` yields `nil`. Binding either source to a single local first would erase the distinction.

## Operators and library boundaries

- No automatic conversion in either direction between strings and numbers. `"2" == 2` is false; `"2" + 1` and `"n=" .. 2` are type errors. Use explicit conversion functions. `!=` replaces `~=`; the old spelling is invalid, not an update operator.
- Value-producing metamethods may yield any type. Ordinary operators take one result without casting, so `a == b` can yield a non-boolean. `!=` is `not (a == b)` and therefore tests truthiness. Conditions also test truthiness. A write hook's results are ignored; assignment yields the assigned value. Operator hooks receive their operands, not an additional receiver. A `__call` hook receives just the supplied arguments (including piped values), with the normal call convention and full results.
- Start with immutable dense vectors and string-keyed records. They obey the same array and object rules as tables but preserve present `nil` entries, including in `arguments`. `put` returns an updated collection without changing the original. Vector `map`, `filter` and `fold` traverse in ascending index order; callbacks receive `value` or `accumulator, value` for `fold`. Use the first callback result. `xs |> map(f) |> filter(p) |> fold(0, add)` needs no method syntax.
- Use [POSIX ERE](https://pubs.opengroup.org/onlinepubs/9799919799/basedefs/V1_chap09.html#tag_09_04)-style literals, escapes, `.`, bracket sets/ranges, anchors, grouping, alternation and `* + ?`, with leftmost-longest matching. Match UTF-8 by Unicode scalar value, with [Unicode properties](https://www.unicode.org/reports/tr18/) for categories such as `\p{L}` and scripts such as `\p{Greek}`. Reject invalid UTF-8 and unsupported syntax. No implicit normalization, grapheme clustering or Lua patterns.
- `regex.find(text, pattern)` yields zero-based, half-open **byte** offsets or zero results. A match at byte zero succeeds even if it consumes no bytes:

| Expression | Results | As a condition |
| --- | --- | --- |
| `regex.find("é!", ".")` | `0, 2` (one scalar, two bytes) | True |
| `regex.find("é!", "^")` | `0, 0` (empty match at the start) | True |
| `regex.find("é!", "x")` | No results | False |

The compatibility cuts above are intentional. When auditing upstream, keep machinery needed for a specified behavior or for embedding. For example, removing global lookup must not remove lexical captures, and removing varargs must not remove multiple results.
