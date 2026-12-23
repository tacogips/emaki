// Bounded model of the viewer block lease decisions in odin/viewer_blocks/lease.odin.
// It is the Quint side of proofs/Lease.lean: the same vocabulary and the same single pin.
//
// phase 0 Idle, 1 Pinned, 2 Submitted. Status codes: 0 None, 1 Busy, 2 Closed, 3 Rejected,
// 4 Exhausted, 5 Unbound. Exhaustion needs a counter at 2^64 - 1 and is therefore covered by
// the Lean vectors and the Odin boundary tests, not by this model.
//
// Inputs by op (unused ones are reset to 0 or false so a row names the whole call):
//   init
//   bind (a: epoch 0..3)     observe (a: live epoch 0..3)
//   pin
//   submit (a: serial)       discard (a: serial)
//   terminal (a: serial, b: success)
//   close
// `res` is the production result: the status, the issued serial and whether the terminal
// report published. Poster identity, capacity and resource caches are NOT modeled here.
module lease {
  type S = {
    closed: bool,
    bound: bool,
    epoch: int,
    gen: int,
    live: int,
    last: int,
    phase: int,
    pser: int,
    pep: int,
    pgen: int,
    pins: int,
    rels: int,
    pubs: int,
  }

  type R = { status: int, serial: int, publish: bool }
  type T = { s: S, r: R }

  var op: str
  var a: int
  var b: bool
  var st: S
  var res: R

  pure val EMPTY: S = {
    closed: false, bound: false, epoch: 0, gen: 0, live: 0, last: 0, phase: 0,
    pser: 0, pep: 0, pgen: 0, pins: 0, rels: 0, pubs: 0,
  }
  pure val QUIET: R = { status: 0, serial: 0, publish: false }

  pure def refuse(s: S, code: int): T = { s: s, r: { status: code, serial: 0, publish: false } }
  pure def accept(s: S): T = { s: s, r: QUIET }

  pure def bindT(s: S, e: int): T =
    if (s.closed) refuse(s, 2)
    else if (e == 0) refuse(s, 3)
    else if (s.phase != 0) refuse(s, 1)
    else if (s.bound and s.epoch == e) accept({ ...s, live: e })
    else accept({ ...s, gen: s.gen + 1, epoch: e, live: e, bound: true })

  pure def observeT(s: S, e: int): T =
    if (s.closed) refuse(s, 2) else accept({ ...s, live: e })

  pure def pinT(s: S): T =
    if (s.closed) refuse(s, 2)
    else if (not(s.bound)) refuse(s, 5)
    else if (s.phase != 0) refuse(s, 1)
    else {
      s: { ...s, last: s.last + 1, phase: 1, pser: s.last + 1, pep: s.epoch, pgen: s.gen, pins: s.pins + 1 },
      r: { status: 0, serial: s.last + 1, publish: false },
    }

  pure def submitT(s: S, n: int): T =
    if (s.phase != 1 or n != s.pser) refuse(s, 3) else accept({ ...s, phase: 2 })

  pure def discardT(s: S, n: int): T =
    if (s.phase != 1 or n != s.pser) refuse(s, 3) else accept({ ...s, phase: 0, rels: s.rels + 1 })

  pure def terminalT(s: S, n: int, success: bool): T =
    if (s.phase != 2 or n != s.pser) refuse(s, 3)
    else {
      val pub = success and s.pep == s.live and s.pgen == s.gen
      {
        s: { ...s, phase: 0, rels: s.rels + 1, pubs: if (pub) s.pubs + 1 else s.pubs },
        r: { status: 0, serial: 0, publish: pub },
      }
    }

  pure def closeT(s: S): T =
    if (s.closed) accept(s)
    else if (s.phase != 0) refuse(s, 1)
    else accept({ ...s, closed: true, bound: false })

  action doStep(o: str, x: int, y: bool, t: T): bool = all {
    op' = o,
    a' = x,
    b' = y,
    st' = t.s,
    res' = t.r,
  }

  action init = all {
    op' = "init",
    a' = 0,
    b' = false,
    st' = EMPTY,
    res' = QUIET,
  }

  action bindA(e: int): bool = doStep("bind", e, false, bindT(st, e))
  action observeA(e: int): bool = doStep("observe", e, false, observeT(st, e))
  action pinA: bool = doStep("pin", 0, false, pinT(st))
  action submitA(n: int): bool = doStep("submit", n, false, submitT(st, n))
  action discardA(n: int): bool = doStep("discard", n, false, discardT(st, n))
  action terminalA(n: int, ok: bool): bool = doStep("terminal", n, ok, terminalT(st, n, ok))
  action closeA: bool = doStep("close", 0, false, closeT(st))

