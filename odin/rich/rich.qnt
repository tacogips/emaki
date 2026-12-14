// Bounded, implementation-independent model of package rich.
//
// Text is a list of bytes (multibyte scalars and the literal U+FFFC are
// written out by hand below), spans/blocks/elements are ordered records, the
// playback side table is a map keyed by element ID. The model shares no code
// with the Odin package: edit mapping, boundary tests, clamps, the append
// scan and every playback transition are re-derived here. Expected results of
// the ceiling-based last-slot estimate are cross-checked with the equivalent
// floor((P-1)/1000) form in `safe`.
//
// Bounds: text <= 24 bytes, spans <= 6, live elements <= 4, blocks <= 4,
// issued IDs <= 64. Machine maxima (u64 text offsets, IDs near 2^64) are
// exercised by the native tests, not by this model; slots, durations and times
// use the full u64/u32 range.
//
// Catalogs (the Odin replay carries the same tables; values are not copied
// from the trace into the implementation):
//   INS   edit/tail insertion bytes: "", "a", "é", U+FFFC, LF, "日", "ab"
//   mid   media: 0 Image{a,b}  1 Image{"",""}  2 Video{v, no poster, dur 10,
//         paused, 0}  3 Video{w, poster "", dur 5, playing, pos 7}
//         4 Canvas{7,c}  5 Custom{k, "p\0"}
//   mt    raw metrics (w,h,a): (10,10,5) (-5,20000,30000) (5000,0,-3) (320,200,200)
//   bl    raw layouts (align,indent,before,after,level,background):
//         (0,0,0,0,0,-) (1,5000,-1,7,9,3) (3,4000,4000,4000,6,0) (2,-1,3000,0,0,-)
//   col   0 = red, 1 = green;  rs reasons: 0 "", 1 "x", 2 "boom", 3 "no video frames"
// Playback tags: 0 Unloaded 1 Loading 2 Ready 3 Playing 4 Paused 5 Ended
// 6 Unavailable. A reason index is -1 unless its tag is Unavailable.
//
// Sampled coverage only. It is not a proof (see proofs/Rich.lean) and not Rust
// parity (the coordinator's differential harness covers that).
module rich {
  type Span = { lo: int, hi: int, incl: bool, bold: int, fsz: int, col: int }
  type Blk = { line: int, align: int, ind: int, sb: int, sa: int, lvl: int, bg: int }
  type El = {
    id: int, pos: int, disp: int, mid: int, playing: bool, vpos: int,
    mw: int, mh: int, ma: int,
  }
  type PB = {
    st: int, rs: int, ps: int, rate: int, last: int, ex: bool, dur: int,
    rst: int, rrs: int,
  }
  type St = {
    text: List[int], spans: List[Span], blocks: List[Blk], els: List[El],
    next: int, prefix: int, pbs: int -> PB,
  }
  type In = {
    f: int, t: int, ins: int, disp: int, mid: int, mt: int, incl: bool,
    bold: int, fsz: int, col: int, line: int, bl: int, tid: int, d: int,
    r: int, x: int, has: bool, rs: int, tail: int,
  }
  type Res = { ok: bool, id: int, tog: bool, slot: int, found: bool, ctl: bool, pms: int }
  type Out = { s: St, r: Res }

  pure val MAXU = 18446744073709551615
  pure val MAXR = 4294967295

  pure val NO_IN: In = {
    f: 0, t: 0, ins: 0, disp: 0, mid: 0, mt: 0, incl: false, bold: 0, fsz: 0,
    col: 0, line: 0, bl: 0, tid: 0, d: 0, r: 0, x: 0, has: false, rs: 0, tail: 0,
  }
  pure val NO_RES: Res = { ok: false, id: 0, tog: false, slot: 0, found: false, ctl: false, pms: 0 }
  pure val EMPTY: St = { text: [], spans: [], blocks: [], els: [], next: 1, prefix: 0, pbs: Map() }
  pure val DEF_PB: PB = { st: 0, rs: -1, ps: 0, rate: 0, last: 0, ex: false, dur: 0, rst: 0, rrs: -1 }

  pure val PH: List[int] = [239, 191, 188]
  pure val INS: List[List[int]] = [[], [97], [195, 169], [239, 191, 188], [10], [230, 151, 165], [97, 98]]
  pure val DUR: List[int] = [0, 0, 10, 5, 0, 0]
  pure val MET_W: List[int] = [10, -5, 5000, 320]
  pure val MET_H: List[int] = [10, 20000, 0, 200]
  pure val MET_A: List[int] = [5, 30000, -3, 200]
  pure val BL_ALIGN: List[int] = [0, 1, 3, 2]
  pure val BL_IND: List[int] = [0, 5000, 4000, -1]
  pure val BL_SB: List[int] = [0, -1, 4000, 3000]
  pure val BL_SA: List[int] = [0, 7, 4000, 0]
  pure val BL_LVL: List[int] = [0, 9, 6, 0]
  pure val BL_BG: List[int] = [-1, 3, 0, -1]

  var op: str
  var inp: In
  var res: Res
  var st: St
  var pre: St // the store before the last transition (witness)

  // ----- pure helpers -----

