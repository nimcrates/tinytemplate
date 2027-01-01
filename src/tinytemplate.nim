## tinytemplate — a port of the Rust `TinyTemplate` crate
## (bheisler/TinyTemplate) to Nimony.
##
## A minimal template engine with the crate's exact syntax:
##
## - values `{name}` (dotted paths `{friend.name}`, indexed `{foo.1}`,
##   root `{@root}`) and formatter use `{value | unescaped}`
## - conditionals `{{ if path }}...{{ else }}...{{ endif }}` (with `not`);
##   truthiness: null=false, bool, non-zero number, non-empty
##   string/array, object=true
## - loops `{{ for name in path }}...{{ endfor }}` with `@index`,
##   `@first`, `@last` (innermost loop wins)
## - with blocks `{{ with path as name }}...{{ endwith }}`
## - calls `{{ call template with path }}` (via the macro registry)
## - comments `{# ... #}` and whitespace trimming with `-` at a tag's
##   edges; curly-brace escaping with `\{`
##
## The context mirrors the crate's `serde_json::Value` usage: a
## `ContextValue` variant (null/bool/number/string/array/object). Objects
## are ordered `seq[ContextPair]`.
##
## API:
## - `renderTemplate*(tpl: string; ctx: seq[(string, ContextValue)]): string`
##   — the one-shot entry point: renders, returning "" on any error
##   (parse or render), like a caught `Result`
## - `renderTemplateEx*(tpl; ctx: ContextValue; macros: seq[(string,
##   string)]; outp: var string; err: var TtError): bool` — one-shot with
##   error details and the `{{ call }}` macro registry
## - `compileTemplate*(tpl; t: var CompiledTemplate; err): bool` and
##   `renderCompiled*(t; ctx; macros; outp; err): bool`
## - `escapeHtml*` (the crate's `escape`), `formatValue*` /
##   `formatValueUnescaped*` (the crate's `format`/`format_unescaped`
##   formatters, as bools: arrays/objects are unprintable)
## - `==` on `ContextValue`
##
## Deviations (see status.md): numbers are `int` only (no float contexts);
## no custom formatter registration (only the built-in "unescaped");
## errors are a bool + `TtError` (message, line, column) instead of the
## crate's error enum and its called-template/-formatter wrappers; the
## crate's bytecode is rendered from an equivalent AST.

# ---------------------------------------------------------------------------
# Context values
# ---------------------------------------------------------------------------

type
  ContextKind* {.pure.} = enum
    ## The kinds of context values (mirrors `serde_json::Value` usage).
    ctxNull
    ctxBool
    ctxNum
    ctxStr
    ctxArr
    ctxObj

  ContextPair* = object
    ## One `name: value` pair of an object context (insertion-ordered).
    name*: string
    value*: ContextValue

  ContextValue* = object
    ## A context value: null, bool, number (int), string, array of
    ## values, or object (ordered pairs).
    case kind*: ContextKind
    of ctxNull:
      nil
    of ctxBool:
      bval*: bool
    of ctxNum:
      num*: int
    of ctxStr:
      str*: string
    of ctxArr:
      arr*: seq[ContextValue]
    of ctxObj:
      pairs*: seq[ContextPair]

func cnull*(): ContextValue {.inline.} = ContextValue(kind: ctxNull)
func cbool*(b: bool): ContextValue {.inline.} =
  ContextValue(kind: ctxBool, bval: b)

func cnum*(n: int): ContextValue {.inline.} =
  ContextValue(kind: ctxNum, num: n)

func cstr*(s: string): ContextValue {.inline.} =
  ContextValue(kind: ctxStr, str: s)

func carr*(items: seq[ContextValue]): ContextValue {.inline.} =
  ContextValue(kind: ctxArr, arr: items)

func cobj*(pairs2: seq[ContextPair]): ContextValue {.inline.} =
  ContextValue(kind: ctxObj, pairs: pairs2)

func cpair*(name: string; value: ContextValue): ContextPair {.inline.} =
  ContextPair(name: name, value: value)

func `==`*(a, b: ContextValue): bool =
  if a.kind != b.kind:
    return false
  case a.kind
  of ctxNull:
    result = true
  of ctxBool:
    result = a.bval == b.bval
  of ctxNum:
    result = a.num == b.num
  of ctxStr:
    result = a.str == b.str
  of ctxArr:
    result = a.arr.len == b.arr.len
    if result:
      for i in 0 ..< a.arr.len:
        if not (a.arr[i] == b.arr[i]):
          return false
  of ctxObj:
    result = a.pairs.len == b.pairs.len
    if result:
      for i in 0 ..< a.pairs.len:
        if a.pairs[i].name != b.pairs[i].name or
            not (a.pairs[i].value == b.pairs[i].value):
          return false

# ---------------------------------------------------------------------------
# Errors
# ---------------------------------------------------------------------------

type
  TtErrKind* {.pure.} = enum
    errParse    ## template failed to compile
    errRender   ## failed while rendering

  TtError* = object
    ## Where and why things failed (the crate's `Error` enum flattened).
    kind*: TtErrKind
    msg*: string
    line*: int ## 1-based line of the failure position
    col*: int  ## 0-based column of the failure position

