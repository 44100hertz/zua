# Zua

Zua is an experimental, deliberately incompatible fork of Lua. The aim is to keep a small embeddable language with sparse tables, closures and multiple results, while making dependencies, argument binding and control flow explicit. There are no globals. Code gets capabilities through host-authorized `require` and values passed to it.

## Try it

Build with Make, a C99 compiler and Python 3. The resulting `zua` executable includes the compiler and VM; it does not need an installed Lua or a checkout at runtime.

```sh
make -j4
./zua -e 'const xs = {4, 13, 21} => xs[0], #xs'
./zua examples/find.zua
make test
```

The first snippet prints `4` and `3`, separated by a tab. Run `./zua file.zua` to execute a file, `./zua -` to read stdin or `./zua --check file.zua` to compile without executing. The CLI prints the file's results. For output inside a program, use `const {:print} = require("std.io")`.

Grant a module explicitly with `--module NAME=FILE`. For example, save the [program below](#how-it-could-read) as `main.zua` and run `./zua --module app=tests/app.zua main.zua`. The grant applies to the entire invocation, including imports. The CLI uses the supplied path string as the cache identity and never searches the filesystem for module names.

**Status:** working reference interpreter for trying the language, not a sandbox or a stable embedding API. The [front end](src/compiler.lua) checks lexical names and lowers Zua into private Lua code for the [bundled Lua 5.5.1 VM](LUA-AUDIT.md). Sparse spans currently scan stored entries; compiler temporaries count against Lua's local/register limits. The [library](LIBRARY.md) is small and diagnostics may still expose backend details.

See the [language design](DESIGN.md), [grammar](GRAMMAR.md) and [work plan](TASKS.md). The vendored runtime includes [Lua's license](vendor/lua/doc/readme.html).

## Initial proposal

These are the original requirements. Where the design has changed, [the current rules](DESIGN.md) take precedence.

- Index from zero. Forbid globals and implicit `self` everywhere.
- Replace statements with expressions. Let `break` carry values to an optionally named target, as in Rust.
- Add read-modify-write operators such as `+=`, JavaScript-like object destructuring, a JavaScript-like `const` binding and `match`.
- Replace `function` with `fn`. Remove named function declaration shorthand in favor of an explicit recursive binding (originally `local <rec>`, now `const rec` only).
- Retain parameter names on functions. Support named arguments and defaults. Spread pure array tables positionally and objects by parameter name.
- Populate `arguments` automatically with named arguments. Give files the same facility so the host can supply C APIs.
- Add a pipe operator that uses multiple results and a standard library of immutable data structures with functional operations.
- Remove restrictions on metamethod result types. Never convert numbers and strings to one another implicitly. Replace `~=` with `!=`.
- Replace Lua patterns with a minimal standard regular expression dialect. Cut unused Lua features and machinery.

## How it could read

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

If the host's `app` module supplies `samples = {4, 13, 21}`, `{firstAbove(…)}` captures both results and `...` spreads the table into the argument list. `emit` receives `1` and `13` positionally, plus `label` by name. Nothing here looks up a global.
