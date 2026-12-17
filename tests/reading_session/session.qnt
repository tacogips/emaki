// Independent model of the finite reading-session protocol in
// odin/rich_editor/reading_session.odin (design.md), written from the
// contract, not from the Odin code. The replay adapter in
// tests/reading_session/replay drives the production session_* decisions
// and the Frames slot machine with the decoded inputs below and compares
// every observable after init and each step.
//
// A ticket is {ep, gen, inc, seq}: the session epoch captured before
// encoding, the panel generation the frame covers, the slot incarnation,
// and the Gekko submission sequence (submitted+1 at draw time; an abandoned
// sequence is reused with a distinct incarnation). Gekko draws are
// serialized, so at most one slot is encoded-but-uncommitted at a time.
//
// Ops (every post-state records op and ALL inputs, unused ones reset):
//   init(n)             i1 = n (0..2 in random traces)
//   encode(slot, press) i1 = slot, f1 = transient pressure
//   commit(slot)        Gekko submitted reaches the slot sequence
//   retire_ok(slot)     successful execution + pin settlement (may precede commit)
//   retire_err(slot)    failed execution: a device error wins over everything
//   abandon(slot)       encoded frame Gekko never committed; damage retained
//   demand(fresh,valid) display_wake coalescing
//   invalidate(delta)   i2 = generation delta of a resize (0 also invalidates)
//   focus(active)       f1; loss after first active interrupts
//   viewport(valid)     f1; an invalid viewport retains no capacity wake
//   metrics(ok)         f1; sampled metrics still agree with the host
//   tick(ok, delta)     one service decision; i2 = handler generation delta
//   close_hook(reason)  i1: 1 = requested, 2 = native/user close
//
// cause: 0 none, 1 handler, 2 timeout, 3 interrupted, 4 host, 5 device.
module session {
  val BUDGET = 6

  type Ticket = { ep: int, gen: int, inc: int, seq: int }
  type Slot = { st: int, ep: int, gen: int, inc: int, seq: int } // st: 0 free, 1 encoded, 2 submitted
  type Pair = { a: Slot, b: Slot }
  type Sess = {
    n: int, cursor: int, credits: int, epoch: int, lastSeq: int,
    closed: bool, failed: bool, cause: int, latest: Ticket, retired: Ticket
  }
  type World = {
    w: Sess, slots: Pair,
    submitted: int, finished: int, completed: int, failedCnt: int,
    gen: int, acked: int, dirty: bool,
    pending: bool, deferred: bool, valid: bool, active: bool, seenActive: bool,
    metricsOk: bool, ticks: int, timedOut: bool, closeReq: bool,
    closeHooks: int, closeReason: int, frozen: bool, nextInc: int, hostFailed: bool
  }

  var op: str
  var i1: int
  var i2: int
  var f1: bool
  var f2: bool
  var x: World

  pure val NO_TICKET: Ticket = { ep: 0, gen: 0, inc: 0, seq: 0 }
  pure val FREE_SLOT: Slot = { st: 0, ep: 0, gen: 0, inc: 0, seq: 0 }
  pure val blankW: Sess = {
    n: 0, cursor: 0, credits: 0, epoch: 0, lastSeq: 0, closed: false,
    failed: false, cause: 0, latest: NO_TICKET, retired: NO_TICKET
  }
  pure val blankX: World = {
    w: blankW, slots: { a: FREE_SLOT, b: FREE_SLOT },
    submitted: 0, finished: 0, completed: 0, failedCnt: 0,
    gen: 0, acked: 0, dirty: false, pending: false, deferred: false,
    valid: false, active: false, seenActive: false, metricsOk: false,
    ticks: 0, timedOut: false, closeReq: false, closeHooks: 0,
    closeReason: 0, frozen: false, nextInc: 1, hostFailed: false
  }

