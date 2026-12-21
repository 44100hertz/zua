# Rejected features

These are deliberate exclusions, not missing implementations. Please don't submit a feature PR for them. To reopen a decision, first show a concrete program that the existing alternatives handle poorly and explain what changed.

## Pattern matching (`match`)

Zua already separates producing a value, binding its parts and choosing a branch:

```lua
const {ok, value} = pcall(f)
if ok then use(value) else report(value) end
```

For tagged data, bind the subject once and test its tag with `if`/`elseif`. Use a `do` expression when the subject should be local to the calculation.

A table pattern such as `{:x}` binds `nil` when the field is absent. Making that pattern require presence in a match arm would give it two meanings. Making all bindings require presence would also break `{true, value}` for a successful call returning `nil`. Neither extra presence syntax nor a second branching grammar earns its place here.

## Pipe operators (`|>` and variants)

Ordinary calls, named arguments, spread and intermediate bindings already express the data flow. A first-argument pipe assumes consecutive functions agree on where a result belongs. Supporting exceptions invites placeholders, implicit spread or more operators. Keep argument placement and evaluation order visible.

## Other boundaries

- **No second absence value.** Writing `nil` removes a key. `{[2]: nil}` and `{}` have the same raw entries and span. Libraries that need an explicit null can use a unique sentinel; the language does not need a storable null or separate unit value.
- **No regex syntax or bundled engine.** Regular expressions belong in an external library. Long-bracket strings can already carry patterns without another layer of escaping.