  action bindN = nondet e = 0.to(3).oneOf()
    bindA(e)
  action observeN = nondet e = 0.to(3).oneOf()
    observeA(e)
  // The matching serial, a wrong one and zero.
  action submitN = nondet n = Set(st.pser, st.pser + 1, 0).oneOf()
    submitA(n)
  action discardN = nondet n = Set(st.pser, st.pser + 1, 0).oneOf()
    discardA(n)
  action terminalN = nondet n = Set(st.pser, st.pser + 1, 0).oneOf()
    nondet ok = Set(true, false).oneOf()
    terminalA(n, ok)

  action step = any {
    bindN, bindN, bindN,
    observeN,
    pinA, pinA, pinA,
    submitN, submitN, submitN,
    discardN, discardN,
    terminalN, terminalN, terminalN, terminalN,
    closeA,
  }

  // ----- invariants (independent of lease.odin) -----

  val safe: bool = and {
    st.pins == st.rels + (if (st.phase == 0) 0 else 1),
    st.pubs <= st.rels,
    st.phase >= 0 and st.phase <= 2,
    not(st.closed) or (st.phase == 0 and not(st.bound)),
    st.phase == 0 or (st.bound and st.pser == st.last and st.pep == st.epoch and st.pgen == st.gen),
    st.pser <= st.last,
    st.gen >= 0,
    // A publishing report needs the pinned epoch to equal the live epoch.
    not(res.publish) or (op == "terminal" and st.pep == st.live and st.pgen == st.gen and b),
  }

  // ----- witnesses -----

  run publishTest =
    init.expect(safe)
      .then(bindA(1)).expect(safe and res.status == 0 and st.gen == 1)
      .then(pinA).expect(safe and res.serial == 1 and st.phase == 1)
      .then(submitA(1)).expect(safe and st.phase == 2)
      .then(terminalA(1, true)).expect(safe and res.publish and st.pubs == 1 and st.phase == 0)

  run busyCloseTest =
    init.then(bindA(1)).then(pinA)
      .then(closeA).expect(safe and res.status == 1 and not(st.closed))
      .then(bindA(2)).expect(safe and res.status == 1 and st.gen == 1)
      .then(pinA).expect(safe and res.status == 1 and st.last == 1)
      .then(discardA(1)).expect(safe and res.status == 0 and st.rels == 1)
      .then(closeA).expect(safe and st.closed)
      .then(closeA).expect(safe and res.status == 0 and st.closed)
      .then(pinA).expect(safe and res.status == 2)

  run staleCompletionTest =
    init.then(bindA(1)).then(pinA).then(submitA(1))
      .then(observeA(2))
      .then(terminalA(1, true)).expect(safe and not(res.publish) and st.rels == 1 and st.pubs == 0)
      .then(bindA(2)).expect(safe and st.gen == 2)

  run wrongAndRepeatedReleaseTest =
    init.then(bindA(1)).then(pinA)
      .then(discardA(2)).expect(safe and res.status == 3 and st.phase == 1 and st.rels == 0)
      .then(terminalA(1, true)).expect(safe and res.status == 3 and st.phase == 1)
      .then(submitA(1)).expect(safe and st.phase == 2)
      .then(discardA(1)).expect(safe and res.status == 3 and st.phase == 2)
      .then(terminalA(2, true)).expect(safe and res.status == 3 and st.rels == 0)
      .then(terminalA(1, false)).expect(safe and not(res.publish) and st.rels == 1)
      .then(terminalA(1, true)).expect(safe and res.status == 3 and st.rels == 1)

  run failureAndRetryTest =
    init.then(bindA(1)).then(pinA).then(submitA(1))
      .then(terminalA(1, false)).expect(safe and not(res.publish) and st.pubs == 0)
      .then(pinA).expect(safe and res.serial == 2)
      .then(submitA(2)).then(terminalA(2, true)).expect(safe and res.publish and st.pubs == 1)

  run replacementTest =
    init.then(bindA(1)).then(bindA(1)).expect(safe and st.gen == 1)
      .then(pinA).then(discardA(1))
      .then(bindA(2)).expect(safe and st.gen == 2 and st.epoch == 2)
      .then(bindA(0)).expect(safe and res.status == 3)
      .then(pinA).expect(safe and st.pgen == 2 and st.pep == 2)
}
