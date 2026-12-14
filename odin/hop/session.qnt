// Bounded, implementation-independent model of the Hop session reducer
// (odin/hop/session.odin) over fixture documents. Written from the contract in
// design.md, not from the Odin code: labels are NOT produced by interval
// arithmetic here. A rank's label digits are (rank / 3^(d-1-p)) % 3 and the live
// set after typing a prefix is the filter of ranks whose leading digits equal it.
//
// Alphabet "abc" (radix 3), so scalar ids: 0 'a', 1 'b', 2 'c', 3 'x', 4 ' ',
// 5 'z', 6 invalid (a surrogate, never a Unicode scalar). Depth is the least d
// with 3^d >= n.
//
// Fixture documents (head = selection head = byte 0, all rows, no filter):
//   0 "a b c d e f"             words 2,4,6,8,10; spaces 1,3,5,7,9; 'c' at 4
//   1 "ab\ncd\nef"              words 3,6; lines 3,6; 'c' at 3; 'b' at 1
//   2 "xy ab"                   one word (3); 'a' at 3, 'b' at 4, ' ' at 2
//   3 "a a a a a a a a a a a a" 11 words 2..22 (depth 3); 11 spaces 1..21
//   4 "a b c d e"               words 2,4,6,8 (four targets: aa ab ac ba)
// The expected ranked targets below are written by hand (nearest first).
//
// Every post-state records the op and ALL inputs (unused ones reset to 0), the
// session state `s` (derived observables dp, us, lv, sf included), the document
// revision `rev` (bumped by `bump`, a stand-in for any edit) and whether the
// session generation matched at the time of the action (`fresh`).
// Ops: init, start(ikind, idoc), feed(isc), cancel, bump.
//
// Result kinds (res.k): 0 pending, 1 jump, 2 cancel, 3 none yet.
// Cancel reasons (res.why): 1 empty, 2 miss, 3 requested, 4 stale, 5 invalid,
// 6 idle-feed.
module session {
  type Res = { k: int, b: int, why: int }

  type St = {
    phase: int, // 0 idle, 1 await query, 2 choosing
    kind: int, // 0 word, 1 line, 2 char
    doc: int,
    gen: int, // generation captured at start
    q: int, // Char query scalar id
    typed: List[int],
    tl: List[int], // ranked targets (bytes)
    sel: int, // host selection after the last Jump
    res: Res,
    dp: int, // observable: label depth (0 unless choosing)
    us: int, // observable: consumed depth
    lv: List[int], // observable: live target bytes in rank order
    sf: List[List[int]], // observable: untyped suffix digits per live target
  }

  var op: str
  var ikind: int
  var idoc: int
  var isc: int
  var s: St
  var rev: int
  var fresh: bool

  pure def pw(b: int, e: int): int = range(0, e).foldl(1, (acc, _x) => acc * b)

  // Least d >= 1 with 3^d >= n (n >= 2 here).
  pure def depth(n: int): int =
    if (n <= 3) 1 else if (n <= 9) 2 else if (n <= 27) 3 else 4

  pure def digit(r: int, p: int, d: int): int = (r / pw(3, d - 1 - p)) % 3

  pure def fix0(kd: int, q: int): List[int] =
    if (kd == 0) [2, 4, 6, 8, 10]
    else if (kd == 1) []
    else if (q == 1) [2]
    else if (q == 2) [4]
    else if (q == 4) [1, 3, 5, 7, 9]
    else []

  pure def fix1(kd: int, q: int): List[int] =
    if (kd == 0) [3, 6]
    else if (kd == 1) [3, 6]
    else if (q == 2) [3]
    else if (q == 1) [1]
    else []

  pure def fix2(kd: int, q: int): List[int] =
    if (kd == 0) [3]
    else if (kd == 1) []
    else if (q == 0) [3]
    else if (q == 1) [4]
    else if (q == 4) [2]
    else []

