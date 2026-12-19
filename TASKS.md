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
5. [ ] **Optimize.** Measure representative programs, including calls and immutable collection operations. Keep the conformance suite passing and compare before/after measurements.

## Coverage and implementation checklist

Mark the two columns independently. Neither tests nor implementation exist yet.

| Area | Include these boundaries | Tests | Implemented |
| --- | --- | :---: | :---: |
| Scope and functions | No globals or implicit `:` receiver, `fn`, `const rec` only, reject `local rec f`, contextual modifiers, wildcard `_`, captures, `const` versus mutation, proper tail calls | ☐ | ☐ |
| Bodies and exits | Statement-oriented bodies, explicit `return`/`break`, zero-result completion, optional `;`, `return ...xs`/`break ...xs` spread, zero results versus one `nil`, truthy zero | ☐ | ☐ |
| Control flow and cleanup | `return`, `@name:` labels, named/unnamed `break`/`continue`, `const` loop vars, generic `for` zero-result exhaustion and closing handle, `repeat` test scope, `const close` order and error replacement | ☐ | ☐ |
| Tables and sequences | Zero-based constructors, `{a, b}` arrays vs `{:a, k: v}` / `{[k]: v}` objects, literal spread, lengths, exclusive numeric `for` stops in both directions, half-open offsets rejecting negatives, empty/sparse shapes, `nil` absence | ☐ | ☐ |
| Operators | Multi-target and destructuring assignments, single-evaluation updates yielding zero results, bitwise ops and updates, `!=`, invalid `~=`, no coercions, boolean comparisons, exact-arity `__unm`/`__len`/`__call`, no ambient primitive metatables | ☐ | ☐ |
| Patterns | `local`/`const`/`=` array and object destructuring, `:name` shorthand, aliases, nesting, defaults on missing/`nil`, rest, duplicate bindings, `match` signed literals, `0 == 0.0`, exact-length vs `...rest` arrays, OR-patterns, `as` bindings, guards, arm exits, multiple results, no match | ☐ | ☐ |
| Calls and embedding | Retained names, positional (`...args`) and named (`...:kwargs`) rest, call validation before defaults, `nil` triggers defaults vs `false`, duplicate/missing slots, table/vector/record spread, `arguments`, C APIs and file inputs | ☐ | ☐ |
| Immutable library | Dense vectors (length-preserving) and records (`nil`-absent), persistent `put`, callback order and `map`/`filter`/`fold` composition | ☐ | ☐ |
| Regex and removals | UTF-8 scalars, categories and scripts, invalid input, byte spans, truthy empty match at offset zero versus no match, rejected legacy features | ☐ | ☐ |
