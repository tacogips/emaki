// Bounded, implementation-independent model of the emaki_stream Stream.
//
// Bytes are literal lists (UTF-8 of the catalog texts below, written by hand,
// not derived from the Odin replay catalog). Scalar boundaries are decided
// from the bytes: offset i is a boundary iff i = 0, i = length, or byte i is
// not a continuation byte (0x80..0xBF). The model is a plain scan over a list
// of entries: it does not index by id, so it restates the Rust semantics
// rather than the dense-lookup implementation.
//
//   key  text            bytes
//   0    ""              []
//   1    "a"             [97]
//   2    "漢"            [230, 188, 162]
//   3    "😀"            [240, 159, 152, 128]
//   4    "U+FFFC"        [239, 191, 188]
//   5    NUL             [0]
//   6    "ab"            [97, 98]
//
// Roles: 0 System, 1 User, 2 Assistant. Modes: 0 Normal, 1 Insert, (2..5 other
// Vim modes are representable but unreachable). The post-state records the
// operation, all inputs (canonical zeros for unused ones), the optional result
// and a witness copy of the pre-state, so every transition property is a
// predicate over one state.
//
// Bounds (inputs are disabled, never truncated, when they would exceed them):
// composer <= 8 bytes, each entry <= 8 bytes, <= 4 entries.
module stream {
  type Entry = { id: int, role: int, content: List[int], streaming: bool }
  type St = {
    entries: List[Entry],
    next_id: int,
    composer: List[int],
    sel_a: int,
    sel_h: int,
    has_nav: bool,
    nav: int,
    mode: int,
  }
  type In = { ef: int, et: int, ins: int, sa: int, sh: int, id: int, chunk: int, idx: int }
  type Res = { has_ret: bool, ret: int, applied: bool }

  pure val TEXTS: List[List[int]] = [[], [97], [230, 188, 162], [240, 159, 152, 128], [239, 191, 188], [0], [97, 98]]
  pure val MAXB = 8
  pure val MAXE = 4
  pure val EMPTY: St = {
    entries: [], next_id: 0, composer: [], sel_a: 0, sel_h: 0, has_nav: false, nav: 0, mode: 1,
  }
  pure val NO_IN: In = { ef: 0, et: 0, ins: 0, sa: 0, sh: 0, id: 0, chunk: 0, idx: 0 }
  pure val NO_RES: Res = { has_ret: false, ret: 0, applied: false }

  var op: str
  var inp: In
  var st: St
  var pre: St
  var res: Res

  // ----- pure helpers -----

  pure def min2(a: int, b: int): int = if (a < b) a else b
  pure def text(k: int): List[int] = TEXTS.nth(k)
  pure def isCont(b: int): bool = b >= 128 and b < 192
  pure def isBoundary(c: List[int], i: int): bool =
    i == 0 or i == length(c) or (i < length(c) and not(isCont(c.nth(i))))
  pure def editOk(c: List[int], f: int, t: int): bool =
    f <= t and t <= length(c) and isBoundary(c, f) and isBoundary(c, t)
  pure def splice(c: List[int], f: int, t: int, ins: List[int]): List[int] =
    c.slice(0, f).concat(ins).concat(c.slice(t, length(c)))
  pure def total(s: St): int = length(s.composer) + s.entries.foldl(0, (a, e) => a + length(e.content))
  pure def liveMatch(e: Entry, id: int): bool = e.id == id and e.streaming
  pure def anyLive(es: List[Entry], id: int): bool = es.foldl(false, (a, e) => a or liveMatch(e, id))
  pure def anyId(es: List[Entry], id: int): bool = es.foldl(false, (a, e) => a or e.id == id)

  pure def doEdit(s: St, f: int, t: int, ins: List[int], a: int, h: int): St =
    if (editOk(s.composer, f, t)) {
      val c = splice(s.composer, f, t, ins)
      { ...s, composer: c, sel_a: min2(a, length(c)), sel_h: min2(h, length(c)) }
    } else s

  pure def doSubmit(s: St): St =
    if (length(s.composer) == 0) s
    else {
      ...s,
      entries: s.entries.append({ id: s.next_id, role: 1, content: s.composer, streaming: false }),
      next_id: s.next_id + 1,
      composer: [],
      sel_a: 0,
      sel_h: 0,
    }