func noError(): TtError =
  TtError(kind: errParse, msg: "", line: 1, col: 0)

func offsetToLineCol(s: string; offset: int): tuple[line, col: int] =
  ## The crate's `get_offset`: 1-based line, 0-based column counted in
  ## bytes since the last newline.
  result = (line: 1, col: 0)
  var i = 0
  while i < offset and i < s.len:
    if s[i] == '\n':
      result.line = result.line + 1
      result.col = 0
    else:
      result.col = result.col + 1
    inc i

# ---------------------------------------------------------------------------
# AST
# ---------------------------------------------------------------------------

type
  PathStep* = object
    ## One step of a lookup path: a name (`foo`, `@root`) or an index
    ## (`foo.0` — `name` keeps the digit text so object fallback works).
    ## `srcOffset` is the step's byte offset in the template text (error
    ## locations).
    isIndex*: bool
    name*: string
    index*: int
    srcOffset*: int

  NodeKind* {.pure.} = enum
    ndText
    ndValue
    ndIf
    ndFor
    ndWith
    ndCall

  TemplateNode* = object
    ## One parsed template element: literal text, a (formatted) value,
    ## a conditional, a loop, a with block, or a template call.
    case kind*: NodeKind
    of ndText:
      text*: string
    of ndValue:
      path*: seq[PathStep]
      formatter*: string ## "" = the default (escaping) formatter
      formatterOffset*: int
    of ndIf:
      condPath*: seq[PathStep]
      negated*: bool
      thenBody*: seq[TemplateNode]
      elseBody*: seq[TemplateNode]
    of ndFor:
      loopName*: string
      loopPath*: seq[PathStep]
      forBody*: seq[TemplateNode]
    of ndWith:
      withName*: string
      withPath*: seq[PathStep]
      withBody*: seq[TemplateNode]
    of ndCall:
      calleeName*: string
      calleeNameOffset*: int
      calleePath*: seq[PathStep]

  CompiledTemplate* = object
    ## A parsed template: the source plus the node tree.
    source*: string
    nodes*: seq[TemplateNode]

func textNode(text: string): TemplateNode =
  TemplateNode(kind: ndText, text: text)

func valueNode(path: seq[PathStep]; formatter: string;
               formatterOffset: int): TemplateNode =
  TemplateNode(kind: ndValue, path: path, formatter: formatter,
      formatterOffset: formatterOffset)

func ifNode(condPath: seq[PathStep]; negated: bool; thenBody,
            elseBody: seq[TemplateNode]): TemplateNode =
  TemplateNode(kind: ndIf, condPath: condPath, negated: negated,
      thenBody: thenBody, elseBody: elseBody)

func forNode(loopName: string; loopPath: seq[PathStep];
             body: seq[TemplateNode]): TemplateNode =
  TemplateNode(kind: ndFor, loopName: loopName, loopPath: loopPath,
      forBody: body)

func withNode(withName: string; withPath: seq[PathStep];
              body: seq[TemplateNode]): TemplateNode =
  TemplateNode(kind: ndWith, withName: withName, withPath: withPath,
      withBody: body)

func callNode(calleeName: string; calleeNameOffset: int;
              calleePath: seq[PathStep]): TemplateNode =
  TemplateNode(kind: ndCall, calleeName: calleeName,
      calleeNameOffset: calleeNameOffset, calleePath: calleePath)

# ---------------------------------------------------------------------------
# Formatters (port of `escape`, `format`, `format_unescaped`)
# ---------------------------------------------------------------------------

func escapeHtml*(value: string; output: var string) =
  ## Append `value` to `output`, HTML-escaping `< > & ' "` on the way
  ## (the crate's `escape`, taken from rustdoc).
  var lastEmitted = 0
  var i = 0
  while i < value.len:
    let c = value[i]
    if c == '<' or c == '>' or c == '&' or c == '\'' or c == '"':
      var k = lastEmitted
      while k < i:
        output.add(value[k])
        inc k
      case c
      of '>': output.add "&gt;"
      of '<': output.add "&lt;"
      of '&': output.add "&amp;"
      of '\'': output.add "&#39;"
      of '"': output.add "&quot;"
      else: discard
      lastEmitted = i + 1
    inc i
  if lastEmitted < value.len:
    var k = lastEmitted
    while k < value.len:
      output.add(value[k])
      inc k

func formatValue*(v: ContextValue; output: var string): bool =
  ## The default formatter (the crate's `format`): null renders nothing,
  ## bools as `true`/`false`, numbers as themselves, strings
  ## HTML-escaped. Arrays and objects are unprintable — false.
  result = true
  case v.kind
  of ctxNull:
    discard
  of ctxBool:
    if v.bval:
      output.add "true"
    else:
      output.add "false"
  of ctxNum:
    output.add $v.num
  of ctxStr:
    escapeHtml(v.str, output)
  of ctxArr, ctxObj:
    result = false # "Expected a printable value but found array or object."

