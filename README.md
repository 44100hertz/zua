# Zua

Zua is an experimental, incompatible fork of Lua. It keeps Lua's small footprint, closures, sparse tables, and multiple return values, while replacing globals and implicit conventions with lexical scoping, explicit module capabilities, zero-based indexing, named arguments, and expression-oriented control flow.

## Example

```lua
const {:samples, :emit} = require("app")

const firstAbove = fn(xs, limit = 0)
    local i = 0
    while i < #xs do
        if xs[i] > limit then return i, xs[i] end
        i += 1
    end
end

emit(...{firstAbove(samples, limit: 10)}, label: "first above ten")
```

With `app` providing `samples = {4, 13, 21}`, `{firstAbove(...)}` captures both return values and `...` spreads them positionally alongside the named argument `label`.

## Building and running

Requires Make, a C99 compiler, and Python 3 (for embedding the frontend and running tests). The compiled `zua` binary is self-contained.

```sh
make -j4
./zua -e 'const xs = {4, 13, 21} => xs[0], #xs'
./zua examples/find.zua
make test
```

CLI options:

- `./zua file.zua` runs a file and prints any top-level results, tab-separated.
- `./zua -` reads source from stdin; `./zua -e CODE` evaluates a snippet.
- `./zua --check file.zua` compiles without executing.
- `./zua --module NAME=FILE` authorizes a module for the invocation (for example, `./zua --module app=tests/app.zua main.zua`). The CLI never searches the filesystem for module names.

For output inside a program, import `print` from `std.io`: `const {:print} = require("std.io")`.

## Documentation

- [Language reference](docs/language.md) — semantics, scoping, tables, calls, modules, and standard library
- [Grammar](docs/grammar.md) — lexical structure, EBNF, and parsing rules

## Implementation notes

The compiler in `src/` checks lexical names and lowers Zua to Lua running on a vendored Lua 5.5.1 VM (with upstream errata 1–11 and exact unary metamethod arity patched in). Table spans currently scan stored entries, compiler temporaries count toward Lua's local register limit, and the standard library is still small.

The vendored VM carries [Lua's MIT license](vendor/lua/doc/readme.html).
