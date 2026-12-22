// Bounded, implementation-independent model of the public decisions of
// odin/font_catalog (catalog.odin, color.odin).
//
// The model is a finite fixture relation, not a copy of the Odin tables. Tokens
// stand for families: 0 missing everywhere, 1 menlo, 2 georgia, 3 system-ui,
// 4 monospace, 5 serif, 6 sans-serif, 7 sf pro, 8 helvetica neue, 9 arial.
// Chains are restricted to the installed universe: sans is [8, 9], serif [2],
// mono [1]. The Odin driver maps tokens to real spellings and installs only
// names of this universe, so the longer production chains agree.
//
// A snapshot is an ordered list of (token, spelling) entries. The first entry
// of a token wins. A family code is token * 10 + spelling. Code 0 is the system
// face. With no catalog the first literal of the selected list is returned and
// is coded 1000 + list index. A catalog (even an empty one) runs the table.
//
// Slots: 0 system, 1 sans, 2 serif, 3 mono, 4 named. Weights are scaled by two
// (599.5 is 1199) and index 6 stands for positive infinity. Colors are observed
// as exact twelfths of hue, halves of saturation and lightness and eighths of
// alpha.
//
// Each post-state records the operation ("init" first) with its input, the
// output of the operation and the whole state, so every invariant is checkable
// on one state. Failed replacement is the operation fail_replace: the driver
// feeds invalid UTF-8 and the model says nothing changes.
//
// Scope: the decisions, first-wins, alias stops, nil versus empty catalogs and
// rollback. The model says nothing about Unicode lowercase, allocation, native
// shaping or float rounding beyond the exact fixtures above. Those are Odin
// tests and the Lean selection proof.
module catalog {
  type Entry = { tok: int, sp: int }
  type Run = { done: bool, code: int }
  type Verdict = { v: int, code: int }
  type Color = { h: int, s: int, l: int, a: int }
  type S = {
    cat: int, slot: int, ovr: int, named: int, wi: int, it: bool, ci: int,
    fam: int, sys: bool, w2: int, h12: int, s2: int, l2: int, a8: int
  }

  pure val CATS: List[List[Entry]] = [
    [],
    [{ tok: 1, sp: 0 }, { tok: 1, sp: 1 }],
    [{ tok: 2, sp: 0 }, { tok: 1, sp: 0 }, { tok: 8, sp: 0 }],
    [{ tok: 3, sp: 0 }, { tok: 1, sp: 0 }],
    [{ tok: 5, sp: 0 }],
    [{ tok: 1, sp: 1 }, { tok: 1, sp: 0 }],
    [{ tok: 7, sp: 0 }],
    [{ tok: 9, sp: 0 }, { tok: 8, sp: 0 }]
  ]
  pure val NCATS: int = 8

  pure val LISTS: List[List[int]] = [
    [], [1], [4], [3, 1], [0, 2], [5, 1], [0], [6, 5], [7, 1], [6], [5], [4]
  ]
  pure val NLISTS: int = 9

  pure val SANS_CHAIN: List[int] = [8, 9]
  pure val SERIF_CHAIN: List[int] = [2]
  pure val MONO_CHAIN: List[int] = [1]

  pure val W2: List[int] = [0, 200, 1199, 1200, 1800, 1802, 100000]
  pure val COLORS: List[Color] = [
    { h: 0, s: 0, l: 0, a: 8 },
    { h: 0, s: 2, l: 1, a: 8 },
    { h: 4, s: 2, l: 1, a: 8 },
    { h: 10, s: 2, l: 1, a: 8 },
    { h: 11, s: 1, l: 1, a: 3 }
  ]

  var op: str
  var in_a: int
  var out: int
  var s: S

  pure def findTok(c: List[Entry], tok: int): int =
    c.foldl(0, (acc, e) => if (acc == 0 and e.tok == tok) e.tok * 10 + e.sp else acc)

  pure def firstOf(c: List[Entry], chain: List[int]): int =
    chain.foldl(0, (acc, t) => if (acc == 0) findTok(c, t) else acc)