  pure def getP(p: Pair, i: int): Slot = if (i == 0) p.a else p.b
  pure def putP(p: Pair, i: int, s: Slot): Pair =
    if (i == 0) { a: s, b: p.b } else { a: p.a, b: s }
  pure def tk(s: Slot): Ticket = { ep: s.ep, gen: s.gen, inc: s.inc, seq: s.seq }
  pure def occ(p: Pair): int =
    (if (p.a.st == 0) 0 else 1) + (if (p.b.st == 0) 0 else 1)
  pure def latch(s: Sess, c: int): Sess =
    if (s.cause == 0) { ...s, failed: true, cause: c } else { ...s, failed: true }
  // Lean `eligible`, over the owner sample built by the tick transition.
  pure def elig(s: Sess, liveGen: int, sub: int, fin: int, comp: int, err: int,
      stable: bool, drained: bool, clean: bool, act: bool): bool =
    stable and drained and clean and act and s.latest == s.retired and
    s.retired.ep == s.epoch and s.retired.gen == liveGen and s.retired.inc != 0 and
    s.lastSeq < s.retired.seq and s.retired.seq == sub and
    fin == sub and comp == sub and err == 0
  // display_wake demand with fresh = true (geometry and key events).
  pure def wakeFresh(m: World): World =
    if (not(m.valid)) { ...m, deferred: false }
    else if (occ(m.slots) >= 2) { ...m, deferred: true }
    else { ...m, pending: true, deferred: false }

  pure def doInit(nn: int): World = {
    ...blankX, w: { ...blankW, n: nn },
    gen: 1, dirty: true, pending: true, valid: true, metricsOk: true
  }

  // Production draws encode into the first free slot (frames_reserve);
  // the slot input is recorded but placement follows that rule.
  pure def doEncode(m: World, slot: int, press: bool): World =
    val live = (not(m.w.failed)) and (not(m.frozen)) and m.pending and
      m.slots.a.st != 1 and m.slots.b.st != 1
    if (not(live)) m
    else if (occ(m.slots) >= 2) { ...m, pending: false, deferred: true }
    else if (press) {
      if (occ(m.slots) > 0) { ...m, pending: false, deferred: true }
      else { ...m, pending: false, w: latch(m.w, 4), hostFailed: true }
    } else {
      val idx = if (m.slots.a.st == 0) 0 else 1
      val ticket: Ticket = { ep: m.w.epoch, gen: m.gen, inc: m.nextInc, seq: m.submitted + 1 }
      {
        ...m,
        w: if (m.w.closed) m.w else { ...m.w, latest: ticket },
        slots: putP(m.slots, idx, { st: 1, ep: ticket.ep, gen: ticket.gen, inc: ticket.inc, seq: ticket.seq }),
        pending: false, nextInc: m.nextInc + 1
      }
    }

  pure def doCommit(m: World, slot: int): World =
    val t = getP(m.slots, slot)
    if (t.st != 1) m
    else { ...m, submitted: t.seq, slots: putP(m.slots, slot, { ...t, st: 2 }) }

  pure def doRetireOk(m: World, slot: int): World =
    val t = getP(m.slots, slot)
    if (t.st == 0) m
    else {
      val cand = tk(t)
      {
        ...m,
        slots: putP(m.slots, slot, FREE_SLOT),
        submitted: if (t.st == 1) t.seq else m.submitted,
        finished: m.finished + 1, completed: m.completed + 1,
        acked: if (t.gen == m.gen) t.gen else m.acked,
        dirty: if (t.gen == m.gen) false else m.dirty,
        w: if (m.w.failed or m.w.closed) m.w
           else if (m.w.retired.inc == 0 or m.w.retired.seq <= cand.seq)
             { ...m.w, retired: cand }
           else m.w
      }
    }

  pure def doRetireErr(m: World, slot: int): World =
    val t = getP(m.slots, slot)
    if (t.st == 0) m
    else {
      ...m,
      slots: putP(m.slots, slot, FREE_SLOT),
      submitted: if (t.st == 1) t.seq else m.submitted,
      finished: m.finished + 1, failedCnt: m.failedCnt + 1,
      w: latch(m.w, 5), hostFailed: true
    }

  pure def doAbandon(m: World, slot: int): World =
    val t = getP(m.slots, slot)
    if (t.st != 1) m
    else {
      ...m,
      slots: putP(m.slots, slot, FREE_SLOT),
      deferred: true,
      w: if (m.w.retired == tk(t)) { ...m.w, retired: NO_TICKET } else m.w
    }

