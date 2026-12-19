# Zua work plan

## Foundation

- [x] Initialize a Git repository.
- [x] Record the [initial proposal](README.md#initial-proposal).
- [x] Document the remaining work here.
- [x] [Review the proposal](DESIGN.md) and recommend one consistent set of semantics.

## Open tasks, in order

1. [ ] **Choose the Lua base.** Prefer the newest suitable release. Compare the cost of changing parsing, result handling, function metadata, tables and the C embedding API. Audit unmentioned Lua features individually and record what to keep or cut. Record the selected release and rationale before importing it.
2. [ ] **Write conformance tests before implementation.** Cover every row below, including rejected programs, runtime errors and host calls. Check result counts as well as values. Use the [README example](README.md#how-it-could-read) as an end-to-end case.
3. [ ] **Implement one change at a time.** Work through the same rows, keeping passing tests green. Remove displaced syntax, library paths and unused machinery as each replacement lands.
4. [ ] **Build tooling.** Start with a runner and diagnostics. Add editor support or an LSP for lexical names, signatures, named arguments and patterns.
5. [ ] **Optimize.** Measure representative programs, including calls, pipes and immutable collection operations. Keep the conformance suite passing and compare before/after measurements.

## Coverage and implementation checklist

Mark the two columns independently. Neither tests nor implementation exist yet.

| Area | Include these boundaries | Tests | Implemented |
| --- | --- | :---: | :---: |
| Scope and functions | No globals or implicit receiver, `fn`, `const rec` only, reject `local rec f`, contextual modifiers, captures, `const` versus mutation | ☐ | ☐ |
| Expressions | Optional separators, adjacent calls and operators, trailing `;` versus explicit exits, zero results versus one `nil`, truthy zero | ☐ | ☐ |
| Control flow and cleanup | `return`, named and unnamed `break`/`continue`, `repeat` test scope, function boundaries, `const close` order and chained cleanup errors | ☐ | ☐ |
| Tables and sequences | Zero-based constructors, lengths, exclusive numeric `for` stops in both directions, offsets, empty and sparse shapes | ☐ | ☐ |
| Operators | Single-evaluation updates, `!=`, invalid `~=`, no coercions, non-boolean metamethod results | ☐ | ☐ |
| Patterns | Destructuring, aliases, nesting, defaults, rest, duplicate bindings, arm order, multiple results, no match | ☐ | ☐ |
| Calls and embedding | Retained names, call validation before defaults, duplicate and missing slots, array/object spread, `arguments`, C APIs and file inputs | ☐ | ☐ |
| Pipes | Zero, one and many results, explicit `nil`, table as one value, evaluation order | ☐ | ☐ |
| Immutable library | Persistent updates, stored `nil`, callback order and `map`/`filter`/`fold` composition | ☐ | ☐ |
| Regex and removals | UTF-8 scalars, categories and scripts, invalid input, byte spans, truthy empty match at offset zero versus no match, rejected legacy features | ☐ | ☐ |