  pure def isGeneric(tok: int): bool = tok == 4 or tok == 5 or tok == 6

  pure def chainFor(tok: int): List[int] =
    if (tok == 6) SANS_CHAIN else if (tok == 5) SERIF_CHAIN else MONO_CHAIN

  // v: 0 continue, 1 system stop, 2 installed stop.
  pure def decide(c: List[Entry], tok: int): Verdict =
    if (tok == 3) { v: 1, code: 0 }
    else if (isGeneric(tok))
      (if (firstOf(c, chainFor(tok)) != 0) { v: 2, code: firstOf(c, chainFor(tok)) } else { v: 0, code: 0 })
    else if (findTok(c, tok) != 0) { v: 2, code: findTok(c, tok) }
    else if (tok == 7) { v: 1, code: 0 }
    else { v: 0, code: 0 }

  pure def stepD(a: Run, d: Verdict): Run = if (d.v == 0) a else { done: true, code: d.code }
  pure def stepR(c: List[Entry], a: Run, tok: int): Run = if (a.done) a else stepD(a, decide(c, tok))

  pure def resolveCat(c: List[Entry], toks: List[int]): int =
    toks.foldl({ done: false, code: 0 }, (a, t) => stepR(c, a, t)).code

  pure def resolveList(cat: int, li: int): int =
    if (cat < 0) (if (LISTS[li].length() == 0) 0 else 1000 + li)
    else resolveCat(CATS[cat], LISTS[li])

  // The list index a slot selects, or -1 for the system slot.
  pure def styleList(slot: int, ovr: int, named: int): int =
    if (slot == 0) -1
    else if (slot == 1) (if (ovr >= 0) ovr else 9)
    else if (slot == 2) 10
    else if (slot == 3) 11
    else named

  pure def styleFam(cat: int, slot: int, ovr: int, named: int): int =
    if (styleList(slot, ovr, named) < 0) 0 else resolveList(cat, styleList(slot, ovr, named))

  pure def clampW(w: int): int = if (w < 200) 200 else if (w > 1800) 1800 else w

  pure def derive(b: S): S = {
    val f = styleFam(b.cat, b.slot, b.ovr, b.named)
    val c = COLORS[b.ci]
    { ...b, fam: f, sys: f == 0, w2: clampW(W2[b.wi]), h12: c.h, s2: c.s, l2: c.l, a8: c.a }
  }

  pure val INIT: S = derive({
    cat: -1, slot: 0, ovr: -1, named: 0, wi: 0, it: false, ci: 0,
    fam: 0, sys: true, w2: 0, h12: 0, s2: 0, l2: 0, a8: 0
  })

  action record(o: str, a: int, ou: int, n: S): bool = all {
    op' = o, in_a' = a, out' = ou, s' = n
  }

  action init: bool = record("init", 0, 0, INIT)

  action set_catalog_to(c: int): bool = record("set_catalog", c, 0, derive({ ...s, cat: c }))
  action fail_replace: bool = all { s.cat >= 0, record("fail_replace", 0, 1, s) }
  action release: bool = record("release", 0, 0, derive({ ...s, cat: -1 }))
  action lookup_of(t: int): bool =
    record("lookup", t, if (s.cat < 0) 0 else findTok(CATS[s.cat], t), s)
  action resolve_of(li: int): bool = record("resolve", li, resolveList(s.cat, li), s)
  action set_slot_to(k: int): bool = record("set_slot", k, 0, derive({ ...s, slot: k }))
  action set_ovr_to(o: int): bool = record("set_ovr", o, 0, derive({ ...s, ovr: o }))
  action set_named_to(li: int): bool = record("set_named", li, 0, derive({ ...s, named: li }))
  action set_weight_to(i: int): bool = record("set_weight", i, 0, derive({ ...s, wi: i }))
  action set_italic_to(b: bool): bool = record("set_italic", if (b) 1 else 0, 0, derive({ ...s, it: b }))
  action set_color_to(i: int): bool = record("set_color", i, 0, derive({ ...s, ci: i }))

