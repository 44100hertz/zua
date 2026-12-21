# Zua roadmap

Zua is experimental. Prefer making existing rules compose over adding new syntax. See the [language reference](language.md) and [grammar](grammar.md) for current behavior, and [rejected features](rejected-features.md) before proposing changes.

## Implemented in 0.0.4

- [Immutable tables](language.md#immutable-tables): `const {...}` snapshots the completed graph, including metatables, preserving aliases and cycles. Mutable table keys are rejected. `setmetatable` on an immutable value returns a new immutable value.
- [Unicode and iteration](language.md#strings-and-iteration): valid UTF-8 strings, scalar `#s`, explicit byte operations, `std.string` iterators and `std.iter.entries` for sparse tables.
- [Call and table symmetry](language.md#signatures-and-binding): arbitrary keys survive rest forwarding. Without rest, leftovers are errors, not silently discarded.
- [Patterns](language.md#destructuring): every pattern requires a table, even `{}`. Missing fields still bind `nil`.
- [Uniform suffixes and field names](grammar.md#parsing-rules): calls and indexing after literals and blocks; keywords as explicit field names, not bindings.

### Migrating programs

Use `std.string.byteLength` for byte counts. Invalid byte sequences are no longer strings. Check for absent nested tables or provide defaults before destructuring. Remove unexpected argument keys or collect them with `...rest`. Use `;` before a new statement starting with `(` when it could attach to a preceding literal or block.

## Next: exercise the language

Write representative Zua programs: a configuration reader, a Unicode text processor and an object-heavy simulation. Measure sparse traversal, repeated string operations and allocation during method lookup before changing representations or dispatch.

## Open questions, not commitments

- **Method ergonomics:** Keep ordinary calls and explicit `std.string` functions. A bound method can survive extraction (`const move = p.move`), but creating a closure on every lookup can be costly. Lua-style `:` conflicts with named arguments: `f(s:trim())` already supplies `s` by name. If actual programs justify reopening chaining, compare bound lookup, explicit receiver calls and pipelines. No new dispatch rule or optimization is planned.
- **Bytecode serialization:** Revisit only if startup measurements justify a persistent format and its compatibility costs.