  pure def min2(a: int, b: int): int = if (a < b) a else b
  pure def max2(a: int, b: int): int = if (a > b) a else b
  pure def clampi(x: int, lo: int, hi: int): int = max2(lo, min2(x, hi))
  pure def is_video(mid: int): bool = mid == 2 or mid == 3
  pure def is_cont(b: int): bool = b >= 128 and b < 192
  pure def is_bnd(t: List[int], i: int): bool =
    if (i == 0 or i == length(t)) true
    else if (i < 0 or i > length(t)) false
    else not(is_cont(t.nth(i)))
  // Greatest boundary at or below min(p, length).
  pure def floor_bnd(t: List[int], p: int): int =
    range(0, min2(p, length(t)) + 1).foldl(0, (acc, i) => if (is_bnd(t, i)) i else acc)
  pure def ids_of(es: List[El]): List[int] = es.foldl([], (acc, e) => acc.append(e.id))

  // ----- edit mapping (branch order: before, after, start, end, interior) -----

  pure def mpos(f: int, t: int, k: int, aft: bool, p: int): int =
    if (p < f) p
    else if (p > t) p - (t - f) + k
    else if (f < t and p == f) f
    else if (f < t and p == t) f + k
    else if (aft) f + k
    else f

  pure def map_span(s: Span, f: int, t: int, k: int): List[Span] = {
    val lo = mpos(f, t, k, true, s.lo)
    val hi = mpos(f, t, k, s.incl, s.hi)
    if (lo >= hi) [] else [{ ...s, lo: lo, hi: hi }]
  }
  pure def map_spans(ss: List[Span], f: int, t: int, k: int): List[Span] =
    ss.foldl([], (acc, s) => acc.concat(map_span(s, f, t, k)))
  pure def survives(e: El, f: int, t: int): bool = not(f <= e.pos and e.pos < t)
  pure def map_els(es: List[El], f: int, t: int, k: int): List[El] =
    es.foldl([], (acc, e) => if (survives(e, f, t)) acc.append({ ...e, pos: mpos(f, t, k, true, e.pos) }) else acc)
  pure def keep_pbs(pbs: int -> PB, es: List[El]): int -> PB = {
    val live = es.foldl(Set(), (acc, e) => acc.union(Set(e.id)))
    pbs.keys().filter(k => live.contains(k)).mapBy(k => pbs.get(k))
  }
  pure def remap(s: St, f: int, t: int, ins: List[int]): St = {
    val k = length(ins)
    val es = map_els(s.els, f, t, k)
    {
      ...s,
      text: s.text.slice(0, f).concat(ins).concat(s.text.slice(t, length(s.text))),
      spans: map_spans(s.spans, f, t, k),
      els: es,
      prefix: 0,
      pbs: keep_pbs(s.pbs, es),
    }
  }
  pure def edit_ok(s: St, f: int, t: int): bool =
    and { f <= t, t <= length(s.text), is_bnd(s.text, f), is_bnd(s.text, t) }

  // ----- playback (independent transcription of the slot machine) -----

  pure def pb_pos_ms(p: PB): int = if (p.rate == 0) 0 else min2(MAXU, (p.ps * 1000) / p.rate)
  pure def pb_slot_for(p: PB, tm: int): int = min2(p.last, (tm * p.rate) / 1000)
  pure def pb_ctl(p: PB): bool = p.st == 2 or p.st == 3 or p.st == 4 or p.st == 5
  // Entering a tag keeps the reason only for Unavailable.
  pure def pb_to(p: PB, tag: int): PB = { ...p, st: tag, rs: if (tag == 6) p.rs else -1 }
  pure def pb_loaded(p: PB, d: int, r: int): PB = {
    val slots = (d * r + 999) / 1000
    val last = if (slots > 0) slots - 1 else 0
    pb_to({ ...p, dur: d, rate: r, last: min2(last, MAXU), ex: false }, 2)
  }
  pure def pb_play(p: PB): PB =
    if (p.st == 2 or p.st == 4) pb_to(p, 3)
    else if (p.st == 5) pb_to({ ...p, ps: 0 }, 3)
    else p
  pure def pb_pause(p: PB): PB = if (p.st == 3) pb_to(p, 4) else p
  pure def pb_seek(p: PB, tm: int): PB = {
    val q = { ...p, ps: pb_slot_for(p, tm) }
    if (p.st == 5) pb_to(q, 4) else q
  }
  pure def pb_begin(p: PB): PB =
    if (p.st == 1) p else { ...p, rst: p.st, rrs: p.rs, st: 1, rs: -1 }
  pure def pb_presented(p: PB, x: int): PB = {
    val q = { ...p, ps: x }
    if (p.st == 1) { ...q, st: p.rst, rs: p.rrs } else q
  }
  pure def pb_end(p: PB, has: bool, x: int): PB =
    if (has) pb_to({ ...p, ps: x, last: x, ex: true }, 5)
    else { ...p, st: 6, rs: 3 }
  pure def pb_failed(p: PB, rs: int): PB = { ...p, st: 6, rs: rs }

  // ----- operations: (store, input) -> (store, result) -----

  pure def new_el(id: int, pos: int, disp: int, mid: int, mt: int): El = {
    val h = clampi(MET_H.nth(mt), 1, 10000)
    {
      id: id, pos: pos, disp: disp, mid: mid, playing: mid == 3,
      vpos: if (mid == 3) 7 else 0,
      mw: clampi(MET_W.nth(mt), 1, 4000), mh: h, ma: clampi(MET_A.nth(mt), 0, h),
    }
  }
  pure def register(s: St, e: El): St = {
    ...s,
    els: s.els.append(e),
    next: s.next + 1,
    pbs: if (is_video(e.mid)) s.pbs.put(e.id, DEF_PB) else s.pbs,
  }

