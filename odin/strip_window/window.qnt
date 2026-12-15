// Bounded, implementation-independent model of the carousel window host's lifecycle and
// publication state (odin/strip_window/lifecycle.odin and the host procedures that call it).
// It is the Quint side of proofs/Window.lean: the same vocabulary, the same two slots, the
// same release obligations.
//
// Vocabulary: phase 0 Destroyed, 1 Live, 2 Stopping, 3 Drained. Slot state ss 0 Free,
// 1 Reserved, 2 Encoded, 3 Submitted. `gen` is the content revision (strip events and child
// damage), `dsc` the descriptor revision (metrics, scale, pixels), `demand` the damage serial,
// `ack` the highest acknowledged serial, (pgen, pdsc) the stamp of the last successful prepare.
//
// Inputs by op (unused ones are reset to 0/false in the post-state, so a trace row names the
// whole call):
//   init
//   change (a: 0 content only, 1 descriptor only, 2 both)   resize (b: valid)
//   busy (a draw callback found the host busy)
//   begin (a: seq 1..3, b: valid)    prepare (b: ok)
//   cancel (a: slot, b: fail the host instead of retrying)
//   encode (a: slot, b: nonnil submission)    reconcile (a: committed sequence count)
//   complete (a: slot, c: incarnation, b: success)
//   tick, close, fail, drain, timeout, teardown
// `ok` is the result of the lifecycle procedure: whether the action took effect (for change,
// resize and tick: whether request_display must be called).
// `pg` is a ghost: the content revision before the step.
module window {
  type Slot = { ss: int, inc: int, seq: int, ser: int, sub: bool }

  type S = {
    phase: int,
    gen: int,
    dsc: int,
    demand: int,
    ack: int,
    hasPrep: bool,
    pgen: int,
    pdsc: int,
    slots: List[Slot],
    nextInc: int,
    created: int,
    released: int,
    deferred: bool,
    req: bool,
    susp: bool,
    wakes: int,
    failed: bool,
    pinned: bool,
    violation: bool,
    pg: int,
  }

  type R = { s: S, ok: bool }

  var op: str
  var a: int
  var c: int
  var b: bool
  var st: S
  var ok: bool

  pure val EMPTY: Slot = { ss: 0, inc: 0, seq: 0, ser: 0, sub: false }

  pure val OPENED: S = {
    phase: 1,
    gen: 1,
    dsc: 1,
    demand: 1,
    ack: 0,
    hasPrep: false,
    pgen: 0,
    pdsc: 0,
    slots: [EMPTY, EMPTY],
    nextInc: 1,
    created: 0,
    released: 0,
    deferred: false,
    req: true,
    susp: false,
    wakes: 0,
    failed: false,
    pinned: false,
    violation: false,
    pg: 1,
  }

  // ----- helpers mirroring lifecycle.odin -----

  pure def live(s: S): bool = s.phase == 1 and not(s.failed)
  pure def slotAt(s: S, i: int): Slot = s.slots.nth(i)
  pure def occupied(s: S): int = s.slots.foldl(0, (n, x) => if (x.ss != 0) n + 1 else n)
  pure def outstanding(s: S): int =
    s.slots.foldl(0, (n, x) => if ((x.ss == 2 or x.ss == 3) and x.sub) n + 1 else n)
  pure def freeSlot(s: S): int =
    if (s.slots.nth(0).ss == 0) 0 else if (s.slots.nth(1).ss == 0) 1 else -1
  pure def asInt(x: bool): int = if (x) 1 else 0
  pure def reject(s: S): R = { s: s, ok: false }

  pure def closeS(s: S): S =
    if (s.phase != 1) s else { ...s, phase: 2, req: false, deferred: false, susp: false }
  pure def failS(s: S): S = closeS({ ...s, failed: true })

