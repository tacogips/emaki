// State model of odin/markup (design.md "markup.qnt models a finite alphabet of physical line
// fragments"). The source is a growing concatenation of short fixed fragments, each one physical
// line ending in LF. After every append the model gives the complete observable projection of
// parsing the whole prefix: the ordered blocks, the typed requests, the ordered image targets
// and the depth error. An unclosed opaque region is projected as one tentative Code block that
// covers the opener to the end of the prefix; closing it replaces that block.
//
// Fragments (token: literal, bytes)
//    0 blank        "\n"            1
//    1 prose        "p\n"           2
//    2 imgA         "![](a)\n"      7     image, target a
//    3 imgB         "![](b)\n"      7     image, target b
//    4 escImg       "\\![](c)\n"    8     escaped image: a paragraph, no target
//    5 codeImg      "`![](c)`\n"    9     code span: a paragraph, no target
//    6 math         "$`x`\n"        5     inline math request in a paragraph
//    7 textFence    "```text\n"     8     opens an untyped code fence
//    8 typFence     "```typ\n"      7     opens a typed (Typst_Fragment) fence
//    9 typDiv       "::: typ\n"     8     opens a typed div
//   10 div          "::: note\n"    9     opens an untyped div, also a nested div
//   11 fenceClose   "```\n"         4     closes a fence, in a div an inert fence opener
//   12 divClose     ":::\n"         4     closes a div, in a fence a mismatched body line
//
// Modes: 0 outside, 1 inside a fence, 2 inside a div (dep = nesting 1..2), 3 inside an inert
// fence within a div. The replay runs production with depth limit 2: a third nested div opener
// is a Depth_Limit error with no output at all until reset.
//
// Kinds are the production Kind ordinals (Paragraph 1, Code 4, Image 6, Typeset 7), Syntax
// ordinals (Typst_Fragment 1, Latex_Math 4) and Placement ordinals (Inline 0, Block 2). Targets
// are 0 for a.png-like "a" and 1 for "b". The ordinary guard keeps two prose-like lines from
// being adjacent, so a paragraph or an image is always a single line here; joined lines are
// covered by the native LinesAndMerges tests.
module markup {
  type Blk = { k: int, lo: int, ln: int }
  type Req = { syn: int, pl: int, ln: int, alo: int, blo: int, bhi: int }

  type M = {
    n: int,
    off: int,
    mode: int,
    dep: int,
    ty: bool,
    olo: int,
    oln: int,
    obody: int,
    prev: bool,
    failed: bool,
    orph: int,
    blocks: List[Blk],
    reqs: List[Req],
    tg: List[int],
    vis: List[Blk]
  }

  pure val MAX_LINES: int = 40
  pure val DEPTH: int = 2

  var m: M
  var op: str
  var a1: int
  var err: str

  pure def tlen(t: int): int =
    if (t == 0) 1
    else if (t == 1) 2
    else if (t == 2) 7
    else if (t == 3) 7
    else if (t == 4) 8
    else if (t == 5) 9
    else if (t == 6) 5
    else if (t == 7) 8
    else if (t == 8) 7
    else if (t == 9) 8
    else if (t == 10) 9
    else if (t == 11) 4
    else 4

  pure val EMPTY: M = {
    n: 0, off: 0, mode: 0, dep: 0, ty: false, olo: 0, oln: 0, obody: 0, prev: false,
    failed: false, orph: 0, blocks: List(), reqs: List(), tg: List(), vis: List()
  }

  // ---- projection ---------------------------------------------------------------------------------

  pure def project(s: M): M =
    if (s.failed) { ...s, blocks: List(), reqs: List(), tg: List(), vis: List() }
    else if (s.mode == 0) { ...s, vis: s.blocks }
    else { ...s, vis: s.blocks.append({ k: 4, lo: s.olo, ln: s.oln }) }

  // ---- one append ---------------------------------------------------------------------------------

  pure def ordinary(s: M, t: int): bool = s.mode == 0 and t >= 1 and t <= 6

  pure def can_step(s: M, t: int): bool = and {
    not(s.failed),
    s.n < MAX_LINES,
    t >= 0 and t <= 12,
    not(s.prev and ordinary(s, t)),
    // closer-only tokens are enabled only in opaque mode, or for an orphaned div closer
    or { s.mode != 0, t <= 10, and { t == 12, s.orph > 0 } }
  }

  // The region that began at s.olo closes with the line starting at byte s.off.
  pure def close_region(s: M, nxt: int): M = {
    val blk = if (s.ty) { k: 7, lo: s.olo, ln: s.oln } else { k: 4, lo: s.olo, ln: s.oln }
    val rq = if (s.ty) List({ syn: 1, pl: 2, ln: s.oln, alo: s.olo, blo: s.obody, bhi: s.off }) else List()
    { ...s, n: s.n + 1, off: nxt, mode: 0, dep: 0, ty: false, prev: false,
      blocks: s.blocks.append(blk), reqs: s.reqs.concat(rq) }
  }