func formatValueUnescaped*(v: ContextValue; output: var string): bool =
  ## The `unescaped` formatter (the crate's `format_unescaped`): like
  ## `formatValue` but strings are appended raw.
  result = true
  case v.kind
  of ctxNull:
    discard
  of ctxBool:
    if v.bval:
      output.add "true"
    else:
      output.add "false"
  of ctxNum:
    output.add $v.num
  of ctxStr:
    output.add(v.str)
  of ctxArr, ctxObj:
    result = false

# ---------------------------------------------------------------------------
# Small helpers
# ---------------------------------------------------------------------------

func isWs(c: char): bool =
  ## ASCII whitespace (the crate uses `char::is_whitespace`).
  c == ' ' or c == '\t' or c == '\n' or c == '\r' or c == '\x0B' or c == '\x0C'

func trimRange(s: string; a, b: int): tuple[a, b: int] =
  ## Trim whitespace of [a, b) (b exclusive).
  result = (a: a, b: b)
  while result.a < b and isWs(s[result.a]):
    inc result.a
  while result.b > result.a and isWs(s[result.b - 1]):
    dec result.b

func findIn(s: string; a, b: int; needle: string): int =
  ## First index of `needle` within [a, b) (b exclusive), -1 if absent.
  result = -1
  var i = a
  while i + needle.len <= b:
    var match = true
    for k in 0 ..< needle.len:
      if s[i + k] != needle[k]:
        match = false
        break
    if match:
      return i
    inc i

func startsWithAt(s: string; i: int; prefix: string): bool =
  if i + prefix.len > s.len:
    return false
  result = true
  for k in 0 ..< prefix.len:
    if s[i + k] != prefix[k]:
      return false

func sliceOf(s: string; a, b: int): string =
  result = ""
  var i = a
  while i < b:
    result.add(s[i])
    inc i

func pathToStr(steps: seq[PathStep]): string =
  ## `path_to_str`: the dotted path (indices rendered as their digits).
  result = ""
  for i in 0 ..< steps.len:
    if i > 0:
      result.add '.'
    if steps[i].isIndex:
      result.add $steps[i].index
    else:
      result.add(steps[i].name)

# ---------------------------------------------------------------------------
# Path parsing (port of `parse_path`)
# ---------------------------------------------------------------------------

const knownKeywords = ["@index", "@first", "@last", "@root"]

func parsePathSteps(s: string; a, b: int; steps: var seq[PathStep]): bool =
  ## Split [a, b) at dots; an all-digit segment is an Index (with the
  ## digit text kept in `name` for object-key fallback), else a Name.
  result = true
  steps = newSeq[PathStep]()
  var segA = a
  var i = a
  while i <= b:
    if i == b or s[i] == '.':
      if i == segA:
        # empty segment (also the empty path itself)
        steps.add(PathStep(isIndex: false, name: "", index: 0,
            srcOffset: segA))
      else:
        var allDigits = true
        var k = segA
        while k < i:
          if s[k] < '0' or s[k] > '9':
            allDigits = false
            break
          inc k
        var nm = sliceOf(s, segA, i)
        if allDigits:
          var v = 0
          k = segA
          while k < i:
            v = v * 10 + int(ord(s[k]) - ord('0'))
            inc k
          steps.add(PathStep(isIndex: true, name: nm, index: v,
              srcOffset: segA))
        else:
          steps.add(PathStep(isIndex: false, name: nm, index: 0,
              srcOffset: segA))
      if i == b:
        break
      segA = i + 1
    inc i

func parsePathChecked(s: string; a, b: int; steps: var seq[PathStep];
                      errOffset: var int; errMsg: var string): bool =
  ## `parse_path`: a path starting with `@` must be exactly one of the
  ## known keywords.
  result = false
  if a < b and s[a] == '@':
    let text = sliceOf(s, a, b)
    var known = false
    for k in 0 ..< knownKeywords.len:
      if knownKeywords[k] == text:
        known = true
    if not known:
      errOffset = a
      errMsg = "Invalid keyword name '" & text & "'"
      return
    steps = newSeq[PathStep]()
    steps.add(PathStep(isIndex: false, name: text, index: 0, srcOffset: a))
    result = true
    return
  result = parsePathSteps(s, a, b, steps)

# ---------------------------------------------------------------------------
# Compiler (port of compiler.rs, building an AST instead of bytecode)
# ---------------------------------------------------------------------------

type
  FrameKind = enum
    frRoot      ## the top level
    frIf        ## an open `{{ if }}` (then- or else-part)
    frFor       ## an open `{{ for }}`
    frWith      ## an open `{{ with }}`

  Frame = object
    ## One open block during compilation. `nodes` collects the body being
    ## parsed; for an `if`, the then-part moves to `savedNodes` when the
    ## `else` tag arrives.
    frKind: FrameKind
    discOffset: int   ## offset of the opening tag's discriminant (errors)
    condPath: seq[PathStep]
    negated: bool
    loopName: string
    loopPath: seq[PathStep]
    withName: string
    withPath: seq[PathStep]
    inElse: bool
    nodes: seq[TemplateNode]
    savedNodes: seq[TemplateNode]

  Compiler = object
    s: string
    i: int
    frames: seq[Frame]
    trimNext: bool
    failed: bool
    errMsg: string
    errOffset: int
    tagA: int   ## last consumed tag's range [tagA, tagB)
    tagB: int

