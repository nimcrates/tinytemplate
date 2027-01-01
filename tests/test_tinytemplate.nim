## Tests for tinytemplate: the crate's own test suites (src/template.rs
## render tests, src/compiler.rs parse tests, and the syntax-module
## examples), all with the crate's TestContext fixture.
import std/[syncio, assertions]
import tinytemplate

proc testContext(): ContextValue =
  ## The crate's TestContext: number/string/boolean/null/array/nested/
  ## escapes fields.
  cobj(@[
    cpair("number", cnum(5)),
    cpair("string", cstr("test")),
    cpair("boolean", cbool(true)),
    cpair("null", cnull()),
    cpair("array", carr(@[cnum(1), cnum(2), cnum(3)])),
    cpair("nested", cobj(@[cpair("value", cnum(10))])),
    cpair("escapes", cstr("1:< 2:> 3:& 4:' 5:\""))])

proc err0(): TtError = TtError(kind: errParse, msg: "", line: 1, col: 0)

proc render(tpl: string; ctx: ContextValue): string =
  ## Render with the crate's macro registry ("my_macro" = "{value}");
  ## failures return a marker so failures show up in assertions.
  var outp = ""
  var err = err0()
  if not renderTemplateEx(tpl, ctx, @[("my_macro", "{value}")], outp, err):
    return "<ERROR: " & err.msg & ">"
  outp

proc renderFails(tpl: string; ctx: ContextValue): bool =
  var outp = ""
  var err = err0()
  result = not renderTemplateEx(tpl, ctx, @[("my_macro", "{value}")],
      outp, err)

proc compileFails(tpl: string) =
  var t = CompiledTemplate(source: "", nodes: newSeq[TemplateNode]())
  var err = err0()
  assert not compileTemplate(tpl, t, err), "unexpectedly compiled: " & tpl
  assert err.msg.len > 0, "expected an error message for: " & tpl