  pure def doStart(s: St): St = {
    ...s,
    entries: s.entries.append({ id: s.next_id, role: 2, content: [], streaming: true }),
    next_id: s.next_id + 1,
  }

  pure def doAppend(s: St, id: int, chunk: List[int]): St = {
    ...s,
    entries: s.entries.foldl([], (acc, e) =>
      acc.append(if (liveMatch(e, id)) { ...e, content: e.content.concat(chunk) } else e)),
  }

  pure def doFinish(s: St, id: int): St = {
    ...s,
    entries: s.entries.foldl([], (acc, e) =>
      acc.append(if (e.id == id) { ...e, streaming: false } else e)),
  }

  pure def doNav(s: St, idx: int): St =
    if (length(s.entries) == 0) s
    else { ...s, has_nav: true, nav: min2(idx, length(s.entries) - 1), mode: 0 }

  // ----- actions -----

  action post(o: str, i: In, n: St, r: Res): bool = all {
    op' = o,
    inp' = i,
    st' = n,
    pre' = st,
    res' = r,
  }

  action init = all {
    op' = "init",
    inp' = NO_IN,
    st' = EMPTY,
    pre' = EMPTY,
    res' = NO_RES,
  }

  action editA(f: int, t: int, k: int, a: int, h: int): bool = all {
    // Reject only inputs that would leave the model bounds; invalid edits stay.
    or { not(editOk(st.composer, f, t)), length(st.composer) - (t - f) + length(text(k)) <= MAXB },
    post(
      "edit",
      { ef: f, et: t, ins: k, sa: a, sh: h, id: 0, chunk: 0, idx: 0 },
      doEdit(st, f, t, text(k), a, h),
      { has_ret: false, ret: 0, applied: editOk(st.composer, f, t) },
    ),
  }

  action submitA: bool = all {
    or { length(st.composer) == 0, length(st.entries) < MAXE },
    post(
      "submit",
      NO_IN,
      doSubmit(st),
      { has_ret: length(st.composer) > 0, ret: if (length(st.composer) > 0) st.next_id else 0, applied: length(st.composer) > 0 },
    ),
  }

  action startA: bool = all {
    length(st.entries) < MAXE,
    post("start", NO_IN, doStart(st), { has_ret: true, ret: st.next_id, applied: true }),
  }

  action appendA(id: int, k: int): bool = all {
    or { not(anyLive(st.entries, id)), st.entries.foldl(true, (a, e) => a and (not(liveMatch(e, id)) or length(e.content) + length(text(k)) <= MAXB)) },
    post(
      "append",
      { ef: 0, et: 0, ins: 0, sa: 0, sh: 0, id: id, chunk: k, idx: 0 },
      doAppend(st, id, text(k)),
      { has_ret: false, ret: 0, applied: anyLive(st.entries, id) },
    ),
  }

  action finishA(id: int): bool = post(
    "finish",
    { ef: 0, et: 0, ins: 0, sa: 0, sh: 0, id: id, chunk: 0, idx: 0 },
    doFinish(st, id),
    { has_ret: false, ret: 0, applied: anyId(st.entries, id) },
  )

  action navA(idx: int): bool = post(
    "nav",
    { ef: 0, et: 0, ins: 0, sa: 0, sh: 0, id: 0, chunk: 0, idx: idx },
    doNav(st, idx),
    { has_ret: false, ret: 0, applied: length(st.entries) > 0 },
  )

  action step = {
    nondet f = 0.to(10).oneOf()
    nondet t = 0.to(10).oneOf()
    nondet k = 0.to(6).oneOf()
    nondet a = Set(0, 1, 2, 3, 4, 5, 9, 100).oneOf()
    nondet h = Set(0, 1, 2, 3, 4, 5, 9, 100).oneOf()
    nondet id = Set(0, 1, 2, 3, 4, 5, 99).oneOf()
    nondet idx = Set(0, 1, 2, 3, 5, 1000).oneOf()
    any {
      editA(f, t, k, a, h),
      submitA,
      startA,
      appendA(id, k),
      finishA(id),
      navA(idx),
    }
  }