proc fail(self: var Compiler; offset: int; msg: string) =
  if not self.failed:
    self.failed = true
    self.errMsg = msg
    self.errOffset = offset

proc parsePathInto(self: var Compiler; a, b: int;
                   steps: var seq[PathStep]): bool =
  var errOffset = 0
  var errMsg = ""
  if parsePathChecked(self.s, a, b, steps, errOffset, errMsg):
    return true
  self.fail(errOffset, errMsg)
  result = false

proc addNode(self: var Compiler; node: TemplateNode) =
  let f = self.frames.len - 1
  self.frames[f].nodes.add(node)

proc trimLastWhitespace(self: var Compiler) =
  ## Right-trim the last text of the innermost frame (the crate's
  ## `trim_last_whitespace`; only literal text is trimmed).
  let f = self.frames.len - 1
  if f >= 0 and self.frames[f].nodes.len > 0 and
      self.frames[f].nodes[self.frames[f].nodes.len - 1].kind == ndText:
    var t = self.frames[f].nodes[self.frames[f].nodes.len - 1].text
    while t.len > 0 and isWs(t[t.len - 1]):
      t = t.substr(0, t.len - 2) & ""
    self.frames[f].nodes[self.frames[f].nodes.len - 1] = textNode(t)

proc consumeText(self: var Compiler; escaped: bool): string =
  ## `consume_text`: text up to the next `{` (skipping one character
  ## when `escaped`).
  let searchFrom = if escaped: self.i + 1 else: self.i
  var position = -1
  var k = searchFrom
  while k < self.s.len:
    if self.s[k] == '{':
      position = k
      break
    inc k
  if position < 0:
    position = self.s.len
  result = sliceOf(self.s, self.i, position)
  self.i = position

proc consumeTag(self: var Compiler; close: string): bool =
  ## `consume_tag`: the tag must close within the current line; the start
  ## token is assumed to be as long as the close token. On success the
  ## tag's range is [self.tagA, self.tagB) and `self.i` advances past it.
  result = false
  if self.i >= self.s.len:
    self.fail(self.i, "Expected a closing '" & close &
        "' but found end-of-text instead.")
    return false
  var lineEnd = self.i
  while lineEnd < self.s.len and self.s[lineEnd] != '\n':
    inc lineEnd
  let pos = findIn(self.s, self.i + close.len, lineEnd, close)
  if pos < 0:
    self.fail(self.i, "Expected a closing '" & close &
        "' but found end-of-line instead.")
    return false
  self.tagA = self.i
  self.tagB = pos + close.len
  self.i = self.tagB
  result = true

proc compileValue(self: var Compiler) =
  ## `consume_value`: `{ path | formatter }` with `-` trimming.
  if not self.consumeTag("}"):
    return
  var r = trimRange(self.s, self.tagA + 1, self.tagB - 1)
  var a = r.a
  var b = r.b
  if a < b and self.s[a] == '-':
    r = trimRange(self.s, a + 1, b)
    a = r.a
    b = r.b
    self.trimLastWhitespace()
  if a < b and self.s[b - 1] == '-':
    r = trimRange(self.s, a, b - 1)
    a = r.a
    b = r.b
    self.trimNext = true
  var fmtName = ""
  var fmtOffset = a
  var pathHi = b
  let bar = findIn(self.s, a, b, "|")
  if bar >= 0:
    var r2 = trimRange(self.s, a, bar)
    a = r2.a
    pathHi = r2.b
    var r3 = trimRange(self.s, bar + 1, b)
    fmtName = sliceOf(self.s, r3.a, r3.b)
    fmtOffset = r3.a
  var steps = newSeq[PathStep]()
  if not self.parsePathInto(a, pathHi, steps):
    return
  self.addNode(valueNode(steps, fmtName, fmtOffset))

proc compileComment(self: var Compiler) =
  ## `{# comment #}` with `-` trimming.
  if not self.consumeTag("#}"):
    return
  var r = trimRange(self.s, self.tagA + 2, self.tagB - 2)
  if r.a < r.b and self.s[r.a] == '-':
    self.trimLastWhitespace()
    r = trimRange(self.s, r.a + 1, r.b)
  if r.a < r.b and self.s[r.b - 1] == '-':
    self.trimNext = true
    r = trimRange(self.s, r.a, r.b - 1)
  # the comment content itself is dropped