  pure def doDemand(m: World, fresh: bool, v: bool): World =
    if (not(v)) { ...m, valid: false, deferred: false }
    else if (occ(m.slots) >= 2) {
      if (m.dirty or fresh) { ...m, valid: true, deferred: true } else { ...m, valid: true }
    } else if (m.deferred) { ...m, valid: true, pending: true, deferred: false }
    else if ((m.dirty and occ(m.slots) == 0) or fresh) { ...m, valid: true, pending: true }
    else { ...m, valid: true }

  pure def doInvalidate(m: World, delta: int): World =
    if (m.w.failed or m.w.closed or m.frozen) m
    else
      wakeFresh({
        ...m,
        w: { ...m.w, epoch: m.w.epoch + 1, retired: NO_TICKET },
        gen: m.gen + delta, dirty: if (delta == 1) true else m.dirty
      })

  pure def doFocus(m: World, act: bool): World =
    if (act) { ...m, active: true, seenActive: true }
    else if (m.seenActive and (not(m.w.closed)) and (not(m.frozen)))
      { ...m, active: false, w: latch(m.w, 3), hostFailed: true }
    else { ...m, active: false }

  pure def doTick(m: World, handlerOk: bool, delta: int): World =
    val m1 = { ...m, ticks: m.ticks + 1 }
    if (m.w.failed or m.frozen) m1
    else if (m.hostFailed or m.failedCnt > 0)
      { ...m1, w: latch(m.w, if (m.failedCnt > 0) 5 else 4), closeReq: true }
    else if ((not(m.active)) and m.seenActive)
      { ...m1, w: latch(m.w, 3), hostFailed: true, closeReq: true }
    else if (m1.ticks >= BUDGET)
      { ...m1, timedOut: true, w: latch(m.w, 2), closeReq: true }
    else if ((not(m.seenActive)) or (not(m.active))) m1
    else {
      val stable = m.metricsOk and m.valid
      val drained = occ(m.slots) == 0
      val clean = (not(m.dirty)) and m.acked == m.gen and m.valid and
        (not(m.deferred)) and (not(m.pending))
      if (not(elig(m.w, m.gen, m.submitted, m.finished, m.completed, m.failedCnt,
          stable, drained, clean, m.active))) m1
      else {
        val paid = { ...m1.w, credits: m1.w.credits + 1, lastSeq: m.w.retired.seq, retired: NO_TICKET }
        if (m.w.cursor == m.w.n)
          { ...m1, w: { ...paid, closed: true }, closeReq: true }
        else if (handlerOk) {
          val afterKey = {
            ...m1, w: { ...paid, cursor: paid.cursor + 1, epoch: paid.epoch + 1 },
            gen: if (delta == 1) m.gen + 1 else m.gen,
            dirty: if (delta == 1) true else m.dirty
          }
          wakeFresh(afterKey)
        } else { ...m1, w: latch(paid, 1), closeReq: true }
      }
    }

  pure def doCloseHook(m: World, reason: int): World =
    if (m.closeHooks >= 1) m
    else if (reason == 1 and (not(m.closeReq))) m
    else if (reason != 1 and reason != 2) m
    else {
      val base = { ...m, closeHooks: 1, closeReason: reason, frozen: true }
      if (reason == 2 and (not(m.w.closed))) { ...base, w: latch(m.w, 3) } else base
    }

