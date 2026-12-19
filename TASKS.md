# Zua work plan

## Foundation

- [x] Initialize the repository and record the [initial proposal](README.md#initial-proposal).
- [x] Review the proposal and write the [working design](DESIGN.md) and [grammar](GRAMMAR.md).
- [x] Simplify bodies and exits, distinguish results from sparse tables, share constructor and call syntax, and move expansion to [library `unpack`](LIBRARY.md#tables-and-results).
- [x] Specify evaluation phases, module caching and authority, and Lua-style coroutine cleanup. Defer `match`, pipes and immutable collections.

## Next: audit Lua and choose a base

Compare Lua 5.4 and 5.5, preferring the newest suitable release. Record the choice and rationale before importing code. Check unmentioned Lua features individually, including what must survive for embedding.

- **Parser and VM:** assess grammar changes, result adjustment, exits from expressions, proper tail calls, closing scopes and coroutine lifecycle.
- **Assignments:** inspect the compiler's destination handling and settle final write order, including observable write hooks. Preserve left-to-right evaluation and the read-before-write phases.
- **Tables and numbers:** assess zero-based storage, cheap raw span, sparse copies, numeric loop bounds and safe handling of unrepresentable spans and shifted keys.
- **Calls and limits:** assess positional fast paths, retained signatures, stripped bytecode and C APIs. Identify stack/result limits and check `unpack` before expansion. Determine whether any call path must materialize sparse gaps and needs a separate guard.
- **Embedding and library:** choose the built-in binding set, host resolver and cache interfaces, retained libraries and removal of ambient lookup paths. Preserve captures, multiple results and proper tail calls.

## After the audit

1. **Write conformance cases before implementation.** Include rejected programs, runtime failures and host calls, not just successful examples.
2. **Build a vertical slice.** Start with the [README example](README.md#how-it-could-read) and the value-returning `find` loop in [the design](DESIGN.md#bodies-and-control-flow). Implement one change at a time, running tests and removing displaced machinery as replacements land.
3. **Finish coverage and tooling.** Add a runner and diagnostics, then editor support for lexical names, signatures and named arguments. Retire the temporary grammar document once the parser and tests express it.
4. **Optimize.** Measure representative programs, including calls and table spreads. Keep the conformance suite passing and compare before/after measurements.

## Coverage and implementation checklist

Mark the two columns independently. Neither tests nor implementation exist yet.

| Area | Include these boundaries | Tests | Implemented |
| --- | --- | :---: | :---: |
| Scope | No globals or implicit `self`, lexical built-ins versus keys, captures, `const` versus mutation, contextual `rec` and `close`, `const rec` only, shadowing versus duplicate declarations | ☐ | ☐ |
| Modules | Parameterless files, authorization even on cache hits, resolved identity, delegated `require`, shared objects, zero/false/multiple results, cycles and retry after errors | ☐ | ☐ |
| Bodies and parsing | Explicit `=>`, discarded statement and iteration results, no tail passthrough, valued breaks to statement targets, exits last, abandoned operands, greedy `until` and suffixes, `;`, proper tail calls versus pending work | ☐ | ☐ |
| Loops and cleanup | Labels and `continue`, `repeat` test scope, half-open numeric bounds both ways, `const` loop vars, iterator stop on `nil`, implicit handles, reverse close order, hook errors, yield, failed `resume`, `close` and `wrap` | ☐ | ☐ |
| Results | Scalar adjustment, final call/control-flow expansion, parentheses, interior gaps versus trailing absence, forbidden loose spreads, capture and raw `unpack`, dense and sparse expansion limits | ☐ | ☐ |
| Tables | Zero-based cursor, keyed writes, deletion, raw span versus `__len`, spread snapshots and shifts, holes versus explicit `nil`, no structural hooks, half-open library offsets | ☐ | ☐ |
| Assignment and patterns | Destination/RHS/destructuring/write phases, duplicate destinations, single-evaluation updates, mixed patterns, `__index`, nested lazy defaults, earlier bindings, wildcard consumption, sparse raw rest | ☐ | ☐ |
| Calls | Same fields as constructors including computed keys, repeated keys versus double binding, key filtering, sparse arguments, rest forwarding, checks before defaults, earlier parameters, retained names and C metadata | ☐ | ☐ |
| Operators | No coercion, boolean comparisons, `!=`, no XOR update, exact hook operands, unrestricted length results, `__call`, no primitive metatables | ☐ | ☐ |
| Library and removals | UTF-8 scalars, categories and scripts, invalid input, byte spans, empty match at zero versus failure, rejected legacy syntax (`function` declarations, `~=`, bare string and table calls, `:` calls, `goto`) | ☐ | ☐ |
