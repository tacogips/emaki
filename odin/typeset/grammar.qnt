// Scanner and list group transitions of standalone documents (document-grammar.md). It restates
// doc_step and group_step of document.odin. tests/grammar replays every state against them.
// This model is independent of the publication machine in typeset.qnt.
//
// Contexts  0 text  1 url  2 line_comment  3 block_comment
// Tokens    0 reject or none  1 text  2 space  3 newline  4 trivia  5 escape  6 double  7 single
//           8 em_dash  9 en_dash  10 star  11 underscore  12 math
// Classes   0 blank  1 comment  2 prose  3 block  4 bullet  5 auto  6 numbered  7 bare
// Kinds     0 none  1 bullet  2 enum
// For a line operation tok records the ordinal of the item.
//
// Operations  init scan line base reset. The inputs are recorded in glex, gcls, gind and gnum.
//
// Quint strings have no escape sequences. Scan inputs that need them are closed symbols which the
// replay converts to exact bytes.
//   sym_lf             0A
//   sym_crlf           0D 0A
//   sym_cr             0D
//   sym_double_quote   22
//   sym_escaped_quote  5C 22
//   sym_escaped_slash  5C 2F
module grammar {
  type G = {
    ctx: int,
    cursor: int,
    depth: int,
    base: int,
    kind: int,
    ord: int,
    blank: bool,
    tok: int,
    dead: bool
  }

  pure val MAX_NEST: int = 64
  pure val MAX_ORDINAL: int = 4096

  pure val EMPTY: G = {
    ctx: 0, cursor: 0, depth: 0, base: 0, kind: 0, ord: 0, blank: false, tok: 0, dead: false
  }

  var g: G
  var gop: str
  var glex: str
  var gcls: int
  var gind: bool
  var gnum: int

  pure def spanOf(x: str): int =
    if (x == "https://") 8
    else if (x == "http://") 7
    else if (or { x == "---", x == "$x$" }) 3
    else if (or { x == "/*", x == "*/", x == "//", x == "--", x == "sym_crlf",
                  x == "sym_escaped_quote", x == "sym_escaped_slash" }) 2
    else 1

  pure def refuse(s: G): G = { ...s, dead: true, tok: 0 }

  pure def eat(s: G, t: int, n: int): G = { ...s, tok: t, cursor: s.cursor + n }

  pure def scanned(s: G, x: str): G = {
    val n = spanOf(x)
    if (x == "sym_cr") refuse(s)
    else if (or { x == "sym_lf", x == "sym_crlf" })
      (if (s.ctx == 3) eat(s, 4, n) else eat({ ...s, ctx: 0 }, 3, n))
    else if (s.ctx == 2) eat(s, 4, n)
    else if (s.ctx == 3)
      (if (x == "/*")
        (if (s.depth + s.base >= MAX_NEST) refuse(s) else eat({ ...s, depth: s.depth + 1 }, 4, n))
      else if (x == "*/")
        eat({ ...s, depth: s.depth - 1, ctx: if (s.depth == 1) 0 else 3 }, 4, n)
      else eat(s, 4, n))
    else if (x == " ") eat({ ...s, ctx: 0 }, 2, n)
    else if (or { x == "sym_escaped_quote", x == "sym_escaped_slash" }) eat(s, 5, n)
    else if (x == "#") refuse(s)
    else if (x == "$x$") eat(s, 12, n)
    else if (x == "sym_double_quote") eat(s, 6, n)
    else if (s.ctx == 1) eat(s, if (x == "'") 7 else 1, n)
    else if (x == "/*")
      (if (s.base >= MAX_NEST) refuse(s) else eat({ ...s, ctx: 3, depth: 1 }, 4, n))
    else if (x == "//") eat({ ...s, ctx: 2 }, 4, n)
    else if (x == "*/") refuse(s)
    else if (or { x == "http://", x == "https://" }) eat({ ...s, ctx: 1 }, 1, n)
    else if (x == "---") eat(s, 8, n)
    else if (x == "--") eat(s, 9, n)
    else if (x == "'") eat(s, 7, n)
    else if (x == "*") eat(s, 10, n)
    else if (x == "_") eat(s, 11, n)
    else eat(s, 1, n)
  }