  pure def base_of(s: M, t: int): M = { ...s, n: s.n + 1, off: s.off + tlen(t), prev: false }

  pure def line_blk(s: M, k: int): List[Blk] = s.blocks.append({ k: k, lo: s.off, ln: s.n })

  pure def adv_out(s: M, t: int): M =
    if (t == 0) base_of(s, t)
    else if (t == 1) { ...base_of(s, t), prev: true, blocks: line_blk(s, 1) }
    else if (t == 2) { ...base_of(s, t), prev: true, blocks: line_blk(s, 6), tg: s.tg.append(0) }
    else if (t == 3) { ...base_of(s, t), prev: true, blocks: line_blk(s, 6), tg: s.tg.append(1) }
    else if (t == 4) { ...base_of(s, t), prev: true, blocks: line_blk(s, 1) }
    else if (t == 5) { ...base_of(s, t), prev: true, blocks: line_blk(s, 1) }
    else if (t == 6) {
      ...base_of(s, t), prev: true, blocks: line_blk(s, 1),
      reqs: s.reqs.append({ syn: 4, pl: 0, ln: s.n, alo: s.off, blo: s.off + 2, bhi: s.off + 3 })
    }
    else if (t == 7) { ...base_of(s, t), mode: 1, ty: false, olo: s.off, oln: s.n, obody: s.off + tlen(t) }
    else if (t == 8) { ...base_of(s, t), mode: 1, ty: true, olo: s.off, oln: s.n, obody: s.off + tlen(t) }
    else if (t == 9) { ...base_of(s, t), mode: 2, dep: 1, ty: true, olo: s.off, oln: s.n, obody: s.off + tlen(t) }
    else { ...base_of(s, t), mode: 2, dep: 1, ty: false, olo: s.off, oln: s.n, obody: s.off + tlen(t) }

  pure def adv_fence(s: M, t: int): M =
    if (t == 11) close_region(s, s.off + tlen(t)) else base_of(s, t)

  pure def adv_div(s: M, t: int): M =
    if (t == 9 or t == 10) (if (s.dep + 1 > DEPTH) { ...base_of(s, t), failed: true } else { ...base_of(s, t), dep: s.dep + 1 })
    // an inert fence is one more active nesting level, bounded by the same depth
    else if (t == 7 or t == 8 or t == 11) (if (s.dep + 1 > DEPTH) { ...base_of(s, t), failed: true } else { ...base_of(s, t), mode: 3 })
    // a typed div closes at once and leaves the closers of its nested openers orphaned
    else if (t == 12) (
      if (s.ty or s.dep == 1) { ...close_region(s, s.off + tlen(t)), orph: s.dep - 1 }
      else { ...base_of(s, t), dep: s.dep - 1 }
    )
    else base_of(s, t)

  pure def adv_inert(s: M, t: int): M =
    if (t == 11) { ...base_of(s, t), mode: 2 } else base_of(s, t)

  pure def adv(s: M, t: int): M =
    // an orphaned closer that directly follows is consumed, any other line forgets it
    if (s.mode == 0 and t == 12) project({ ...base_of(s, t), orph: s.orph - 1 })
    else if (s.mode == 0) project(adv_out({ ...s, orph: 0 }, t))
    else if (s.mode == 1) project(adv_fence(s, t))
    else if (s.mode == 2) project(adv_div(s, t))
    else project(adv_inert(s, t))

  // ---- actions ------------------------------------------------------------------------------------

  action keep: bool = all { m' = m, err' = err }

  pure val FRESH: M = project(EMPTY)

  action init: bool = all { m' = FRESH, op' = "init", a1' = 0, err' = "none" }

  action app(t: int): bool = all {
    can_step(m, t),
    m' = adv(m, t),
    op' = "append",
    a1' = t,
    err' = if (adv(m, t).failed) "depth" else "none"
  }

  // Always enabled, including after a failure and at the line limit.
  action reset: bool = all { m' = FRESH, op' = "reset", a1' = 0, err' = "none" }

  // Compares the complete state again; production is not called.
  action check_that(p: bool): bool = all { p, keep, op' = "assert", a1' = 0 }

  action step: bool = {
    nondet t = oneOf(0.to(12))
    any {
      app(t),
      app(t),
      app(t),
      reset
    }
  }

  // ---- invariants -----------------------------------------------------------------------------------

  val image_count = m.blocks.indices().fold(0, (a, i) => if (m.blocks[i].k == 6) a + 1 else a)