  pure def do_insert(s: St, i: In): Out = {
    val at = floor_bnd(s.text, i.f)
    val e = new_el(s.next, at, i.disp, i.mid, i.mt)
    { s: register(remap(s, at, at, PH), e), r: { ...NO_RES, ok: true, id: s.next } }
  }

  pure def grows(sp: Span, n: int): bool = sp.incl and sp.hi == n
  // append_element: scan from the closed prefix, grow inclusive ends at the old
  // length, close the prefix at the first grown span (or the span count).
  pure def do_append(s: St, i: In): Out = {
    val n = length(s.text)
    val spans2 = range(0, length(s.spans)).foldl([], (acc, j) =>
      acc.append(if (j >= s.prefix and grows(s.spans.nth(j), n)) { ...s.spans.nth(j), hi: n + 3 } else s.spans.nth(j)))
    val first = range(s.prefix, length(s.spans)).foldl(length(s.spans), (acc, j) =>
      if (grows(s.spans.nth(j), n)) min2(acc, j) else acc)
    val e = new_el(s.next, n, i.disp, i.mid, i.mt)
    val moved: St = { ...s, text: s.text.concat(PH), spans: spans2, prefix: first }
    { s: register(moved, e), r: { ...NO_RES, ok: true, id: s.next } }
  }

  pure def do_add(s: St, i: In): Out =
    if (i.f < i.t and i.t <= length(s.text)) {
      val sp: Span = {
        lo: i.f, hi: i.t, incl: i.incl, bold: i.bold,
        fsz: if (i.fsz < 0) -1 else clampi(i.fsz, 1, 400), col: i.col,
      }
      { s: { ...s, spans: s.spans.append(sp) }, r: { ...NO_RES, ok: true } }
    } else { s: s, r: NO_RES }

  pure def do_block(s: St, i: In): Out = {
    val b: Blk = {
      line: i.line, align: BL_ALIGN.nth(i.bl), ind: clampi(BL_IND.nth(i.bl), 0, 4000),
      sb: clampi(BL_SB.nth(i.bl), 0, 4000), sa: clampi(BL_SA.nth(i.bl), 0, 4000),
      lvl: min2(BL_LVL.nth(i.bl), 6), bg: BL_BG.nth(i.bl),
    }
    val low = s.blocks.select(x => x.line < i.line)
    val high = s.blocks.select(x => x.line > i.line)
    { s: { ...s, blocks: low.append(b).concat(high) }, r: { ...NO_RES, ok: true } }
  }

  pure def do_edit(s: St, i: In): Out =
    if (edit_ok(s, i.f, i.t)) { s: remap(s, i.f, i.t, INS.nth(i.ins)), r: { ...NO_RES, ok: true } }
    else { s: s, r: NO_RES }

  // Plain tail growth: text only, the store is deliberately not remapped.
  pure def do_tail(s: St, i: In): Out =
    { s: { ...s, text: s.text.concat(INS.nth(i.tail)) }, r: { ...NO_RES, ok: true } }

  pure def do_toggle(s: St, i: In): Out = {
    val hit = s.els.select(e => e.id == i.tid and is_video(e.mid))
    if (length(hit) == 0) { s: s, r: NO_RES }
    else {
      val es = s.els.foldl([], (acc, e) =>
        acc.append(if (e.id == i.tid and is_video(e.mid)) { ...e, playing: not(e.playing) } else e))
      { s: { ...s, els: es }, r: { ...NO_RES, tog: not(hit.nth(0).playing) } }
    }
  }

  pure def do_seek_video(s: St, i: In): Out = {
    val es = s.els.foldl([], (acc, e) =>
      acc.append(if (e.id == i.tid and is_video(e.mid)) { ...e, vpos: min2(i.x, DUR.nth(e.mid)) } else e))
    { s: { ...s, els: es }, r: NO_RES }
  }

  pure def pb_out(s: St, i: In, np: PB, slot: int): Out = {
    s: { ...s, pbs: s.pbs.put(i.tid, np) },
    r: { ...NO_RES, found: true, ctl: pb_ctl(np), pms: pb_pos_ms(np), slot: slot },
  }

  pure def do_pb(o: str, s: St, i: In): Out =
    if (not(s.pbs.keys().contains(i.tid))) { s: s, r: NO_RES }
    else {
      val p = s.pbs.get(i.tid)
      if (o == "pb_loaded") pb_out(s, i, pb_loaded(p, i.d, i.r), 0)
      else if (o == "pb_play") pb_out(s, i, pb_play(p), 0)
      else if (o == "pb_pause") pb_out(s, i, pb_pause(p), 0)
      else if (o == "pb_seek") pb_out(s, i, pb_seek(p, i.x), pb_seek(p, i.x).ps)
      else if (o == "pb_begin") pb_out(s, i, pb_begin(p), 0)
      else if (o == "pb_presented") pb_out(s, i, pb_presented(p, i.x), 0)
      else if (o == "pb_end") pb_out(s, i, pb_end(p, i.has, i.x), 0)
      else pb_out(s, i, pb_failed(p, i.rs), 0)
    }