  pure def fix3(kd: int, q: int): List[int] =
    if (kd == 0) [2, 4, 6, 8, 10, 12, 14, 16, 18, 20, 22]
    else if (kd == 1) []
    else if (q == 4) [1, 3, 5, 7, 9, 11, 13, 15, 17, 19, 21]
    else if (q == 0) [2, 4, 6, 8, 10, 12, 14, 16, 18, 20, 22]
    else []

  pure def fix4(kd: int, q: int): List[int] =
    if (kd == 0) [2, 4, 6, 8]
    else if (kd == 1) []
    else if (q == 1) [2]
    else if (q == 2) [4]
    else if (q == 4) [1, 3, 5, 7]
    else []

  pure def fixture(d: int, kd: int, q: int): List[int] =
    if (d == 0) fix0(kd, q)
    else if (d == 1) fix1(kd, q)
    else if (d == 2) fix2(kd, q)
    else if (d == 3) fix3(kd, q)
    else fix4(kd, q)

  // Ranks whose leading digits equal the typed prefix.
  pure def live_ranks(tl: List[int], typed: List[int]): List[int] =
    range(0, tl.length()).select(r => typed.indices().forall(p => digit(r, p, depth(tl.length())) == typed.nth(p)))

  pure def suffix_of(r: int, used: int, d: int): List[int] =
    range(used, d).foldl([], (acc, p) => acc.append(digit(r, p, d)))

  pure def obs(t: St, lr: List[int]): St = {
    ...t,
    dp: depth(t.tl.length()),
    us: t.typed.length(),
    lv: lr.foldl([], (acc, r) => acc.append(t.tl.nth(r))),
    sf: lr.foldl([], (acc, r) => acc.append(suffix_of(r, t.typed.length(), depth(t.tl.length())))),
  }

  pure def with_obs(t: St): St =
    if (t.phase == 2) obs(t, live_ranks(t.tl, t.typed))
    else { ...t, dp: 0, us: 0, lv: [], sf: [] }

  pure def idle_st(t: St, r: Res): St = { ...t, phase: 0, typed: [], tl: [], q: 0, res: r }

  pure def cancel_res(why: int): Res = { k: 2, b: 0, why: why }

  // Collection result: zero cancels, one jumps (and moves the selection), many choose.
  pure def begin(t: St, ts: List[int]): St =
    if (ts.length() == 0) idle_st(t, cancel_res(1))
    else if (ts.length() == 1) { ...idle_st(t, { k: 1, b: ts.nth(0), why: 0 }), sel: ts.nth(0) }
    else { ...t, phase: 2, typed: [], tl: ts, res: { k: 0, b: 0, why: 0 } }

  pure def start(t: St, r: int, kd: int, d: int): St = {
    val base = { ...t, kind: kd, doc: d, gen: r, typed: [], tl: [], q: 0 }
    if (kd == 2) { ...base, phase: 1, res: { k: 0, b: 0, why: 0 } }
    else begin(base, fixture(d, kd, 0))
  }

  pure def narrow(t: St, sc: int): St = {
    val typed2 = t.typed.append(sc)
    val lr = live_ranks(t.tl, typed2)
    val d = depth(t.tl.length())
    if (lr.length() == 0) idle_st(t, cancel_res(2))
    else if (typed2.length() == d) { ...idle_st(t, { k: 1, b: t.tl.nth(lr.nth(0)), why: 0 }), sel: t.tl.nth(lr.nth(0)) }
    else { ...t, typed: typed2, res: { k: 0, b: 0, why: 0 } }
  }

  pure def feed(t: St, r: int, sc: int): St =
    if (t.phase == 0) { ...t, res: cancel_res(6) }
    else if (t.gen != r) idle_st(t, cancel_res(4))
    else if (sc == 6) idle_st(t, cancel_res(5))
    else if (t.phase == 1) begin({ ...t, q: sc }, fixture(t.doc, 2, sc))
    else if (sc > 2) idle_st(t, cancel_res(2))
    else narrow(t, sc)