proc compileBlock(self: var Compiler) =
  ## `{{ discriminant rest }}` — if/else/endif/with/endwith/for/endfor/call.
  if not self.consumeTag("}}"):
    return
  var r = trimRange(self.s, self.tagA + 2, self.tagB - 2)
  var a = r.a
  var b = r.b
  if a < b and self.s[a] == '-':
    r = trimRange(self.s, a + 1, b)
    a = r.a
    b = r.b
    self.trimLastWhitespace()
  if a < b and self.s[b - 1] == '-':
    r = trimRange(self.s, a, b - 1)
    a = r.a
    b = r.b
    self.trimNext = true
  # discriminant = first whitespace-delimited word
  var discB = a
  while discB < b and not isWs(self.s[discB]):
    inc discB
  let disc = sliceOf(self.s, a, discB)
  let discOff = a
  var restR = trimRange(self.s, discB, b)
  let restA = restR.a
  let restB = restR.b
  if disc == "if":
    var negated = false
    var pathA = restA
    if restA + 3 <= restB and findIn(self.s, restA, restA + 3, "not") == restA:
      # the crate treats any "not..." prefix as negation (so "if nothing"
      # negates and uses "hing" as the path)
      negated = true
      pathA = restA + 4
    var steps = newSeq[PathStep]()
    if not self.parsePathInto(pathA, restB, steps):
      return
    self.frames.add(Frame(frKind: frIf, discOffset: discOff,
        condPath: steps, negated: negated, nodes: newSeq[TemplateNode]()))
  elif disc == "else":
    if restA != restB:
      self.fail(restA, "Unexpected text '" & sliceOf(self.s, restA, restB) & "'")
      return
    if self.frames.len < 2 or self.frames[self.frames.len - 1].frKind != frIf or
        self.frames[self.frames.len - 1].inElse:
      self.fail(discOff, "Found a closing endif or else which doesn't " &
          "match with a preceding if.")
      return
    let f = self.frames.len - 1
    self.frames[f].savedNodes = self.frames[f].nodes
    self.frames[f].nodes = newSeq[TemplateNode]()
    self.frames[f].inElse = true
  elif disc == "endif":
    if restA != restB:
      self.fail(restA, "Unexpected text '" & sliceOf(self.s, restA, restB) & "'")
      return
    if self.frames.len < 2 or self.frames[self.frames.len - 1].frKind != frIf:
      self.fail(discOff, "Found a closing endif or else which doesn't " &
          "match with a preceding if.")
      return
    let f = self.frames.len - 1
    var frame = self.frames[f]
    self.frames.setLen(f)
    if frame.inElse:
      self.addNode(ifNode(frame.condPath, frame.negated, frame.savedNodes,
          frame.nodes))
    else:
      self.addNode(ifNode(frame.condPath, frame.negated, frame.nodes,
          newSeq[TemplateNode]()))
  elif disc == "with":
    let asPos = findIn(self.s, restA, restB, " as ")
    if asPos < 0:
      self.fail(restA, "Expected 'as <path>' in with block, but found \"" &
          sliceOf(self.s, restA, restB) & "\" instead")
      return
    var r2 = trimRange(self.s, restA, asPos)
    var steps = newSeq[PathStep]()
    if not self.parsePathInto(r2.a, r2.b, steps):
      return
    var r3 = trimRange(self.s, asPos + 4, restB)
    let nm = sliceOf(self.s, r3.a, r3.b)
    self.frames.add(Frame(frKind: frWith, discOffset: discOff,
        withName: nm, withPath: steps, nodes: newSeq[TemplateNode]()))
  elif disc == "endwith":
    if restA != restB:
      self.fail(restA, "Unexpected text '" & sliceOf(self.s, restA, restB) & "'")
      return
    if self.frames.len < 2 or self.frames[self.frames.len - 1].frKind != frWith:
      self.fail(discOff, "Found a closing endwith that doesn't match with " &
          "a preceding with.")
      return
    let f = self.frames.len - 1
    var frame = self.frames[f]
    self.frames.setLen(f)
    self.addNode(withNode(frame.withName, frame.withPath, frame.nodes))
  elif disc == "for":
    let inPos = findIn(self.s, restA, restB, " in ")
    if inPos < 0:
      self.fail(restA, "Unable to parse for block text '" &
          sliceOf(self.s, restA, restB) & "'")
      return
    var r2 = trimRange(self.s, restA, inPos)
    let nm = sliceOf(self.s, r2.a, r2.b)
    var r3 = trimRange(self.s, inPos + 4, restB)
    var steps = newSeq[PathStep]()
    if not self.parsePathInto(r3.a, r3.b, steps):
      return
    self.frames.add(Frame(frKind: frFor, discOffset: discOff, loopName: nm,
        loopPath: steps, nodes: newSeq[TemplateNode]()))
  elif disc == "endfor":
    if restA != restB:
      self.fail(restA, "Unexpected text '" & sliceOf(self.s, restA, restB) & "'")
      return
    if self.frames.len < 2 or self.frames[self.frames.len - 1].frKind != frFor:
      self.fail(discOff, "Found a closing endfor which doesn't match with " &
          "a preceding for.")
      return
    let f = self.frames.len - 1
    var frame = self.frames[f]
    self.frames.setLen(f)
    self.addNode(forNode(frame.loopName, frame.loopPath, frame.nodes))
  elif disc == "call":
    let withPos = findIn(self.s, restA, restB, " with ")
    if withPos < 0:
      self.fail(restA, "Unable to parse call block text '" &
          sliceOf(self.s, restA, restB) & "'")
      return
    var r2 = trimRange(self.s, restA, withPos)
    let nm = sliceOf(self.s, r2.a, r2.b)
    var r3 = trimRange(self.s, withPos + 6, restB)
    var steps = newSeq[PathStep]()
    if not self.parsePathInto(r3.a, r3.b, steps):
      return
    self.addNode(callNode(nm, r2.a, steps))
  else:
    self.fail(discOff, "Unknown block type '" & disc & "'")