  pure def apply_op(o: str, i: In, s: St): Out =
    if (o == "add") do_add(s, i)
    else if (o == "block") do_block(s, i)
    else if (o == "insert") do_insert(s, i)
    else if (o == "append") do_append(s, i)
    else if (o == "edit") do_edit(s, i)
    else if (o == "tail") do_tail(s, i)
    else if (o == "toggle") do_toggle(s, i)
    else if (o == "seek_video") do_seek_video(s, i)
    else if (o == "reset") { s: EMPTY, r: NO_RES }
    else do_pb(o, s, i)

  // Keeps every reachable store inside the stated bounds.
  pure def canApply(o: str, i: In, s: St): bool = {
    val n = length(s.text)
    val room = and { length(s.els) < 4, s.next < 65, n + 3 <= 24 }
    if (o == "insert" or o == "append") room
    else if (o == "edit")
      not(edit_ok(s, i.f, i.t)) or n - (i.t - i.f) + length(INS.nth(i.ins)) <= 24
    else if (o == "add") not(i.f < i.t and i.t <= n) or length(s.spans) < 6
    else if (o == "tail") n + length(INS.nth(i.tail)) <= 24
    else if (o == "block") length(s.blocks) < 4 or length(s.blocks.select(b => b.line == i.line)) > 0
    else true
  }

  // Unused input fields are canonical zero.
  pure def canon(o: str, r: In): In =
    if (o == "add") { ...NO_IN, f: r.f, t: r.t, incl: r.incl, bold: r.bold, fsz: r.fsz, col: r.col }
    else if (o == "block") { ...NO_IN, line: r.line, bl: r.bl }
    else if (o == "insert") { ...NO_IN, f: r.f, disp: r.disp, mid: r.mid, mt: r.mt }
    else if (o == "append") { ...NO_IN, disp: r.disp, mid: r.mid, mt: r.mt }
    else if (o == "edit") { ...NO_IN, f: r.f, t: r.t, ins: r.ins }
    else if (o == "tail") { ...NO_IN, tail: r.tail }
    else if (o == "toggle") { ...NO_IN, tid: r.tid }
    else if (o == "seek_video") { ...NO_IN, tid: r.tid, x: r.x }
    else if (o == "pb_loaded") { ...NO_IN, tid: r.tid, d: r.d, r: r.r }
    else if (o == "pb_play" or o == "pb_pause" or o == "pb_begin") { ...NO_IN, tid: r.tid }
    else if (o == "pb_seek" or o == "pb_presented") { ...NO_IN, tid: r.tid, x: r.x }
    else if (o == "pb_end") { ...NO_IN, tid: r.tid, has: r.has, x: if (r.has) r.x else 0 }
    else if (o == "pb_failed") { ...NO_IN, tid: r.tid, rs: r.rs }
    else NO_IN

  // ----- actions -----

  action post(o: str, i: In, r: Res, s: St): bool = all {
    op' = o,
    inp' = i,
    res' = r,
    pre' = st,
    st' = s,
  }

  action init = all {
    op' = "init",
    inp' = NO_IN,
    res' = NO_RES,
    st' = EMPTY,
    pre' = EMPTY,
  }

  // One enabled operation on exactly the given (canonical) input.
  action act(o: str, i: In): bool = all {
    canApply(o, i, st),
    post(o, i, apply_op(o, i, st).r, apply_op(o, i, st).s),
  }

  pure val OPS: Set[str] = Set(
    "add", "block", "insert", "append", "edit", "tail", "toggle", "seek_video",
    "pb_loaded", "pb_play", "pb_pause", "pb_seek", "pb_begin", "pb_presented",
    "pb_end", "pb_failed", "reset",
  )
  pure val DS: Set[int] = Set(0, 10, 550, 1000, 1001, MAXU)
  pure val RS: Set[int] = Set(0, 1, 3, 10, MAXR)
  pure val XS: Set[int] = Set(0, 1, 5, 9, 550, 1000, 5000, MAXU)

  action step = {
    val n = length(st.text)
    val tids = st.els.foldl(Set(0, 100), (acc, e) => acc.union(Set(e.id)))
    nondet o = OPS.oneOf()
    nondet f = 0.to(n + 1).oneOf()
    nondet t = 0.to(n + 1).oneOf()
    nondet ins = 0.to(6).oneOf()
    nondet disp = Set(0, 1).oneOf()
    nondet mid = 0.to(5).oneOf()
    nondet mt = 0.to(3).oneOf()
    nondet incl = Set(true, false).oneOf()
    nondet bold = Set(-1, 0, 1).oneOf()
    nondet fsz = Set(-1, 0, 5, 400, 900).oneOf()
    nondet col = Set(-1, 0, 1).oneOf()
    nondet line = Set(0, 1, 3, MAXU).oneOf()
    nondet bl = 0.to(3).oneOf()
    nondet tid = tids.oneOf()
    nondet d = DS.oneOf()
    nondet r = RS.oneOf()
    nondet x = XS.oneOf()
    nondet has = Set(true, false).oneOf()
    nondet rs = 0.to(2).oneOf()
    nondet tailIndex = 0.to(6).oneOf()
    val chosen = canon(o, {
      f: f, t: t, ins: ins, disp: disp, mid: mid, mt: mt, incl: incl, bold: bold,
      fsz: fsz, col: col, line: line, bl: bl, tid: tid, d: d, r: r, x: x,
      has: has, rs: rs, tail: tailIndex,
    })
    // At the model bound take a real reset instead of backtracking through unused inputs.
    if (canApply(o, chosen, st)) act(o, chosen) else act("reset", NO_IN)
  }

