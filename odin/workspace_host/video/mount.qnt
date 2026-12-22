// Mount authority, debts and wakes of the workspace video pane. The replay in
// tests/workspace_host/video/replay drives the production decisions with the
// recorded inputs and compares every field after every step.
module mount {
  pure val MAXIMUM = 18446744073709551615

  type MountState = {
    epoch: int, generation: int, attempted: int, failed: int, capture: int,
    region: str, owed: bool, woke: bool, deferred: bool, closing: bool,
    captures: int, wakes: int, abandons: int, released: int
  }
  type MountInput = {
    op: str, arg: int, eligible: bool, visible: bool, current: bool, clear: bool,
    receipt: bool, submitted: bool, success: bool, ok: bool
  }
  type Outcome = { after: MountState, effect: str }

  var st: MountState
  var last: MountInput
  var effect: str
  // The replay selector. It repeats last.op.
  var op: str

  pure val blank = {
    op: "init", arg: 0, eligible: false, visible: false, current: false, clear: false,
    receipt: false, submitted: false, success: false, ok: false
  }

  pure def bumped(e: int): int = if (e == 0 or e == MAXIMUM) 0 else e + 1
  pure def quiet(s: MountState): bool = s.capture == 0 and s.region == "Vacant"
  pure def out(s: MountState, e: str): Outcome = { after: s, effect: e }

  pure def onObserve(s: MountState, i: MountInput): Outcome =
    if (i.arg != s.generation) out(s.with("generation", i.arg).with("epoch", bumped(s.epoch)), "None")
    else out(s, "None")

  pure def onGate(s: MountState, i: MountInput): Outcome = {
    val w = s.with("woke", false)
    if (w.closing) out(w.with("deferred", false), "Draw")
    else if (not(quiet(w))) out(w.with("owed", true), "Defer")
    else {
      val c = w.with("deferred", false).with("owed", false)
      if (not(w.deferred) and i.eligible and i.visible and not(i.current) and
          w.attempted != w.generation and w.epoch != 0)
        out(c.with("capture", w.epoch).with("attempted", w.generation)
          .with("deferred", true).with("owed", true), "Capture")
      else out(c, "Draw")
    }
  }

  pure def onCaptureDone(s: MountState, i: MountInput): Outcome =
    if (s.capture == 0) out(s, "None")
    else {
      val accept = s.epoch != 0 and s.capture == s.epoch and not(s.closing) and i.ok
      val d = s.with("capture", 0)
      out(if (s.closing) d else d.with("owed", true), if (accept) "Accept" else "Reject")
    }

  pure def onAppend(s: MountState, i: MountInput): Outcome =
    if (s.closing or not(quiet(s)) or s.epoch == 0) out(s, "Matte")
    else if (not(i.current))
      out(if (s.attempted != s.generation) s.with("owed", true) else s, "Matte")
    else if (not(i.clear) or s.failed == s.generation) out(s, "Matte")
    else out(s, "Encode")

  pure def onEncoded(s: MountState, i: MountInput): Outcome =
    if (s.closing or not(quiet(s))) out(s, "Matte")
    else if (not(i.receipt)) out(s.with("failed", s.generation), "Matte")
    else {
      val held = s.with("region", "Appended")
      if (not(s.epoch != 0 and i.eligible)) out(held.with("failed", s.generation), "Abandon")
      else out(held, "Keep")
    }

  pure def onRetire(s: MountState, i: MountInput): Outcome =
    if (s.region != "Appended") out(s, "None")
    else if (not(i.submitted)) {
      val v = s.with("region", "Vacant")
      out(if (s.closing) v else v.with("owed", true), "Report_Discard")
    }
    else out(s.with("region", if (i.success) "Completed" else "Failed"),
             if (i.success) "Report_Success" else "Report_Failure")

  pure def onPoll(s: MountState, i: MountInput): Outcome =
    if ((s.region != "Completed" and s.region != "Failed") or not(i.ok)) out(s, "None")
    else {
      val v = s.with("region", "Vacant")
      out(if (not(i.eligible) and not(s.closing)) v.with("owed", true) else v, "Released")
    }