  val anchors_ok = and {
    m.blocks.indices().forall(i => and {
      m.blocks[i].lo >= 0,
      m.blocks[i].lo < m.off,
      m.blocks[i].ln >= 0,
      m.blocks[i].ln < m.n,
      m.blocks[i].ln <= m.blocks[i].lo
    }),
    m.blocks.indices().forall(i => m.blocks.indices().forall(j =>
      or { i >= j, and { m.blocks[i].lo < m.blocks[j].lo, m.blocks[i].ln < m.blocks[j].ln } }))
  }

  val targets_ok = and {
    m.tg.indices().forall(i => m.tg[i] == 0 or m.tg[i] == 1),
    // no image leakage: every target is an outside image block, and vice versa
    m.tg.length() == image_count
  }

  val modes_ok = and {
    or { m.mode != 0, and { m.dep == 0, not(m.ty) } },
    or { m.mode != 1, m.dep == 0 },
    or { m.mode < 2, and { m.dep >= 1, m.dep <= DEPTH } },
    or { m.mode >= 2, m.dep == 0 },
    m.mode >= 0 and m.mode <= 3,
    m.orph >= 0 and m.orph < DEPTH,
    or { m.orph == 0, m.mode == 0 }
  }

  val requests_ok = m.reqs.indices().forall(i => and {
    m.reqs[i].alo >= 0,
    m.reqs[i].alo < m.off,
    or {
      m.reqs[i].syn == 4,
      and {
        m.reqs[i].syn == 1,
        m.reqs[i].pl == 2,
        m.reqs[i].alo < m.reqs[i].blo,
        m.reqs[i].blo <= m.reqs[i].bhi,
        m.reqs[i].bhi <= m.off,
        m.blocks.indices().exists(j => m.blocks[j].k == 7 and m.blocks[j].lo == m.reqs[i].alo and m.blocks[j].ln == m.reqs[i].ln)
      }
    },
    or { m.reqs[i].syn != 4, and { m.reqs[i].pl == 0, m.reqs[i].blo == m.reqs[i].alo + 2, m.reqs[i].bhi == m.reqs[i].alo + 3 } }
  })

  val projection_ok = and {
    or { not(m.failed), and { m.vis.length() == 0, m.blocks.length() == 0, m.reqs.length() == 0, m.tg.length() == 0 } },
    or { m.failed, m.mode != 0, m.vis == m.blocks },
    or { m.failed, m.mode == 0, m.vis.length() == m.blocks.length() + 1 },
    err == (if (m.failed) "depth" else "none")
  }

  val safe = and {
    m.n >= 0 and m.n <= MAX_LINES,
    m.off >= m.n,
    anchors_ok,
    targets_ok,
    modes_ok,
    requests_ok,
    projection_ok
  }

  // ---- reachability witnesses (each is expected to be violated) -------------------------------

  val no_target = m.tg.length() == 0
  val no_request = m.reqs.length() == 0
  val no_failure = not(m.failed)
  val no_tentative_code = m.mode == 0
  val no_typed_close = m.reqs.indices().forall(i => m.reqs[i].syn != 1)
  val no_inert_fence = m.mode != 3
  val no_orphan = m.orph == 0

  // ---- directed traces ------------------------------------------------------------------------------

  // image A, blank, image B: both visible, in order, at their lines
  run visibleOrderTest = {
    init
      .then(app(2))
      .then(app(0))
      .then(app(3))
      .then(check_that(and {
        m.tg == List(0, 1),
        m.vis == List({ k: 6, lo: 0, ln: 0 }, { k: 6, lo: 8, ln: 2 }),
        m.reqs.length() == 0,
        err == "none"
      }))
  }

  // an image inside a text fence is literal; after the close, images are visible again
  run literalResumeTest = {
    init
      .then(app(7))
      .then(app(2))
      .then(check_that(and { m.tg.length() == 0, m.mode == 1, m.vis == List({ k: 4, lo: 0, ln: 0 }) }))
      .then(app(12))
      .then(app(11))
      .then(check_that(and { m.tg.length() == 0, m.mode == 0, m.vis == List({ k: 4, lo: 0, ln: 0 }) }))
      .then(app(3))
      .then(check_that(and {
        m.tg == List(1),
        m.vis == List({ k: 4, lo: 0, ln: 0 }, { k: 6, lo: 23, ln: 4 })
      }))
  }