  pure def cancel(t: St): St =
    if (t.phase == 0) t else idle_st(t, cancel_res(3))

  pure val blank: St = {
    phase: 0, kind: 0, doc: 0, gen: 0, q: 0, typed: [], tl: [], sel: 0,
    res: { k: 3, b: 0, why: 0 }, dp: 0, us: 0, lv: [], sf: [],
  }

  action init = all {
    s' = with_obs(blank),
    rev' = 0,
    op' = "init",
    ikind' = 0,
    idoc' = 0,
    isc' = 0,
    fresh' = true,
  }

  action start_with(kd: int, d: int): bool = all {
    s' = with_obs(start(s, rev, kd, d)),
    rev' = rev,
    op' = "start",
    ikind' = kd,
    idoc' = d,
    isc' = 0,
    fresh' = true,
  }

  action feed_with(sc: int): bool = all {
    s' = with_obs(feed(s, rev, sc)),
    rev' = rev,
    op' = "feed",
    ikind' = 0,
    idoc' = 0,
    isc' = sc,
    fresh' = (s.phase == 0 or s.gen == rev),
  }

  action cancel_with: bool = all {
    s' = with_obs(cancel(s)),
    rev' = rev,
    op' = "cancel",
    ikind' = 0,
    idoc' = 0,
    isc' = 0,
    fresh' = true,
  }

  action bump_with: bool = all {
    rev < 3,
    s' = s,
    rev' = rev + 1,
    op' = "bump",
    ikind' = 0,
    idoc' = 0,
    isc' = 0,
    fresh' = true,
  }

  action step = any {
    nondet kd = 0.to(2).oneOf()
    nondet d = 0.to(4).oneOf()
    start_with(kd, d),
    nondet sc = 0.to(6).oneOf()
    feed_with(sc),
    cancel_with,
    bump_with,
  }

  // ---- invariants (independent of the implementation) ----------------------

  val idle_clean = s.phase != 0 or (s.typed.length() == 0 and s.tl.length() == 0 and s.lv.length() == 0 and s.sf.length() == 0)
  val await_clean = s.phase != 1 or (
    s.typed.length() == 0 and s.tl.length() == 0 and s.lv.length() == 0 and s.sf.length() == 0 and
    s.dp == 0 and s.us == 0
  )
  val choosing_ok = s.phase != 2 or (
    s.tl.length() >= 2 and s.typed.length() < s.dp and s.lv.length() >= 1 and
    s.sf.indices().forall(i => s.sf.nth(i).length() == s.dp - s.us and s.sf.nth(i).length() >= 1)
  )
  // Stable membership: while choosing, the targets are exactly the fixture's.
  val stable = s.phase != 2 or s.tl == fixture(s.doc, s.kind, s.q)
  // Live targets are an order-preserving subsequence of the targets: each is a member
  // and any two keep their relative rank order.
  val live_member =
    s.lv.indices().forall(i => s.tl.indices().exists(j => s.tl.nth(j) == s.lv.nth(i))) and
    s.lv.indices().forall(i =>
      s.lv.indices().forall(i2 =>
        i >= i2 or s.tl.indices().exists(j =>
          s.tl.indices().exists(j2 => j < j2 and s.tl.nth(j) == s.lv.nth(i) and s.tl.nth(j2) == s.lv.nth(i2))
        )
      )
    )
  // No stale jump: a Jump after a feed requires an unchanged generation.
  val no_stale_jump = s.res.k != 1 or fresh
  // A jump is a member of the fixture's targets and is the selection.
  // (The query is cleared when the session ends, so membership is over every query.)
  val jump_member = s.res.k != 1 or (
    s.sel == s.res.b and
    0.to(6).exists(q => fixture(s.doc, s.kind, q).indices().exists(j => fixture(s.doc, s.kind, q).nth(j) == s.res.b))
  )
  val phase_ok = s.phase >= 0 and s.phase <= 2
  val safe = phase_ok and idle_clean and await_clean and choosing_ok and stable and live_member and no_stale_jump and jump_member

