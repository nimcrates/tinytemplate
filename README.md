# tinytemplate — string templating for Nimony

![CI](https://github.com/NimCrates/tinytemplate/actions/workflows/ci.yml/badge.svg)

A **Nimony** port of the Rust [`tinytemplate`](https://crates.io/crates/tinytemplate) crate. Built for **Nimony 6.0.0**
(commit `a02d1c5c4`, 2026-12-29). See [status.md](status.md) for what is ported and how it differs.

## Installation

```sh
nimble install https://github.com/NimCrates/tinytemplate
# or, inside an Atlas workspace
atlas use https://github.com/NimCrates/tinytemplate
```

Then add the package to Nimony's search path: `nimony c -p:"$(nimble path tinytemplate)" app.nim`
(repeat `-p:` for each dependency).

## Dependencies

None.

## Development

```sh
nimble typecheck   # nimony check
nimble test        # test suite
nimble doctest     # run the examples below
nimble docs        # HTML docs in docs/
```

A port of the Rust `TinyTemplate` crate: a minimal template engine with
values, conditionals, loops, with blocks, template calls, comments,
whitespace trimming, and HTML-escaped rendering by default.

## Import

Each example imports what it needs — typically `import std/[syncio, assertions]`
for `echo`/`assert` plus `import tinytemplate`. Every ```nim block in this file is a
complete, runnable program; `nimble doctest` compiles and runs them all.

## API

| Symbol | Kind | Description |
|---|---|---|
| `ContextValue` | object | Null / bool / number / string / array / object context value |
| `ContextPair` | object | One `name: value` pair of an object context |
| `cnull() / cbool(b) / cnum(n) / cstr(s)` | func | Scalar constructors |
| `carr(items) / cobj(pairs) / cpair(name, value)` | func | Array/object constructors |
| `renderTemplate(tpl; ctx: seq[(string, ContextValue)])` | proc | One-shot render; "" on any error |
| `renderTemplateEx(tpl; ctx; macros; outp; err)` | proc | One-shot with error info + `{{ call }}` registry |
| `compileTemplate(tpl; t: var CompiledTemplate; err)` | proc | Compile a template |
| `renderCompiled(t; ctx; macros; outp; err)` | proc | Render a compiled template |
| `escapeHtml(value; output)` | func | The crate's `escape` (append escaped) |
| `formatValue(v; output): bool` | func | Default formatter (false: array/object) |
| `formatValueUnescaped(v; output): bool` | func | The `unescaped` formatter |
| `==` on `ContextValue` | func | Value equality |

## Template syntax

```text
{ name }                     a context value, HTML-escaped
{ friend.name }              dotted path; { foo.1 } indexes arrays/objects
{ name | unescaped }         rendered raw (no HTML escaping)
{ @root } / {{ if @root }}   the root context value
{{ if path }}A{{ else }}B{{ endif }}   conditional; "not path" negates
{{ for item in items }}...{{ endfor }} loop; @index, @first, @last inside
{{ with path.to.value as s }}...{{ endwith }}  name shadowing
{{ call template_name with path }}           renders a registered macro
{# comment #}                skipped (with - trimming: {#- ... -#})
{- value -}                  trims surrounding whitespace
h2 \{                        literal { must be escaped with a backslash
```

## Example 1 — values and escaping

```nim
import std/[syncio, assertions]
import tinytemplate

# values are HTML-escaped by default, like the crate's `format`
assert renderTemplate("Hello {name}!",
    @[("name", cstr("World"))]) == "Hello World!"

# only the interpolated values are escaped, not the literal text
let rendered = renderTemplate("<b>{tag}</b> & {quote}'s",
    @[("tag", cstr("i>&x")), ("quote", cstr("\"'"))])
assert rendered == "<b>i&gt;&amp;x</b> & &quot;&#39;'s"

# numbers, bools and nulls render like serde_json; arrays and objects
# are unprintable (the render errors, and the one-shot returns "")
assert renderTemplate("{n} {b} {z}|",
    @[("n", cnum(5)), ("b", cbool(true)), ("z", cnull())]) == "5 true |"
assert renderTemplate("{arr}", @[("arr", carr(@[cnum(1)]))]) == ""

# `{ value | unescaped }` opts out of HTML escaping
assert renderTemplate("{ x | unescaped }",
    @[("x", cstr("<b>&'\""))]) == "<b>&'\""
echo "values example OK"
```

## Example 2 — conditionals and loops

```nim
import std/[syncio, assertions]
import tinytemplate

let ctx: seq[(string, ContextValue)] = @[
  ("user", cobj(@[cpair("name", cstr("Phil")),
                  cpair("is_birthday", cbool(false))])),
  ("guests", carr(@[cstr("Alice"), cstr("Bob"), cstr("Cleo")]))]

assert renderTemplate("{{ if user.is_birthday }}Happy!{{ else }}Have a nice day.{{ endif }}", ctx) ==
  "Have a nice day."
assert renderTemplate("{{ if not user.is_birthday }}Next year.{{ endif }}", ctx) ==
  "Next year."
assert renderTemplate("{{ if guests }}Guests coming.{{ endif }}", ctx) ==
  "Guests coming." # non-empty arrays are truthy

# loops: the loop name shadows for the body; @index/@first/@last work
assert renderTemplate("{{ for name in guests }}{ name },{{ endfor }}", ctx) ==
  "Alice,Bob,Cleo,"
assert renderTemplate("{{ for g in guests }}{ @index }{{ endfor }}", ctx) ==
  "012"
assert renderTemplate(
    "{{ for g in guests }}{{ if @first }}[{ g }]{{ endif }}{{ endfor }}",
    ctx) == "[Alice]"
assert renderTemplate(
    "{{ for g in guests }}{{ if @last }}({ @index }){{ endif }}{{ endfor }}",
    ctx) == "(2)"

# nested access inside loops: array-of-objects contexts
let people = carr(@[cobj(@[cpair("name", cstr("A"))]),
                    cobj(@[cpair("name", cstr("B"))])])
assert renderTemplate("{{ for p in ps }}{ p.name }-{{ endfor }}",
    @[("ps", people)]) == "A-B-"
echo "control example OK"
```

## Example 3 — with blocks and template calls

```nim
import std/[syncio, assertions]
import tinytemplate

let person = cobj(@[cpair("spouse", cobj(@[cpair("name", cstr("Marta"))])),
                    cpair("name", cstr("Fred"))])

# with blocks shadow one name; the outer context stays reachable
assert renderTemplate("{{ with person.spouse as s }}Hello { s.name }, { person.name }!{{ endwith }}",
    @[("person", person)]) == "Hello Marta, Fred!"

# template calls: macros are passed as (name, text) pairs and render
# with the value at the path as their whole context
var outp = ""
var err = TtError(kind: errParse, msg: "", line: 1, col: 0)
assert renderTemplateEx("{{ call greet with person.spouse }}",
    cobj(@[cpair("person", person)]),
    @[("greet", "Hi { name }!")], outp, err)
assert outp == "Hi Marta!"
echo "calls example OK"
```

## Example 4 — trimming, comments, and error positions

```nim
import std/[syncio, assertions]
import tinytemplate

# "- " / " -" at a tag's edges trim the adjacent whitespace
assert renderTemplate("Hello { name -}   , world.",
    @[("name", cstr("x"))]) == "Hello x, world."
assert renderTemplate("1  \n\t   {- name -}  \n   1",
    @[("name", cnum(5))]) == "151"

# comments are dropped; `{#- ... -#}` also trims around them
assert renderTemplate("Hello,{#- note -#} world!",
    @[("note", cnull())]) == "Hello,world!"

# a literal { must be escaped with a backslash
assert renderTemplate("h2 \\{ color: { c }; }",
    @[("c", cstr("red"))]) == "h2 { color: red; }"

# errors carry the message, 1-based line and 0-based column
var t = CompiledTemplate(source: "", nodes: newSeq[TemplateNode]())
var err = TtError(kind: errParse, msg: "", line: 1, col: 0)
assert not compileTemplate("\n\n\n{{ foobar }}", t, err)
assert err.line == 4 and err.col == 3

var outp = ""
assert not renderTemplateEx("{ nope }",
    cobj(@[cpair("a", cbool(true))]),
    newSeq[(string, string)](), outp, err)
assert err.msg == "Failed to find value 'nope' from path 'nope'." &
    " Available values at this level are 'a'"
echo "trimming example OK"
```

## Notes

- Template tags must close on the same line (unclosed tags are parse
  errors), and a `\` at the end of text escapes the next `{`.
- Missing keys are hard errors for the `Ex` APIs (false + `err`); the
  one-shot `renderTemplate` collapses every error to "".
- See [status.md](status.md) for the full deviation list (int-only
  numbers, no custom formatter registration, AST instead of bytecode).

## Credits and license

Ported from [`tinytemplate`](https://crates.io/crates/tinytemplate); credit for the design belongs to its authors. The Nim port is by Ghazali.
License: `Apache-2.0 OR MIT`. See [LICENSE](LICENSE).