  // ----- invariants -----

  pure def pb_wf(p: PB): bool = and {
    p.st >= 0, p.st <= 6, p.rst >= 0, p.rst <= 6, p.rst != 1,
    (p.st == 6) iff (p.rs >= 0), (p.rst == 6) iff (p.rrs >= 0),
    p.rs <= 3, p.rrs <= 3,
    p.ps >= 0, p.ps <= MAXU, p.last >= 0, p.last <= MAXU,
    p.rate >= 0, p.rate <= MAXR, p.dur >= 0, p.dur <= MAXU,
  }

  pure def anchored(s: St, e: El): bool =
    if (e.pos >= 0 and e.pos + 3 <= length(s.text)) s.text.slice(e.pos, e.pos + 3) == PH else false

  pure def pairs_distinct(es: List[El]): bool =
    range(0, length(es)).foldl(true, (acc, a) =>
      acc and range(a + 1, length(es)).foldl(true, (acc2, b) =>
        acc2 and es.nth(a).id != es.nth(b).id and es.nth(a).pos != es.nth(b).pos))

  pure def st_wf(s: St): bool = {
    val n = length(s.text)
    val video_ids = s.els.foldl(Set(), (acc, e) => if (is_video(e.mid)) acc.union(Set(e.id)) else acc)
    and {
      n <= 24,
      s.text.foldl(true, (acc, b) => acc and b >= 0 and b < 256),
      length(s.spans) <= 6,
      s.spans.foldl(true, (acc, sp) =>
        acc and sp.lo < sp.hi and sp.hi <= n and (sp.fsz == -1 or (sp.fsz >= 1 and sp.fsz <= 400))),
      length(s.els) <= 4,
      s.next >= 1,
      s.next <= 65,
      s.els.foldl(true, (acc, e) =>
        acc and e.id >= 1 and e.id < s.next and anchored(s, e)
        and e.mw >= 1 and e.mw <= 4000 and e.mh >= 1 and e.mh <= 10000
        and e.ma >= 0 and e.ma <= e.mh),
      pairs_distinct(s.els),
      s.prefix >= 0,
      s.prefix <= length(s.spans),
      range(0, s.prefix).foldl(true, (acc, j) =>
        acc and (not(s.spans.nth(j).incl) or s.spans.nth(j).hi < n)),
      length(s.blocks) <= 4,
      range(1, if (length(s.blocks) == 0) 1 else length(s.blocks)).foldl(true, (acc, j) =>
        acc and s.blocks.nth(j - 1).line < s.blocks.nth(j).line),
      s.blocks.foldl(true, (acc, b) =>
        acc and b.ind >= 0 and b.ind <= 4000 and b.sb >= 0 and b.sb <= 4000
        and b.sa >= 0 and b.sa <= 4000 and b.lvl >= 0 and b.lvl <= 6),
      s.pbs.keys() == video_ids,
      s.pbs.keys().forall(k => pb_wf(s.pbs.get(k))),
    }
  }

