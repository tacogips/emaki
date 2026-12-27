// Bounded, implementation-independent model of the Hop session reducer
// (odin/hop/session/session.odin) over fixture documents. Written from the contract in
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
// Ops: init, start(ikind, idoc), start_rust(ikind, idoc), start_rust_abc(idoc),
// feed(isc), cancel, bump.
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

  // Document 5 is 28 words "x x ... x " (56 bytes). Word targets are 2, 4, .. 54 (27 of
  // them, the head word at byte 0 is excluded). Space has 28 matches at 1, 3, .. 55.
  pure def fix5(kd: int, q: int): List[int] =
    if (kd == 0) range(1, 28).foldl([], (acc, i) => acc.append(2 * i))
    else if (kd == 1) []
    else if (q == 3) range(1, 28).foldl([], (acc, i) => acc.append(2 * i))
    else if (q == 4) range(0, 28).foldl([], (acc, i) => acc.append(2 * i + 1))
    else []

  pure def fixture(d: int, kd: int, q: int): List[int] =
    if (d == 0) fix0(kd, q)
    else if (d == 1) fix1(kd, q)
    else if (d == 2) fix2(kd, q)
    else if (d == 3) fix3(kd, q)
    else if (d == 4) fix4(kd, q)
    else fix5(kd, q)

  // ---- Rust label policy (kind 3 is Word and kind 4 is Line under it) -------
  //
  // Written as a direct port of the historical assign_labels, not from the interval
  // arithmetic of the implementation. Key ids are 100 + the index in the default
  // alphabet, so 125 is the last key. Start from all single keys and repeatedly
  // replace the last label by its children until there are enough, then truncate.
  // Typing filters the labels by prefix. A label that equals the typed keys jumps.
  pure val rust_alpha: List[int] = range(100, 126)

  // Kind 5 is Word under the Rust policy with the custom alphabet "abc", key ids 0..2.
  pure val abc_alpha: List[int] = [0, 1, 2]

  pure def alphabet_of(kd: int): List[int] = if (kd == 5) abc_alpha else rust_alpha

  pure def has_key(alpha: List[int], sc: int): bool = alpha.indices().exists(i => alpha.nth(i) == sc)

  pure def rust_step(alpha: List[int], ls: List[List[int]]): List[List[int]] = {
    val last = ls.nth(ls.length() - 1)
    ls.slice(0, ls.length() - 1).concat(alpha.foldl([], (acc, c) => acc.append(last.append(c))))
  }

  // Every expansion adds at least one label, so n rounds always suffice.
  pure def rust_labels(alpha: List[int], n: int): List[List[int]] = {
    val init = alpha.foldl([], (acc, c) => acc.append([c]))
    range(0, n).foldl(init, (ls, _x) => if (ls.length() >= n) ls else rust_step(alpha, ls)).slice(0, n)
  }

  pure def has_prefix(l: List[int], p: List[int]): bool =
    p.length() <= l.length() and p.indices().forall(i => l.nth(i) == p.nth(i))

  pure def rust_live(ls: List[List[int]], typed: List[int]): List[int] =
    range(0, ls.length()).select(r => has_prefix(ls.nth(r), typed))

  pure def fix_kind(kd: int): int = if (kd == 5) 0 else if (kd >= 3) kd - 3 else kd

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

  // Observables under the Rust policy: depth is the longest label and each live
  // suffix is its label after the typed keys.
  pure def rust_obs(t: St): St = {
    val ls = rust_labels(alphabet_of(t.kind), t.tl.length())
    val lr = rust_live(ls, t.typed)
    val u = t.typed.length()
    {
      ...t,
      dp: ls.foldl(0, (m, l) => if (l.length() > m) l.length() else m),
      us: u,
      lv: lr.foldl([], (acc, r) => acc.append(t.tl.nth(r))),
      sf: lr.foldl([], (acc, r) => acc.append(ls.nth(r).slice(u, ls.nth(r).length()))),
    }
  }

  pure def with_obs(t: St): St =
    if (t.phase == 2 and t.kind >= 3) rust_obs(t)
    else if (t.phase == 2) obs(t, live_ranks(t.tl, t.typed))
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
    else begin(base, fixture(d, fix_kind(kd), 0))
  }

  pure def narrow(t: St, sc: int): St = {
    val typed2 = t.typed.append(sc)
    val lr = live_ranks(t.tl, typed2)
    val d = depth(t.tl.length())
    if (lr.length() == 0) idle_st(t, cancel_res(2))
    else if (typed2.length() == d) { ...idle_st(t, { k: 1, b: t.tl.nth(lr.nth(0)), why: 0 }), sel: t.tl.nth(lr.nth(0)) }
    else { ...t, typed: typed2, res: { k: 0, b: 0, why: 0 } }
  }

  // Rust narrowing: filter by prefix. No label left misses, a label equal to the
  // typed keys jumps to its target, otherwise the typed keys stay pending.
  pure def narrow_rust(t: St, sc: int): St = {
    val ls = rust_labels(alphabet_of(t.kind), t.tl.length())
    val typed2 = t.typed.append(sc)
    val lr = rust_live(ls, typed2)
    val done = lr.select(r => ls.nth(r).length() == typed2.length())
    if (lr.length() == 0) idle_st(t, cancel_res(2))
    else if (done.length() > 0) { ...idle_st(t, { k: 1, b: t.tl.nth(done.nth(0)), why: 0 }), sel: t.tl.nth(done.nth(0)) }
    else { ...t, typed: typed2, res: { k: 0, b: 0, why: 0 } }
  }

  pure def feed(t: St, r: int, sc: int): St =
    if (t.phase == 0) { ...t, res: cancel_res(6) }
    else if (t.gen != r) idle_st(t, cancel_res(4))
    else if (sc == 6) idle_st(t, cancel_res(5))
    else if (t.phase == 1) begin({ ...t, q: sc }, fixture(t.doc, 2, sc))
    else if (t.kind >= 3) (if (has_key(alphabet_of(t.kind), sc)) narrow_rust(t, sc) else idle_st(t, cancel_res(2)))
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

  // Rust policy start. Kind 3 is Word and kind 4 is Line. Char is not modelled here.
  action start_rust_with(kd: int, d: int): bool = all {
    s' = with_obs(start(s, rev, kd + 3, d)),
    rev' = rev,
    op' = "start_rust",
    ikind' = kd,
    idoc' = d,
    isc' = 0,
    fresh' = true,
  }

  action start_rust_abc_with(d: int): bool = all {
    s' = with_obs(start(s, rev, 5, d)),
    rev' = rev,
    op' = "start_rust_abc",
    ikind' = 0,
    idoc' = d,
    isc' = 0,
    fresh' = true,
  }

  // Scalar ids 0..6 against the "abc" session. Ids 0..2 are its keys.
  action feed_abc_with(sc: int): bool = all {
    s.kind == 5,
    s' = with_obs(feed(s, rev, sc)),
    rev' = rev,
    op' = "feed",
    ikind' = 0,
    idoc' = 0,
    isc' = sc,
    fresh' = (s.phase == 0 or s.gen == rev),
  }

  // Keys of a default Rust session are ids 100..125. Id 4 (space) and 6 (invalid) probe misses.
  action feed_rust_with(sc: int): bool = all {
    s.kind == 3 or s.kind == 4,
    s' = with_obs(feed(s, rev, sc)),
    rev' = rev,
    op' = "feed",
    ikind' = 0,
    idoc' = 0,
    isc' = sc,
    fresh' = (s.phase == 0 or s.gen == rev),
  }

  action feed_with(sc: int): bool = all {
    s.kind < 3,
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
    nondet rk = 0.to(1).oneOf()
    nondet rd = 0.to(5).oneOf()
    start_rust_with(rk, rd),
    nondet ri = 0.to(27).oneOf()
    feed_rust_with(if (ri < 26) 100 + ri else if (ri == 26) 4 else 6),
    nondet ad = 0.to(4).oneOf()
    start_rust_abc_with(ad),
    nondet ac = 0.to(6).oneOf()
    feed_abc_with(ac),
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
    s.sf.indices().forall(i =>
      s.sf.nth(i).length() >= 1 and s.sf.nth(i).length() <= s.dp - s.us and
      (s.kind >= 3 or s.sf.nth(i).length() == s.dp - s.us)
    )
  )
  // Under the Rust policy no label is a prefix of another label.
  val rust_free = s.phase != 2 or s.kind < 3 or (
    val ls = rust_labels(alphabet_of(s.kind), s.tl.length())
    ls.indices().forall(i =>
      ls.indices().forall(j => i == j or not(has_prefix(ls.nth(j), ls.nth(i))))
    )
  )
  // Stable membership: while choosing, the targets are exactly the fixture's.
  val stable = s.phase != 2 or s.tl == fixture(s.doc, fix_kind(s.kind), s.q)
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
    0.to(6).exists(q => fixture(s.doc, fix_kind(s.kind), q).indices().exists(j => fixture(s.doc, fix_kind(s.kind), q).nth(j) == s.res.b))
  )
  val phase_ok = s.phase >= 0 and s.phase <= 2
  val safe = phase_ok and idle_clean and await_clean and choosing_ok and rust_free and stable and live_member and no_stale_jump and jump_member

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
  // Rust policy over the 27 target document 5 (keys 100 'a', 101 's', 125 'j').
  run rustShortPrefixTest = init.then(start_rust_with(0, 5)).then(feed_rust_with(100)).expect(s.res.k == 1 and s.res.b == 2 and s.sel == 2 and s.phase == 0)
  run rustLiveNarrowTest = init.then(start_rust_with(0, 5)).then(feed_rust_with(125)).expect(s.phase == 2 and s.kind == 3 and s.us == 1 and s.dp == 2 and s.lv == [52, 54] and s.sf == [[100], [101]])
  run rustJaTest = init.then(start_rust_with(0, 5)).then(feed_rust_with(125)).then(feed_rust_with(100)).expect(s.res.k == 1 and s.res.b == 52 and s.sel == 52 and s.phase == 0)
  run rustJsTest = init.then(start_rust_with(0, 5)).then(feed_rust_with(125)).then(feed_rust_with(101)).expect(s.res.k == 1 and s.res.b == 54 and s.sel == 54 and s.phase == 0)
  run rustMissTest = init.then(start_rust_with(0, 5)).then(feed_rust_with(125)).then(feed_rust_with(102)).expect(s.res.k == 2 and s.res.why == 2 and s.phase == 0 and s.sel == 0)
  run rustSpaceMissTest = init.then(start_rust_with(0, 5)).then(feed_rust_with(4)).expect(s.res.k == 2 and s.res.why == 2 and s.phase == 0)
  run rustRestartTest = init.then(start_rust_with(0, 5)).then(feed_rust_with(125)).then(start_rust_with(0, 5)).expect(s.phase == 2 and s.us == 0 and s.dp == 2 and s.lv.length() == 27)
  run rustStaleTest = init.then(start_rust_with(0, 5)).then(feed_rust_with(125)).then(bump_with).then(feed_rust_with(100)).expect(s.phase == 0 and s.res.why == 4 and s.sel == 0)
  run rustInvalidTest = init.then(start_rust_with(0, 5)).then(feed_rust_with(6)).expect(s.phase == 0 and s.res.why == 5)
  run rustEmptyTest = init.then(start_rust_with(1, 5)).expect(s.res.k == 2 and s.res.why == 1 and s.phase == 0 and s.kind == 4)
  run rustCancelTest = init.then(start_rust_with(0, 5)).then(feed_rust_with(125)).then(cancel_with).expect(s.phase == 0 and s.res.why == 3 and s.lv == [] and s.sf == [])
  run rustSingleKeyLabelsTest = init.then(start_rust_with(0, 0)).then(feed_rust_with(101)).expect(s.res.k == 1 and s.res.b == 4)
  // Custom alphabet "abc" over the four targets of document 4. Labels are a, b, ca, cb.
  run rustAbcLabelsTest = init.then(start_rust_abc_with(4)).expect(s.phase == 2 and s.kind == 5 and s.dp == 2 and s.lv == [2, 4, 6, 8] and s.sf == [[0], [1], [2, 0], [2, 1]])
  run rustAbcNarrowTest = init.then(start_rust_abc_with(4)).then(feed_abc_with(2)).expect(s.phase == 2 and s.us == 1 and s.lv == [6, 8] and s.sf == [[0], [1]])
  run rustAbcShortATest = init.then(start_rust_abc_with(4)).then(feed_abc_with(0)).expect(s.res.k == 1 and s.res.b == 2 and s.sel == 2 and s.phase == 0)
  run rustAbcShortBTest = init.then(start_rust_abc_with(4)).then(feed_abc_with(1)).expect(s.res.k == 1 and s.res.b == 4 and s.sel == 4 and s.phase == 0)
  run rustAbcCaTest = init.then(start_rust_abc_with(4)).then(feed_abc_with(2)).then(feed_abc_with(0)).expect(s.res.k == 1 and s.res.b == 6 and s.sel == 6 and s.phase == 0)
  run rustAbcCbTest = init.then(start_rust_abc_with(4)).then(feed_abc_with(2)).then(feed_abc_with(1)).expect(s.res.k == 1 and s.res.b == 8 and s.sel == 8 and s.phase == 0)
  run rustAbcCcMissTest = init.then(start_rust_abc_with(4)).then(feed_abc_with(2)).then(feed_abc_with(2)).expect(s.res.k == 2 and s.res.why == 2 and s.phase == 0 and s.sel == 0)
  run rustAbcUnknownMissTest = init.then(start_rust_abc_with(4)).then(feed_abc_with(3)).expect(s.res.k == 2 and s.res.why == 2 and s.phase == 0 and s.sel == 0)
  run docZeroBTest =init.then(start_with(2, 0)).then(feed_with(1)).expect(s.res.k == 1 and s.sel == 2)
}
