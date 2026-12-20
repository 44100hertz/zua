# Zua Architecture & Design Notes

Zua is implemented from scratch in **MoonBit** as a multi-stage compiler and register-based bytecode VM. All core packages in `lib/` are pure, target-independent MoonBit—compiling cleanly to **WasmGC**, **native**, and **JavaScript** without writing a custom garbage collector.

## Pipeline & Package Layout

| Package | Responsibility | Dependencies |
| --- | --- | --- |
| `lib/token` | Token kinds, 1-based line spans, `LexError` | core only |
| `lib/ast` | Full AST (`Block`, `Stmt`, `Expr`, `Pattern`, `Control`, `Field`, `Param`) | core only |
| `lib/bytecode` | Algebraic `Op` ISA, `Proto`, `UpvalDesc`, `ConstVal`, `CompileError` | core only |
| `lib/lexer` | Lua 5.5 + Zua lexer (UTF-8 byte strings, escapes, dec/hex IEEE 754 `Double`) | `token` |
| `lib/parser` | Recursive-descent + Pratt parser matching [grammar.md](grammar.md) | `token`, `ast` |
| `lib/compiler` | Lexical scope resolver, static checks, register allocator, bytecode emitter | `ast`, `bytecode` |
| `lib/vm` | Runtime values, 0-based sparse tables, stackful coroutines, VM loop, stdlib | `bytecode` |
| `lib/zua` | Embeddable high-level facade (`compile`, `check`, `run`, `make_host`) | all `lib/*` |
| `cmd/zua` | Native CLI executable (`--check`, `--module`, `-e`, `-`, `FILE`) + tiny `io.c` | `lib/zua`, `lib/vm` |
| `cmd/zua_wasm` | WasmGC / JS target entrypoint | `lib/zua`, `lib/vm` |

## Forward Pressure (Keeping the Interpreter Open-Ended)

The implementation intentionally avoids premature low-level packing or single-pass fusion so planned features (`match`, pipe operators, immutable collections, UTF-8 string/regex modules) can be added without re-architecting:

1. **Explicit AST (`lib/ast`)**: Unlike Lua's single-pass parser, Zua preserves a clean AST between parsing and lowering. New syntactic forms (`match` arms, `|>` pipes, immutable constructors, regex literals) become ordinary AST nodes.
2. **Algebraic Bytecode ISA (`lib/bytecode`)**: Instructions are a MoonBit `enum Op` with `Int` register indices rather than 32-bit packed bitfields. There is no 255-register ceiling, no `EXTRAARG` encoding tricks, and new opcodes for structural matching or immutable collections are single enum variants.
3. **Open `Value` Representation (`lib/vm`)**: `Value` is a clean tagged enum (`Nil`, `Bool`, `Num`, `Str`, `Table`, `Closure`, `NativeFn`, `Thread`), with unified IEEE 754 64-bit `Double` numbers (`Num(Double)`, 32-bit signed `ToInt32` bitwise ops) and metamethod dispatch centralized in `get_metamethod`. Adding `ImmutableTable`, `Regex`, or host `UserData` variants fits directly into the existing dispatch paths.
4. **Virtual Coroutine Call Stack**: Each `ZThread` owns its own `stack`, `frames`, `open_upvals`, and per-frame `tbc_slots` on the managed heap. Because frames live on the VM's heap rather than the Wasm/native C stack, stackful coroutines work identically on WasmGC, JS, and native targets without requiring Wasm stack-switching support.
5. **Pluggable `Host` Capability Interface**: `print_line`, `resolve_module`, and `compile_source` are injected via `Host`, keeping `lib/vm` and `lib/zua` embeddable in browsers, Wasm hosts, or native apps.

## Back Pressure (Semantic & Implementation Trade-offs)

Where Lua 5.5's C implementation relies on mechanisms that add disproportionate complexity on a managed/WasmGC VM, Zua makes explicit, documented choices with equivalent functionality:

1. **No yielding across synchronous metamethods**:
   - Yielding across normal Zua calls, `pcall`, and `__call` metamethods is fully supported because all three execute directly on the active coroutine's virtual `CallFrame` stack.
   - Yielding across synchronous operator/access/cleanup hooks (`__add`, `__index`, `__newindex`, `__lt`, `__len`, `__close`, etc.) or `require` raises a runtime error (`attempt to yield across a metamethod/C-call boundary`). This avoids Lua 5.5's per-opcode `finishOp` continuation machinery while keeping coroutine suspension across Zua functions, `pcall`, and `__call` intact.
2. **Explicit object identity IDs instead of pointer hashing**:
   - WasmGC does not expose memory addresses for movable GC objects. Every heap-allocated Zua object (`ZTable`, `ZClosure`, `ZNativeFn`, `ZThread`) carries a monotonic `Int64` `id` used for exact identity equality and `TableKey` hashing.
3. **Zero-based dense+sparse tables with cached exact `raw_span`**:
   - `ZTable` combines a bounded dense 0-based `Array[Value]` with a sparse `Map[TableKey, Value]` (so keys like `[1000000000]` stay sparse without allocating gigabytes) and caches the highest non-negative safe integer key in `[0, 2^53 - 1]` (`span_dirty` only rescans when deleting the current max key).
   - Spreading tables into positional call arguments enforces an explicit capacity cap (`MAX_SPREAD_ARGS = 1_048_576`) before allocating, matching the overflow-protection guarantee.
4. **In-memory `Proto` (no binary bytecode dump format yet)**:
   - Bytecode serialization is deferred until the ISA settles after planned features (`match`, pipes, immutable collections) land.
5. **Deterministic `const close` instead of `__gc` finalizers**:
   - WasmGC has no finalizers; Zua's deterministic `const close` (`__close`) handles resource lifetimes and unwinds cleanly on normal exit, `break`, `continue`, `return`, `error`, and `coroutine.close`.
