# Zua work plan

## Foundation

- [x] Initialize a Git repository.
- [x] Record the [initial proposal](README.md#initial-proposal).
- [x] Document the remaining work here.
- [x] [Review the proposal](DESIGN.md) and recommend one consistent set of semantics.
- [x] Defer `match`, the pipe and immutable data structures; settle `nil` as absence, `=>` tail values and table-shaped argument lists.

## Open tasks, in order

1. [x] **Write a [formal grammar](GRAMMAR.md)** and check it for ambiguities and contradictions with the design.
2. [x] **Resolve the questions the grammar raised** (tail-position passthrough).
3. [ ] **Choose the Lua base.** Prefer the newest suitable release. Compare the cost of changing parsing, result handling, function metadata, tables and the C embedding API. Audit unmentioned Lua features individually, choose the built-in keyword set, and record the selected release and rationale before importing it.
4. [ ] **Write conformance tests before implementation.** Cover every row below, including rejected programs, runtime errors and host calls. Use the [README example](README.md#how-it-could-read) as an end-to-end case.
5. [ ] **Implement one change at a time.** Work through the same rows, keeping passing tests green. Remove displaced syntax, library paths and unused machinery as each replacement lands.
6. [ ] **Build tooling.** Start with a runner and diagnostics. Add editor support or an LSP for lexical names, signatures and named arguments.
7. [ ] **Optimize.** Measure representative programs, including calls and table spreads. Keep the conformance suite passing and compare before/after measurements.

## Coverage and implementation checklist

Mark the two columns independently. Neither tests nor implementation exist yet.

| Area | Include these boundaries | Tests | Implemented |
| --- | --- | :---: | :---: |
| Scope and modules | No globals or implicit `:` receiver, built-in keywords, host-controlled `require`, files as parameterless functions, `fn`, `const rec` only, reject `local rec f`, contextual modifiers, captures, `const` versus mutation | ☐ | ☐ |
| Bodies and exits | `=>` only as a tail, value-position `if`/`do`/loops, tail-position passthrough through `if`/`do`, other `if`/`do` statements ending in `=>` rejected, exits last in body, exits abandoning operands, proper tail calls, optional `;` | ☐ | ☐ |
| Control flow and cleanup | `@name:` labels, unlabeled `break` passing through `do`/`if`, `continue`, `const` loop vars, generic `for` stopping on `nil` and closing its handle, `repeat` test scope, `const close` order and error replacement | ☐ | ☐ |
| Tables | Zero-based constructors, `{:a, k: v, [k]: v}`, `nil` absence, `#` as largest integer key + 1, spread shifting and copying all keys, last-call capture in `{f()}`, half-open library offsets, numeric `for` stops in both directions | ☐ | ☐ |
| Operators | Multi-target and destructuring assignments, single-evaluation updates, bitwise ops and updates, `!=`, invalid `~=`, no coercions, boolean comparisons, exact-arity `__unm`/`__len`/`__call`, no primitive metatables | ☐ | ☐ |
| Destructuring | Array and object patterns through `__index`, `:name`, aliases, nesting, defaults on `nil`, raw-entry rest renumbered from `0`, duplicate bindings | ☐ | ☐ |
| Calls | Retained names, table-shaped argument lists, stripping and the gap limit, duplicate non-`nil` bindings, single rest parameter and forwarding, checks before defaults, `nil` triggering defaults, C signature metadata | ☐ | ☐ |
| Regex and removals | UTF-8 scalars, categories and scripts, invalid input, byte spans, truthy empty match at offset zero versus no match, rejected legacy syntax (`function`, `~=`, bare string and table calls, `:` calls, `goto`) | ☐ | ☐ |
