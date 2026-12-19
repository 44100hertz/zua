# Zua work plan

## Foundation

- [x] Initialize the repository and record the [initial proposal](README.md#initial-proposal).
- [x] Review the proposal and write the [working design](DESIGN.md) and [grammar](GRAMMAR.md).
- [x] Simplify bodies and exits, distinguish results from sparse tables, share constructor and call syntax, and move expansion to [library `unpack`](LIBRARY.md#tables-and-results).
- [x] Specify evaluation phases, module caching and authority, and Lua-style coroutine cleanup. Defer `match`, pipes and immutable collections.
- [x] [Compare Lua 5.4.9 and 5.5.1](LUA-AUDIT.md) and select 5.5.1. Settle assignment writes, lexical built-ins and sparse binding versus dense expansion limits.

## Next: conformance cases and import

1. **Write conformance cases before implementation.** Include rejected programs, runtime failures and host calls, not just successful examples.
2. **Import Lua 5.5.1 separately.** Verify the [pinned source](LUA-AUDIT.md#evidence) and retain its license. Establish the upstream smoke and probe baseline, review current errata and isolate applicable fixes before diverging.
3. **Build a vertical slice.** Start with the [README example](README.md#how-it-could-read) and the value-returning `find` loop in [the design](DESIGN.md#bodies-and-control-flow). Implement one change at a time, running tests and removing displaced machinery as replacements land.
4. **Finish coverage and tooling.** Add a runner and diagnostics, then editor support for lexical names, signatures and named arguments. Retire the temporary grammar document once the parser and tests express it.
5. **Optimize.** Measure representative programs, including calls and table spreads. Keep the conformance suite passing and compare before/after measurements.

## Coverage and implementation checklist

Mark the two columns independently. The stock Lua probe is not a Zua conformance suite. Neither Zua tests nor implementation exist yet.

| Area | Include these boundaries | Tests | Implemented |
| --- | --- | :---: | :---: |
| Scope | No globals or implicit `self`, lexical built-ins versus keys, captures, `const` versus mutation, contextual `rec` and `close`, `const rec` only, shadowing versus duplicate declarations | ☐ | ☐ |
| Modules | Parameterless files, authorization even on cache hits, resolved identity, delegated `require`, shared objects, zero/false/multiple results, cycles and retry after errors | ☐ | ☐ |
| Bodies and parsing | Explicit `=>`, discarded statement and iteration results, no tail passthrough, valued breaks to statement targets, exits last, abandoned operands, greedy `until` and suffixes, `;`, proper tail calls versus pending work | ☐ | ☐ |
| Loops and cleanup | Labels and `continue`, `repeat` test scope, half-open numeric bounds both ways, `const` loop vars, iterator stop on `nil`, implicit handles, reverse close order, hook errors, yield, failed `resume`, `close` and `wrap` | ☐ | ☐ |
| Results | Scalar adjustment, final call/control-flow expansion, parentheses, interior gaps versus trailing absence, forbidden loose spreads, capture and raw `unpack`, dense and sparse expansion limits | ☐ | ☐ |
| Tables | Zero-based cursor, keyed writes after buffered positions, deletion, raw span versus `__len`, spread snapshots and shifts, holes versus explicit `nil`, no structural hooks, half-open library offsets | ☐ | ☐ |
| Assignment and patterns | Saved destination bases and keys across RHS mutations, ordered destructuring, right-to-left write hooks, duplicate destinations, single-evaluation updates, mixed patterns, `__index`, nested lazy defaults, earlier bindings, wildcard consumption, sparse raw rest | ☐ | ☐ |
| Calls | Same fields as constructors including computed keys, repeated keys versus double binding, key filtering, sparse arguments without dense expansion, rest forwarding, checks before defaults, earlier parameters, retained names and C metadata | ☐ | ☐ |
| Operators | No coercion, boolean comparisons, `!=`, no XOR update, exact hook operands, unrestricted length results, `__call`, no primitive metatables | ☐ | ☐ |
| Library and removals | UTF-8 scalars, categories and scripts, invalid input, byte spans, empty match at zero versus failure, rejected legacy syntax (`function` declarations, `~=`, bare string and table calls, `:` calls, `goto`) | ☐ | ☐ |
