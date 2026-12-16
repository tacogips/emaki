// Bounded model of the one-slot painter frame lifetime of odin/chart_view/lifetime.odin.
//
// Independent of the Odin code: it restates metal_notes/design.md on small integers and
// shares no code with the implementation. Metal execution, floating point and allocation
// belong to the native tests. The same transition system is proved in Lifetime.lean.
//
// Phases: 0 idle, 1 reserved, 2 prepared, 3 encoded, 4 submitted, 5 faulted.
// Operations (inputs in `In`): init reserve stage_fail staged discard encode_abort encode
// reconcile complete timeout close. Every post-state records the operation, all of its
// inputs, a witness copy of the pre-state and whether the transition fired. A refused
// operation changes nothing (applied = false).
//
// Gekko facts the model assumes (checked by the window tests, not here): submitted + 1 is
// assigned before draw and the count is incremented only just before commit, so with no
// intervening submission submitted = seq - 1 proves abandonment and submitted = seq proves
// the commit; `settled` is gpu_snapshot.settled; a drained close follows the drain barrier.
module lifetime {
  type S = { phase: int, closed: bool, gen: int, acq: int, ret: int, seq: int }
  type In = { t: int, q: int, n: int, settled: bool, fail: bool, ok: bool, drained: bool }
  type R = { s: S, applied: bool }

  var op: str
  var inp: In
  var st: S
  var pre: S
  var applied: bool

  pure val S0: S = { phase: 0, closed: false, gen: 0, acq: 0, ret: 0, seq: 0 }
  pure val NI: In = { t: 0, q: 0, n: 0, settled: false, fail: false, ok: false, drained: false }

  pure def retire(s: S): S = { ...s, phase: 0, ret: s.ret + 1 }

  pure def reduce(s: S, o: str, i: In): R = {
    val noop: R = { s: s, applied: false }
    if (o == "reserve") {
      if (s.phase == 0 and not(s.closed)) { s: { ...s, phase: 1, gen: s.gen + 1, acq: s.acq + 1 }, applied: true } else noop
    } else if (o == "stage_fail") {
      if (s.phase == 1 and i.t == s.gen) { s: retire(s), applied: true } else noop
    } else if (o == "staged") {
      if (s.phase == 1 and i.t == s.gen) { s: { ...s, phase: 2 }, applied: true } else noop
    } else if (o == "discard" or o == "encode_abort") {
      if (s.phase == 2 and i.t == s.gen) { s: retire(s), applied: true } else noop
    } else if (o == "encode") {
      if (s.phase == 2 and i.t == s.gen and i.q >= 1) { s: { ...s, phase: 3, seq: i.q }, applied: true } else noop
    } else if (o == "reconcile") {
      if (s.phase == 3) {
        if (i.n + 1 == s.seq) { s: retire(s), applied: true }
        else if (i.n == s.seq) {
          if (i.fail) { s: { ...s, phase: 5 }, applied: true }
          else if (i.settled) { s: retire(s), applied: true }
          else { s: { ...s, phase: 4 }, applied: true }
        }
        else { s: { ...s, phase: 5 }, applied: true }
      } else if (s.phase == 4) {
        if (i.fail) { s: { ...s, phase: 5 }, applied: true }
        else if (i.settled) { s: retire(s), applied: true }
        else noop
      } else noop
    } else if (o == "complete") {
      if ((s.phase == 3 or s.phase == 4) and i.t == s.gen) {
        if (i.ok) { s: retire(s), applied: true } else { s: { ...s, phase: 5 }, applied: true }
      } else noop
    } else if (o == "timeout") {
      if (s.phase == 3 or s.phase == 4) { s: { ...s, phase: 5 }, applied: true } else noop
    } else if (o == "close") {
      if (s.phase == 0) { s: { ...s, closed: true }, applied: true }
      else if (s.phase == 1 or s.phase == 2 or i.drained) { s: { ...retire(s), closed: true }, applied: true }
      else { s: { ...s, closed: true }, applied: true }
    } else noop
  }

  action init = all {
    op' = "init",
    inp' = NI,
    st' = S0,
    pre' = S0,
    applied' = false,
  }

  action cmd(o: str, i: In): bool = {
    val r = reduce(st, o, i)
    all {
      op' = o,
      inp' = i,
      pre' = st,
      st' = r.s,
      applied' = r.applied,
    }
  }

  pure val OPS = Set("reserve", "stage_fail", "staged", "discard", "encode_abort", "encode", "reconcile", "complete", "timeout", "close")
  pure val TS = Set(0, 1, 2, 3)
  pure val QS = Set(0, 1, 2, 3)
  pure val NS = Set(0, 1, 2, 3, 4)

