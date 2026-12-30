// State model of the block state that classless divs and attribute lines add to odin/markup
// (docs/migration/emaki-djot-rest.md, sections 5.1, 5.2 and 5.5). markup.qnt covers opaque
// regions and requests. Here the source is a growing list of whole lines and the model gives
// every block of the parsed prefix, its line, and the address that a reference `[h][]` in a
// paragraph after the prefix resolves to.
//
// Lines (token: literal)
//    0 blank "\n"        4 set       "{#k}\n"    8 item div    "  :::\n"
//    1 prose "p\n"       5 heading   "# h\n"     9 quote text  "> p\n"
//    2 div3  ":::\n"     6 item      "- p\n"    10 quote div3  "> :::\n"
//    3 div4  "::::\n"    7 item text "  p\n"
//
// A paragraph goes on over prose, over a colon line that closes nothing and over a set. After a
// heading a line of prose or a second heading would join its text, so the guard keeps them away.
// The differential cases cover that. Kinds are the ordinals of markup.Kind: Heading 0,
// Paragraph 1, Quote 2, List_Item 3. The replay runs production with depth limit 3.
module blocks {
  type Div = { cnt: int, qd: int, fr: int, mk: int }
  type Blk = { k: int, ln: int }
  type M = {
    n: int,
    divs: List[Div],
    item: bool,       // a list item is open, marker column 0, content column 2
    fqd: int,         // quote depth of the item
    lz: int,          // depth available to unmarked prose
    g: int,           // open text: 0 none, 1 paragraph, quote or item, 2 heading
    gqd: int,
    pend: bool,       // a set waits for the block that follows directly
    pqd: int,
    pln: int,
    id: bool,         // the id k waits for a heading
    heads: int,
    last: int,        // -2 no heading, -1 the id k, else the number of the generated id
    failed: bool,
    blocks: List[Blk]
  }

  pure val MAX_LINES: int = 24
  pure val DEPTH: int = 3
  pure val FAR: int = 99

  var m: M
  var op: str
  var a1: int

  pure val EMPTY: M = {
    n: 0, divs: List(), item: false, fqd: 0, lz: 0, g: 0, gqd: 0, pend: false, pqd: 0, pln: 0,
    id: false, heads: 0, last: -2, failed: false, blocks: List()
  }

  // ---- containers ---------------------------------------------------------------------------------

  pure def frames(s: M): int = if (s.item) 1 else 0
  pure def depth(s: M, qd: int): int = frames(s) + qd + s.divs.length()

  pure def stays(s: M, d: Div, qd: int, ind: int): bool =
    d.qd <= qd and d.fr <= frames(s) and (d.qd < qd or ind > d.mk)

  // Divs end from the inside while their quote or item is over. An ended container drops the id.
  pure def settle(s: M, qd: int, ind: int): M = {
    val keep = s.divs.indices().fold(0, (a, i) => if (stays(s, s.divs[i], qd, ind)) i + 1 else a)
    { ...s, divs: s.divs.slice(0, keep), id: s.id and keep == s.divs.length() }
  }

  // A line at or left of the marker ends the item.
  pure def pop_item(s: M, ind: int): M =
    settle(if (s.item and ind <= 0) { ...s, item: false, id: false } else s, s.fqd, ind)

  // Every line that is not blank first settles its quote depth.
  pure def enter(s: M, qd: int): M = {
    val a = if (qd == s.fqd) s
      else settle({ ...s, id: s.id and not(s.item) and qd > s.fqd, item: false, fqd: qd }, qd, FAR)
    val b = if (depth(a, qd) > DEPTH) { ...a, failed: true } else a
    if (b.g != 0 and b.gqd != qd) { ...b, g: 0 } else b
  }

  pure def text_open(s: M, ind: int): bool = s.g == 1 and not(s.item and ind <= 0)

  pure def line_of(s: M, qd: int): int = if (s.pend and s.pqd == qd) s.pln else s.n

  pure def add(s: M, k: int, ln: int, g: int, qd: int): M =
    { ...s, blocks: s.blocks.append({ k: k, ln: ln }), g: g, gqd: qd }

  // ---- lines --------------------------------------------------------------------------------------

  pure def blank(s: M): M = { ...settle({ ...s, pend: false, id: false }, 0, FAR), g: 0, lz: 0 }

