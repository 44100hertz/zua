# Lua base audit

**Use Lua 5.5.1.** Both candidates require a new argument binder, a different definition of table length and changes to expression compilation. The deciding difference is table storage, not syntax. On the audited build, 5.5 uses about 44% less memory for a dense array's slots, and it separates allocated capacity from the length hint. Both matter for a language that uses tables for sequences, objects and rest arguments. This audit preceded the import. The source references and recommendations below describe the upstream release and a direct VM implementation, not the current compiler's internals.

## Evidence

Built the two [official release archives](https://www.lua.org/ftp/) outside the repository after verifying the published SHA-256 checksums. Source references below are relative to each archive's `src/`, defaulting to 5.5.1.

| Release | SHA-256 |
| --- | --- |
| [5.4.9](https://www.lua.org/ftp/lua-5.4.9.tar.gz) | `2335b6c582a52654f94612bf10d2f4672805d05329aa6568b1d8cd9e5c6fb8e6` |
| [5.5.1](https://www.lua.org/ftp/lua-5.5.1.tar.gz) | `1c4b4068d67061f2a2231ad2b5422e77acea1487ea9890f6320af614f4373dce` |

Reproduce with `make -C /path/to/lua-VERSION generic`, `make -C /path/to/lua-VERSION test`, then `/path/to/lua-VERSION/src/lua tools/probe-lua.lua` from this repository. The upstream `test` target is a version smoke check. [The probe](tools/probe-lua.lua) observes stock Lua behavior, **not** Zua requirements.

| Observation (x86-64, GCC 16.2, default configuration) | 5.4.9 | 5.5.1 |
| --- | --- | --- |
| Lua heap growth filling an existing table at keys 1–65,536 | 1,024 KiB | 576 KiB + 4 bytes |
| `sizeof(Table)` in a C build including `lstate.h` | 56 bytes | 48 bytes |
| `function(...r) return r end` | Syntax error | One-based table with explicit `n` |
| Parameter names / arity after stripping | Lost / retained | Lost / retained |
| Open `table.unpack` results requested for 300 slots | 300 | 300 |
| Request for a billion slots | Rejected | Rejected |
| Unhandled error via `resume` / explicit `close` | Retains / unwinds | Retains / unwinds |

5.4 has less global-declaration and vararg machinery to remove. Its array is also simpler to manipulate directly. Neither advantage eliminates a Zua subsystem. In 5.5 the extra global syntax can be cut, and accesses to the compact array already have macros. These measurements are not a prediction of Zua's total memory use or speed.

## Compiler and execution

- **Assignments.** In both versions `lparser.c:restassign` emits stores on the way out of recursion. The probe sees `a, b, x, y, write b, write a` for `t[a()], t[b()] = x(), y()` and the same reverse writes with a padded RHS. Keep **right-to-left writes** after all reads, including for flattened pattern destinations. This lets the compiler consume the last temporary first. It does not reverse expression evaluation or constructor writes.
- **Freeze destinations.** `check_conflict` protects some conflicts between assignment targets, not arbitrary side effects. In both builds `dst[index] = rebind()` writes key `2` when `index` starts at `1` and the call changes it to `2`. Zua must write key `1`. Save mutable bases and keys before later expressions can change them. Test both the base and the key, including mutations from pattern defaults.
- **Bodies and exits.** Retain the register compiler, lexical scopes, upvalues and jump patching. `lparser.c:retstat` only recognizes a single direct call outside `insidetbc`; extending `simpleexp` alone will not make control flow return multiple results. Give branches and labeled exits a shared destination and result demand (discard, fixed count or open). Propagate a function return through explicit tails only. Keep `OP_CLOSE`, `OP_TBC` and `lfunc.c:luaF_close`; close exited scopes after computing outgoing values. A generic loop's pending handle also blocks tail-call elimination.
- **Loops.** Both `forlist` implementations request four values. In 5.5 `lvm.c:1862–1906` rearranges them and calls the iterator with state and control. Replace this with iterator plus closing handle, a zero-argument call and a first-result `nil` check; mark all user loop variables constant. Change `forlimit`, `forprep`, `floatforloop` and `OP_FORLOOP` together for exclusive stops. Do not implement this by blindly subtracting one from the stop: descending loops, fractional stops and integer bounds need separate cases.

## Tables and construction

5.4.9 `ltable.c:745–764` uses `alimit` for both lookup and the border search. 5.5.1 stores `asize` separately and splits each slot into a value and a tag (`lobject.h:777`, `ltable.h:97–134`). Both put key zero in the hash part. Both reported length zero for a lone key `0` and for a lone key `1000000000`.

- Change the mapping in `ltable.h:luaH_fastgeti/luaH_fastseti` and `ltable.c:checkrange`, integer lookup, resize, rehash and `next` together. Zero currently doubles as a failure sentinel. Keep logical keys consistent across array/hash migrations and the C API. Do not shift arbitrary signed keys by one.
- Replace `luaH_getn`'s border search with raw span. A first implementation can cache the maximum across **both** storage parts, invalidate on deletion of the maximum and recompute from allocated storage on demand. Account for direct VM stores (`OP_SETLIST`), fast and raw setters, and weak-value collection (`lgc.c:808–826`), not just ordinary assignment. Check arithmetic before shifting keys or allocating. Review internal consumers too: `lauxlib.c:luaL_ref` currently uses `lua_rawlen + 1`.
- `lparser.c:recfield` emits keyed stores while `closelistfield` buffers positions. Both builds give `11` for Lua `({11, [1] = 22})[1]`. Zua `({11, [0]: 22})[0]` must give **22**. Flush pending positions before keyed fields or spreads; preserve batching for uninterrupted runs. Use the same emitter for call fields. Trim trailing absence from an open final result before writing, not from explicit scalar positions.

## Calls, results and embedding

- **Signatures.** 5.5 `parlist` recognizes named rest, but `ltm.c:231–309` builds a one-based table with `n` or hides extra arguments on the stack. Neither represents sparse named rest. Keep fixed arity; store ordered parameter names and rest metadata outside `LocVar` debug data. Update `Proto` allocation, traversal and release, `ldump.c:dumpFunction` and `lundump.c:loadFunction`. Use a distinct bytecode identity. Do not accept stock chunks as Zua code.
- **One binder.** `luaD_precall` and `luaD_pretailcall` currently consume contiguous slots. Keep a positional fast path for already contiguous values; check non-`nil` extras before defaults. For mixed or spread calls iterate stored entries, fill fixed slots and collect sparse leftovers directly. Normalize `__call` before binding. Give exported C functions the same signature and bound slots, including a single rest table; neither `luaL_Reg` nor a bare C function pointer carries this information. Keep the C stack, protected calls and continuations, not binary module compatibility.
- **Limits.** No argument gap limit is needed with sparse binding. Never turn raw span into an argument count. 5.5's `MAXRESULTS = 250` limits *fixed requests* (`lstate.h:216`, `lapi.c:1029–1034`), not `LUA_MULTRET`. The normal large-platform default stack ceiling is 1,000,000 slots, shared with live frames (`ldo.c:186–211`). In `unpack`, check the span against the C count range before narrowing, then use `lua_checkstack` before pushing. Keep the guard from `ltablib.c:tunpack`, not its one-based indices or hook-aware reads. Check capacity on cached module result replay too.
- **Lexical authority.** Remove the global fallback and declarations in `lparser.c`, the vararg main chunk and `_ENV` installation in `mainfunc` **and** `lapi.c:lua_load`. Keep the private registry, not its public global environment. Bind `require`, `error`, `pcall`, `type`, `tostring` and `setmetatable` lexically. Bind `require` to the file's host context. The host resolves `(context, name)` to denial or a stable identity and loader. Only then consult a per-state private cache with loading and loaded states. Store a result sequence, not a truthy sentinel. `luaL_openselectedlibs` still calls `luaL_requiref` with global publication; neither implements this contract.

## Library and import boundaries

Keep coroutine support and adapt table, math, string and UTF-8 facilities as host-authorized modules. Replace Lua patterns separately. Do not install the base library wholesale, `package`, debug access, dynamic loading, filesystem or OS facilities by default. Host-only facilities are not lexical built-ins. Omit `select` and argument-count exposure. Enable `LUA_NOCVTN2S` and `LUA_NOCVTS2N`, remove `lstrlib.c:createmetatable`, and fix duplicate operands for unary hooks in both VM and C paths. Preserve per-object metatables, GC barriers, error unwinding and coroutine suspension.

The [Lua license](vendor/lua/doc/readme.html) and pristine sources were imported in `1b2de48`. Commit `59c4c1d` backports [upstream errata 1–11](https://www.lua.org/bugs.html#5.5.1); the CLI does not expose Lua file handles to Zua (#12). The weak-table resize backport (#5) also needed a local fix: `luaH_resize` must not shift by the dummy hash sentinel `-1`. Recheck with `make clean` followed by `make test CFLAGS='-O1 -g -fsanitize=undefined -fno-sanitize-recover=all -DLUA_USE_APICHECK'`.

The reference interpreter uses a [Zua parser](src/parser.lua), [compiler](src/compiler.lua) and [runtime](src/runtime.lua) embedded in the executable. It uses Lua syntax internally as an intermediate step rather than generating bytecode directly. The VM runs the resulting code, including real tail calls and closing scopes. Zua signatures are executable constants, not debug names. Table key zero currently uses the hash part; raw span and checked unpack are implemented in [C](src/main.c). Direct VM storage changes and a public C API are still future work.