  // Transition witnesses against the previous store.
  pure def trans_ok(o: str, i: In, r: Res, p: St, s: St): bool = {
    val n = length(p.text)
    val others_kept = s.pbs.keys().forall(k =>
      k == i.tid or not(p.pbs.keys().contains(k)) or s.pbs.get(k) == p.pbs.get(k))
    if (o == "init" or o == "reset") s == EMPTY
    else if (o == "add" or o == "edit") and {
      not(r.ok) implies (s == p),
      (o == "edit" and r.ok) implies and {
        s.text == p.text.slice(0, i.f).concat(INS.nth(i.ins)).concat(p.text.slice(i.t, n)),
        // stable survivors: IDs are the old IDs minus the removed anchors, in order
        ids_of(s.els) == ids_of(p.els.select(e => survives(e, i.f, i.t))),
        s.prefix == 0,
        s.next == p.next,
        s.pbs.keys().forall(k => s.pbs.get(k) == p.pbs.get(k)),
      },
      (o == "add" and r.ok) implies and {
        s.text == p.text,
        length(s.spans) == length(p.spans) + 1,
        s.spans.slice(0, length(p.spans)) == p.spans,
        s.els == p.els,
        s.prefix == p.prefix,
      },
    }
    else if (o == "insert" or o == "append") and {
      r.ok,
      r.id == p.next,
      s.next == p.next + 1,
      length(s.els) == length(p.els) + 1,
      s.els.nth(length(s.els) - 1).id == r.id,
      ids_of(s.els).slice(0, length(p.els)) == ids_of(p.els),
      is_video(i.mid) iff s.pbs.keys().contains(r.id),
      is_video(i.mid) implies (s.pbs.get(r.id) == DEF_PB),
      s.pbs.keys().forall(k => k == r.id or s.pbs.get(k) == p.pbs.get(k)),
      // append equals general insertion at the end (modulo the prefix)
      (o == "append") implies and {
        s.text == p.text.concat(PH),
        s.spans == map_spans(p.spans, n, n, 3),
        s.els.slice(0, length(p.els)) == p.els,
        s.els.nth(length(s.els) - 1).pos == n,
        s.prefix >= p.prefix,
        s.prefix <= length(s.spans),
      },
      (o == "insert") implies and {
        s.prefix == 0,
        s.spans == map_spans(p.spans, s.els.nth(length(s.els) - 1).pos, s.els.nth(length(s.els) - 1).pos, 3),
        length(s.text) == n + 3,
      },
    }
    else if (o == "tail") and {
      s.text == p.text.concat(INS.nth(i.tail)),
      s.spans == p.spans, s.els == p.els, s.prefix == p.prefix, s.pbs == p.pbs, s.next == p.next,
    }
    else if (o == "block") and {
      s.text == p.text, s.spans == p.spans, s.els == p.els, s.pbs == p.pbs,
      length(s.blocks.select(b => b.line == i.line)) == 1,
    }
    else if (o == "toggle" or o == "seek_video") and {
      s.text == p.text, s.spans == p.spans, s.pbs == p.pbs, s.next == p.next,
      ids_of(s.els) == ids_of(p.els),
      s.els.foldl(true, (acc, e) => acc and (e.id == i.tid or p.els.select(q => q.id == e.id).nth(0) == e)),
    }
    else and {
      // playback operations touch only the targeted playback and nothing else
      s.text == p.text, s.spans == p.spans, s.els == p.els, s.next == p.next, s.prefix == p.prefix,
      s.pbs.keys() == p.pbs.keys(),
      others_kept,
      r.found iff p.pbs.keys().contains(i.tid),
      (r.found and o == "pb_seek") implies and {
        s.pbs.get(i.tid).ps <= s.pbs.get(i.tid).last,
        r.slot == s.pbs.get(i.tid).ps,
        s.pbs.get(i.tid).st == (if (p.pbs.get(i.tid).st == 5) 4 else p.pbs.get(i.tid).st),
      },
      // last-slot estimate against the floor((P-1)/1000) form
      (r.found and o == "pb_loaded") implies and {
        s.pbs.get(i.tid).st == 2,
        s.pbs.get(i.tid).ex == false,
        s.pbs.get(i.tid).last == (if (i.d * i.r == 0) 0 else min2(MAXU, (i.d * i.r - 1) / 1000)),
        s.pbs.get(i.tid).ps == p.pbs.get(i.tid).ps,
        s.pbs.get(i.tid).rst == p.pbs.get(i.tid).rst,
        s.pbs.get(i.tid).rrs == p.pbs.get(i.tid).rrs,
      },
      (r.found and o == "pb_begin") implies (s.pbs.get(i.tid).st == 1),
      (r.found and (o == "pb_failed" or (o == "pb_end" and not(i.has)))) implies
        (s.pbs.get(i.tid).st == 6 and s.pbs.get(i.tid).ps == p.pbs.get(i.tid).ps),
      (r.found and o == "pb_end" and i.has) implies
        (s.pbs.get(i.tid).st == 5 and s.pbs.get(i.tid).ex and s.pbs.get(i.tid).last == i.x),
      r.found implies (r.ctl == pb_ctl(s.pbs.get(i.tid))),
    }
  }

  val safe = and {
    st_wf(st),
    st_wf(pre),
    trans_ok(op, inp, res, pre, st),
  }

  // ----- directed runs (ending _run) -----

  // Ties, deletion and replacement of anchors, boundary flooring, literal U+FFFC.
  run anchors_run =
    init
      .then(act("tail", { ...NO_IN, tail: 2 }))
      .then(act("insert", { ...NO_IN, f: 1, disp: 1, mid: 0, mt: 3 }))
      .expect(and { length(st.els) == 1, st.els.nth(0).pos == 0, st.text == PH.concat([195, 169]) })
      .then(act("insert", { ...NO_IN, f: 0, disp: 0, mid: 4, mt: 0 }))
      .expect(and { ids_of(st.els) == [1, 2], st.els.nth(0).pos == 3, st.els.nth(1).pos == 0 })
      .then(act("tail", { ...NO_IN, tail: 3 }))
      .then(act("edit", { ...NO_IN, f: 0, t: 3, ins: 3 }))
      .expect(and { ids_of(st.els) == [1], st.els.nth(0).pos == 3, length(st.text) == 11 })
      .then(act("edit", { ...NO_IN, f: 1, t: 3, ins: 0 }))
      .expect(and { not(res.ok), st == pre })
      .then(act("edit", { ...NO_IN, f: 3, t: 3, ins: 3 }))
      .expect(and { st.els.nth(0).pos == 6, length(st.text) == 14 })
      .then(act("edit", { ...NO_IN, f: 6, t: 9, ins: 0 }))
      .expect(and { length(st.els) == 0, res.ok })
      .then(act("insert", { ...NO_IN, f: 100, disp: 1, mid: 5, mt: 1 }))
      .expect(and { res.id == 3, st.next == 4, st.els.nth(0).pos == length(st.text) - 3 })