  action set_catalog: bool = {
    nondet c = (-1).to(NCATS - 1).oneOf()
    set_catalog_to(c)
  }
  action lookup: bool = {
    nondet t = 1.to(9).oneOf()
    lookup_of(t)
  }
  action resolve: bool = {
    nondet li = 0.to(NLISTS - 1).oneOf()
    resolve_of(li)
  }
  action set_slot: bool = {
    nondet k = 0.to(4).oneOf()
    set_slot_to(k)
  }
  action set_ovr: bool = {
    nondet o = (-1).to(NLISTS - 1).oneOf()
    set_ovr_to(o)
  }
  action set_named: bool = {
    nondet li = 0.to(NLISTS - 1).oneOf()
    set_named_to(li)
  }
  action set_weight: bool = {
    nondet i = 0.to(6).oneOf()
    set_weight_to(i)
  }
  action set_italic: bool = {
    nondet b = Set(true, false).oneOf()
    set_italic_to(b)
  }
  action set_color: bool = {
    nondet i = 0.to(4).oneOf()
    set_color_to(i)
  }

  action step: bool = any {
    set_catalog, fail_replace, release, lookup, resolve, set_slot, set_ovr, set_named,
    set_weight, set_italic, set_color
  }
  action init_or_step: bool = any { init, step }

  // ---- Invariants -------------------------------------------------------------------------

  val range_ok: bool =
    s.cat >= -1 and s.cat < NCATS and s.slot >= 0 and s.slot <= 4
    and s.ovr >= -1 and s.ovr < NLISTS and s.named >= 0 and s.named < NLISTS
    and s.wi >= 0 and s.wi <= 6 and s.ci >= 0 and s.ci <= 4
  // Expected half units per weight index, written without the clamp helper.
  pure val EXPECTED_W2: List[int] = [200, 200, 1199, 1200, 1800, 1800, 1800]
  val weight_ok: bool = s.w2 == EXPECTED_W2[s.wi]
  val sys_ok: bool = s.sys == (s.fam == 0)
  // A literal result exists only without a catalog, and an installed code only with one.
  val literal_ok: bool = (s.fam >= 1000) == (s.cat < 0 and s.fam != 0)
  // system-ui stops the search even when a family named system-ui is installed.
  val stop_ok: bool = (s.cat >= 0 and s.slot == 4 and s.named == 3) implies s.sys
  // The first spelling of a duplicated key wins.
  val first_wins: bool =
    ((s.slot == 4 and s.named == 1 and s.cat == 1) implies s.fam == 10)
    and ((s.slot == 4 and s.named == 1 and s.cat == 5) implies s.fam == 11)
  // An empty catalog still executes the table: nothing is installed so it is the system face.
  val empty_ok: bool = (s.cat == 0) implies s.sys
  val color_ok: bool = s.h12 >= 0 and s.h12 < 12 and s.s2 >= 0 and s.s2 <= 2 and s.a8 >= 0 and s.a8 <= 8

  val safe: bool = range_ok and weight_ok and sys_ok and literal_ok and stop_ok and first_wins and empty_ok and color_ok

  // ---- Fixed runs (replayed against the real package) -----------------------------------------

  // Assertions add a trace row. Never replay the preceding input twice.
  action step_nothing: bool = all { op' = "observe", in_a' = 0, out' = 0, s' = s }

  run init_run: bool = init.then(all { assert(s == INIT), step_nothing })

  run collision_run: bool =
    init
    .then(set_catalog_to(1))
    .then(set_slot_to(4))
    .then(set_named_to(1))
    .then(all { assert(s.fam == 10 and not(s.sys)), step_nothing })
    .then(set_catalog_to(5))
    .then(all { assert(s.fam == 11), step_nothing })
    .then(lookup_of(1))
    .then(all { assert(out == 11), step_nothing })
    .then(set_catalog_to(-1))
    .then(all { assert(s.fam == 1001), step_nothing })