  pure def prose(s: M, qd: int, ind: int): M =
    if (s.g != 0) { ...s, pend: false }
    else {
      val t = pop_item(s, ind)
      { ...add(t, if (qd > 0) 2 else 1, line_of(t, qd), 1, qd), pend: false, id: false }
    }

  // The outermost div of the quote depth that is not longer closes. Else text goes on or a div opens.
  pure def colons(s0: M, cnt: int, qd: int, ind: int): M = {
    val s = settle(s0, qd, ind)
    val hits = s.divs.indices().filter(i => s.divs[i].qd == qd and s.divs[i].cnt <= cnt)
    if (hits != Set()) {
      val i = hits.fold(FAR, (a, x) => if (x < a) x else a)
      { ...s, g: 0, pend: false, id: false, item: s.item and s.divs[i].fr == 1, divs: s.divs.slice(0, i) }
    } else if (text_open(s, ind)) prose(s, qd, ind)
    else {
      val mk = if (s.item and ind > 0) 0 else -1
      val t = pop_item({ ...s, g: 0 }, ind)
      if (depth(t, qd) + 1 > DEPTH) { ...t, failed: true }
      else { ...t, pend: false, divs: t.divs.append({ cnt: cnt, qd: qd, fr: frames(t), mk: mk }) }
    }
  }

  pure def attributes(s: M): M =
    if (text_open(s, 0)) prose(s, 0, 0)
    else {
      val t = pop_item({ ...s, g: 0 }, 0)
      { ...t, pln: line_of(t, 0), pend: true, pqd: 0, id: true }
    }

  // Inside a container the block starts at its set. At top level the set belongs to the section.
  pure def heading(s: M): M = {
    val t = pop_item({ ...s, g: 0 }, 0)
    val ln = if (depth(t, 0) > 0) line_of(t, 0) else t.n
    { ...add(t, 0, ln, 2, 0), pend: false, heads: t.heads + 1, last: if (t.id) -1 else t.heads }
  }

  // Column 0 makes a sibling of the open item, or a new item.
  pure def list_item(s: M): M = {
    val t = settle({ ...s, id: false }, 0, 0)
    if (not(t.item) and depth(t, 0) + 1 > DEPTH) { ...t, failed: true }
    else { ...add({ ...t, item: true }, 3, t.n, 1, 0), pend: false }
  }

  pure def line(s: M, t: int): M =
    if (t == 0) blank(s)
    else {
      val qd = if (t >= 9) 1 else if (t == 1 or t == 7) s.lz else 0
      val e = { ...enter(s, qd), lz: qd }
      if (e.failed) e
      else if (t == 1) prose(e, qd, 0)
      else if (t == 2) colons(e, 3, 0, 0)
      else if (t == 3) colons(e, 4, 0, 0)
      else if (t == 4) attributes(e)
      else if (t == 5) heading(e)
      else if (t == 6) list_item(e)
      else if (t == 7) prose(e, qd, 2)
      else if (t == 8) colons(e, 3, 0, 2)
      else if (t == 9) prose(e, 1, 0)
      else colons(e, 3, 1, 0)
    }

  pure def can_step(s: M, t: int): bool = and {
    not(s.failed),
    s.n < MAX_LINES,
    not(s.g == 2 and (t == 1 or t == 5 or t == 7))
  }

  pure def adv(s: M, t: int): M = {
    val r = { ...line(s, t), n: s.n + 1 }
    if (r.failed) { ...EMPTY, n: r.n, failed: true } else r
  }

  // ---- actions ------------------------------------------------------------------------------------