  // the design example: ::: typ, ![](a), :::, ![](b)
  run typedCloseTest = {
    init
      .then(app(9))
      .then(check_that(and { m.vis == List({ k: 4, lo: 0, ln: 0 }), m.reqs.length() == 0, m.tg.length() == 0 }))
      .then(app(2))
      .then(check_that(and { m.vis == List({ k: 4, lo: 0, ln: 0 }), m.reqs.length() == 0, m.tg.length() == 0 }))
      .then(app(12))
      .then(check_that(and {
        m.vis == List({ k: 7, lo: 0, ln: 0 }),
        m.reqs == List({ syn: 1, pl: 2, ln: 0, alo: 0, blo: 8, bhi: 15 }),
        m.tg.length() == 0
      }))
      .then(app(3))
      .then(check_that(and {
        m.vis == List({ k: 7, lo: 0, ln: 0 }, { k: 6, lo: 19, ln: 3 }),
        m.reqs == List({ syn: 1, pl: 2, ln: 0, alo: 0, blo: 8, bhi: 15 }),
        m.tg == List(1)
      }))
  }

  // ::: typ, ::: note, ![](a), :::, :::, ![](b): the first closer ends the typed div and the
  // second is consumed
  run typedNestedCloseTest = {
    init
      .then(app(9))
      .then(app(10))
      .then(app(2))
      .then(app(12))
      .then(check_that(and {
        m.orph == 1,
        m.vis == List({ k: 7, lo: 0, ln: 0 }),
        m.reqs == List({ syn: 1, pl: 2, ln: 0, alo: 0, blo: 8, bhi: 24 }),
        m.tg.length() == 0
      }))
      .then(app(12))
      .then(check_that(and { m.orph == 0, m.vis == List({ k: 7, lo: 0, ln: 0 }) }))
      .then(app(3))
      .then(check_that(and {
        m.vis == List({ k: 7, lo: 0, ln: 0 }, { k: 6, lo: 32, ln: 5 }),
        m.tg == List(1)
      }))
  }

  // unclosed regions are one Code block to the end, with no request and no target
  run unclosedTest = {
    init
      .then(app(8))
      .then(app(2))
      .then(app(12))
      .then(check_that(and { m.vis == List({ k: 4, lo: 0, ln: 0 }), m.reqs.length() == 0, m.tg.length() == 0, m.mode == 1 }))
      .then(reset)
      .then(app(10))
      .then(app(3))
      .then(app(7))
      .then(app(2))
      .then(check_that(and { m.vis == List({ k: 4, lo: 0, ln: 0 }), m.tg.length() == 0, m.mode == 3 }))
      .then(app(11))
      .then(app(12))
      .then(check_that(and { m.vis == List({ k: 4, lo: 0, ln: 0 }), m.tg.length() == 0, m.mode == 0 }))
  }

  // escaped image and code-span image never produce a target; inline math is a request
  run inlineEscapeTest = {
    init
      .then(app(4))
      .then(app(0))
      .then(app(5))
      .then(app(0))
      .then(app(6))
      .then(app(0))
      .then(check_that(and {
        m.tg.length() == 0,
        m.reqs == List({ syn: 4, pl: 0, ln: 4, alo: 19, blo: 21, bhi: 22 }),
        m.vis.length() == 3
      }))
      .then(app(2))
      .then(check_that(and { m.tg == List(0), m.vis[3] == { k: 6, lo: 25, ln: 6 } }))
  }

  // a third nested opener fails with no output; reset recovers
  run nestedLimitResetTest = {
    init
      .then(app(10))
      .then(app(10))
      .then(check_that(and { not(m.failed), m.dep == 2 }))
      .then(app(10))
      .then(check_that(and { m.failed, err == "depth", m.vis.length() == 0, m.tg.length() == 0 }))
      .then(reset)
      .then(check_that(and { m.n == 0, m.off == 0, not(m.failed), err == "none" }))
      .then(app(10))
      .then(app(10))
      .then(app(12))
      .then(app(12))
      .then(check_that(and { m.mode == 0, m.vis == List({ k: 4, lo: 0, ln: 0 }), err == "none" }))
  }

  // an inert fence inside a div counts toward the depth: allowed at one div, an error at two
  run inertFenceDepthTest = {
    init
      .then(app(10))
      .then(app(7))
      .then(check_that(and { not(m.failed), m.mode == 3, m.dep == 1 }))
      .then(app(11))
      .then(app(12))
      .then(check_that(and { not(m.failed), m.mode == 0, m.vis == List({ k: 4, lo: 0, ln: 0 }) }))
      .then(reset)
      .then(app(10))
      .then(app(10))
      .then(app(7))
      .then(check_that(and { m.failed, err == "depth", m.vis.length() == 0, m.tg.length() == 0, m.reqs.length() == 0 }))
  }

  // the line limit blocks every append, reset still works
  run saturationTest = {
    init
      .then(40.reps(_ => app(0)))
      .then(check_that(and { m.n == 40, m.off == 40, not(can_step(m, 0)), not(can_step(m, 1)) }))
      .then(reset)
      .then(check_that(and { m.n == 0, m.off == 0, err == "none" }))
      .then(app(1))
      .then(check_that(m.vis == List({ k: 1, lo: 0, ln: 0 })))
  }
}