  // lc_changed: returns the new state and whether request_display must be called.
  pure def changeR(s: S, genBump: bool, dscBump: bool): R = {
    if (not(live(s))) reject(s)
    else if (not(genBump) and not(dscBump)) reject(s)
    else {
      val want = not(s.deferred) and not(s.susp) and not(s.req)
      val s1 = {
        ...s,
        gen: if (genBump) s.gen + 1 else s.gen,
        dsc: if (dscBump) s.dsc + 1 else s.dsc,
        demand: s.demand + 1,
        req: if (want) true else s.req,
      }
      { s: s1, ok: want }
    }
  }

  pure def resizeR(s: S, valid: bool): R = {
    if (not(live(s))) reject(s)
    else {
      val s1 = { ...s, dsc: s.dsc + 1, demand: s.demand + 1, susp: not(valid) }
      if (not(valid)) { s: { ...s1, req: false }, ok: false }
      else {
        val want = not(s.deferred) and not(s.req)
        { s: { ...s1, req: if (want) true else s.req }, ok: want }
      }
    }
  }

  // ----- draw -----

  pure def beginR(s: S, seq: int, valid: bool): R = {
    if (s.phase != 1) reject(s)
    else if (s.failed) reject(s)
    else {
      val s0 = { ...s, req: false }
      if (not(valid)) { s: { ...s0, susp: true }, ok: false }
      else {
        val s1 = { ...s0, susp: false }
        val i = freeSlot(s1)
        if (i < 0) { s: { ...s1, deferred: true }, ok: false }
        else {
          val slot = { ss: 1, inc: s1.nextInc, seq: seq, ser: s1.demand, sub: false }
          { s: { ...s1, slots: s1.slots.replaceAt(i, slot), nextInc: s1.nextInc + 1 }, ok: true }
        }
      }
    }
  }

  // lc_busy_draw: the request is consumed, nothing is reserved, the damage is retained.
  pure def busyR(s: S): R = {
    if (not(live(s))) reject(s)
    else { s: { ...s, req: false, deferred: true }, ok: true }
  }

  pure def prepareR(s: S, good: bool): R =
    { s: if (good) { ...s, hasPrep: true, pgen: s.gen, pdsc: s.dsc } else s, ok: true }

  pure def cancelR(s: S, i: int, failIt: bool): R = {
    if (slotAt(s, i).ss != 1) reject(s)
    else {
      val s1 = {
        ...s,
        slots: s.slots.replaceAt(i, EMPTY),
        deferred: if (not(failIt) and s.phase == 1) true else s.deferred,
      }
      { s: if (failIt) failS(s1) else s1, ok: true }
    }
  }

  pure def encodeR(s: S, i: int, sub: bool): R = {
    val x = slotAt(s, i)
    if (x.ss != 1 or not(s.hasPrep) or s.pgen != s.gen or s.pdsc != s.dsc) reject(s)
    else {
      {
        s: {
          ...s,
          slots: s.slots.replaceAt(i, { ...x, ss: 2, sub: sub }),
          created: s.created + asInt(sub),
        },
        ok: true,
      }
    }
  }

  pure def recSlot(s: S, i: int, n: int): S = {
    val x = slotAt(s, i)
    if (x.ss != 2) s
    else if (x.seq <= n) { ...s, slots: s.slots.replaceAt(i, { ...x, ss: 3 }) }
    else {
      {
        ...s,
        released: s.released + asInt(x.sub),
        slots: s.slots.replaceAt(i, EMPTY),
        deferred: if (s.phase == 1) true else s.deferred,
      }
    }
  }

  pure def reconcileR(s: S, n: int): R = { s: recSlot(recSlot(s, 0, n), 1, n), ok: true }

  pure def completeR(s: S, i: int, inc: int, good: bool): R = {
    val x = slotAt(s, i)
    if ((x.ss != 2 and x.ss != 3) or x.inc != inc) reject(s)
    else {
      val s1 = {
        ...s,
        released: s.released + asInt(x.sub),
        ack: if (good and x.ser > s.ack) x.ser else s.ack,
        slots: s.slots.replaceAt(i, EMPTY),
      }
      { s: if (good) s1 else failS(s1), ok: true }
    }
  }