proc compileTemplate*(tpl: string; t: var CompiledTemplate;
                      err: var TtError): bool =
  ## Compile a template (the crate's `Template::compile`). False sets
  ## `err` with the parse failure's message, line and column.
  result = false
  t = CompiledTemplate(source: tpl, nodes: newSeq[TemplateNode]())
  err = noError()
  var self = Compiler(s: tpl, i: 0,
      frames: @[Frame(frKind: frRoot, nodes: newSeq[TemplateNode]())],
      trimNext: false, failed: false, errMsg: "", errOffset: 0, tagA: 0,
      tagB: 0)
  while self.i < self.s.len and not self.failed:
    let c = self.s[self.i]
    if startsWithAt(self.s, self.i, "{#"):
      self.trimNext = false
      self.compileComment()
    elif startsWithAt(self.s, self.i, "{{"):
      self.trimNext = false
      self.compileBlock()
    elif c == '{':
      self.trimNext = false
      self.compileValue()
    else:
      # literal text with `\{` escape handling (the crate's loop)
      var escaped = false
      while true:
        var text = self.consumeText(escaped)
        if self.trimNext:
          var k = 0
          while k < text.len and isWs(text[k]):
            inc k
          text = text.substr(k) & ""
          self.trimNext = false
        escaped = text.len > 0 and text[text.len - 1] == '\\'
        if escaped:
          text = text.substr(0, text.len - 2) & ""
        self.addNode(textNode(text))
        if not escaped:
          break
        if escaped and self.i >= self.s.len:
          self.fail(self.i - 1,
              "Found an escape that doesn't escape any character.")
          break
  if not self.failed and self.frames.len != 1:
    let f = self.frames.len - 1
    self.fail(self.frames[f].discOffset,
        "Expected block-closing tag, but reached the end of input.")
  if self.failed:
    let lc = offsetToLineCol(tpl, self.errOffset)
    err = TtError(kind: errParse, msg: self.errMsg, line: lc.line, col: lc.col)
    return false
  t.nodes = self.frames[0].nodes
  result = true

# ---------------------------------------------------------------------------
# Rendering (port of template.rs as an AST walker)
# ---------------------------------------------------------------------------

type
  RFrameKind = enum
    rfObject   ## root (or called-template) context: shadows everything
    rfNamed    ## `with` frames: shadow one name
    rfIter     ## current iteration: shadows one name plus @index/@first/@last

  RFrame = object
    kind: RFrameKind
    name: string
    value: ContextValue
    iterIndex: int
    iterLen: int

  Renderer = object
    src: string
    output: string
    frames: seq[RFrame]
    failed: bool
    err: TtError
    lookupValue: ContextValue

proc rfail(ren: var Renderer; kind: TtErrKind; offset: int; msg: string) =
  if not ren.failed:
    ren.failed = true
    let lc = offsetToLineCol(ren.src, offset)
    ren.err = TtError(kind: kind, msg: msg, line: lc.line, col: lc.col)

func availableAt(v: ContextValue): string =
  ## The crate's "available values" hint for object lookup errors.
  result = ""
  if v.kind == ctxObj:
    result = " Available values at this level are "
    for i in 0 ..< v.pairs.len:
      if i > 0:
        result.add ", "
      result.add '\''
      result.add(v.pairs[i].name)
      result.add '\''

proc lookupIn(ren: var Renderer; steps: seq[PathStep]; fromStep: int;
              obj: ContextValue): bool =
  ## `lookup_in` resolving steps from `fromStep` down in `obj`; on the
  ## first miss, sets the crate's lookup error located at that step.
  ## The resolved value lands in `ren.lookupValue`.
  result = true
  var current = obj
  var si = fromStep
  while si < steps.len:
    let step = steps[si]
    if step.isIndex:
      if current.kind == ctxArr and step.index < current.arr.len:
        current = current.arr[step.index]
        inc si
        continue
      # fall back to a key lookup with the digit text
    if current.kind == ctxObj:
      var found = false
      for p in 0 ..< current.pairs.len:
        if current.pairs[p].name == step.name:
          current = current.pairs[p].value
          found = true
          break
      if found:
        inc si
        continue
      rfail(ren, errRender, step.srcOffset, "Failed to find value '" &
          step.name & "' from path '" & pathToStr(steps) & "'." &
          availableAt(current))
      return false
    else:
      rfail(ren, errRender, step.srcOffset, "Failed to find value '" &
          step.name & "' from path '" & pathToStr(steps) & "'.")
      return false
  ren.lookupValue = current

proc lookup(ren: var Renderer; steps: seq[PathStep]): bool =
  ## `RenderContext::lookup`: scan the context stack top-down; an object
  ## frame shadows everything, named/iteration frames shadow one name.
  var f = ren.frames.len - 1
  while f >= 0:
    let frame = ren.frames[f]
    case frame.kind
    of rfObject:
      return lookupIn(ren, steps, 0, frame.value)
    of rfNamed, rfIter:
      if steps.len > 0 and frame.name == steps[0].name:
        return lookupIn(ren, steps, 1, frame.value)
    dec f
  rfail(ren, errRender, 0, "Empty context stack.")
  false