  action init_with(nn: int): bool = all {
    x' = doInit(nn), op' = "init", i1' = nn, i2' = 0, f1' = false, f2' = false,
  }
  action encode_with(slot: int, press: bool): bool = all {
    x' = doEncode(x, slot, press), op' = "encode", i1' = slot, i2' = 0, f1' = press, f2' = false,
  }
  action commit_with(slot: int): bool = all {
    x' = doCommit(x, slot), op' = "commit", i1' = slot, i2' = 0, f1' = false, f2' = false,
  }
  action retire_ok_with(slot: int): bool = all {
    x' = doRetireOk(x, slot), op' = "retire_ok", i1' = slot, i2' = 0, f1' = false, f2' = false,
  }
  action retire_err_with(slot: int): bool = all {
    x' = doRetireErr(x, slot), op' = "retire_err", i1' = slot, i2' = 0, f1' = false, f2' = false,
  }
  action abandon_with(slot: int): bool = all {
    x' = doAbandon(x, slot), op' = "abandon", i1' = slot, i2' = 0, f1' = false, f2' = false,
  }
  action demand_with(fresh: bool, v: bool): bool = all {
    x' = doDemand(x, fresh, v), op' = "demand", i1' = 0, i2' = 0, f1' = fresh, f2' = v,
  }
  action invalidate_with(delta: int): bool = all {
    x' = doInvalidate(x, delta), op' = "invalidate", i1' = 0, i2' = delta, f1' = false, f2' = false,
  }
  action focus_with(act: bool): bool = all {
    x' = doFocus(x, act), op' = "focus", i1' = 0, i2' = 0, f1' = act, f2' = false,
  }
  action viewport_with(v: bool): bool = all {
    x' = { ...x, valid: v, deferred: if (v) x.deferred else false },
    op' = "viewport", i1' = 0, i2' = 0, f1' = v, f2' = false,
  }
  action metrics_with(ok: bool): bool = all {
    x' = { ...x, metricsOk: ok },
    op' = "metrics", i1' = 0, i2' = 0, f1' = ok, f2' = false,
  }
  action tick_with(handlerOk: bool, delta: int): bool = all {
    x' = doTick(x, handlerOk, delta), op' = "tick", i1' = 0, i2' = delta, f1' = handlerOk, f2' = false,
  }
  action close_hook_with(reason: int): bool = all {
    x' = doCloseHook(x, reason), op' = "close_hook", i1' = reason, i2' = 0, f1' = false, f2' = false,
  }

  action init = all {
    x' = blankX, op' = "init", i1' = 0, i2' = 0, f1' = false, f2' = false,
  }

  action step = any {
    nondet nn = 0.to(2).oneOf()
    init_with(nn),
    nondet slot = 0.to(1).oneOf()
    nondet press = Bool.oneOf()
    encode_with(slot, press),
    nondet slot2 = 0.to(1).oneOf()
    commit_with(slot2),
    nondet slot3 = 0.to(1).oneOf()
    retire_ok_with(slot3),
    nondet slot4 = 0.to(1).oneOf()
    retire_err_with(slot4),
    nondet slot5 = 0.to(1).oneOf()
    abandon_with(slot5),
    nondet fresh = Bool.oneOf()
    nondet vv = Bool.oneOf()
    demand_with(fresh, vv),
    nondet delta = 0.to(1).oneOf()
    invalidate_with(delta),
    nondet act = Bool.oneOf()
    focus_with(act),
    nondet v2 = Bool.oneOf()
    viewport_with(v2),
    nondet ok2 = Bool.oneOf()
    metrics_with(ok2),
    nondet hok = Bool.oneOf()
    nondet delta2 = 0.to(1).oneOf()
    tick_with(hok, delta2),
    nondet reason = 1.to(2).oneOf()
    close_hook_with(reason),
  }

  // ---- invariants (independent of the implementation) ----------------------