  pure def onWake(s: MountState): Outcome =
    if (s.owed and not(s.woke) and quiet(s) and not(s.closing)) out(s.with("woke", true), "Wake")
    else out(s, "None")

  pure def onClose(s: MountState): Outcome =
    if (s.closing) out(s, "None")
    else out(s.with("closing", true).with("epoch", bumped(s.epoch))
      .with("owed", false).with("woke", false).with("deferred", false), "None")

  pure def decide(s: MountState, i: MountInput): Outcome =
    if (i.op == "observe") onObserve(s, i)
    else if (i.op == "gate") onGate(s, i)
    else if (i.op == "captureDone") onCaptureDone(s, i)
    else if (i.op == "append") onAppend(s, i)
    else if (i.op == "encoded") onEncoded(s, i)
    else if (i.op == "retire") onRetire(s, i)
    else if (i.op == "poll") onPoll(s, i)
    else if (i.op == "wake") onWake(s)
    else if (i.op == "close") onClose(s)
    // Test-only input that places the epoch one step below exhaustion.
    else out(s.with("epoch", MAXIMUM - 1), "None")

  action init = all {
    st' = { epoch: 1, generation: 0, attempted: 0, failed: 0, capture: 0, region: "Vacant",
            owed: false, woke: false, deferred: false, closing: false,
            captures: 0, wakes: 0, abandons: 0, released: 0 },
    last' = blank,
    effect' = "None",
    op' = "init"
  }

  action deliver(i: MountInput): bool = {
    val o = decide(st, i)
    val e = o.effect
    all {
      st' = o.after
        .with("captures", st.captures + (if (e == "Capture") 1 else 0))
        .with("wakes", st.wakes + (if (e == "Wake") 1 else 0))
        .with("abandons", st.abandons + (if (e == "Abandon") 1 else 0))
        .with("released", st.released + (if (e == "Released" or e == "Report_Discard") 1 else 0)),
      last' = i,
      effect' = e,
      op' = i.op
    }
  }

  action observe(g: int): bool = deliver(blank.with("op", "observe").with("arg", g))
  action gate(eligible: bool, visible: bool, current: bool): bool =
    deliver(blank.with("op", "gate").with("eligible", eligible).with("visible", visible).with("current", current))
  action captureDone(ok: bool): bool = deliver(blank.with("op", "captureDone").with("ok", ok))
  action appendRegion(current: bool, clear: bool): bool =
    deliver(blank.with("op", "append").with("current", current).with("clear", clear))
  action encoded(receipt: bool, eligible: bool): bool =
    deliver(blank.with("op", "encoded").with("receipt", receipt).with("eligible", eligible))
  action retire(submitted: bool, success: bool): bool =
    deliver(blank.with("op", "retire").with("submitted", submitted).with("success", success))
  action poll(ok: bool, eligible: bool): bool =
    deliver(blank.with("op", "poll").with("ok", ok).with("eligible", eligible))
  action wake = deliver(blank.with("op", "wake"))
  action shutdown = deliver(blank.with("op", "close"))
  action saturate = deliver(blank.with("op", "saturate"))

  action step = {
    nondet a = Set(true, false).oneOf()
    nondet b = Set(true, false).oneOf()
    nondet c = Set(true, false).oneOf()
    nondet g = Set(1, 2, 3).oneOf()
    any {
      observe(g), gate(a, b, c), gate(true, true, false), captureDone(a), appendRegion(a, b),
      appendRegion(true, true), encoded(a, b), retire(a, b), poll(a, b), wake, shutdown, saturate
    }
  }

  val safe = and {
    not(st.capture != 0 and st.region != "Vacant"),
    st.closing implies not(st.owed),
    st.woke implies st.owed,
    effect == "Wake" implies (quiet(st) and st.owed and not(st.closing)),
    effect == "Accept" implies (st.epoch != 0 and not(st.closing)),
    effect == "Capture" implies (st.capture == st.epoch and st.epoch != 0 and not(st.closing)),
    effect == "Keep" implies (st.region == "Appended" and st.epoch != 0 and not(st.closing)),
    st.epoch >= 0 and st.epoch <= MAXIMUM
  }

  run publishTest = init
    .then(observe(7)).then(gate(true, true, false)).expect(effect == "Capture")
    .then(gate(true, true, false)).expect(effect == "Defer")
    .then(captureDone(true)).expect(effect == "Accept")
    .then(wake).expect(effect == "Wake").then(wake).expect(effect == "None" and st.wakes == 1)
    .then(gate(true, true, true)).expect(effect == "Draw")
    .then(appendRegion(true, true)).expect(effect == "Encode")
    .then(encoded(true, true)).expect(effect == "Keep")
    .then(retire(true, true)).expect(effect == "Report_Success")
    .then(poll(false, true)).expect(st.region == "Completed")
    .then(poll(true, true)).expect(effect == "Released" and st.released == 1)

  run abandonTest = init
    .then(observe(4)).then(appendRegion(true, true)).then(encoded(true, false))
    .expect(effect == "Abandon")
    .then(gate(true, true, true)).expect(effect == "Defer")
    .then(retire(false, false)).expect(effect == "Report_Discard")
    .then(wake).expect(effect == "Wake")
    .then(gate(true, true, true)).then(appendRegion(true, true)).expect(effect == "Matte")
    // Only a later generation recovers, with its own receipt and release.
    .then(observe(5)).then(appendRegion(true, true)).expect(effect == "Encode")
    .then(encoded(true, true)).expect(effect == "Keep")
    .then(retire(true, true)).then(poll(true, true))
    .expect(effect == "Released" and st.abandons == 1 and st.released == 2)

  run pendingSlotsTest = init
    .then(observe(2)).then(gate(true, true, false))
    .then(gate(true, true, false)).then(gate(true, true, false)).expect(effect == "Defer")
    .then(appendRegion(true, true)).expect(effect == "Matte")
    .then(encoded(true, true)).expect(effect == "Matte" and st.region == "Vacant")
    .then(wake).expect(effect == "None")

  run staleSeekTest = init
    .then(observe(2)).then(gate(true, true, false)).then(observe(3))
    .then(captureDone(true)).expect(effect == "Reject")
    .then(gate(true, true, false)).expect(effect == "Draw")
    .then(gate(true, true, false)).expect(effect == "Capture")

  run staleSuccessTest = init
    .then(observe(2)).then(appendRegion(true, true)).then(encoded(true, true))
    .then(observe(3)).then(retire(true, true)).then(poll(true, false))
    .expect(effect == "Released" and st.owed)

  run duplicateReleaseTest = init
    .then(observe(2)).then(appendRegion(true, true)).then(encoded(true, true))
    .then(retire(false, false)).then(retire(false, false)).expect(effect == "None" and st.released == 1)
    .then(poll(true, true)).expect(effect == "None")
    .then(captureDone(true)).expect(effect == "None")

  run pausedIdleTest = init
    .then(observe(5)).then(gate(true, true, true)).then(wake).expect(effect == "None")
    .then(gate(true, true, true)).then(wake).expect(st.wakes == 0 and st.captures == 0)

  run failedCaptureTest = init
    .then(observe(5)).then(gate(true, true, false)).then(captureDone(false)).expect(effect == "Reject")
    .then(gate(true, true, false)).then(appendRegion(false, true)).expect(effect == "Matte" and not(st.owed))
    .then(gate(true, true, false)).expect(effect == "Draw" and st.captures == 1)

  run saturationTest = init
    .then(saturate).then(observe(1)).expect(st.epoch == MAXIMUM)
    .then(observe(2)).expect(st.epoch == 0)
    .then(gate(true, true, false)).expect(effect == "Draw")
    .then(observe(3)).expect(st.epoch == 0)
    .then(appendRegion(true, true)).expect(effect == "Matte")

  run closeCaptureTest = init
    .then(observe(5)).then(gate(true, true, false)).then(shutdown).expect(st.capture != 0 and not(st.owed))
    .then(captureDone(true)).expect(effect == "Reject" and not(st.owed))
    .then(wake).expect(effect == "None")
    .then(gate(true, true, false)).expect(effect == "Draw")
}