  pure def tickR(s: S): R = {
    if (s.phase != 1 or s.failed or not(s.deferred) or freeSlot(s) < 0) reject(s)
    else {
      { s: { ...s, deferred: false, wakes: s.wakes + 1, req: if (s.susp) s.req else true }, ok: not(s.susp) }
    }
  }

  // ----- close, drain, teardown -----

  pure def closeR(s: S): R = { s: closeS(s), ok: true }
  pure def failR(s: S): R = { s: failS(s), ok: true }

  pure def drainR(s: S): R = {
    if (s.phase == 3) { s: s, ok: true }
    else if (s.phase != 2 or occupied(s) != 0 or s.pinned) reject(s)
    else { s: { ...s, phase: 3 }, ok: true }
  }

  pure def timeoutR(s: S): R =
    if (s.phase == 2 and occupied(s) != 0) { s: { ...s, pinned: true, failed: true }, ok: true }
    else { s: s, ok: true }

  pure def teardownR(s: S): R =
    if (s.phase != 3 or s.pinned or occupied(s) != 0 or outstanding(s) != 0) reject(s)
    else { s: { ...s, phase: 0 }, ok: true }

  // ----- actions -----

  action post(o: str, x: int, y: int, z: bool, r: R): bool = all {
    op' = o,
    a' = x,
    c' = y,
    b' = z,
    st' = { ...r.s, pg: st.gen },
    ok' = r.ok,
  }

  action init: bool = all {
    op' = "init",
    a' = 0,
    c' = 0,
    b' = false,
    st' = OPENED,
    ok' = true,
  }

  action changeAct(k: int): bool = post("change", k, 0, false, changeR(st, k != 1, k != 0))
  action resizeAct(valid: bool): bool = post("resize", 0, 0, valid, resizeR(st, valid))
  action beginAct(seq: int, valid: bool): bool = post("begin", seq, 0, valid, beginR(st, seq, valid))
  action busyAct: bool = post("busy", 0, 0, false, busyR(st))
  action prepareAct(good: bool): bool = post("prepare", 0, 0, good, prepareR(st, good))
  action cancelAct(i: int, failIt: bool): bool = post("cancel", i, 0, failIt, cancelR(st, i, failIt))
  action encodeAct(i: int, sub: bool): bool = post("encode", i, 0, sub, encodeR(st, i, sub))
  action reconcileAct(n: int): bool = post("reconcile", n, 0, false, reconcileR(st, n))
  action completeAct(i: int, inc: int, good: bool): bool =
    post("complete", i, inc, good, completeR(st, i, inc, good))
  action tickAct: bool = post("tick", 0, 0, false, tickR(st))
  action closeAct: bool = post("close", 0, 0, false, closeR(st))
  action failAct: bool = post("fail", 0, 0, false, failR(st))
  action drainAct: bool = post("drain", 0, 0, false, drainR(st))
  action timeoutAct: bool = post("timeout", 0, 0, false, timeoutR(st))
  action teardownAct: bool = post("teardown", 0, 0, false, teardownR(st))