  // Closed prefix: append scan, plain tail growth, general edit reset.
  run prefix_run =
    init
      .then(act("tail", { ...NO_IN, tail: 5 }))
      .then(act("add", { ...NO_IN, f: 0, t: 3, incl: true, bold: 1, fsz: -1, col: -1 }))
      .then(act("add", { ...NO_IN, f: 0, t: 3, incl: false, bold: 1, fsz: -1, col: -1 }))
      .then(act("add", { ...NO_IN, f: 0, t: 3, incl: true, bold: 0, fsz: -1, col: -1 }))
      .then(act("append", { ...NO_IN, disp: 1, mid: 5, mt: 0 }))
      .expect(and { st.prefix == 0, st.spans.nth(0).hi == 6, st.spans.nth(1).hi == 3, st.spans.nth(2).hi == 6 })
      .then(act("append", { ...NO_IN, disp: 1, mid: 2, mt: 0 }))
      .expect(and { st.prefix == 0, st.spans.nth(0).hi == 9, st.spans.nth(2).hi == 9 })
      .then(act("tail", { ...NO_IN, tail: 1 }))
      .then(act("append", { ...NO_IN, disp: 0, mid: 4, mt: 2 }))
      .expect(and { st.prefix == 3, st.spans.nth(0).hi == 9 })
      .then(act("append", { ...NO_IN, disp: 0, mid: 4, mt: 2 }))
      .expect(and { st.prefix == 3, st.spans.nth(2).hi == 9 })
      .then(act("add", { ...NO_IN, f: 0, t: 24 - 6 - 3 - 3, incl: true, bold: 1, fsz: -1, col: -1 }))
      .then(act("edit", { ...NO_IN, f: 3, t: 0 + 3, ins: 4 }))
      .expect(and { st.prefix == 0, res.ok })

  // Style clamps, sparse ordered blocks, last write wins, rejected spans.
  run styles_run =
    init
      .then(act("tail", { ...NO_IN, tail: 6 }))
      .then(act("add", { ...NO_IN, f: 0, t: 2, incl: false, bold: 0, fsz: 900, col: 1 }))
      .expect(and { res.ok, st.spans.nth(0).fsz == 400, st.spans.nth(0).bold == 0 })
      .then(act("add", { ...NO_IN, f: 1, t: 2, incl: true, bold: -1, fsz: 0, col: 0 }))
      .expect(st.spans.nth(1).fsz == 1)
      .then(act("add", { ...NO_IN, f: 2, t: 2, incl: true, bold: 1, fsz: 5, col: 0 }))
      .expect(and { not(res.ok), st == pre })
      .then(act("add", { ...NO_IN, f: 0, t: 3, incl: true, bold: 1, fsz: 5, col: 0 }))
      .expect(and { not(res.ok), length(st.spans) == 2 })
      .then(act("block", { ...NO_IN, line: 3, bl: 1 }))
      .expect(and { st.blocks.nth(0).ind == 4000, st.blocks.nth(0).sb == 0, st.blocks.nth(0).lvl == 6, st.blocks.nth(0).bg == 3 })
      .then(act("block", { ...NO_IN, line: MAXU, bl: 0 }))
      .then(act("block", { ...NO_IN, line: 0, bl: 3 }))
      .then(act("block", { ...NO_IN, line: 3, bl: 2 }))
      .expect(and {
        length(st.blocks) == 3,
        st.blocks.nth(0).line == 0, st.blocks.nth(1).line == 3, st.blocks.nth(2).line == MAXU,
        st.blocks.nth(1).align == 3, st.blocks.nth(1).bg == 0, st.blocks.nth(0).ind == 0,
      })
      .then(act("insert", { ...NO_IN, f: 0, disp: 0, mid: 1, mt: 2 }))
      .expect(and { st.els.nth(0).mw == 4000, st.els.nth(0).mh == 1, st.els.nth(0).ma == 0, length(st.blocks) == 3 })
      .then(act("insert", { ...NO_IN, f: 0, disp: 1, mid: 0, mt: 1 }))
      .expect(and { st.els.nth(1).mw == 1, st.els.nth(1).mh == 10000, st.els.nth(1).ma == 10000 })