  val inv_cursor = x.w.cursor <= x.w.n and x.w.cursor <= x.w.credits and
    x.w.credits <= x.w.cursor + 1 and x.w.credits <= x.w.lastSeq and
    x.w.cursor <= x.w.epoch
  val inv_closed = (not(x.w.closed)) or
    (x.w.cursor == x.w.n and x.w.credits == x.w.n + 1)
  val inv_live_credits = x.w.failed or x.w.closed or x.w.credits == x.w.cursor
  // An older submitted frame may still occupy the other slot. Its
  // sequence precedes the retired ticket but it has not completed yet.
  pure def outstandingBefore(t: Slot, seq: int): int =
    if (t.st == 2 and t.seq < seq) 1 else 0
  val inv_retired = x.w.retired.inc == 0 or
    (x.finished > 0 and x.w.retired.seq > 0 and
     x.w.retired.inc != x.slots.a.inc and x.w.retired.inc != x.slots.b.inc and
     x.w.retired.seq <= x.finished + outstandingBefore(x.slots.a, x.w.retired.seq)
                                   + outstandingBefore(x.slots.b, x.w.retired.seq) and x.w.retired.seq <= x.submitted and
     x.w.retired.seq <= x.w.latest.seq and x.w.retired.inc < x.nextInc)
  val inv_latest = x.w.latest.inc == 0 or x.w.latest.inc < x.nextInc
  val inv_slots_inc = x.slots.a.inc == 0 or x.slots.b.inc == 0 or
    x.slots.a.inc != x.slots.b.inc
  val inv_slots_enc = not(x.slots.a.st == 1 and x.slots.b.st == 1)
  val inv_slot_seq =
    (x.slots.a.st != 1 or x.slots.a.seq == x.submitted + 1) and
    (x.slots.b.st != 1 or x.slots.b.seq == x.submitted + 1) and
    (x.slots.a.st != 2 or x.slots.a.seq <= x.submitted) and
    (x.slots.b.st != 2 or x.slots.b.seq <= x.submitted)
  val inv_failed = x.failedCnt == 0 or x.w.failed
  val inv_deadline = x.ticks < BUDGET or x.timedOut or x.w.failed or x.frozen
  val inv_close = x.closeHooks <= 1 and ((not(x.frozen)) or x.closeHooks == 1) and
    (x.closeReason != 1 or x.closeReq)
  // pending (queued Gekko display) and deferred (host capacity wake) may
  // transiently coexist after an abandon; the next demand coalesces them.
  // Exercise a service tick without fresh damage at every reachable state.
  // Capacity must preserve the retry. Returning capacity must publish it.
  val inv_wake = {
    val service = doDemand(x, false, true)
    val hidden = doDemand(x, false, false)
    not(hidden.deferred) and hidden.pending == x.pending and
      (not(x.deferred) or
        (if (occ(x.slots) >= 2) service.deferred and service.pending == x.pending
         else service.pending and not(service.deferred))) and
      (op != "demand" or (if (f2) occ(x.slots) >= 2 or not(x.deferred)
                           else not(x.deferred)))
  }
  val inv_panel = x.acked <= x.gen and (x.acked == x.gen or x.dirty)
  val inv_slot_ticket = (x.slots.a.st == 0 or x.slots.a.inc < x.nextInc) and
    (x.slots.b.st == 0 or x.slots.b.inc < x.nextInc)
  val safe = inv_cursor and inv_closed and inv_live_credits and inv_retired and
    inv_latest and inv_slots_inc and inv_slots_enc and inv_slot_seq and
    inv_failed and inv_deadline and inv_close and inv_wake and inv_panel and
    inv_slot_ticket

  // ---- named cases ----------------------------------------------------------

  // Minimal overlap from the random trace with seed 0x803c.
  run abandonWakeTest = init.then(init_with(0)).then(encode_with(0, false))
    .then(invalidate_with(0)).then(abandon_with(0))
    .expect(x.pending and x.deferred and inv_wake)
    .then(demand_with(false, true))
    .expect(x.pending and not(x.deferred) and x.w.credits == 0)