  action change_n = nondet k = 0.to(2).oneOf()
    changeAct(k)
  action resize_ok = resizeAct(true)
  action resize_zero = resizeAct(false)
  action begin_ok = nondet q = 1.to(3).oneOf()
    beginAct(q, true)
  action begin_zero = nondet q = 1.to(3).oneOf()
    beginAct(q, false)
  action prepare_ok = prepareAct(true)
  action prepare_bad = prepareAct(false)
  action cancel_retry = nondet i = 0.to(1).oneOf()
    cancelAct(i, false)
  action cancel_fail = nondet i = 0.to(1).oneOf()
    cancelAct(i, true)
  action encode_n = nondet i = 0.to(1).oneOf()
    nondet s = Set(true, false).oneOf()
    encodeAct(i, s)
  action reconcile_n = nondet n = 0.to(3).oneOf()
    reconcileAct(n)
  action complete_ok = nondet i = 0.to(1).oneOf()
    completeAct(i, slotAt(st, i).inc, true)
  action complete_err = nondet i = 0.to(1).oneOf()
    completeAct(i, slotAt(st, i).inc, false)
  // A report for another incarnation: always ignored.
  action stale_n = nondet i = 0.to(1).oneOf()
    nondet d = Set(1, 2, 5).oneOf()
    nondet g = Set(true, false).oneOf()
    completeAct(i, slotAt(st, i).inc + d, g)

  action step = {
    if (st.phase == 0) init
    // Repeated entries are weights. Productive actions dominate so a trace stays live long
    // enough to publish several frames and wake from retained damage; close, fail, error
    // completions and zero extents stay rare.
    else any {
      change_n, change_n, change_n, change_n,
      resize_ok, resize_ok,
      resize_zero,
      busyAct, busyAct,
      begin_ok, begin_ok, begin_ok, begin_ok,
      begin_zero,
      prepare_ok, prepare_ok, prepare_ok,
      prepare_bad,
      cancel_retry, cancel_retry,
      cancel_fail,
      encode_n, encode_n, encode_n, encode_n,
      reconcile_n, reconcile_n, reconcile_n, reconcile_n,
      complete_ok, complete_ok, complete_ok, complete_ok,
      complete_err,
      stale_n,
      tickAct, tickAct, tickAct, tickAct,
      closeAct,
      failAct,
      drainAct, drainAct,
      timeoutAct,
      teardownAct, teardownAct,
    }
  }

  // ----- invariants (independent of lifecycle.odin) -----

  pure def slotOk(s: S, x: Slot): bool =
    x.ss == 0 or (and {
      x.ss >= 1,
      x.ss <= 3,
      x.inc >= 1,
      x.inc < s.nextInc,
      x.ser <= s.demand,
      not(x.ss == 1 and x.sub),
    })

  pure def covered(s: S): bool =
    s.req or s.deferred or s.susp or s.slots.foldl(false, (z, x) => z or (x.ss != 0 and x.ser >= s.demand))

  val safe: bool = and {
    not(st.violation),
    st.phase >= 0,
    st.phase <= 3,
    st.created == st.released + outstanding(st),
    st.ack <= st.demand,
    st.demand >= 1,
    st.nextInc >= 1,
    not(st.hasPrep) or (st.pgen <= st.gen and st.pdsc <= st.dsc),
    slotOk(st, st.slots.nth(0)),
    slotOk(st, st.slots.nth(1)),
    st.slots.nth(0).ss == 0 or st.slots.nth(1).ss == 0 or st.slots.nth(0).inc != st.slots.nth(1).inc,
    st.phase == 1 or st.phase == 2 or occupied(st) == 0,
    st.phase != 3 or not(st.pinned),
    st.phase != 0 or not(st.pinned),
    not(st.failed) or st.phase != 1,
    st.phase != 1 or st.ack >= st.demand or covered(st),
    st.slots.length() == 2,
    // Closing admits nothing: once not live, the content revision never advances.
    op == "init" or st.phase == 1 or st.gen == st.pg,
  }

  // ----- witnesses: scenarios and the states they must reach -----

