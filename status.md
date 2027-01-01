# tinytemplate — port of Rust's `TinyTemplate` crate

> Compiler: Nimony 6.0.0 (commit `a02d1c5c4`, 2026-12-29). Usage and API: [README.md](README.md).

A minimal template engine (Criterion.rs's template library) with the
crate's exact syntax: values, dotted/indexed paths, `@root`, HTML-escaped
rendering with the `unescaped` formatter, conditionals with `not`,
loops with `@index`/`@first`/`@last`, with blocks, template calls,
comments, whitespace trimming, and `\{` escaping.

## What is ported
- Context model: `ContextValue` (null/bool/number/string/array/object —
  the crate's `serde_json::Value` contexts), `ContextPair`,
  constructors (`cnull`, `cbool`, `cnum`, `cstr`, `carr`, `cobj`,
  `cpair`), `==`.
- The full template syntax of the crate's `syntax` module:
  `{ value }`, `{ value | unescaped }`, `{ a.b }`, `{ foo.1 }`,
  `{ @root }`, `{{ if path }}…{{ else }}…{{ endif }}` (with `not`),
  `{{ for name in path }}…{{ endfor }}`, `{{ with path as name }}`,
  `{{ call template with path }}`, `{# comments #}`, `-` whitespace
  trimming at tag edges, and `\{` literal-brace escaping.
- `renderTemplate(tpl; ctx: seq[(string, ContextValue)])` — the one-shot
  entry point ("" on any error, like a caught `Result`);
  `renderTemplateEx` with error details and the macro registry;
  `compileTemplate`/`renderCompiled`; `escapeHtml`, `formatValue`,
  `formatValueUnescaped` (the crate's `escape`/`format`/
  `format_unescaped`).
- Rendering semantics: context-stack shadowing (objects shadow
  everything, `with`/`for` frames shadow one name; inner loops shadow
  outer), truthiness (null=false, bool, non-zero number, non-empty
  string/array, object=true), HTML escaping by default,
  arrays/objects unprintable, tag-close-on-same-line rule, trimming
  behavior, error messages with 1-based line / 0-based column.

## Deviations from the Rust crate
- Numbers are `int` only — the crate's `serde_json::Number` also holds
  floats (with serde_json-style formatting); no test vector in the
  crate uses them. `n.as_f64()` truthiness corner cases do not exist
  here.
- No `add_formatter`/`set_default_formatter`: the only formatter is the
  built-in `unescaped`, and the default is always the escaping
  formatter. Custom formatter closures cannot be expressed cleanly, so
  `{ x | anything-else }` errors like an unknown formatter.
- Errors: a `bool` + `TtError` (kind, message, line, column) instead
  of the crate's `Result<_, Error>` enum; the crate's
  `CalledTemplateError`/`CalledFormatterError` wrappers and the
  error-chaining they produce are dropped (inner errors propagate
  directly). `SerdeError`/`StdFormatError` cannot occur.
- Compiled to an AST that is interpreted directly rather than the
  crate's bytecode (`Instruction` list) — same observable behavior.
- A second `{{ else }}` for the same `{{ if }}` is a parse error here;
  the crate happens to parse it with degenerate jump targets.
- Object contexts are ordered `seq[ContextPair]` (first match wins on
  duplicate keys) instead of `serde_json` maps.

## Tests
`tests/test_tinytemplate.nim` ports the crate's own test suites — all
render vectors from `src/template.rs` (values, paths, indexed paths and
object-key fallback, every if/if-not/else combination, nested ifs, loops
with `@index`/`@first`/`@last`, root printing/branching/iterating,
number truthiness, with blocks, calls, escaping and `unescaped`,
whitespace trimming, curly-brace escaping) and the parse rejections of
`src/compiler.rs` (unclosed tags, unknown blocks, invalid keywords,
mismatched nesting, unmatched escapes, and the parse-error line/column
vector), plus the syntax module's documented examples. Run with
`nimble test`.