  run happyPathTest = init.then(init_with(1)).then(focus_with(true))
    .then(encode_with(0, false)).then(retire_ok_with(0))
    .then(tick_with(true, 1)).then(encode_with(0, false))
    .then(commit_with(0)).then(retire_ok_with(0))
    .then(tick_with(true, 0)).then(close_hook_with(1))
    .expect(x.w.closed and x.w.credits == 2 and x.w.cursor == 1 and
      x.closeHooks == 1 and x.closeReason == 1 and x.gen == 2 and not(x.w.failed))
  run emptyPlanTest = init.then(init_with(0)).then(focus_with(true))
    .then(encode_with(0, false)).then(commit_with(0)).then(retire_ok_with(0))
    .then(tick_with(true, 0)).then(close_hook_with(1))
    .expect(x.w.closed and x.w.credits == 1 and x.w.cursor == 0 and x.w.lastSeq == 1)
  run staleEpochTest = init.then(init_with(1)).then(focus_with(true))
    .then(encode_with(0, false)).then(invalidate_with(0))
    .then(retire_ok_with(0)).then(tick_with(true, 0))
    .expect(x.w.credits == 0 and x.w.cursor == 0 and x.w.epoch == 1 and not(x.w.failed))
  run abandonReuseTest = init.then(init_with(1)).then(focus_with(true))
    .then(encode_with(0, false)).then(abandon_with(0))
    .then(demand_with(true, true)).then(encode_with(0, false))
    .then(commit_with(0)).then(retire_ok_with(0)).then(tick_with(true, 0))
    .expect(x.w.cursor == 1 and x.w.credits == 1 and x.w.lastSeq == 1 and
      x.slots.b.inc == 0 and x.slots.a.st == 0 and x.w.latest.inc == 2)
  run reversedRetireTest = init.then(init_with(2)).then(focus_with(true))
    .then(encode_with(0, false)).then(commit_with(0))
    .then(demand_with(true, true)).then(encode_with(1, false))
    .then(retire_ok_with(1)).then(retire_ok_with(0)).then(tick_with(true, 0))
    .expect(x.w.credits == 1 and x.w.lastSeq == 2 and x.w.cursor == 1)
  run newestFirstTest = init.then(init_with(1)).then(focus_with(true))
    .then(encode_with(0, false)).then(commit_with(0))
    .then(demand_with(true, true)).then(encode_with(1, false))
    .then(retire_ok_with(1)).then(tick_with(true, 0))
    .expect(x.w.retired.seq == 2 and x.completed == 1 and x.w.credits == 0 and inv_retired)
    .then(retire_ok_with(0)).then(tick_with(true, 0))
    .expect(x.w.credits == 1 and x.w.lastSeq == 2)
  run failedOlderSlotTest = init.then(init_with(1)).then(focus_with(true))
    .then(encode_with(0, false)).then(commit_with(0))
    .then(demand_with(true, true)).then(encode_with(1, false))
    .then(retire_err_with(0)).then(tick_with(true, 0))
    .expect(x.w.failed and x.w.cause == 5 and x.w.credits == 0 and x.failedCnt == 1 and
      x.completed == 0 and x.finished == 1 and x.submitted == 1)
  run duplicateRetireTest = init.then(init_with(1)).then(focus_with(true))
    .then(encode_with(0, false)).then(retire_ok_with(0)).then(retire_ok_with(0))
    .then(tick_with(true, 0))
    .expect(x.w.credits == 1 and x.w.cursor == 1 and x.completed == 1)
  run handlerRejectTest = init.then(init_with(1)).then(focus_with(true))
    .then(encode_with(0, false)).then(retire_ok_with(0)).then(tick_with(false, 0))
    .expect(x.w.failed and x.w.cause == 1 and x.w.credits == 1 and x.w.cursor == 0)
  run nativeCloseTest = init.then(init_with(1)).then(focus_with(true))
    .then(close_hook_with(2))
    .expect(x.frozen and x.w.failed and x.w.cause == 3 and x.closeReason == 2)
  run timeoutTest = init.then(init_with(1))
    .then(tick_with(false, 0)).then(tick_with(false, 0)).then(tick_with(false, 0))
    .then(tick_with(false, 0)).then(tick_with(false, 0)).then(tick_with(false, 0))
    .expect(x.timedOut and x.w.failed and x.w.cause == 2 and x.w.credits == 0)
  run focusLossTest = init.then(init_with(1)).then(focus_with(true)).then(focus_with(false))
    .expect(x.w.failed and x.w.cause == 3 and x.hostFailed)
  run pressureFailTest = init.then(init_with(1)).then(encode_with(0, true))
    .expect(x.w.failed and x.w.cause == 4 and x.hostFailed and x.nextInc == 1)
  run noopKeyTest = init.then(init_with(1)).then(focus_with(true))
    .then(encode_with(0, false)).then(retire_ok_with(0)).then(tick_with(true, 0))
    .then(encode_with(0, false)).then(retire_ok_with(0)).then(tick_with(true, 0))
    .expect(x.w.closed and x.w.credits == 2 and x.gen == 1 and x.submitted == 2)
}