  run busyWakeTest =
    init.expect(safe)
      .then(beginAct(1, true)).expect(safe and ok)
      .then(prepareAct(true)).expect(safe)
      .then(encodeAct(0, true)).expect(safe and ok and st.created == 1)
      .then(reconcileAct(1)).expect(safe and st.slots.nth(0).ss == 3)
      .then(changeAct(0)).expect(safe and ok and st.demand == 2 and st.req)
      .then(beginAct(2, true)).expect(safe and ok and st.slots.nth(1).ss == 1)
      .then(prepareAct(true)).expect(safe)
      .then(encodeAct(1, true)).expect(safe and ok and st.created == 2)
      .then(reconcileAct(2)).expect(safe and st.slots.nth(1).ss == 3)
      .then(changeAct(2)).expect(safe and ok and st.demand == 3)
      .then(beginAct(3, true)).expect(safe and not(ok) and st.deferred and occupied(st) == 2)
      .then(completeAct(0, 1, true)).expect(safe and ok and st.ack == 1 and st.released == 1)
      .then(tickAct).expect(safe and ok and st.wakes == 1 and not(st.deferred) and st.req)
      .then(beginAct(3, true)).expect(safe and ok and st.slots.nth(0).ser == 3)
      .then(prepareAct(true)).expect(safe)
      .then(encodeAct(0, true)).expect(safe and ok)
      .then(reconcileAct(3)).expect(safe)
      .then(completeAct(1, 2, true)).expect(safe and ok and st.ack == 2 and st.ack < st.demand)
      .then(completeAct(0, 3, true)).expect(safe and ok and st.ack == 3 and st.created == st.released)

  run staleCompletionTest =
    init.expect(safe)
      .then(beginAct(1, true)).expect(safe and ok)
      .then(prepareAct(true)).expect(safe)
      .then(encodeAct(0, true)).expect(safe and ok)
      .then(reconcileAct(1)).expect(safe)
      .then(changeAct(1)).expect(safe and ok and st.demand == 2)
      .then(completeAct(0, 1, true)).expect(safe and ok and st.ack == 1 and st.ack < st.demand and st.req)
      .then(completeAct(0, 1, true)).expect(safe and not(ok))
      .then(completeAct(1, 9, true)).expect(safe and not(ok))
      .then(beginAct(2, true)).expect(safe and ok and st.slots.nth(0).ser == 2)

  run closePendingTest =
    init.expect(safe)
      .then(beginAct(1, true)).expect(safe and ok)
      .then(prepareAct(true)).expect(safe)
      .then(encodeAct(0, true)).expect(safe and ok)
      .then(reconcileAct(1)).expect(safe)
      .then(changeAct(0)).expect(safe and ok)
      .then(beginAct(2, true)).expect(safe and ok)
      .then(prepareAct(true)).expect(safe)
      .then(encodeAct(1, true)).expect(safe and ok)
      .then(reconcileAct(2)).expect(safe)
      .then(changeAct(0)).expect(safe and ok)
      .then(beginAct(3, true)).expect(safe and not(ok) and st.deferred)
      .then(closeAct).expect(safe and st.phase == 2 and not(st.deferred) and not(st.req))
      .then(changeAct(0)).expect(safe and not(ok) and st.gen == 3)
      .then(beginAct(3, true)).expect(safe and not(ok))
      .then(drainAct).expect(safe and not(ok) and st.phase == 2)
      .then(teardownAct).expect(safe and not(ok) and st.phase == 2)
      .then(completeAct(0, 1, true)).expect(safe and ok)
      .then(completeAct(1, 2, true)).expect(safe and ok and st.created == st.released)
      .then(drainAct).expect(safe and ok and st.phase == 3)
      .then(teardownAct).expect(safe and ok and st.phase == 0)
      .then(init).expect(safe and st.phase == 1)

  run closeAfterEncodeTest =
    init.expect(safe)
      .then(beginAct(1, true)).expect(safe and ok)
      .then(prepareAct(true)).expect(safe)
      .then(encodeAct(0, true)).expect(safe and ok and st.created == 1 and st.released == 0)
      .then(closeAct).expect(safe and st.phase == 2)
      .then(drainAct).expect(safe and not(ok))
      .then(reconcileAct(0)).expect(safe and st.released == 1 and occupied(st) == 0)
      .then(drainAct).expect(safe and ok and st.phase == 3)
      .then(teardownAct).expect(safe and ok and st.phase == 0)

