# Zua standard library notes

Standard modules are obtained through the host's `require`, not an implicit prelude. These are the library decisions made so far, not a complete API. See the [language design](DESIGN.md) for raw span, result adjustment and module loading.

Sequence operations, iterator indices and byte offsets start at zero. Ranges are half-open `[start, stop)` and reject negative or out-of-order bounds.

## Available in the CLI

- `std.io`: `print(...values)` writes positional values separated by tabs and a newline.
- `std.table`: `unpack(t)`, described below.
- `std.math`: `abs`, `floor`, `ceil`, `sqrt`, `exp`, `sin`, `cos`, `tan`, `type`, `tointeger` (each takes `x`), positional `min` and `max`, and `pi`, `huge`, `mininteger`, `maxinteger`.
- `std.coroutine`: `create(f)`, `resume(thread, ...values)`, `yield(...values)`, `status(thread)`, `running()`, `close(thread)` and `wrap(f)`. Coroutine transfers currently use positional VM slots.

The CLI also supplies the six lexical built-ins: `require(name)`, `error(message)`, `pcall(f, ...args)`, `type(value)`, `tostring(value)` and `setmetatable(t, mt)`.

## Tables and results

`std.table.unpack(t)` is an ordinary function. It returns the raw entries of `t` at indices `0` through `span(t) - 1` in order, with `nil` for gaps. It ignores other keys and invokes neither `__index` nor `__len`. Span zero produces zero results.

```lua
const {:unpack} = require("std.table")
const t = {[0]: 1, [2]: 3, tag: "example"}
const a, b, c = unpack(t)       -- 1, nil, 3
return unpack({0, ...t, 4})    -- 0, 1, nil, 3, 4
```

Check the span against the VM's result capacity **before** expanding it. Raise an error if it cannot fit, whether sparse or dense. Ordinary sparse copies do not produce a dense result list. Sparse argument binding does not expand gaps and has no gap-count limit. The [Lua base audit](LUA-AUDIT.md#calls-results-and-embedding) distinguishes fixed result requests from available stack capacity.

## Regular expressions (not implemented)

There are no Lua patterns. The intended dialect uses [POSIX ERE](https://pubs.opengroup.org/onlinepubs/9799919799/basedefs/V1_chap09.html#tag_09_04)-style literals, escapes, `.`, bracket sets and ranges, anchors, grouping, alternation and `* + ?`. Matching is leftmost-longest over UTF-8 scalar values, with [Unicode properties](https://www.unicode.org/reports/tr18/) such as `\p{L}` and `\p{Greek}`. Reject invalid UTF-8 and unsupported syntax.

`regex.find(text, pattern)` returns zero-based, half-open byte offsets or zero results on failure. `regex.find("é!", "^")` yields `0, 0`; the first result is truthy, unlike a failed search.

Deferred: capture results and POSIX submatch rules, a start offset for iterating matches, and the size cost of Unicode script tables.
