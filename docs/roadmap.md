# Zua roadmap

Zua is experimental. Prefer making existing rules compose over adding new syntax. See the [language reference](language.md) and [grammar](grammar.md) for current behavior, and [rejected features](rejected-features.md) before proposing changes.

## Implemented in 0.0.5

- **Leftover arguments are ignored** when a function has no rest parameter. Binding one parameter both by position and by name is still an error.
- **[Modules are frozen](language.md#modules)**, including the standard library. Keep a module's mutable state in captured locals.
- **[`require(name, reload: true)`](language.md#reloading)** for hot reloading.
- `print` honors `__tostring`.
- [Limits](language.md#limits) on recursion and nesting, reported as errors instead of crashes.

## Implemented in 0.0.4

- [Immutable tables](language.md#immutable-tables): `const {...}` snapshots the completed graph, including metatables, preserving aliases and cycles. Mutable table keys are rejected. `setmetatable` on an immutable value returns a new immutable value.
- [Unicode and iteration](language.md#strings-and-iteration): valid UTF-8 strings, scalar `#s`, explicit byte operations, `std.string` iterators and `std.iter.entries` for sparse tables.
- [Call and table symmetry](language.md#signatures-and-binding): arbitrary keys survive rest forwarding. (0.0.4 made other leftovers errors; they are now ignored.)
- [Patterns](language.md#destructuring): every pattern requires a table, even `{}`. Missing fields still bind `nil`.
- [Uniform suffixes and field names](grammar.md#parsing-rules): calls and indexing after literals and blocks; keywords as explicit field names, not bindings.

### Migrating programs

Use `std.string.byteLength` for byte counts. Invalid byte sequences are no longer strings. Check for absent nested tables or provide defaults before destructuring. Use `;` before a new statement starting with `(` when it could attach to a preceding literal or block.

## Planned

### Embedding

The goal is that an application can expose its own functions to Zua, call Zua functions back, and keep a program running between events. Today `run` takes source text and returns one value, and a module can only be Zua source or a built-in.

There is no language-level hurdle: all I/O already goes through the host, and `require` is already the place where a host grants capabilities. What is missing is API, in this order:

1. **Native modules.** Add a `ModuleTarget` case holding a host-built value, and make the constructors for native functions public (`make_fixed_fn` and friends in `lib/vm/stdlib.mbt`). The standard library can then use the same route as any host.
2. **A lasting instance.** Let the facade create a VM, load a program, and call its functions repeatedly, with helpers to convert values in both directions.
3. **JavaScript.** Replace the JSON-string bridge in zua-docs with an exported version of the API above, and make that the wasm/JS entry point in place of the fixed demo in `cmd/zua_wasm`.
4. **C.** This is the real unknown. A C host needs a stable ABI: opaque handles, explicit ownership of reference-counted values, and errors as return codes. First build a small library from MoonBit's native output to see whether it can be linked and called from a C program at all. If not, say that Zua embeds in MoonBit and JavaScript hosts, and stop claiming more.

### Execution limits

Let a host stop a program that runs too long or uses too much memory. Recursion is already capped. An instruction budget checked on backward jumps and calls is cheap; a memory limit is harder, since the managed heap does not report allocation, and may have to count table and string growth. Exceeding a budget must not be catchable by `pcall`.

### Standard library

- **Conversion:** string to number, and number formatting.
- **Tables:** sort, join, insert and remove with shifting.
- **Strings:** split, trim, replace, case mapping for ASCII at least. Join also fixes quadratic string building.
- **Math:** logarithms, random numbers, rounding.
- **Input:** reading lines and files, as a capability the host grants rather than part of `std.io`.
- **Introspection:** reading a metatable, and raw access. Decide whether immutable metatables may be read.

The programs below need the first four groups. Generate the library's reference from doc comments beside each function, rather than maintaining it by hand in two places.

### `freeze(t)`

Replace the `const {...}` expression with a built-in function. `const` then only ever means a fixed binding, the parser no longer scans ahead to tell a frozen constructor from a pattern, and existing tables can be frozen too. This is a breaking change; `const {` in expression position can report the replacement.

### Linter

`zua --check` finds only compile errors. A linter should also report calls that pass more arguments than a known function accepts, misspelled named arguments, unused bindings, and writes to a module's export table after it is returned.

### Exercise the language

Write representative Zua programs: a configuration reader, a Unicode text processor and an object-heavy simulation. Measure sparse traversal, repeated string operations and allocation during method lookup before changing representations or dispatch.

## Open questions, not commitments

- **Method ergonomics:** Keep ordinary calls and explicit `std.string` functions. A bound method can survive extraction (`const move = p.move`), but creating a closure on every lookup can be costly. Lua-style `:` conflicts with named arguments: `f(s:trim())` already supplies `s` by name. If actual programs justify reopening chaining, compare bound lookup, explicit receiver calls and pipelines. No new dispatch rule or optimization is planned.
- **Bytecode serialization:** Revisit only if startup measurements justify a persistent format and its compatibility costs.