proc main =
  let ctx = testContext()

  # -- literals and values (crate test_literal/value/path) ---------------
  block:
    assert render("Hello!", ctx) == "Hello!"
    assert render("{ number }", ctx) == "5"
    assert render("The number of the day is { nested.value }.", ctx) ==
      "The number of the day is 10."
    assert render("Hello { name }!", cobj(@[cpair("name", cstr("World"))])) ==
      "Hello World!"
    # indexed paths: tuples serialize as JSON arrays
    assert render("{ foo.1 }{ foo.0 }", cobj(@[
        cpair("foo", carr(@[cnum(123), cnum(456)]))])) == "456123"
    # indexed paths fall back to object keys (HashMap "0"/"1" test)
    assert render("{ foo.1 }{ foo.0 }", cobj(@[
        cpair("foo", cobj(@[cpair("0", cnum(123)), cpair("1", cnum(456))]))])) ==
      "456123"
    # root printing for a simple context
    assert render("{ @root }", cstr("Hello World!")) == "Hello World!"
    assert render("{ @root }", cnum(5)) == "5"

  # -- conditionals (crate test_if* / test_ifnot*) ------------------------
  block:
    assert render("{{ if boolean }}Hello!{{ endif }}", ctx) == "Hello!"
    assert render("{{ if null }}Hello!{{ endif }}", ctx) == ""
    assert render("{{ if boolean }}Hello!{{ else }}Goodbye!{{ endif }}",
        ctx) == "Hello!"
    assert render("{{ if null }}Hello!{{ else }}Goodbye!{{ endif }}",
        ctx) == "Goodbye!"
    assert render("{{ if not boolean }}Hello!{{ endif }}", ctx) == ""
    assert render("{{ if not null }}Hello!{{ endif }}", ctx) == "Hello!"
    assert render("{{ if not boolean }}Hello!{{ else }}Goodbye!{{ endif }}",
        ctx) == "Goodbye!"
    assert render("{{ if not null }}Hello!{{ else }}Goodbye!{{ endif }}",
        ctx) == "Hello!"
    assert render(
        "{{ if boolean }}Hi, {{ if null }}there!{{ else }}Hello!{{ endif }}{{ endif }}",
        ctx) == "Hi, Hello!"
    # truthiness of strings, arrays, numbers, objects
    assert render("{{ if string }}S{{ endif }}", ctx) == "S"
    assert render("{{ if array }}A{{ endif }}", ctx) == "A"
    assert render("{{ if number }}N{{ endif }}", ctx) == "N"
    assert render("{{ if nested }}O{{ endif }}", ctx) == "O"
    # root truthiness (crate test_root_branch / number truthiness)
    assert render("{{ if @root }}Hello World!{{ endif }}",
        cbool(true)) == "Hello World!"
    assert render("{{ if @root }}truthy{{else}}not truthy{{ endif }}",
        cnum(0)) == "not truthy"
    assert render("{{ if @root }}truthy{{else}}not truthy{{ endif }}",
        cnum(1)) == "truthy"
    assert render("{{ if @root }}truthy{{else}}not truthy{{ endif }}",
        cstr("")) == "not truthy"
    assert render("{{ if @root }}truthy{{else}}not truthy{{ endif }}",
        cstr("x")) == "truthy"

  # -- loops (crate test_for_loop*) ---------------------------------------
  block:
    assert render("{{ for a in array }}{ a }{{ endfor }}", ctx) == "123"
    assert render("{{ for a in array }}{ @index }{{ endfor }}", ctx) == "012"
    assert render("{{ for a in array }}{{if @first }}{ @index }{{ endif }}{{ endfor }}",
        ctx) == "0"
    assert render("{{ for a in array }}{{ if @last}}{ @index }{{ endif }}{{ endfor }}",
        ctx) == "2"
    # loop over the root array
    assert render("{{ for a in @root }}{ a }{{ endfor }}",
        carr(@[cstr("foo"), cstr("bar")])) == "foobar"
    # inner loops shadow outer names; the crate's docs example
    let people = carr(@[
      cobj(@[cpair("name", cstr("A")), cpair("friends",
        carr(@[cstr("x"), cstr("y")]))]),
      cobj(@[cpair("name", cstr("B")), cpair("friends",
        carr(newSeq[ContextValue]()))])])
    assert render("{{ for person in people }}{ person.name }{{ for friend in person.friends }}({ friend }){{ endfor }}{{ endfor }}",
        cobj(@[cpair("people", people)])) == "A(x)(y)B"
    # same name shadowing (docs: "Hello to {person} ... your friend {person}")
    assert render("{{ for person in people }}{ person.name }:{{ for person in person.friends }}{person}{{ endfor }}{{ endfor }}",
        cobj(@[cpair("people", people)])) == "A:xyB:"
    # non-array loop targets error (crate not_iterable_error)
    assert renderFails("{{ for a in nested }}{ a }{{ endfor }}", ctx)
    assert renderFails("{{ for a in string }}{ a }{{ endfor }}", ctx)

  # -- with blocks (crate test_with) --------------------------------------
  block:
    assert render("{{ with nested as n }}{ n.value } { number }{{endwith}}",
        ctx) == "10 5"

  # -- calls (crate test_call) ---------------------------------------------
  block:
    assert render("{{ call my_macro with nested }}", ctx) == "10"
    # unknown template errors
    assert renderFails("{{ call nope with nested }}", ctx)

  # -- escaping (crate test_escaping / test_unescaped) --------------------
  block:
    assert render("{ escapes }", ctx) ==
      "1:&lt; 2:&gt; 3:&amp; 4:&#39; 5:&quot;"
    assert render("{ escapes | unescaped }", ctx) == "1:< 2:> 3:& 4:' 5:\""
    # the escapeHtml API directly
    var outp = ""
    escapeHtml("<b>&'\"", outp)
    assert outp == "&lt;b&gt;&amp;&#39;&quot;"
    # unprintable values error through both formatters
    assert renderFails("{ array }", ctx)
    assert renderFails("{ array | unescaped }", ctx)
    assert renderFails("{ nested }", ctx)
    # formatters are looked up by name; unknown ones error
    assert renderFails("{ number | nope }", ctx)

  # -- whitespace trimming (crate tests + syntax docs example) -----------
  block:
    assert render("1  \n\t   {- number -}  \n   1", ctx) == "151"
    # value tag immediately followed by another tag
    assert render("{value -}{value} Hello",
        cobj(@[cpair("value", cnum(9))])) == "99 Hello"
    # the syntax module's documented example
    assert render(
        "Hello { friend.name -}\n, how are you?\n\n{{- if status.good }} I am fine.               {{- endif }}",
        cobj(@[cpair("friend", cobj(@[cpair("name", cstr("friend"))])),
               cpair("status", cobj(@[cpair("good", cbool(true))]))])) ==
      "Hello friend, how are you? I am fine."
    # comments
    assert render("Hello, {# foo bar baz #} there!", ctx) == "Hello,  there!"
    assert render("Hello, \t\n    {#- foo bar baz -#} \t  there!",
        ctx) == "Hello,there!"

  # -- curly brace escaping (crate test_curly_brace_escaping) -------------
  block:
    assert render("body \\{ \nfont-size: {fontsize} \n}",
        cobj(@[cpair("fontsize", cnum(12))])) == "body { \nfont-size: 12 \n}"
    assert render("hello \\{world}",
        cobj(newSeq[ContextPair]())) == "hello {world}"

  # -- compile rejections (crate test_unclosed_tags etc.) -----------------
  block:
    for bad in ["{", "{ foo.bar", "{ foo.bar\n }", "{{", "{{ if foo.bar",
                "{{ if foo.bar \n}}", "{#", "{# if foo.bar",
                "{# if foo.bar \n#}", "{#}", "{{ foobar }}", "{ @foo }",
                "{{ if foo }}", "0\\", "{{ endif }}", "{{ endfor }}",
                "{{ endwith }}", "{{ for foo }}", "{{ with foo }}",
                "{{ call foo }}"]:
      compileFails(bad)
    # mismatched block nesting
    compileFails("{{ if foo }}{{ with bar }}{{ endif }} {{ endwith }}")
    # parse error line/column (crate test_parse_error_line_column_num)
    var t = CompiledTemplate(source: "", nodes: newSeq[TemplateNode]())
    var err = err0()
    assert not compileTemplate("\n\n\n{{ foobar }}", t, err)
    assert err.line == 4 and err.col == 3,
        "line " & $err.line & " col " & $err.col
    # unclosed if at end of input
    assert not compileTemplate("{{ if foo }}", t, err)

  # -- render errors (missing keys, bad keywords) -------------------------
  block:
    assert renderFails("{ foobar }", ctx)
    assert renderFails("{ nested.missing }", ctx)
    assert renderFails("{ @index }", ctx)
    assert renderFails("{{ if @first }}x{{ endif }}", ctx)
    assert renderFails("{ { number } }", ctx)
    # the one-shot API collapses errors to ""
    assert renderTemplate("{ foobar }",
        @[("number", cnum(5))]) == ""
    assert renderTemplate("{{ if }}", @[("a", cbool(true))]) == ""

  # -- the one-shot API ----------------------------------------------------
  block:
    assert renderTemplate("Hello {name}!",
        @[("name", cstr("World"))]) == "Hello World!"
    # numbers, bools, null, nested objects, arrays of objects
    assert renderTemplate("{ n } { b } { s }|",
        @[("n", cnum(42)), ("b", cbool(false)), ("s", cnull())]) ==
      "42 false |"
    assert renderTemplate("{{ for i in items }}{ i.x }-{{ endfor }}",
        @[("items", carr(@[cobj(@[cpair("x", cnum(1))]),
                            cobj(@[cpair("x", cnum(2))])]))]) == "1-2-"
    assert renderTemplate("{{ if a }}A{{ else }}B{{ endif }}",
        @[("a", cbool(false))]) == "B"
    # ContextValue equality
    assert cnum(5) == cnum(5)
    assert cstr("a") != cstr("b")
    assert carr(@[cnum(1)]) == carr(@[cnum(1)])
    assert cobj(@[cpair("a", cbool(true))]) == cobj(@[cpair("a", cbool(true))])
    assert cnull() == cnull()

  echo "tinytemplate: all tests passed"

main()