  pure def cleared(s: G): G = { ...s, kind: 0, ord: 0, blank: false, tok: 0 }

  pure def grouped(s: G, c: int, ind: bool, num: int): G =
    if (c == 0) { ...s, blank: s.kind != 0, tok: 0 }
    else if (c == 1) { ...s, tok: 0 }
    else if (c == 2)
      (if (and { s.kind != 0, or { ind, not(s.blank) } }) refuse(s) else cleared(s))
    else if (c == 3)
      (if (and { s.kind != 0, ind }) refuse(s) else cleared(s))
    else if (c == 4)
      (if (ind) refuse(s) else { ...s, kind: 1, ord: 0, blank: false, tok: 0 })
    else if (or { c == 5, c == 6 }) {
      val prev = if (s.kind == 2) s.ord else 0
      val value = if (c == 5) prev + 1 else num
      if (or { ind, value < 1, value > MAX_ORDINAL }) refuse(s)
      else { ...s, kind: 2, ord: value, blank: false, tok: value }
    }
    else refuse(s)

  action init: bool = all {
    g' = EMPTY, gop' = "init", glex' = "", gcls' = 0, gind' = false, gnum' = 0
  }

  action scanStep(x: str): bool = all {
    not(g.dead),
    g' = scanned(g, x), gop' = "scan", glex' = x, gcls' = 0, gind' = false, gnum' = 0
  }

  action lineStep(c: int, ind: bool, num: int): bool = all {
    not(g.dead),
    g' = grouped(g, c, ind, num), gop' = "line", glex' = "", gcls' = c, gind' = ind, gnum' = num
  }

  // The inline nesting already in force when a comment opens.
  action baseStep(b: int): bool = all {
    not(g.dead),
    g.ctx <= 1,
    g' = { ...g, base: b, tok: 0 }, gop' = "base", glex' = "", gcls' = 0, gind' = false, gnum' = b
  }

  action resetStep: bool = all {
    g.dead,
    g' = EMPTY, gop' = "reset", glex' = "", gcls' = 0, gind' = false, gnum' = 0
  }

  action anyScan: bool = {
    nondet x = Set(
      "a", " ", "sym_lf", "sym_crlf", "sym_cr", "/*", "*/", "//", "http://", "https://", "sym_double_quote",
      "'", "--", "---", "-", "#", "sym_escaped_quote", "sym_escaped_slash", "*", "_", "$x$"
    ).oneOf()
    scanStep(x)
  }

  action anyLine: bool = {
    nondet c = Set(0, 1, 2, 3, 4, 5, 6, 7).oneOf()
    nondet ind = Set(true, false).oneOf()
    nondet num = Set(0, 1, 4095, 4096, 4097).oneOf()
    lineStep(c, ind, num)
  }

  action anyBase: bool = {
    nondet b = Set(0, 63, 64).oneOf()
    baseStep(b)
  }

  action step: bool = any { anyScan, anyLine, anyBase, resetStep }

  // ---- invariants ---------------------------------------------------------------------------------

  val nesting: bool = and {
    g.depth >= 0,
    g.depth + g.base <= MAX_NEST,
    (g.ctx == 3) == (g.depth > 0)
  }

  val numbering: bool = and {
    g.kind >= 0, g.kind <= 2,
    g.ord >= 0, g.ord <= MAX_ORDINAL,
    (g.kind == 2) == (g.ord > 0)
  }

  val safe: bool = and { nesting, numbering, g.cursor >= 0 }

  // ---- reachability witnesses (each is expected to be violated) -----------------------------------

  val no_reject: bool = not(g.dead)
  val no_comment: bool = g.ctx != 3
  val no_nested: bool = g.depth < 2
  val no_url: bool = g.ctx != 1
  val no_successor: bool = g.ord < 2

  // ---- directed runs ------------------------------------------------------------------------------

  run depthGuardTest = init
    .then(baseStep(63))
    .then(scanStep("/*"))
    .expect(and { g.depth == 1, not(g.dead), safe })
    .then(scanStep("/*"))
    .expect(and { g.dead, g.depth == 1, safe })

