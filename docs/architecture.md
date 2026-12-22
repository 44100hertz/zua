# Zua Architecture & Design Notes

Zua is implemented from scratch in **MoonBit** as a multi-stage compiler and register-based bytecode VM. All core packages in `lib/` are pure, target-independent MoonBit—compiling cleanly to **WasmGC**, **native**, and **JavaScript** without writing a custom garbage collector.

## Pipeline & Package Layout

| Package | Responsibility | Dependencies |
| --- | --- | --- |
| `lib/diagnostic` | `SyntaxError` (all compile stages) and `Diagnostic` (`source`, `line`, `message`) | core only |
| `lib/token` | Token kinds with 1-based lines | core only |
| `lib/ast` | Full AST (`Block`, `Stmt`, `Expr`, `Pattern`, `Control`, `Field`, `Param`) | core only |
| `lib/bytecode` | Algebraic `Op` ISA, `Proto`, `UpvalDesc`, `ConstVal` | core only |
| `lib/lexer` | Lexer (validated UTF-8 literals, escapes, dec/hex IEEE 754 `Double`) | `token`, `diagnostic` |
| `lib/parser` | Recursive-descent + Pratt parser matching [grammar.md](grammar.md) | `token`, `ast`, `diagnostic` |
| `lib/compiler` | Lexical scope resolver, static checks, register allocator, bytecode emitter | `ast`, `bytecode`, `diagnostic` |
| `lib/vm` | Runtime values, 0-based sparse tables, stackful coroutines, VM loop, stdlib | `bytecode`, `diagnostic` |
| `lib/zua` | Embeddable high-level facade (`compile`, `check`, `run`, `make_host`) | all `lib/*` |
| `cmd/zua` | Native CLI executable (`--check`, `--module`, `-e`, `-`, `FILE`) + tiny `io.c` | `lib/zua`, `lib/vm` |
| `cmd/zua_wasm` | WasmGC / JS target entrypoint | `lib/zua`, `lib/vm` |

## Forward Pressure (Keeping the Interpreter Open-Ended)

The compiler keeps parsing, lowering and execution separate. These boundaries let the language evolve without tying its grammar to a packed instruction format:

1. **Explicit AST (`lib/ast`)**: The AST preserves source constructs between parsing and lowering. Table constructors and call arguments share `Field`; declarations and generic loops share `Target`.
2. **Algebraic Bytecode ISA (`lib/bytecode`)**: Instructions are a MoonBit `enum Op` with `Int` register indices rather than 32-bit packed bitfields. There is no 255-register ceiling or need for `EXTRAARG` encoding tricks.
3. **Open `Value` Representation (`lib/vm`)**: `Value` is a clean tagged enum (`Nil`, `Bool`, `Num`, `Str`, `Table`, `Closure`, `NativeFn`, `Thread`), with unified IEEE 754 64-bit `Double` numbers (`Num(Double)`, 32-bit signed `ToInt32` bitwise ops) and metamethod dispatch centralized in `get_metamethod`.
4. **Virtual Coroutine Call Stack**: Each `ZThread` owns its own `stack`, `frames`, `open_upvals`, and `tbc_slots` (pending `const close` handles) on the managed heap. Because frames live on the VM's heap rather than the Wasm/native C stack, stackful coroutines work identically on WasmGC, JS, and native targets without requiring Wasm stack-switching support.
5. **Pluggable `Host` Capability Interface**: `print_line`, `resolve_module`, and `compile_source` are injected via `Host`, so `lib/vm` and `lib/zua` do no I/O of their own. A host cannot yet supply its own functions; see [embedding](roadmap.md#embedding).

## Back Pressure (Semantic & Implementation Trade-offs)

Where Lua 5.5's C implementation relies on mechanisms that add disproportionate complexity on a managed/WasmGC VM, Zua makes explicit, documented choices with equivalent functionality:

1. **No yielding across synchronous metamethods**:
   - Yielding across normal Zua calls, `pcall`, and `__call` metamethods is fully supported because all three execute directly on the active coroutine's virtual `CallFrame` stack.
   - Yielding across synchronous operator/access/cleanup hooks (`__add`, `__index`, `__newindex`, `__lt`, `__len`, `__close`, etc.) or `require` raises a runtime error (`attempt to yield across a metamethod/C-call boundary`). These run in a nested interpreter loop on the host's own stack, so they may nest only `MAX_NATIVE_DEPTH` deep. This avoids Lua 5.5's per-opcode `finishOp` continuation machinery while keeping coroutine suspension across Zua functions, `pcall`, and `__call` intact.
2. **Explicit object identity IDs instead of pointer hashing**:
   - WasmGC does not expose memory addresses for movable GC objects. Every heap-allocated Zua object (`ZTable`, `ZClosure`, `ZNativeFn`, `ZThread`) carries a monotonic `Int64` `id` used for exact identity equality and `TableKey` hashing.
3. **Zero-based dense+sparse tables with cached exact `raw_span`**:
   - `ZTable` combines a bounded dense 0-based `Array[Value]` with a sparse `Map[TableKey, Value]` (so keys like `[1000000000]` stay sparse without allocating gigabytes) and caches the highest non-negative safe integer key in `[0, 2^53 - 1]` (`span_dirty` only rescans when deleting the current max key).
   - `ZTable` storage is opaque. Host mutations must use checked `raw_set` and `set_metatable` operations. Immutable snapshots preserve aliases across entries and metatables; see `lib/vm/snapshot.mbt`.
   - Sparse rest arguments retain raw keys. The capacity cap (`MAX_SPREAD_ARGS = 1_048_576`) applies when positional-only native functions need a dense slice.
4. **In-memory `Proto` (no binary bytecode dump format yet)**:
   - Keeping prototypes in memory lets the instruction set evolve without a file-format compatibility requirement.
5. **Deterministic `const close` instead of `__gc` finalizers**:
   - WasmGC has no finalizers; Zua's deterministic `const close` (`__close`) handles resource lifetimes and unwinds cleanly on normal exit, `break`, `continue`, `return`, `error`, and `coroutine.close`.

## Performance

Zua is a plain interpreter, and correctness has come first. `fib(30)` takes about 0.25 s natively, against 0.04 s for Lua 5.5, and a loop of ten million additions about 0.23 s. Known costs, roughly by expected impact:

- **Boxed values.** `Value` is an enum, so every number an instruction produces is a heap allocation on native and WasmGC. Constants are boxed again on each load. This is likely the largest remaining cost in arithmetic, and the hardest to remove.
- **General calls.** Positional calls to closures without a rest parameter copy registers directly. Named, spread and rest calls, `pcall`, `__call` and every native function allocate argument arrays or tables. Binding a named argument also searches the parameter list.
- **Metamethod lookup.** Each `__index`, `__add` and so on hashes the event name. Lua caches absent metamethods in the metatable; Zua does not.
- **Reads through `__index`.** Method lookup misses in the object, finds the metatable's `__index`, then looks up again. Nothing is cached per call site.
- **String indexing.** `#s`, `slice` and `find` count scalars from the start, so scanning a string by scalar index is quadratic. Use `chars`, or the byte functions.
- **String building.** `..=` in a loop copies the whole string each time. A join or buffer in the standard library would fix this.
- **Snapshots.** `const {...t}` and `setmetatable` on an immutable table copy every entry of that table.

Measure with `make zua` builds; debug builds are several times slower.