proc lookupRoot(ren: var Renderer): bool =
  ## `lookup_root`: the bottom frame.
  if ren.frames.len > 0 and ren.frames[0].kind == rfObject:
    ren.lookupValue = ren.frames[0].value
    result = true
  else:
    rfail(ren, errRender, 0, "Empty context stack.")
    result = false

proc lookupIndex(ren: var Renderer): tuple[ok: bool; index, length: int] =
  ## `lookup_index`: the innermost iteration frame.
  var f = ren.frames.len - 1
  while f >= 0:
    if ren.frames[f].kind == rfIter:
      return (ok: true, index: ren.frames[f].iterIndex,
          length: ren.frames[f].iterLen)
    dec f
  rfail(ren, errRender, 0, "Used @index outside of a foreach block.")
  result = (ok: false, index: 0, length: 0)

proc isTruthy(v: ContextValue): bool =
  ## `value_is_truthy`.
  case v.kind
  of ctxNull:
    result = false
  of ctxBool:
    result = v.bval
  of ctxNum:
    result = v.num != 0
  of ctxStr:
    result = v.str.len > 0
  of ctxArr:
    result = v.arr.len > 0
  of ctxObj:
    result = true

proc truthyAt(ren: var Renderer; steps: seq[PathStep]): bool =
  ## Truthiness for a branch condition, with the @-keyword cases.
  if steps.len == 0 or steps[0].isIndex or
      steps[0].name.len == 0 or steps[0].name[0] != '@':
    if lookup(ren, steps):
      return isTruthy(ren.lookupValue)
    return false
  let first = steps[0].name
  if first == "@index":
    let r = lookupIndex(ren)
    return r.ok and r.index != 0
  if first == "@first":
    let r = lookupIndex(ren)
    return r.ok and r.index == 0
  if first == "@last":
    let r = lookupIndex(ren)
    return r.ok and r.index == r.length - 1
  if first == "@root":
    if lookupRoot(ren):
      return isTruthy(ren.lookupValue)
    return false
  rfail(ren, errRender, steps[0].srcOffset, "Unknown keyword '" & first & "'")
  false

proc renderValue(ren: var Renderer; node: TemplateNode): bool =
  ## A Value node: @-keyword handling plus (formatted) output.
  if node.formatter.len == 0:
    if node.path.len > 0 and not node.path[0].isIndex and
        node.path[0].name.len > 0 and node.path[0].name[0] == '@':
      let first = node.path[0].name
      if first == "@index":
        let r = lookupIndex(ren)
        if not r.ok:
          return false
        ren.output.add $r.index
        return true
      if first == "@first":
        let r = lookupIndex(ren)
        if not r.ok:
          return false
        if r.index == 0:
          ren.output.add "true"
        else:
          ren.output.add "false"
        return true
      if first == "@last":
        let r = lookupIndex(ren)
        if not r.ok:
          return false
        if r.index == r.length - 1:
          ren.output.add "true"
        else:
          ren.output.add "false"
        return true
      if first == "@root":
        if not lookupRoot(ren):
          return false
        if not formatValue(ren.lookupValue, ren.output):
          rfail(ren, errRender, node.path[0].srcOffset,
              "Expected a printable value but found array or object.")
          return false
        return true
      rfail(ren, errRender, node.path[0].srcOffset,
          "Unknown keyword '" & first & "'")
      return false
    if not lookup(ren, node.path):
      return false
    if not formatValue(ren.lookupValue, ren.output):
      rfail(ren, errRender, node.path[node.path.len - 1].srcOffset,
          "Expected a printable value but found array or object.")
      return false
    return true
  # formatted value: the @-keywords are not supported (as in the crate)
  if not lookup(ren, node.path):
    return false
  if node.formatter == "unescaped":
    if not formatValueUnescaped(ren.lookupValue, ren.output):
      rfail(ren, errRender, node.formatterOffset,
          "Expected a printable value but found array or object.")
      return false
    return true
  rfail(ren, errRender, node.formatterOffset, "Tried to call an unknown " &
      "formatter '" & node.formatter & "'")
  false

proc lookupLoopPath(ren: var Renderer; steps: seq[PathStep]): bool =
  ## Loop-path lookup with the `@root` special case.
  if steps.len > 0 and not steps[0].isIndex and steps[0].name == "@root":
    return lookupRoot(ren)
  result = lookup(ren, steps)

func findMacro(macros: seq[(string, CompiledTemplate)]; name: string): int =
  result = -1
  for i in 0 ..< macros.len:
    if macros[i][0] == name:
      return i