  run fullDepthTest = init
    .then(baseStep(64))
    .then(scanStep("/*"))
    .expect(and { g.dead, g.depth == 0, safe })

  run nestedCommentTest = init
    .then(scanStep("/*"))
    .then(scanStep("/*"))
    .then(scanStep("//"))
    .then(scanStep("sym_double_quote"))
    .then(scanStep("*/"))
    .expect(and { g.ctx == 3, g.depth == 1, safe })
    .then(scanStep("*/"))
    .then(scanStep("a"))
    .expect(and { g.ctx == 0, g.depth == 0, g.tok == 1, safe })

  run dashPriorityTest = init
    .then(scanStep("---"))
    .expect(g.tok == 8)
    .then(scanStep("--"))
    .expect(g.tok == 9)
    .then(scanStep("-"))
    .expect(and { g.tok == 1, g.cursor == 6, safe })

  run urlShieldTest = init
    .then(scanStep("https://"))
    .then(scanStep("//"))
    .expect(and { g.ctx == 1, g.tok == 1, safe })
    .then(scanStep("--"))
    .then(scanStep("/*"))
    .then(scanStep("'"))
    .expect(and { g.ctx == 1, g.tok == 7, g.depth == 0 })
    .then(scanStep(" "))
    .then(scanStep("//"))
    .then(scanStep("sym_double_quote"))
    .expect(and { g.ctx == 2, g.tok == 4 })
    .then(scanStep("sym_lf"))
    .expect(and { g.ctx == 0, g.tok == 3, safe })
    .then(scanStep("http://"))
    .expect(g.ctx == 1)

  run strayCloseTest = init
    .then(scanStep("*/"))
    .expect(and { g.dead, g.cursor == 0 })
    .then(resetStep)
    .expect(g == EMPTY)

  run escapeTest = init
    .then(scanStep("sym_escaped_slash"))
    .then(scanStep("sym_escaped_quote"))
    .expect(and { g.tok == 5, g.cursor == 4, safe })

  run crlfCommentTest = init
    .then(scanStep("/*"))
    .then(scanStep("sym_crlf"))
    .expect(and { g.ctx == 3, g.tok == 4 })
    .then(scanStep("*/"))
    .then(scanStep("sym_crlf"))
    .expect(and { g.tok == 3, g.cursor == 8, safe })

  run loneReturnTest = init
    .then(scanStep("sym_cr"))
    .expect(g.dead)

  run punctuationTest = init
    .then(scanStep("sym_double_quote"))
    .then(scanStep("'"))
    .then(scanStep("*"))
    .then(scanStep("_"))
    .then(scanStep("$x$"))
    .expect(and { g.tok == 12, g.cursor == 7 })
    .then(scanStep(" "))
    .expect(g.tok == 2)

  run hashTest = init
    .then(scanStep("#"))
    .expect(g.dead)

  run listNumberingTest = init
    .then(lineStep(6, false, 5))
    .then(lineStep(5, false, 0))
    .expect(and { g.ord == 6, g.kind == 2, safe })
    .then(lineStep(4, false, 0))
    .expect(and { g.kind == 1, g.ord == 0 })
    .then(lineStep(5, false, 0))
    .expect(and { g.ord == 1, safe })

  run continuationTest = init
    .then(lineStep(4, false, 0))
    .then(lineStep(1, false, 0))
    .then(lineStep(2, false, 0))
    .expect(and { g.dead, g.kind == 1 })

  run blankThenProseTest = init
    .then(lineStep(4, false, 0))
    .then(lineStep(0, false, 0))
    .then(lineStep(2, false, 0))
    .expect(and { not(g.dead), g.kind == 0, safe })

  run ordinalCapTest = init
    .then(lineStep(6, false, 4096))
    .then(lineStep(5, false, 0))
    .expect(and { g.dead, g.ord == 4096, safe })

  run bareMarkerTest = init
    .then(lineStep(7, false, 0))
    .expect(g.dead)

  run indentedItemTest = init
    .then(lineStep(4, false, 0))
    .then(lineStep(0, false, 0))
    .then(lineStep(2, true, 0))
    .expect(g.dead)
}