  run closeTimeoutTest =
    init.expect(safe)
      .then(beginAct(1, true)).expect(safe and ok)
      .then(prepareAct(true)).expect(safe)
      .then(encodeAct(0, true)).expect(safe and ok)
      .then(reconcileAct(1)).expect(safe)
      .then(closeAct).expect(safe and st.phase == 2)
      .then(timeoutAct).expect(safe and st.pinned and st.failed)
      .then(drainAct).expect(safe and not(ok) and st.phase == 2)
      .then(completeAct(0, 1, true)).expect(safe and ok and st.created == st.released)
      .then(drainAct).expect(safe and not(ok) and st.phase == 2)

  run suspendResumeTest =
    init.expect(safe)
      .then(resizeAct(false)).expect(safe and st.susp and not(st.req))
      .then(changeAct(0)).expect(safe and not(ok) and st.susp and not(st.req))
      .then(resizeAct(true)).expect(safe and not(st.susp) and st.req)

  run busyDrawWakeTest =
    init.expect(safe)
      .then(busyAct).expect(safe and ok and st.deferred and not(st.req) and st.demand == 1)
      .then(changeAct(0)).expect(safe and not(ok) and st.deferred and not(st.req) and st.demand == 2)
      .then(tickAct).expect(safe and ok and st.wakes == 1 and st.req and not(st.deferred))
      .then(beginAct(1, true)).expect(safe and ok and st.slots.nth(0).ser == 2)
      .then(closeAct).expect(safe and st.phase == 2)
      .then(busyAct).expect(safe and not(ok) and not(st.deferred))

  // A committed-before-reconcile frame: the completion arrives while the slot is still
  // Encoded; it retires the obligation and the later reconcile finds nothing.
  run earlyCompletionTest =
    init.expect(safe)
      .then(beginAct(1, true)).expect(safe and ok)
      .then(prepareAct(true)).expect(safe)
      .then(encodeAct(0, true)).expect(safe and ok and st.slots.nth(0).ss == 2)
      .then(completeAct(0, 1, true)).expect(safe and ok and st.released == 1 and st.ack == 1)
      .then(reconcileAct(1)).expect(safe and occupied(st) == 0 and st.created == st.released)

  // A live frame Gekko never committed is abandoned: the obligation is retired and the damage
  // is retained for exactly one wake, then published again.
  run abandonTest =
    init.expect(safe)
      .then(beginAct(1, true)).expect(safe and ok)
      .then(prepareAct(true)).expect(safe)
      .then(encodeAct(0, true)).expect(safe and ok)
      .then(reconcileAct(0)).expect(safe and st.released == 1 and st.deferred and occupied(st) == 0)
      .then(tickAct).expect(safe and ok and st.wakes == 1 and st.req)
      .then(beginAct(2, true)).expect(safe and ok and st.slots.nth(0).inc == 2)

  // Close, drain, teardown and a fresh open with a fresh identity.
  run reopenTest =
    init.expect(safe)
      .then(closeAct).expect(safe and st.phase == 2)
      .then(drainAct).expect(safe and ok and st.phase == 3)
      .then(teardownAct).expect(safe and ok and st.phase == 0)
      .then(init).expect(safe and st.phase == 1 and st.nextInc == 1 and st.created == 0)

  run completionErrorTest =
    init.expect(safe)
      .then(beginAct(1, true)).expect(safe and ok)
      .then(prepareAct(true)).expect(safe)
      .then(encodeAct(0, true)).expect(safe and ok)
      .then(reconcileAct(1)).expect(safe)
      .then(completeAct(0, 1, false)).expect(safe and st.failed and st.phase == 2 and st.ack == 0)
      .then(drainAct).expect(safe and ok and st.phase == 3)
      .then(teardownAct).expect(safe and ok and st.phase == 0)
}
