// Model of odin/document_blocks/players: which visible videos of a document own a decoder.
//
// Phase 0 Free, 1 Live, 2 Draining. Effect 0 None, 1 Start, 2 Dispose.
//
// Inputs by op (the unused one is 0, so a row names the whole call):
//   init
//   replace (a: epoch 1..3)
//   reconcile (a: mask of the playable elements 1..4, taken in that order)
//   want (a: element 1..4)
//   fail (a: player 0..1)      drained (a: player 0..1)
//   shut
// `res` is what production returned: one effect per player and the drained answer.
// `starts` and `joins` count Start effects and accepted drains per player.
module players {
  type P = { phase: int, epoch: int, element: int, starts: int, joins: int }
  type S = { p0: P, p1: P, epoch: int, wanted: int, has: bool, closing: bool }
  type R = { e0: int, e1: int, ok: bool }
  type T = { s: S, r: R }

  var op: str
  var a: int
  var st: S
  var res: R

  pure val FREE: P = { phase: 0, epoch: 0, element: 0, starts: 0, joins: 0 }
  pure val EMPTY: S = { p0: FREE, p1: FREE, epoch: 0, wanted: 0, has: false, closing: false }
  pure val QUIET: R = { e0: 0, e1: 0, ok: false }

  pure def pick(m: int): List[int] =
    [1, 2, 3, 4].select(e =>
      (if (e == 1) m % 2 else if (e == 2) (m / 2) % 2 else if (e == 3) (m / 4) % 2 else (m / 8) % 2) == 1)
  pure def inside(l: List[int], e: int): bool = l.indices().exists(i => l[i] == e)
  pure def liveFor(s: S, e: int): bool =
    (s.p0.phase == 1 and s.p0.element == e) or (s.p1.phase == 1 and s.p1.element == e)

  pure def retire(p: P): P = if (p.phase == 1) { ...p, phase: 2 } else p
  pure def effect(before: P, after: P): int =
    if (after.phase == 2 and before.phase == 1) 2
    else if (after.phase == 1 and before.phase == 0) 1
    else 0
  pure def done(before: S, after: S): T =
    { s: after, r: { e0: effect(before.p0, after.p0), e1: effect(before.p1, after.p1), ok: false } }

  pure def replaceT(s: S, e: int): T =
    done(s, { ...s, p0: retire(s.p0), p1: retire(s.p1), epoch: e, wanted: 0, has: false })

  pure def forget(s: S, l: List[int]): S =
    if (s.has and not(inside(l, s.wanted))) { ...s, wanted: 0, has: false } else s
  pure def leave(p: P, l: List[int]): P =
    if (p.phase == 1 and not(inside(l, p.element))) { ...p, phase: 2 } else p
  pure def evict(s: S): S =
    if (s.has and not(liveFor(s, s.wanted)) and s.p0.phase != 0 and s.p1.phase != 0
        and s.p0.phase != 2 and s.p1.phase != 2)
      { ...s, p0: retire(s.p0) }
    else s
  // The element one free player takes: the wanted one, else the first playable without a player.
  pure def choose(s: S, l: List[int]): List[int] =
    if (s.has and not(liveFor(s, s.wanted))) [s.wanted]
    else l.select(e => not(liveFor(s, e)))
  pure def begin(p: P, s: S, l: List[int]): P =
    if (p.phase == 0 and choose(s, l).length() > 0)
      { ...p, phase: 1, epoch: s.epoch, element: choose(s, l)[0], starts: p.starts + 1 }
    else p
  pure def fill(s: S, l: List[int]): S = {
    val first = { ...s, p0: begin(s.p0, s, l) }
    { ...first, p1: begin(first.p1, first, l) }
  }
  pure def settle(s: S): S =
    if (s.has and liveFor(s, s.wanted)) { ...s, wanted: 0, has: false } else s
  pure def reconcileT(s: S, m: int): T = {
    val l = pick(m)
    val f = forget(s, l)
    val g = { ...f, p0: leave(f.p0, l), p1: leave(f.p1, l) }
    done(s, if (g.closing) g else settle(fill(evict(g), l)))
  }

  pure def wantT(s: S, e: int): T =
    { s: if (s.closing) s else { ...s, wanted: e, has: true }, r: QUIET }

  pure def failT(s: S, i: int): T =
    done(s, if (i == 0) { ...s, p0: retire(s.p0) } else { ...s, p1: retire(s.p1) })

  pure def join(p: P): P = { ...FREE, starts: p.starts, joins: p.joins + 1 }
  pure def drainedT(s: S, i: int): T = {
    val p = if (i == 0) s.p0 else s.p1
    if (p.phase != 2) { s: s, r: QUIET }
    else { s: if (i == 0) { ...s, p0: join(p) } else { ...s, p1: join(p) }, r: { ...QUIET, ok: true } }
  }

  pure def shutT(s: S): T =
    done(s, { ...s, p0: retire(s.p0), p1: retire(s.p1), closing: true, wanted: 0, has: false })

  action doStep(o: str, x: int, t: T): bool = all {
    op' = o,
    a' = x,
    st' = t.s,
    res' = t.r,
  }