  // ---- named cases ----------------------------------------------------------
  run immediateSingletonJumpTest = init.then(start_with(0, 2)).expect(s.res.k == 1 and s.res.b == 3 and s.phase == 0 and s.sel == 3)
  run zeroTargetsCancelTest = init.then(start_with(0, 2)).then(start_with(1, 2)).expect(s.res.k == 2 and s.res.why == 1 and s.phase == 0)
  run wordDepthTwoTest = init.then(start_with(0, 0)).then(feed_with(0)).then(feed_with(1)).expect(s.res.k == 1 and s.res.b == 4 and s.phase == 0)
  run wordDepthTwoPendingTest = init.then(start_with(0, 0)).then(feed_with(0)).expect(s.phase == 2 and s.us == 1 and s.dp == 2 and s.lv == [2, 4, 6])
  run depthThreeTest = init.then(start_with(0, 3)).then(feed_with(0)).then(feed_with(0)).then(feed_with(0)).expect(s.res.k == 1 and s.res.b == 2)
  run charQueryTest = init.then(start_with(2, 0)).then(feed_with(4)).expect(s.phase == 2 and s.dp == 2 and s.lv == [1, 3, 5, 7, 9])
  run charSingletonTest = init.then(start_with(2, 0)).then(feed_with(2)).expect(s.res.k == 1 and s.res.b == 4 and s.sel == 4)
  run missCancelTest = init.then(start_with(0, 0)).then(feed_with(3)).expect(s.res.k == 2 and s.res.why == 2 and s.phase == 0)
  run partialSingletonTest = init.then(start_with(0, 4)).then(feed_with(1)).expect(s.phase == 2 and s.lv == [8] and s.sf == [[0]])
  run partialSingletonJumpTest = init.then(start_with(0, 4)).then(feed_with(1)).then(feed_with(0)).expect(s.res.k == 1 and s.res.b == 8)
  run escapeTest = init.then(start_with(0, 0)).then(cancel_with).expect(s.phase == 0 and s.res.k == 2 and s.res.why == 3)
  run escapeAwaitTest = init.then(start_with(2, 0)).then(cancel_with).expect(s.phase == 0 and s.res.why == 3)
  run idleFeedTest = init.then(feed_with(0)).expect(s.phase == 0 and s.res.why == 6)
  run staleChoosingTest = init.then(start_with(0, 0)).then(bump_with).then(feed_with(0)).expect(s.phase == 0 and s.res.why == 4 and s.sel == 0)
  run staleAwaitTest = init.then(start_with(2, 0)).then(bump_with).then(feed_with(2)).expect(s.phase == 0 and s.res.why == 4 and s.sel == 0)
  run invalidInputTest = init.then(start_with(0, 0)).then(feed_with(6)).expect(s.phase == 0 and s.res.why == 5)
  run restartReplacesTest = init.then(start_with(0, 0)).then(feed_with(0)).then(start_with(0, 3)).expect(s.phase == 2 and s.us == 0 and s.dp == 3)
  run lineKindTest = init.then(start_with(1, 1)).expect(s.phase == 2 and s.lv == [3, 6] and s.dp == 1)
  // Regression from seed 12345, trace 1. Character matches exclude the head.
  run docFourCTest = init.then(start_with(2, 4)).then(feed_with(2)).expect(s.res.k == 1 and s.sel == 4)
  run docFourBTest = init.then(start_with(2, 4)).then(feed_with(1)).expect(s.res.k == 1 and s.sel == 2)
  run docFourSpaceTest = init.then(start_with(2, 4)).then(feed_with(4)).expect(s.phase == 2 and s.lv == [1,3,5,7])
  run docZeroBTest = init.then(start_with(2, 0)).then(feed_with(1)).expect(s.res.k == 1 and s.sel == 2)
}