proc renderNodes(ren: var Renderer; nodes: seq[TemplateNode];
                 macros: seq[(string, CompiledTemplate)]): bool =
  ## Render a node list (the crate's bytecode interpreter, one AST node
  ## per instruction group).
  result = true
  for i in 0 ..< nodes.len:
    if ren.failed:
      return false
    let node = nodes[i]
    case node.kind
    of ndText:
      ren.output.add(node.text)
    of ndValue:
      if not renderValue(ren, node):
        return false
    of ndIf:
      var truthy = truthyAt(ren, node.condPath)
      if ren.failed:
        return false
      if node.negated:
        truthy = not truthy
      if truthy:
        if not renderNodes(ren, node.thenBody, macros):
          return false
      else:
        if not renderNodes(ren, node.elseBody, macros):
          return false
    of ndFor:
      if node.loopPath.len == 0:
        rfail(ren, errRender, 0, "Empty loop path.")
        return false
      if not node.loopPath[0].isIndex and
          node.loopPath[0].name.len > 0 and
          node.loopPath[0].name[0] == '@' and
          node.loopPath[0].name != "@root":
        rfail(ren, errRender, node.loopPath[0].srcOffset,
            "Expected an array for path '" & pathToStr(node.loopPath) &
            "' but found a non-iterable value.")
        return false
      if not lookupLoopPath(ren, node.loopPath):
        return false
      if ren.lookupValue.kind != ctxArr:
        rfail(ren, errRender,
            node.loopPath[node.loopPath.len - 1].srcOffset,
            "Expected an array for path '" & pathToStr(node.loopPath) &
            "' but found a non-iterable value.")
        return false
      let arr = ren.lookupValue.arr
      for k in 0 ..< arr.len:
        ren.frames.add(RFrame(kind: rfIter, name: node.loopName,
            value: arr[k], iterIndex: k, iterLen: arr.len))
        let ok2 = renderNodes(ren, node.forBody, macros)
        ren.frames.setLen(ren.frames.len - 1)
        if not ok2:
          return false
    of ndWith:
      if not lookup(ren, node.withPath):
        return false
      ren.frames.add(RFrame(kind: rfNamed, name: node.withName,
          value: ren.lookupValue, iterIndex: 0, iterLen: 0))
      let ok2 = renderNodes(ren, node.withBody, macros)
      ren.frames.setLen(ren.frames.len - 1)
      if not ok2:
        return false
    of ndCall:
      if not lookup(ren, node.calleePath):
        return false
      let m = findMacro(macros, node.calleeName)
      if m < 0:
        rfail(ren, errRender, node.calleeNameOffset, "Tried to call an " &
            "unknown template '" & node.calleeName & "'")
        return false
      # the called template renders with a fresh context stack
      let saved = ren.frames
      ren.frames = @[RFrame(kind: rfObject, name: "",
          value: ren.lookupValue, iterIndex: 0, iterLen: 0)]
      let ok2 = renderNodes(ren, macros[m][1].nodes, macros)
      ren.frames = saved
      if not ok2:
        return false
  result = not ren.failed

proc renderCompiled*(t: CompiledTemplate; ctx: ContextValue;
                     macros: seq[(string, string)]; outp: var string;
                     err: var TtError): bool =
  ## Render a compiled template with a context (the crate's
  ## `Template::render`). `macros` names extra templates callable
  ## through `{{ call name with path }}` (the crate's registry).
  result = false
  outp = ""
  err = noError()
  var compiledMacros = newSeq[(string, CompiledTemplate)]()
  for i in 0 ..< macros.len:
    var m = CompiledTemplate(source: "", nodes: newSeq[TemplateNode]())
    var merr = noError()
    if not compileTemplate(macros[i][1], m, merr):
      err = merr
      return false
    compiledMacros.add((macros[i][0], m))
  var ren = Renderer(src: t.source, output: "", failed: false,
      err: noError(), lookupValue: cnull(),
      frames: @[RFrame(kind: rfObject, name: "", value: ctx,
          iterIndex: 0, iterLen: 0)])
  if not renderNodes(ren, t.nodes, compiledMacros):
    err = ren.err
    return false
  outp = ren.output
  result = true

proc renderTemplateEx*(tpl: string; ctx: ContextValue;
                       macros: seq[(string, string)]; outp: var string;
                       err: var TtError): bool =
  ## One-shot render with full error reporting: compile, then render.
  result = false
  err = noError()
  var t = CompiledTemplate(source: "", nodes: newSeq[TemplateNode]())
  if not compileTemplate(tpl, t, err):
    return false
  result = renderCompiled(t, ctx, macros, outp, err)

proc renderTemplate*(tpl: string; ctx: seq[(string, ContextValue)]): string =
  ## The one-shot entry point: renders `tpl` with an object context built
  ## from the ordered `ctx` pairs. Returns "" when compiling or
  ## rendering fails (the crate's `Result` collapsed to an empty string;
  ## use `renderTemplateEx` for the error). Values are HTML-escaped by
  ## default; use `{ name | unescaped }` for raw output.
  result = ""
  var outp = ""
  var err = noError()
  var obj = newSeq[ContextPair]()
  for i in 0 ..< ctx.len:
    obj.add(ContextPair(name: ctx[i][0], value: ctx[i][1]))
  if renderTemplateEx(tpl, cobj(obj), newSeq[(string, string)](), outp, err):
    result = outp