  action step = {
    nondet o = OPS.oneOf()
    nondet t = TS.oneOf()
    nondet q = QS.oneOf()
    nondet n = NS.oneOf()
    nondet se = Set(true, false).oneOf()
    nondet fa = Set(true, false).oneOf()
    nondet ok = Set(true, false).oneOf()
    nondet dr = Set(true, false).oneOf()
    cmd(o, { t: t, q: q, n: n, settled: se, fail: fa, ok: ok, drained: dr })
  }

  // ----- invariants -----

  // Occupancy is a bit; zero exactly when idle; the generation counts acquisitions.
  val occupancyOk: bool = and {
    st.gen == st.acq,
    st.ret <= st.acq,
    st.acq <= st.ret + 1,
    (st.phase == 0) == (st.acq == st.ret),
    st.phase >= 0,
    st.phase <= 5,
  }

  val seqOk: bool = not(st.phase == 3 or st.phase == 4) or st.seq >= 1

  // The outstanding generation never changes while the frame is occupied.
  val genImmutableOk: bool = pre.phase == 0 or st.gen == pre.gen

  val genMonotoneOk: bool = st.gen >= pre.gen and st.acq >= pre.acq

  // A reservation fires only from an idle, open frame with every earlier acquisition retired.
  val noReuseOk: bool = not(op == "reserve" and applied) or (pre.phase == 0 and pre.acq == pre.ret and not(pre.closed))

  // At most one retirement per step and per acquisition.
  val retireOnceOk: bool = st.ret <= pre.ret + 1

  // A token other than the outstanding generation never fires.
  val staleOk: bool = not(applied and (op == "stage_fail" or op == "staged" or op == "discard" or op == "encode_abort" or op == "encode" or op == "complete")) or inp.t == pre.gen

  // A retirement of an encoded or submitted frame needs evidence: abandonment, terminal
  // success, or a drained close. A fault (error, timeout, protocol) retires nothing.
  val evidenceOk: bool = not((pre.phase == 3 or pre.phase == 4) and st.ret == pre.ret + 1) or (
    (op == "reconcile" and (
      (pre.phase == 3 and inp.n + 1 == pre.seq) or
      (pre.phase == 3 and inp.n == pre.seq and not(inp.fail) and inp.settled) or
      (pre.phase == 4 and not(inp.fail) and inp.settled)
    )) or
    (op == "complete" and inp.ok) or
    (op == "close" and inp.drained)
  )

  // A faulted frame is left only through a drained close.
  val faultStickyOk: bool = pre.phase != 5 or st.phase == 5 or (op == "close" and inp.drained)

  val refusedOk: bool = applied or st == pre

  val safe: bool = and {
    occupancyOk,
    seqOk,
    genImmutableOk,
    genMonotoneOk,
    noReuseOk,
    retireOnceOk,
    staleOk,
    evidenceOk,
    faultStickyOk,
    refusedOk,
  }

  // ----- named runs -----

  pure def tok(g: int): In = { ...NI, t: g }
  pure def enc(g: int, q: int): In = { ...NI, t: g, q: q }
  pure def rec(n: int, settled: bool, failed: bool): In = { ...NI, n: n, settled: settled, fail: failed }

  // Reserve, stage, encode (sequence 3), the window commits it and it settles: one retirement.
  run success_run = init
    .then(cmd("reserve", NI))
    .expect(st.phase == 1 and st.gen == 1 and st.acq == 1 and st.ret == 0 and applied and safe)
    .then(cmd("reserve", NI))
    .expect(not(applied) and st.phase == 1 and safe)
    .then(cmd("staged", tok(1)))
    .expect(st.phase == 2 and safe)
    .then(cmd("encode", enc(1, 3)))
    .expect(st.phase == 3 and st.seq == 3 and safe)
    .then(cmd("reconcile", rec(3, false, false)))
    .expect(st.phase == 4 and st.ret == 0 and safe)
    .then(cmd("reserve", NI))
    .expect(not(applied) and safe)
    .then(cmd("reconcile", rec(3, true, false)))
    .expect(st.phase == 0 and st.ret == 1 and st.acq == 1 and safe)
    .then(cmd("reserve", NI))
    .expect(applied and st.gen == 2 and st.phase == 1 and safe)

  // Abandonment: submitted = seq - 1 proves the attempt never committed, so the frame is
  // reusable; a count that fits neither case is a protocol error and faults.
  run abandon_run = init
    .then(cmd("reserve", NI))
    .then(cmd("staged", tok(1)))
    .then(cmd("encode", enc(1, 3)))
    .then(cmd("reconcile", rec(2, false, false)))
    .expect(st.phase == 0 and st.ret == 1 and applied and safe)
    .then(cmd("reserve", NI))
    .then(cmd("staged", tok(2)))
    .then(cmd("encode", enc(2, 4)))
    .then(cmd("reconcile", rec(9, true, false)))
    .expect(st.phase == 5 and st.ret == 1 and safe)
    .then(cmd("reserve", NI))
    .expect(not(applied) and safe)
    .then(cmd("close", { ...NI, drained: true }))
    .expect(st.phase == 0 and st.closed and st.ret == 2 and safe)

