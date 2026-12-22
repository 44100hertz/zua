# Zua

<img src="docs/zua.svg" alt="Zua logo" width="120">

Zua is a small language inspired by Lua, intended for embedding. (Embedding is a goal, not yet a finished feature: a host can run programs and decide what they import, but [cannot yet offer its own functions](docs/roadmap.md#embedding).) It keeps Lua's small footprint, closures, sparse tables, and coroutines, while replacing globals and implicit conventions with strict lexical scoping, explicit module capabilities, zero-based indexing, conditional indexing (`?.`, `?[...]`), unified IEEE 754 numbers, named arguments, single-valued expressions with table destructuring, and expression-oriented control flow. Tables can also be recursively immutable snapshots. Strings are UTF-8, with Unicode scalar positions by default and explicit byte operations.

## Example

```lua
const {:samples, :emit} = require("app")

const firstAbove = fn(xs, limit = 0)
    local i = 0
    while i < #xs do
        if xs[i] > limit then return {i, xs[i]} end
        i += 1
    end
end

emit(...firstAbove(samples, limit: 10), label: "first above ten")
```

With `app` providing `samples = {4, 13, 21}`, `firstAbove(...)` returns `{1, 13}` and `...` spreads its positional entries alongside the named argument `label`.

## Building and running

`nix develop` provides everything: [MoonBit](https://www.moonbitlang.com/) (`moon`), Make, a C compiler and Python 3 (for CLI integration tests). The core compiler and bytecode VM in `lib/` are pure, target-independent MoonBit targeting **native**, **WasmGC**, and **JS**.

```sh
make                    # builds native ./zua binary
make wasm               # builds ./zua.wasm, a fixed demo program
./zua -e 'const xs = {4, 13, 21} => xs[0]'
./zua -e 'const t = const {end: "你好"} => #t.end'
./zua examples/find.zua
make test               # runs MoonBit tests (native, wasm-gc, js) + CLI suite
```

CLI options:

- `./zua file.zua` runs a file and prints a non-nil top-level result.
- `./zua -` reads source from stdin; `./zua -e CODE` evaluates a snippet.
- `./zua --check file.zua` compiles without executing.
- `./zua --module NAME=FILE` authorizes a module for the invocation (for example, `./zua --module app=tests/app.zua main.zua`). The CLI never searches the filesystem for module names. `require(name, reload: true)` reads the file again.

For output inside a program, import `print` from `std.io`: `const {:print} = require("std.io")`.

## Documentation

- [Roadmap](docs/roadmap.md) and [rejected features](docs/rejected-features.md) — read before proposing language changes
- [Language reference](docs/language.md) — semantics, scoping, tables, calls, modules, and standard library
- [Grammar](docs/grammar.md) — lexical structure, EBNF, and parsing rules
- [Architecture & design notes](docs/architecture.md) — MoonBit bytecode VM, WasmGC/native targets, forward-pressure extensibility, and back-pressure semantic decisions