  action init: bool = all { m' = EMPTY, op' = "init", a1' = 0 }
  action app(t: int): bool = all { can_step(m, t), m' = adv(m, t), op' = "append", a1' = t }
  action reset: bool = all { m' = EMPTY, op' = "reset", a1' = 0 }
  action check_that(p: bool): bool = all { p, m' = m, op' = "assert", a1' = 0 }

  action step: bool = {
    nondet t = oneOf(0.to(10))
    any { app(t), app(t), app(t), app(t), app(t), app(t), app(t), app(t), reset }
  }

  // ---- invariants ---------------------------------------------------------------------------------

  // Open fences of one quote depth get shorter inwards, so a bare run closes the first that fits.
  val decreasing = m.divs.indices().forall(i => m.divs.indices().forall(j =>
    or { i >= j, m.divs[i].qd < m.divs[j].qd, and { m.divs[i].qd == m.divs[j].qd, m.divs[i].cnt > m.divs[j].cnt } }))
  val bounded = depth(m, m.fqd) <= DEPTH
  val scoped = m.divs.indices().forall(i => m.divs[i].qd <= m.fqd and m.divs[i].fr <= frames(m))
  val lines_ok = and {
    m.blocks.indices().forall(i => m.blocks[i].ln >= 0 and m.blocks[i].ln < m.n),
    m.blocks.indices().forall(i => i == 0 or m.blocks[i - 1].ln < m.blocks[i].ln)
  }
  val pending_ok = and { m.pend implies m.id, m.pend implies m.g == 0, m.pend implies m.pln < m.n }
  val named = m.last < m.heads and (m.last == -2 iff m.heads == 0)
  val clean = m.failed implies (m.blocks == List() and m.divs == List())
  val safe = and { decreasing, bounded, scoped, lines_ok, pending_ok, named, clean }

  // ---- witnesses: each must be violated by some simulated trace -----------------------------------

  val no_nested = m.divs.length() < 2
  val no_item_div = m.divs.indices().forall(i => m.divs[i].fr == 0)
  val no_quote_div = m.divs.indices().forall(i => m.divs[i].qd == 0)
  val no_moved_line = m.blocks.length() == 0 or m.pend or not(m.g == 1 and op == "append" and a1 == 1) or
    m.blocks[m.blocks.length() - 1].ln >= m.n - 1
  val no_failure = not(m.failed)
  val no_explicit = m.last != -1

  // ---- directed ------------------------------------------------------------------------------------

  // the longer outer div closes both, the shorter inner one alone first
  run nestedCloseTest = {
    init.then(app(3)).then(app(2)).then(app(1)).then(app(2))
      .then(check_that(m.divs.length() == 1 and m.g == 0))
      .then(app(2)).then(app(3))
      .then(check_that(m.divs == List() and m.blocks == List({ k: 1, ln: 2 })))
  }

  // a colon line after text that closes nothing stays text
  run openTextTest = {
    init.then(app(1)).then(app(2)).then(app(1))
      .then(check_that(m.divs == List() and m.blocks == List({ k: 1, ln: 0 })))
      .then(app(0)).then(app(2)).then(app(1))
      .then(check_that(m.divs.length() == 1 and m.blocks == List({ k: 1, ln: 0 }, { k: 1, ln: 5 })))
  }

  // a shorter run is a new div inside a longer one, and the end of the item ends it
  run itemScopeTest = {
    init.then(app(6)).then(app(0)).then(app(8)).then(app(7))
      .then(check_that(m.divs == List({ cnt: 3, qd: 0, fr: 1, mk: 0 })))
      .then(app(0)).then(app(1))
      .then(check_that(m.divs == List() and not(m.item)))
  }

  // unmarked prose continues the quote and keeps its div open
  run quoteScopeTest = {
    init.then(app(2)).then(app(10)).then(app(9))
      .then(check_that(m.divs.length() == 2 and m.blocks == List({ k: 2, ln: 2 })))
      .then(app(1))
      .then(check_that(m.divs.length() == 2 and m.blocks == List({ k: 2, ln: 2 })))
  }

  // the id passes into a div and to its heading, a blank line drops it
  run idTest = {
    init.then(app(4)).then(app(2)).then(app(5))
      .then(check_that(m.last == -1 and m.blocks == List({ k: 0, ln: 2 })))
      .then(app(4)).then(app(0)).then(app(5))
      .then(check_that(m.last == 1 and m.blocks == List({ k: 0, ln: 2 }, { k: 0, ln: 5 })))
  }

  // a paragraph starts at its set, a heading only inside a container
  run setLineTest = {
    init.then(app(4)).then(app(4)).then(app(1)).then(app(0)).then(app(4)).then(app(5))
      .then(check_that(m.blocks == List({ k: 1, ln: 0 }, { k: 0, ln: 5 })))
      .then(reset).then(app(2)).then(app(4)).then(app(5))
      .then(check_that(m.blocks == List({ k: 0, ln: 1 })))
  }

  // a quote and one more div exceed depth three
  run depthTest = {
    init.then(app(3)).then(app(2)).then(app(9)).then(check_that(not(m.failed)))
      .then(app(10)).then(check_that(not(m.failed) and m.divs.length() == 2))
      .then(app(0)).then(app(10))
      .then(check_that(m.failed and m.blocks == List()))
      .then(reset).then(check_that(m == EMPTY))
  }
}
