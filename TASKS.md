# Zua work plan

## Foundation

- [x] Initialize the repository and record the [initial proposal](README.md#initial-proposal).
- [x] Review the proposal and write the [working design](DESIGN.md) and [grammar](GRAMMAR.md).
- [x] Simplify bodies and exits, distinguish results from sparse tables, share constructor and call syntax, and move expansion to [library `unpack`](LIBRARY.md#tables-and-results).
- [x] Specify evaluation phases, module caching and authority, and Lua-style coroutine cleanup. Defer `match`, pipes and immutable collections.
- [x] [Compare Lua 5.4.9 and 5.5.1](LUA-AUDIT.md) and select 5.5.1. Settle assignment writes, lexical built-ins and sparse binding versus dense expansion limits.
- [x] Write initial CLI conformance cases, import the [pinned Lua sources](LUA-AUDIT.md#evidence) separately and backport applicable fixes.
- [x] Build the standalone reference CLI and run the [README program](README.md#how-it-could-read) and [value-returning loop](examples/find.zua). Run the black-box suite with `make test`.

## Next: try programs and close gaps

1. Collect small programs and reduce surprising behavior to regression tests. Improve source diagnostics, especially for jumps and calls, and cover lexical edge cases and backend limits.
2. Finish the embedding boundary: per-file host authorization, C signatures and external calls. The CLI currently supplies one explicit grant map to all files.
3. Extend library coverage, including string/UTF-8 operations and [regular expressions](LIBRARY.md#regular-expressions-not-implemented). Add editor support. Retire the temporary grammar once tests and parser cover it.
4. Measure before optimizing. Start with repeated span reads, temporary registers, argument binding and table spreads. Keep the reference behavior covered when replacing the private Lua lowering or storage paths.

## Coverage and implementation checklist

◐ means partial coverage or implementation, not a conformance claim. The [stock Lua probe](tools/probe-lua.lua) is separate from the Zua tests.

| Area | Include these boundaries | Tests | Implemented |
| --- | --- | :---: | :---: |
| Scope | No globals or implicit `self`, lexical built-ins versus keys, captures, `const` versus mutation, contextual `rec` and `close`, `const rec` only, shadowing versus duplicate declarations | ◐ | ◐ |
| Modules | Parameterless files, authorization even on cache hits, resolved identity, delegated `require`, shared objects, zero/false/multiple results, cycles and retry after errors | ◐ | ◐ |
| Bodies and parsing | Explicit `=>`, discarded statement and iteration results, no tail passthrough, valued breaks to statement targets, exits last, abandoned operands, greedy `until` and suffixes, `;`, proper tail calls versus pending work | ◐ | ◐ |
| Loops and cleanup | Labels and `continue`, `repeat` test scope, half-open numeric bounds both ways, `const` loop vars, iterator stop on `nil`, implicit handles, reverse close order, hook errors, yield, failed `resume`, `close` and `wrap` | ◐ | ◐ |
| Results | Scalar adjustment, final call/control-flow expansion, parentheses, interior gaps versus trailing absence, forbidden loose spreads, capture and raw `unpack`, dense and sparse expansion limits | ◐ | ◐ |
| Tables | Zero-based cursor, keyed writes after buffered positions, deletion, raw span versus `__len`, spread snapshots and shifts, holes versus explicit `nil`, no structural hooks, half-open library offsets | ◐ | ◐ |
| Assignment and patterns | Saved destination bases and keys across RHS mutations, ordered destructuring, right-to-left write hooks, duplicate destinations, single-evaluation updates, mixed patterns, `__index`, nested lazy defaults, earlier bindings, wildcard consumption, sparse raw rest | ◐ | ◐ |
| Calls | Same fields as constructors including computed keys, repeated keys versus double binding, key filtering, sparse arguments without dense expansion, rest forwarding, checks before defaults, earlier parameters, retained names and C metadata | ◐ | ◐ |
| Operators | No coercion, boolean comparisons, `!=`, no XOR update, exact hook operands, unrestricted length results, `__call`, no primitive metatables | ✓ | ✓ |
| Library and removals | UTF-8 scalars, categories and scripts, invalid input, byte spans, empty match at zero versus failure, rejected legacy syntax (`function` declarations, `~=`, bare string and table calls, `:` calls, `goto`) | ◐ | ◐ |
