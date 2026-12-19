# Zua grammar

This is a plan: once the parser exists, the grammar lives in the parser and this document is deleted. It describes syntax only; [DESIGN.md](DESIGN.md) gives meaning. Where they disagree, that is a bug in one of them.

Notation is EBNF: `{ x }` repeats zero or more times, `[ x ]` is optional, `|` separates alternatives, and quoted text is a literal token.

## Lexical structure

Whitespace, including newlines, separates tokens and is otherwise ignored. Comments (`--` to end of line, and `--[[ … ]]` long comments), names, numerals and string literals (quoted, escaped and long-bracket forms) are as in Lua 5.4.

**Reserved words:** `and break const continue do else elseif end false fn for if in local nil not or repeat return then true until while`.

`rec` and `close` are ordinary names, read as modifiers only in the positions given below. Built-in keywords such as `require` and `error` are names that resolve to built-ins and cannot be rebound; the grammar treats them as `Name`.

**Symbols**, longest match first:

```
...  ..=  //=  <<=  >>=
=>  ==  !=  <=  >=  <<  >>  //  ..  +=  -=  *=  /=  %=  ^=  &=  |=
+  -  *  /  %  ^  #  &  ~  |  <  >  =  (  )  {  }  [  ]  ;  :  ,  .  @
```

`~=` is lexed as one token and always rejected, with a message pointing to `!=`. `--` starts a comment, so `x--1` is `x`, as in Lua.

## Grammar

```ebnf
chunk       = body EOF ;
body        = { stat [ ";" ] } [ laststat [ ";" ] ] ;

laststat    = "return" [ exprlist ]
            | "break" [ labelref ] [ exprlist ]
            | "continue" [ labelref ]
            | "=>" exprlist ;

stat        = decl
            | assign
            | update
            | callstat
            | ifexp
            | [ labeldef ] block ;

labeldef    = "@" Name ":" ;
labelref    = "@" Name ;                  (* not followed by ":" *)

block       = "do" body "end"
            | "while" expr "do" body "end"
            | "for" Name "=" expr "," expr [ "," expr ] "do" body "end"
            | "for" targetlist "in" expr "do" body "end"
            | "repeat" body "until" expr ;

ifexp       = "if" expr "then" body
              { "elseif" expr "then" body }
              [ "else" body ] "end" ;

(* Declarations *)
decl        = "local" targetlist "=" exprlist
            | "const" "rec" Name "=" fnlit
            | "const" "close" ( Name | "_" ) "=" expr
            | "const" targetlist "=" exprlist ;

targetlist  = target { "," target } ;
target      = Name | "_" | pattern ;

pattern     = "{" [ pfield { "," pfield } [ "," ] ] "}" ;
pfield      = ptarget [ "=" expr ]                    (* positional *)
            | Name ":" ptarget [ "=" expr ]           (* keyed *)
            | ":" Name [ "=" expr ]                   (* shorthand *)
            | "..." ( Name | "_" ) ;                  (* rest, last only *)
ptarget     = target ;                     (* in assignments: also dest *)

(* Assignments and updates *)
assign      = desttarget { "," desttarget } "=" exprlist ;
desttarget  = dest | "_" | destpattern ;
destpattern = pattern ;                    (* ptarget widened to desttarget *)
dest        = Name | suffixedexp ( "." Name | "[" expr "]" ) ;
update      = dest updateop expr ;
updateop    = "+=" | "-=" | "*=" | "/=" | "//=" | "%=" | "^="
            | "..=" | "&=" | "|=" | "<<=" | ">>=" ;
callstat    = suffixedexp args ;

(* Expressions, lowest precedence first; ".." and "^" are right-associative *)
exprlist    = entry { "," entry } ;
entry       = expr | "..." expr ;
expr        = andexp { "or" andexp } ;
andexp      = cmpexp { "and" cmpexp } ;
cmpexp      = borexp { ( "<" | ">" | "<=" | ">=" | "==" | "!=" ) borexp } ;
borexp      = bxorexp { "|" bxorexp } ;
bxorexp     = bandexp { "~" bandexp } ;
bandexp     = shiftexp { "&" shiftexp } ;
shiftexp    = catexp { ( "<<" | ">>" ) catexp } ;
catexp      = addexp [ ".." catexp ] ;
addexp      = mulexp { ( "+" | "-" ) mulexp } ;
mulexp      = unexp { ( "*" | "/" | "//" | "%" ) unexp } ;
unexp       = ( "not" | "#" | "-" | "~" ) unexp | powexp ;
powexp      = simpleexp [ "^" unexp ] ;

simpleexp   = "nil" | "true" | "false" | Numeral | String
            | fnlit | table | ifexp | [ labeldef ] block
            | suffixedexp ;
suffixedexp = primaryexp { "." Name | "[" expr "]" | args } ;
primaryexp  = Name | "(" expr ")" ;

fnlit       = "fn" "(" [ params ] ")" body "end" ;
params      = param { "," param } [ "," "..." Name ] [ "," ]
            | "..." Name [ "," ] ;
param       = Name [ "=" expr ] ;

table       = "{" [ field { "," field } [ "," ] ] "}" ;
field       = expr
            | Name ":" expr
            | ":" Name
            | "[" expr "]" ":" expr
            | "..." expr ;

args        = "(" [ arg { "," arg } [ "," ] ] ")" ;
arg         = expr | Name ":" expr | ":" Name | "..." expr ;
```

