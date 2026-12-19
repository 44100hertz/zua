# Zua grammar

This grammar accompanies the [reference parser](src/parser.lua) until conformance coverage can replace it. It describes syntax only; [DESIGN.md](DESIGN.md) gives meaning. Where they disagree, that is a bug in one of them.

Notation is EBNF: `{ x }` repeats zero or more times, `[ x ]` is optional, `|` separates alternatives, and quoted text is a literal token.

## Lexical structure

Whitespace, including newlines, separates tokens and is otherwise ignored. Comments (`--` to end of line, and `--[[ … ]]` long comments), names, numerals and string literals (quoted, escaped and long-bracket forms) are as in Lua 5.5.1. Zua's reserved words and symbols are listed below.

**Reserved words:** `and break const continue do else elseif end false fn for if in local nil not or repeat return then true until while`.

`rec` and `close` are ordinary names, read as modifiers only in the positions given below. Built-ins such as `require` are lexical bindings, not reserved words. `Name` includes `_`; the checker distinguishes a wildcard from a binding.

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
            | "const" "close" Name "=" expr
            | "const" targetlist "=" exprlist ;

targetlist  = target { "," target } ;
target      = Name | pattern ;

pattern     = "{" [ pfield { "," pfield } [ "," ] ] "}" ;
pfield      = target [ "=" expr ]                     (* positional *)
            | Name ":" target [ "=" expr ]            (* keyed *)
            | ":" Name [ "=" expr ]                   (* shorthand *)
            | "..." Name ;                            (* rest, last only *)

(* Assignments and updates *)
assign      = desttarget { "," desttarget } "=" exprlist ;
desttarget  = dest | destpattern ;
destpattern = pattern ;                    (* recursively replace target in pfield with desttarget *)
dest        = Name | suffixedexp ( "." Name | "[" expr "]" ) ;
update      = dest updateop expr ;
updateop    = "+=" | "-=" | "*=" | "/=" | "//=" | "%=" | "^="
            | "..=" | "&=" | "|=" | "<<=" | ">>=" ;
callstat    = suffixedexp args ;

(* Expressions, lowest precedence first; ".." and "^" are right-associative *)
exprlist    = expr { "," expr } ;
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

(* Constructors and arguments share one entry grammar. *)
table       = "{" [ fields ] "}" ;
args        = "(" [ fields ] ")" ;
fields      = field { "," field } [ "," ] ;
field       = expr
            | Name ":" expr
            | ":" Name
            | "[" expr "]" ":" expr
            | "..." expr ;
```

## Parsing conventions

The EBNF describes the forms, not a fixed-lookahead parsing algorithm. These rules disambiguate it:

1. **Greedy suffixes.** Parse a name or parenthesized expression and consume all available field, index and call suffixes. A statement ending in a call can be a call statement; an assignment or update destination must be a bare name or end in a field or index. Thus `x = f` followed by `(g)()` is `x = f(g)()`; write `x = f; (g)()` for two statements.
2. **Greedy loop test.** After `until`, parse a full expression. In `const x = repeat break 1 until true and false` the test is `true and false`, so the break gives `x` the value `1`. Write `(repeat break 1 until true) and false` for the outer operation.
3. **Statement starts.** Only names and parenthesized expressions take suffixes. Write `(fn() end)()` to call a literal. A leading `{` in a statement starts an assignment pattern, not a table call. Within a field, `Name ":"` starts a keyed field; positional and keyed fields may mix.
4. **Contextual names.** After `const`, read `rec` or `close` as a modifier only when followed by a name. Thus `const rec = 1` and `const close = api.close` are ordinary declarations.
5. **Exit lists.** After `break`, `@a:` begins a labeled expression in the results; `@a` without the colon names the target. A following expression belongs to a `return` or `break` even across a newline. Only a body terminator or optional final semicolon can follow a completed last statement.

## Static checks and diagnostics

- Every body accepts the same last statements. An explicit `=>` is legal even when the results are discarded. A final control-flow statement never implicitly supplies its enclosing body's results.
- Check jumps against enclosing targets in the same function. Unlabeled `break` and `continue` need a loop. A labeled `break` can target a loop or `do`; `continue` can target only a loop. Reject overlapping duplicate labels and `continue` past initialization of a binding visible at a `repeat` test.
- Reject unresolved reads and writes, rebinding built-ins, and assignment or update of constants. Built-in spellings are legal as keys. `const rec` requires one real name and a function literal; diagnose `local rec f` explicitly.
- Names must be unique across a declaration, loop target list or parameter list, including nested patterns and rest. `_` may repeat as a wildcard but is never a parameter, readable binding or update destination. Separate declarations may shadow ordinary bindings.
- Rest must be last. Reject statically identifiable duplicate assignment destinations, excluding wildcards; do not require runtime alias checks.
- Spread is a field, not an expression. Reject `return ...t`, `=> ...t`, `break ...t`, `const a, b = ...t` and `a, b = ...t`. Suggest destructuring for assignment or a call to `unpack` for results.
- Diagnose displaced Lua syntax where unambiguous: function declarations, `~=`, `f"str"`, `f{…}`, `a:b()`, `{k = v}` in a constructor, `::label::` and `goto` statements. In a pattern, `{k = v}` is a positional field with a default, not a keyed field.