  // Delayed failure: committed and not yet settled, then an error: faulted and occupied
  // until the drained close; settled success can no longer retire it.
  run delayed_failure_run = init
    .then(cmd("reserve", NI))
    .then(cmd("staged", tok(1)))
    .then(cmd("encode", enc(1, 2)))
    .then(cmd("reconcile", rec(2, false, false)))
    .expect(st.phase == 4 and safe)
    .then(cmd("reconcile", rec(2, false, true)))
    .expect(st.phase == 5 and st.ret == 0 and safe)
    .then(cmd("reconcile", rec(2, true, false)))
    .expect(not(applied) and st.phase == 5 and safe)
    .then(cmd("complete", { ...NI, t: 1, ok: true }))
    .expect(not(applied) and st.phase == 5 and safe)
    .then(cmd("close", NI))
    .expect(st.phase == 5 and st.closed and st.ret == 0 and safe)
    .then(cmd("close", { ...NI, drained: true }))
    .expect(st.phase == 0 and st.ret == 1 and safe)

  // A token of another generation, or after retirement, never fires.
  run stale_run = init
    .then(cmd("reserve", NI))
    .then(cmd("staged", tok(2)))
    .expect(not(applied) and st.phase == 1 and safe)
    .then(cmd("stage_fail", tok(1)))
    .expect(applied and st.phase == 0 and st.ret == 1 and safe)
    .then(cmd("stage_fail", tok(1)))
    .expect(not(applied) and st.ret == 1 and safe)
    .then(cmd("reserve", NI))
    .then(cmd("staged", tok(1)))
    .expect(not(applied) and st.gen == 2 and st.phase == 1 and safe)
    .then(cmd("staged", tok(2)))
    .then(cmd("discard", tok(1)))
    .expect(not(applied) and st.phase == 2 and safe)
    .then(cmd("discard", tok(2)))
    .expect(applied and st.phase == 0 and st.ret == 2 and safe)

  // A late completion for a retired generation must neither fault nor release
  // the replacement, even when the replacement has already been submitted.
  run reused_completion_run = init
    .then(cmd("reserve", NI))
    .then(cmd("staged", tok(1)))
    .then(cmd("encode", enc(1, 1)))
    .then(cmd("complete", { ...NI, t: 1, ok: true }))
    .expect(applied and st.ret == 1 and st.phase == 0 and safe)
    .then(cmd("reserve", NI))
    .then(cmd("staged", tok(2)))
    .then(cmd("encode", enc(2, 2)))
    .then(cmd("complete", { ...NI, t: 1, ok: false }))
    .expect(not(applied) and st == pre and st.phase == 3 and safe)
    .then(cmd("reconcile", rec(2, false, false)))
    .then(cmd("complete", { ...NI, t: 1, ok: true }))
    .expect(not(applied) and st == pre and st.phase == 4 and st.ret == 1 and safe)
    .then(cmd("complete", { ...NI, t: 2, ok: true }))
    .expect(applied and st.phase == 0 and st.ret == 2 and safe)
    .then(cmd("complete", { ...NI, t: 2, ok: false }))
    .expect(not(applied) and st == pre and st.ret == 2 and safe)
    .then(cmd("complete", { ...NI, t: 2, ok: true }))
    .expect(not(applied) and st == pre and st.ret == 2 and safe)

  // A wait timeout faults the frame, which keeps its storage until the drained close.
  run timeout_run = init
    .then(cmd("reserve", NI))
    .then(cmd("staged", tok(1)))
    .then(cmd("encode", enc(1, 1)))
    .then(cmd("timeout", NI))
    .expect(st.phase == 5 and st.ret == 0 and safe)
    .then(cmd("timeout", NI))
    .expect(not(applied) and safe)
    .then(cmd("reserve", NI))
    .expect(not(applied) and safe)

  // Close from reserved or prepared retires the unsubmitted frame; later admissions stop.
  run close_run = init
    .then(cmd("reserve", NI))
    .then(cmd("close", NI))
    .expect(st.phase == 0 and st.closed and st.ret == 1 and safe)
    .then(cmd("reserve", NI))
    .expect(not(applied) and st.phase == 0 and safe)
    .then(cmd("close", NI))
    .expect(st.phase == 0 and st.closed and st.ret == 1 and safe)

  // Encode failure: the host abandons the whole command buffer, so the frame retires.
  run encode_abort_run = init
    .then(cmd("reserve", NI))
    .then(cmd("staged", tok(1)))
    .then(cmd("encode_abort", tok(1)))
    .expect(st.phase == 0 and st.ret == 1 and safe)
    .then(cmd("reserve", NI))
    .expect(applied and st.gen == 2 and safe)
}