  run alias_stop_run: bool =
    init
    .then(set_catalog_to(3))
    .then(set_slot_to(4))
    .then(set_named_to(3))
    .then(all { assert(s.sys and s.fam == 0), step_nothing })
    .then(lookup_of(3))
    .then(all { assert(out == 30), step_nothing })
    .then(set_named_to(8))
    .then(set_catalog_to(6))
    .then(all { assert(s.fam == 70), step_nothing })
    .then(resolve_of(8))
    .then(all { assert(out == 70), step_nothing })
    .then(set_catalog_to(2))
    .then(all { assert(s.sys), step_nothing })
    .then(resolve_of(8))
    .then(all { assert(out == 0), step_nothing })

  run fallback_run: bool =
    init
    .then(set_catalog_to(2))
    .then(set_slot_to(4))
    .then(set_named_to(4))
    .then(all { assert(s.fam == 20), step_nothing })
    .then(set_named_to(6))
    .then(all { assert(s.sys), step_nothing })
    .then(set_named_to(7))
    .then(all { assert(s.fam == 80), step_nothing })
    .then(set_catalog_to(7))
    .then(all { assert(s.fam == 80), step_nothing })
    .then(set_slot_to(2))
    .then(all { assert(s.sys), step_nothing })

  run slot_run: bool =
    init
    .then(set_catalog_to(2))
    .then(set_slot_to(1))
    .then(all { assert(s.fam == 80), step_nothing })
    .then(set_ovr_to(1))
    .then(all { assert(s.fam == 10), step_nothing })
    .then(set_slot_to(2))
    .then(all { assert(s.fam == 20), step_nothing })
    .then(set_slot_to(3))
    .then(all { assert(s.fam == 10), step_nothing })
    .then(set_slot_to(0))
    .then(all { assert(s.sys), step_nothing })
    .then(set_catalog_to(-1))
    .then(set_slot_to(1))
    .then(all { assert(s.fam == 1001), step_nothing })
    .then(set_ovr_to(0))
    .then(all { assert(s.sys), step_nothing })

  run rollback_run: bool =
    init
    .then(set_catalog_to(1))
    .then(set_slot_to(3))
    .then(all { assert(s.fam == 10), step_nothing })
    .then(fail_replace)
    .then(all { assert(out == 1 and s.fam == 10 and s.cat == 1), step_nothing })
    .then(release)
    .then(all { assert(s.cat == -1 and s.fam == 1011), step_nothing })
    .then(release)
    .then(set_catalog_to(5))
    .then(all { assert(s.fam == 11), step_nothing })

  // Both sides of the old bold switch and both endpoints, across slot and italic.
  run weight_run: bool =
    init
    .then(set_catalog_to(2))
    .then(set_slot_to(1))
    .then(set_weight_to(2))
    .then(all { assert(s.w2 == 1199 and s.fam == 80), step_nothing })
    .then(set_italic_to(true))
    .then(set_weight_to(3))
    .then(all { assert(s.w2 == 1200 and s.it), step_nothing })
    .then(set_slot_to(3))
    .then(set_weight_to(1))
    .then(all { assert(s.w2 == 200 and s.fam == 10), step_nothing })
    .then(set_italic_to(false))
    .then(set_weight_to(4))
    .then(all { assert(s.w2 == 1800 and not(s.it)), step_nothing })

  run style_run: bool =
    init
    .then(set_weight_to(2))
    .then(all { assert(s.w2 == 1199), step_nothing })
    .then(set_weight_to(5))
    .then(all { assert(s.w2 == 1800), step_nothing })
    .then(set_weight_to(6))
    .then(all { assert(s.w2 == 1800), step_nothing })
    .then(set_weight_to(0))
    .then(all { assert(s.w2 == 200), step_nothing })
    .then(set_italic_to(true))
    .then(set_color_to(4))
    .then(all { assert(s.h12 == 11 and s.s2 == 1 and s.l2 == 1 and s.a8 == 3 and s.it), step_nothing })
    .then(set_color_to(2))
    .then(all { assert(s.h12 == 4), step_nothing })
    .then(set_color_to(3))
    .then(all { assert(s.h12 == 10), step_nothing })
}