  // Playback: every transition, legacy independence, side-table pruning.
  run playback_run =
    init
      .then(act("insert", { ...NO_IN, f: 0, disp: 0, mid: 3, mt: 0 }))
      .then(act("insert", { ...NO_IN, f: 0, disp: 1, mid: 2, mt: 3 }))
      .expect(and { ids_of(st.els) == [1, 2], st.els.nth(1).pos == 0, st.els.nth(0).pos == 3 })
      .then(act("pb_play", { ...NO_IN, tid: 1 }))
      .expect(and { res.found, st.pbs.get(1).st == 0, not(res.ctl) })
      .then(act("pb_loaded", { ...NO_IN, tid: 1, d: 1000, r: 10 }))
      .expect(and { st.pbs.get(1).last == 9, res.ctl, res.pms == 0 })
      .then(act("pb_seek", { ...NO_IN, tid: 1, x: 1000 }))
      .expect(and { res.slot == 9, res.pms == 900 })
      .then(act("pb_seek", { ...NO_IN, tid: 1, x: 550 }))
      .expect(res.slot == 5)
      .then(act("pb_loaded", { ...NO_IN, tid: 1, d: 1001, r: 10 }))
      .expect(and { st.pbs.get(1).last == 10, not(st.pbs.get(1).ex), st.pbs.get(1).ps == 5 })
      .then(act("pb_loaded", { ...NO_IN, tid: 1, d: 1000, r: 3 }))
      .then(act("pb_play", { ...NO_IN, tid: 1 }))
      .then(act("pb_presented", { ...NO_IN, tid: 1, x: 1 }))
      .then(act("pb_pause", { ...NO_IN, tid: 1 }))
      .then(act("pb_play", { ...NO_IN, tid: 1 }))
      .expect(and { res.pms == 333, st.pbs.get(1).st == 3 })
      .then(act("pb_begin", { ...NO_IN, tid: 1 }))
      .expect(and { not(res.ctl), st.pbs.get(1).st == 1, st.pbs.get(1).rst == 3 })
      .then(act("pb_presented", { ...NO_IN, tid: 1, x: 1 }))
      .expect(st.pbs.get(1).st == 3)
      .then(act("pb_end", { ...NO_IN, tid: 1, has: true, x: 9 }))
      .expect(and { st.pbs.get(1).st == 5, st.pbs.get(1).ex, st.pbs.get(1).last == 9, st.pbs.get(1).ps == 9 })
      .then(act("pb_play", { ...NO_IN, tid: 1 }))
      .expect(and { st.pbs.get(1).ps == 0, st.pbs.get(1).st == 3 })
      .then(act("pb_end", { ...NO_IN, tid: 1, has: false }))
      .expect(and { st.pbs.get(1).st == 6, st.pbs.get(1).rs == 3, st.pbs.get(1).ex, not(res.ctl) })
      .then(act("pb_seek", { ...NO_IN, tid: 1, x: 5000 }))
      .expect(and { st.pbs.get(1).st == 6, res.slot == 9 })
      .then(act("toggle", { ...NO_IN, tid: 1 }))
      .expect(and { not(res.tog), not(st.els.nth(0).playing), st.pbs.get(1).st == 6 })
      .then(act("seek_video", { ...NO_IN, tid: 1, x: MAXU }))
      .expect(st.els.nth(0).vpos == 5)
      .then(act("toggle", { ...NO_IN, tid: 100 }))
      .expect(and { not(res.tog), not(res.found) })
      .then(act("pb_play", { ...NO_IN, tid: 100 }))
      .expect(not(res.found))
      .then(act("pb_loaded", { ...NO_IN, tid: 2, d: MAXU, r: MAXR }))
      .expect(and { st.pbs.get(2).last == MAXU, res.pms == 0 })
      .then(act("pb_presented", { ...NO_IN, tid: 2, x: MAXU }))
      .then(act("pb_loaded", { ...NO_IN, tid: 2, d: 0, r: 1 }))
      .expect(and { st.pbs.get(2).last == 0, st.pbs.get(2).ps == MAXU, res.pms == MAXU })
      .then(act("edit", { ...NO_IN, f: 0, t: 3, ins: 0 }))
      .expect(and { ids_of(st.els) == [1], st.pbs.keys() == Set(1), st.pbs.get(1).st == 6 })
      .then(act("edit", { ...NO_IN, f: 0, t: 3, ins: 0 }))
      .expect(and { length(st.els) == 0, st.pbs.keys() == Set() })

  // Failure reasons, repeated loading, stale resume and leaving Unavailable.
  run failure_resume_run =
    init
      .then(act("insert", { ...NO_IN, f: 0, disp: 0, mid: 2, mt: 0 }))
      .then(act("pb_loaded", { ...NO_IN, tid: 1, d: 100, r: 10 }))
      .then(act("pb_failed", { ...NO_IN, tid: 1, rs: 2 }))
      .expect(and { st.pbs.get(1).st == 6, st.pbs.get(1).rs == 2, not(res.ctl) })
      .then(act("pb_begin", { ...NO_IN, tid: 1 }))
      .expect(and { st.pbs.get(1).st == 1, st.pbs.get(1).rs == -1, st.pbs.get(1).rst == 6, st.pbs.get(1).rrs == 2 })
      .then(act("pb_begin", { ...NO_IN, tid: 1 }))
      .expect(and { st.pbs.get(1).rst == 6, st.pbs.get(1).rrs == 2 })
      .then(act("pb_presented", { ...NO_IN, tid: 1, x: 7 }))
      .expect(and { st.pbs.get(1).st == 6, st.pbs.get(1).rs == 2, st.pbs.get(1).rrs == 2, st.pbs.get(1).ps == 7 })
      .then(act("pb_failed", { ...NO_IN, tid: 1, rs: 0 }))
      .expect(and { st.pbs.get(1).st == 6, st.pbs.get(1).rs == 0 })
      .then(act("pb_begin", { ...NO_IN, tid: 1 }))
      .then(act("pb_failed", { ...NO_IN, tid: 1, rs: 1 }))
      .expect(and { st.pbs.get(1).st == 6, st.pbs.get(1).rs == 1, st.pbs.get(1).rrs == 0 })
      .then(act("pb_begin", { ...NO_IN, tid: 1 }))
      .then(act("pb_presented", { ...NO_IN, tid: 1, x: 2 }))
      .expect(and { st.pbs.get(1).st == 6, st.pbs.get(1).rs == 1 })
      .then(act("pb_loaded", { ...NO_IN, tid: 1, d: 100, r: 10 }))
      .expect(and { st.pbs.get(1).st == 2, st.pbs.get(1).rs == -1, st.pbs.get(1).rst == 6, st.pbs.get(1).rrs == 1, st.pbs.get(1).ps == 2 })
      .then(act("pb_begin", { ...NO_IN, tid: 1 }))
      .then(act("pb_end", { ...NO_IN, tid: 1, has: false }))
      .then(act("pb_presented", { ...NO_IN, tid: 1, x: 4 }))
      .expect(and { st.pbs.get(1).st == 6, st.pbs.get(1).rs == 3, st.pbs.get(1).rst == 2 })
      .then(act("reset", NO_IN))
      .expect(st == EMPTY)
}
