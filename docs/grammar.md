# Zua grammar

Syntax specification in EBNF: `{ x }` repeats zero or more times, `[ x ]` is optional, `|` separates alternatives, and quoted strings are literal tokens. Semantics are covered in [language.md](language.md).

## Lexical structure

Whitespace (including newlines) separates tokens and is otherwise ignored. Comments (`--` to end of line and `--[[ ... ]]` long comments), identifiers, numerals, and string literals (quoted, escaped, and long-bracket forms) use Lua-style syntax. Source and completed string literals must be valid UTF-8. Byte escapes can combine to encode a scalar.

**Reserved words:** `and break const continue do else elseif end false fn for if in local nil not or repeat return then true until while`.

`rec` and `close` are contextual modifiers after `const`. Built-ins (`require`, `error`, `pcall`, `type`, `tostring`, `setmetatable`) are lexical bindings, not keywords. `_` is lexed as a `Name` and handled as a wildcard during compilation.

**Operators and punctuation** (longest match first):

```
...  ..=  //=  <<=  >>=
=>  ==  !=  <=  >=  <<  >>  //  ..  +=  -=  *=  /=  %=  ^=  &=  |=  ?.  ?[
+  -  *  /  %  ^  #  &  ~  |  <  >  =  (  )  {  }  [  ]  ;  :  ,  .  @
```

`~=` is lexed as a single token and rejected with a message pointing to `!=`. Bare `?` is not a valid token.

## EBNF

```ebnf
chunk       = body EOF ;
body        = { stat [ ";" ] } [ laststat [ ";" ] ] ;

laststat    = "return" [ expr ]
            | "break" [ labelref ] [ expr ]
            | "continue" [ labelref ]
            | "=>" expr ;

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
            | "for" target "in" expr "do" body "end"
            | "repeat" body "until" expr ;

ifexp       = "if" expr "then" body
              { "elseif" expr "then" body }
              [ "else" body ] "end" ;

(* Declarations *)
decl        = "local" target "=" expr
            | "const" "rec" Name "=" fnlit
            | "const" "close" Name "=" expr
            | "const" target "=" expr ;

target      = Name | pattern ;

pattern     = "{" [ pfield { "," pfield } [ "," ] ] "}" ;
pfield      = target [ "=" expr ]                     (* positional *)
            | fieldname ":" target [ "=" expr ]            (* keyed *)
            | ":" Name [ "=" expr ]                   (* shorthand *)
            | "..." Name ;                            (* rest, last only *)

(* Assignments and updates *)
assign      = desttarget "=" expr ;
desttarget  = dest | destpattern ;
destpattern = pattern ;                    (* recursively replaces target with desttarget *)
dest        = Name | suffixedexp ( "." fieldname | "[" expr "]" ) ;  (* no ?. or ?[ in chain *)
update      = dest updateop expr ;
updateop    = "+=" | "-=" | "*=" | "/=" | "//=" | "%=" | "^="
            | "..=" | "&=" | "|=" | "<<=" | ">>=" ;
callstat    = suffixedexp args ;

(* Expressions, lowest precedence first; ".." and "^" are right-associative *)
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
powexp      = suffixedexp [ "^" unexp ] ;

suffixedexp = atom { "." fieldname | "[" expr "]" | "?." fieldname | "?[" expr "]" | args } ;
atom        = Name | "(" expr ")" | "nil" | "true" | "false" | Numeral | String
            | fnlit | [ "const" ] table | ifexp | [ labeldef ] block ;
fieldname   = Name | ReservedWord ;

fnlit       = "fn" "(" [ params ] ")" body "end" ;
params      = param { "," param } [ "," "..." Name ] [ "," ]
            | "..." Name [ "," ] ;
param       = Name [ "=" expr ] ;

(* Constructors and call arguments share one entry syntax *)
table       = "{" [ fields ] "}" ;
args        = "(" [ fields ] ")" ;
fields      = field { "," field } [ "," ] ;
field       = expr
            | fieldname ":" expr
            | ":" Name
            | "[" expr "]" ":" expr
            | "..." expr ;
```

## Parsing rules

1. **Greedy suffixes.** An atom consumes all following `.`, `[...]`, `?.`, `?[...]`, and `(...)` suffixes. A statement ending in a call (including chains starting with conditional indexing, such as `obj?.on_done(val)`) is a call statement; an assignment or update destination must be a bare name or end in an unconditional field or index with no `?.` or `?[` anywhere in the chain (`a?.b = 1`, `a?.b.c = 1`, and `a?.b += 1` are parse errors). Parentheses delimit a conditional short-circuit chain: `(a?.b).c` evaluates `a?.b` first and then unconditionally indexes `.c`. Thus `x = f` followed by `(g)()` parses as `x = f(g)()`; write `x = f; (g)()` for two statements.
2. **Greedy `until` test.** `until` parses a full expression: `const x = repeat break 1 until true and false` parses the test as `true and false`. Parenthesize the loop to apply an outer operator: `(repeat break 1 until true) and false`.
3. **Statement starts.** A suffix after a closing `}` makes a leading `{...}` or `const {...}` a constructor: `{f: f}.f()` is a call, while `{x} = t` and `const {x} = t` use patterns. Bare values are not statements. Inside fields or patterns, `fieldname ":"` introduces a key. Shorthand `:name` requires a binding identifier. Numerals retain their lexical rules: `1.foo` is a malformed number; `(1).foo` parses but numbers cannot be indexed.
4. **Contextual modifiers.** After `const`, `rec` or `close` is treated as a modifier only when immediately followed by another `Name`. `const rec = 1` and `const close = api.close` are ordinary declarations.
5. **Nesting.** Constructs may nest at most 200 levels deep. Left-associative operator chains such as `a + b + c` do not nest.
6. **Exit expressions.** After `break`, `@a:` starts a labeled expression value, while `@a` without a colon names the jump target. Any expression following `return` or `break` belongs to its exit value even across a newline.