  action init = all {
    op' = "init",
    a' = 0,
    st' = EMPTY,
    res' = QUIET,
  }

  action replaceA(e: int): bool = doStep("replace", e, replaceT(st, e))
  action reconcileA(m: int): bool = doStep("reconcile", m, reconcileT(st, m))
  action wantA(e: int): bool = doStep("want", e, wantT(st, e))
  action failA(i: int): bool = doStep("fail", i, failT(st, i))
  action drainedA(i: int): bool = doStep("drained", i, drainedT(st, i))
  action shutA: bool = doStep("shut", 0, shutT(st))

  action replaceN = nondet e = 1.to(3).oneOf()
    replaceA(e)
  action reconcileN = nondet m = 0.to(15).oneOf()
    reconcileA(m)
  action wantN = nondet e = 1.to(4).oneOf()
    wantA(e)
  action failN = nondet i = 0.to(1).oneOf()
    failA(i)
  action drainedN = nondet i = 0.to(1).oneOf()
    drainedA(i)

  action step = any {
    reconcileN, reconcileN, reconcileN, reconcileN, reconcileN, reconcileN,
    wantN, wantN,
    drainedN, drainedN, drainedN,
    failN,
    replaceN,
    shutA,
  }

  // ----- invariants (independent of players.odin) -----

  pure def owned(p: P): bool = p.starts - p.joins == (if (p.phase == 0) 0 else 1)

  val safe: bool = and {
    op != "reconcile" or (
      (st.p0.phase != 1 or (inside(pick(a), st.p0.element) and st.p0.epoch == st.epoch)) and
      (st.p1.phase != 1 or (inside(pick(a), st.p1.element) and st.p1.epoch == st.epoch))),
    not(st.p0.phase == 1 and st.p1.phase == 1 and st.p0.element == st.p1.element),
    (op != "replace" and op != "shut") or (st.p0.phase != 1 and st.p1.phase != 1),
    not(st.closing) or (st.p0.phase != 1 and st.p1.phase != 1 and res.e0 != 1 and res.e1 != 1),
    owned(st.p0),
    owned(st.p1),
  }

  // ----- witnesses -----

  run scrollAwayTest =
    init.expect(safe)
      .then(replaceA(1))
      .then(reconcileA(3)).expect(safe and res.e0 == 1 and res.e1 == 1)
      .then(reconcileA(0)).expect(safe and res.e0 == 2 and res.e1 == 2)
      .then(drainedA(0)).expect(safe and res.ok)
      .then(drainedA(1)).expect(safe and res.ok and st.p0.phase == 0 and st.p1.phase == 0)
      .then(drainedA(1)).expect(safe and not(res.ok))

  run returnWhileDrainingTest =
    init.then(replaceA(1)).then(reconcileA(1)).expect(safe and res.e0 == 1)
      .then(reconcileA(0)).expect(safe and st.p0.phase == 2)
      .then(reconcileA(1)).expect(safe and res.e0 == 0 and res.e1 == 1 and st.p1.element == 1)
      .then(drainedA(0)).expect(safe)
      .then(reconcileA(1)).expect(safe and res.e0 == 0 and st.p0.phase == 0)

  run replaceWhileLiveTest =
    init.then(replaceA(1)).then(reconcileA(3))
      .then(replaceA(2)).expect(safe and st.p0.phase == 2 and st.p1.phase == 2 and st.epoch == 2)
      .then(reconcileA(3)).expect(safe and res.e0 == 0 and res.e1 == 0)
      .then(drainedA(1))
      .then(reconcileA(3)).expect(safe and res.e1 == 1 and st.p1.epoch == 2)

  run wantEvictsOneTest =
    init.then(replaceA(1)).then(reconcileA(7)).expect(safe and st.p0.element == 1 and st.p1.element == 2)
      .then(wantA(3)).expect(safe and st.has)
      .then(reconcileA(7)).expect(safe and res.e0 == 2 and res.e1 == 0)
      .then(reconcileA(7)).expect(safe and res.e0 == 0 and res.e1 == 0)
      .then(drainedA(0))
      .then(reconcileA(7)).expect(safe and res.e0 == 1 and st.p0.element == 3 and not(st.has))

  run failDoesNotRestartTest =
    init.then(replaceA(1)).then(reconcileA(1))
      .then(failA(0)).expect(safe and res.e0 == 2)
      .then(failA(0)).expect(safe and res.e0 == 0)
      .then(drainedA(0))
      .then(reconcileA(0)).expect(safe and res.e0 == 0 and st.p0.starts == 1)

  run closeWhileDrainingTest =
    init.then(replaceA(1)).then(reconcileA(3))
      .then(reconcileA(2)).expect(safe and st.p0.phase == 2)
      .then(shutA).expect(safe and st.closing and st.p1.phase == 2)
      .then(wantA(1)).expect(safe and not(st.has))
      .then(reconcileA(15)).expect(safe and res.e0 == 0 and res.e1 == 0)
      .then(drainedA(0)).then(drainedA(1)).expect(safe and st.p0.phase == 0 and st.p1.phase == 0)
      .then(reconcileA(15)).expect(safe and res.e0 == 0 and res.e1 == 0)
}