  // ----- invariants -----

  // Rust is_well_formed.
  pure def wfRust(s: St): bool =
    s.sel_a <= length(s.composer) and s.sel_h <= length(s.composer) and
    s.entries.indices().forall(i =>
      s.entries.nth(i).id < s.next_id and
      s.entries.indices().forall(j => j == i or s.entries.nth(j).id != s.entries.nth(i).id))

  // Stronger reachable invariant.
  pure def reachInv(s: St): bool =
    wfRust(s) and
    s.next_id == length(s.entries) and
    s.entries.indices().forall(i => s.entries.nth(i).id == i) and
    s.entries.indices().forall(i => s.entries.nth(i).streaming implies s.entries.nth(i).role == 2) and
    s.entries.indices().forall(i => s.entries.nth(i).role != 0) and
    (if (s.has_nav) s.nav < length(s.entries) and s.mode == 0 else s.nav == 0) and
    length(s.composer) <= MAXB

  // Transition checks of the post-state `st` against the witness `pre` and inputs.
  pure def transOk(o: str, i: In, p: St, n: St, r: Res): bool =
    if (o == "init") n == EMPTY and r == NO_RES
    else if (o == "edit") {
      val ins = text(i.ins)
      if (editOk(p.composer, i.ef, i.et)) {
        val c = splice(p.composer, i.ef, i.et, ins)
        r.applied and not(r.has_ret) and
        n.composer == c and
        c.slice(0, i.ef) == p.composer.slice(0, i.ef) and
        c.slice(i.ef + length(ins), length(c)) == p.composer.slice(i.et, length(p.composer)) and
        total(n) + (i.et - i.ef) == total(p) + length(ins) and
        n.sel_a == min2(i.sa, length(c)) and n.sel_h == min2(i.sh, length(c)) and
        n.entries == p.entries and n.next_id == p.next_id and
        n.has_nav == p.has_nav and n.nav == p.nav and n.mode == p.mode
      } else n == p and not(r.applied) and not(r.has_ret)
    }
    else if (o == "submit") {
      if (length(p.composer) == 0) n == p and not(r.has_ret) and not(r.applied)
      else
        r.has_ret and r.ret == p.next_id and
        length(n.entries) == length(p.entries) + 1 and
        n.entries.slice(0, length(p.entries)) == p.entries and
        n.entries.nth(length(p.entries)) == { id: p.next_id, role: 1, content: p.composer, streaming: false } and
        n.next_id == p.next_id + 1 and n.composer == [] and n.sel_a == 0 and n.sel_h == 0 and
        total(n) == total(p) and
        n.has_nav == p.has_nav and n.nav == p.nav and n.mode == p.mode
    }
    else if (o == "start") {
      r.has_ret and r.ret == p.next_id and
      length(n.entries) == length(p.entries) + 1 and
      n.entries.slice(0, length(p.entries)) == p.entries and
      n.entries.nth(length(p.entries)) == { id: p.next_id, role: 2, content: [], streaming: true } and
      n.next_id == p.next_id + 1 and
      n.composer == p.composer and n.sel_a == p.sel_a and n.sel_h == p.sel_h and
      total(n) == total(p) and
      n.has_nav == p.has_nav and n.nav == p.nav and n.mode == p.mode
    }
    else if (o == "append") {
      length(n.entries) == length(p.entries) and
      n.next_id == p.next_id and n.composer == p.composer and n.sel_a == p.sel_a and n.sel_h == p.sel_h and
      n.has_nav == p.has_nav and n.nav == p.nav and n.mode == p.mode and
      r.applied == anyLive(p.entries, i.id) and not(r.has_ret) and
      p.entries.indices().forall(j => {
        val pe = p.entries.nth(j)
        val ne = n.entries.nth(j)
        if (liveMatch(pe, i.id)) ne == { ...pe, content: pe.content.concat(text(i.chunk)) } else ne == pe
      }) and
      total(n) == total(p) + (p.entries.foldl(0, (a, e) => a + (if (liveMatch(e, i.id)) 1 else 0))) * length(text(i.chunk))
    }
    else if (o == "finish") {
      length(n.entries) == length(p.entries) and
      n.next_id == p.next_id and n.composer == p.composer and n.sel_a == p.sel_a and n.sel_h == p.sel_h and
      n.has_nav == p.has_nav and n.nav == p.nav and n.mode == p.mode and
      r.applied == anyId(p.entries, i.id) and not(r.has_ret) and
      p.entries.indices().forall(j => {
        val pe = p.entries.nth(j)
        val ne = n.entries.nth(j)
        if (pe.id == i.id) ne == { ...pe, streaming: false } else ne == pe
      }) and
      total(n) == total(p)
    }
    else if (o == "nav") {
      n.entries == p.entries and n.next_id == p.next_id and n.composer == p.composer and
      n.sel_a == p.sel_a and n.sel_h == p.sel_h and not(r.has_ret) and
      total(n) == total(p) and
      (if (length(p.entries) == 0) n == p and not(r.applied)
       else r.applied and n.has_nav and n.nav == min2(i.idx, length(p.entries) - 1) and n.mode == 0)
    }
    else false