## Rules the grammar does not express

The checker enforces these after parsing:

- `callstat` must end in a call, and `dest` must end in a field or index, not a call.
- `=>` ends only a value body: a `fn` body, a file, a value-position `do`, or a branch of a value-position `if`. An `if` or `do` that is the last statement of a value body is in value position (tail-position passthrough). `=>` is rejected at the end of a loop body or of any other statement-position `if` or `do`.
- Unlabeled `break` needs an enclosing loop; `break` with values needs that loop to be in value position. `continue @name` must name a loop.
- `const rec` requires a single name and a function literal; `local rec f` produces a targeted error.
- A rest (`...name`) is the last entry of a pattern or parameter list. Names are unique within one pattern or parameter list, except `_`.
- Pattern defaults and keys are evaluated only when destructuring reaches them.
- Common Lua habits get targeted errors: `function`, `~=`, `f"str"`, `f{…}`, `a:b()`, `{k = v}` in a constructor or argument list, `::label::` and `goto`.

## Findings

Ambiguities and contradictions found while writing the grammar.

**Resolved by the grammar:**

1. **Statement boundaries need no newline rule.** A statement cannot start with an infix or postfix token, so `-`, `~`, `[`, `.`, binary operators and string literals at the start of a line always continue the previous expression, and that is the only reading. `{` cannot continue an expression, since there is no table-call form, so `res = foo(x, y)` followed by `{:x, :y} = res` is two statements.
2. **Destructuring needs no cover grammar.** A table constructor is a `simpleexp`, not a `suffixedexp`, so it can neither be called nor indexed, and `{` at the start of a statement can only begin a pattern. The parser knows which it is reading from the first token.
3. **Value constructs are not suffixable.** `if`, `do`, loops and `fn` literals are `simpleexp`s, so `if … end(x)` and `fn() end()` are errors; write `(fn() end)()`. At the start of a statement they always parse as statements.
4. **`exprlist` after an exit is unambiguous.** `laststat` must end its body, and nothing that can start an expression can follow a body (`end`, `else`, `elseif`, `until`, end of file). So `break x` and `return f()` read the same however they are spaced.
5. **Lookahead.** The grammar is LL(2): `Name ":"` versus `expr` in fields, arguments and patterns; `for Name "="` versus `for targetlist "in"`; and `const rec`/`const close` followed by a name versus `const rec =`. One case needs a third token: after `break`, `@a` followed by `:` is a labeled block in the value list, while `@a` followed by anything else is the break target. Lua's prefix-expression trick handles `assign`, `update` and `callstat`: parse a `suffixedexp`, then decide from the next token.

**Remaining hazards:**

6. **`(` at the start of a statement** still continues a call: `x = f` followed by `(g)()` is `x = f(g)()`. This is Lua's one ambiguity, and `;` separates. A linter could warn when a `(` that continues a call starts a new line.
7. **A leftover `return` with loops as expressions.** In Lua, a stray debugging `return` before more code is a syntax error. In Zua, `return` followed by `if …`, `do …` or a loop at the end of a body parses as returning that construct's value, and runs it. Accepting this is probably fine, since the "exit is last" rule still catches it when any statement follows.
8. **Pattern defaults look like Lua tables.** `const {a = 1} = t` binds `a` from index 0 with default `1`, while Lua readers see a table with key `a`. That is not an ambiguity, since Zua constructors use `:`, but it is worth a lint for `{Name = …}` patterns.
9. **`=> if` in tail position.** A body whose value came from an `if` had to say so twice: `fn(x) => if x then => 1 else => 2 end end`. Resolved by tail-position passthrough: an `if` or `do` ending a value body passes its `=>` up, so `fn(x) if x then => 1 else => 2 end end` works without new syntax.