  val safe = reachInv(st) and reachInv(pre) and transOk(op, inp, pre, st, res)

  // ----- deterministic witnesses -----

  // Interior selection offsets are accepted while interior edit offsets are not.
  run boundary_run = init
    .then(editA(0, 0, 1, 0, 0))
    .then(editA(1, 1, 2, 0, 0))
    .then(editA(4, 4, 3, 0, 0))
    .expect(st.composer == [97, 230, 188, 162, 240, 159, 152, 128])
    .then(editA(2, 2, 1, 7, 7))
    .expect(st.composer == [97, 230, 188, 162, 240, 159, 152, 128] and st.sel_a == 0 and st.sel_h == 0 and not(res.applied))
    .then(editA(0, 0, 0, 2, 100))
    .expect(res.applied and st.sel_a == 2 and st.sel_h == 8 and length(st.composer) == 8)
    .then(editA(1, 4, 1, 99, 2))
    .expect(res.applied and st.composer == [97, 97, 240, 159, 152, 128] and st.sel_a == 6 and st.sel_h == 2)

  run empty_run = init
    .then(submitA)
    .expect(st == EMPTY and not(res.has_ret) and not(res.applied))
    .then(navA(0))
    .expect(st == EMPTY and not(res.applied))
    .then(navA(1000))
    .expect(st == EMPTY and not(res.applied) and not(st.has_nav) and st.mode == 1)

  run nav_persist_run = init
    .then(startA)
    .then(startA)
    .then(navA(1000))
    .expect(st.has_nav and st.nav == 1 and st.mode == 0)
    .then(editA(0, 0, 1, 1, 1))
    .then(submitA)
    .expect(res.has_ret and res.ret == 2 and length(st.entries) == 3 and st.nav == 1 and st.mode == 0 and st.composer == [])

  run interleaved_run = init
    .then(startA)
    .then(startA)
    .then(appendA(0, 1))
    .then(appendA(1, 2))
    .then(editA(0, 0, 6, 0, 0))
    .then(submitA)
    .then(appendA(0, 1))
    .then(appendA(2, 1))
    .then(finishA(1))
    .then(appendA(1, 1))
    .expect(
      st.entries == [
        { id: 0, role: 2, content: [97, 97], streaming: true },
        { id: 1, role: 2, content: [230, 188, 162], streaming: false },
        { id: 2, role: 1, content: [97, 98], streaming: false },
      ] and st.next_id == 3 and not(res.applied)
    )
    .then(finishA(0))
    .expect(res.applied and not(st.entries.nth(0).streaming))

  run stale_run = init
    .then(startA)
    .then(finishA(0))
    .then(finishA(0))
    .expect(res.applied and not(st.entries.nth(0).streaming))
    .then(finishA(99))
    .expect(not(res.applied))
    .then(appendA(0, 1))
    .expect(not(res.applied) and st.entries.nth(0).content == [])
    .then(appendA(5, 1))
    .expect(not(res.applied) and st.next_id == 1 and length(st.entries) == 1)
}
