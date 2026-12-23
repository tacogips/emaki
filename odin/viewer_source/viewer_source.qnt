// Independent model of live source replacement in the running viewer, written from
// the contract in odin/viewer_source/design.md and not from the Odin code. The replay
// in tests/viewer_source/replay drives the public production decisions of
// odin/viewer_source with the recorded inputs and compares every post-state field.
//
// Every post-state records the operation and its inputs, the state, the effect and
// the denial, and the capture and resolve results for the recorded geometry.
//   phase 0 init, 1 live, 2 stopping, 3 quiesced, 4 closed
//   fx   0 none, 1 proceed, 2 request display, 3 refused
//   den  0 none, 1 not live, 2 nested, 3 blocked, 4 duplicate, 5 stale, 6 no metrics,
//        7 no transaction, 8 exhausted
// Geometry is uniform. Line i starts at 10*i, the total is 10*n and the viewport is vp.
// With eHas the geometry has one entry eId covering eCount lines from eFirst.
// The target resolves the retained correction while one is pending.
module viewer_source {
  val MAXV = 18446744073709551615

  type Anchor = { bottom: bool, line: int, off: int, hasE: bool, id: int, rel: int }
  type S = {
    phase: int, failed: bool, inCall: bool, work: int, hasVer: bool, ver: int,
    pending: bool, anc: Anchor, serial: int, commits: int, refusals: int, redraws: int
  }
  type In = {
    version: int, metricsOk: bool, busy: bool, anc: Anchor, serial: int, current: bool,
    n: int, vp: int, top: int, eHas: bool, eId: int, eFirst: int, eCount: int,
    // Where each retained selection endpoint's entry sits in the new feed.
    saF: bool, saStart: int, saEnd: int, saOff: int,
    shF: bool, shStart: int, shEnd: int, shOff: int
  }
  type Out = { s: S, fx: int, den: int }

  var op: str
  var version: int
  var metricsOk: bool
  var busy: bool
  var aBottom: bool
  var aLine: int
  var aOff: int
  var aHas: bool
  var aId: int
  var aRel: int
  var pubSerial: int
  var current: bool
  var n: int
  var vp: int
  var top: int
  var eHas: bool
  var eId: int
  var eFirst: int
  var eCount: int
  var phase: int
  var failed: bool
  var inCall: bool
  var work: int
  var hasVer: bool
  var ver: int
  var pending: bool
  var pBottom: bool
  var pLine: int
  var pOff: int
  var pHas: bool
  var pId: int
  var pRel: int
  var serial: int
  var commits: int
  var refusals: int
  var redraws: int
  var fx: int
  var den: int
  var capBottom: bool
  var capLine: int
  var capOff: int
  var capHas: bool
  var capId: int
  var capRel: int
  var target: int
  var preTerminal: bool
  var preInCall: bool
  var preHas: bool
  var preVer: int
  var prePending: bool
  var preBottom: bool
  var preLine: int
  var preOff: int
  var preEntry: bool
  var preId: int
  var preRel: int
  var preSerial: int
  var saF: bool
  var saStart: int
  var saEnd: int
  var saOff: int
  var shF: bool
  var shStart: int
  var shEnd: int
  var shOff: int
  var selKept: bool
  var selA: int
  var selH: int

  pure val noAnchor: Anchor = { bottom: false, line: 0, off: 0, hasE: false, id: 0, rel: 0 }
  pure val bottomAnchor: Anchor = { ...noAnchor, bottom: true }
  pure def lineAnchor(line: int, off: int): Anchor = { ...noAnchor, line: line, off: off }
  pure def entryAnchor(line: int, off: int, id: int, rel: int): Anchor =
    { bottom: false, line: line, off: off, hasE: true, id: id, rel: rel }
  pure val fresh: S = {
    phase: 0, failed: false, inCall: false, work: 0, hasVer: true, ver: 1, pending: false,
    anc: noAnchor, serial: 0, commits: 0, refusals: 0, redraws: 0
  }
  pure val noIn: In = {
    version: 0, metricsOk: false, busy: false, anc: noAnchor, serial: 0, current: false,
    n: 1, vp: 10, top: 0, eHas: false, eId: 0, eFirst: 0, eCount: 0,
    saF: false, saStart: 0, saEnd: 0, saOff: 0, shF: false, shStart: 0, shEnd: 0, shOff: 0
  }

  pure def imin(a: int, b: int): int = if (a < b) a else b
  pure def imax(a: int, b: int): int = if (a > b) a else b

  pure def isTerminal(s: S): bool = s.phase >= 2 or s.failed

  pure def admitDen(s: S, i: In): int =
    if (s.phase != 1 or isTerminal(s)) 1
    else if (s.inCall) 2
    else if (s.work > 0 or i.busy) 3
    else if (s.hasVer and i.version == s.ver) 4
    else if (s.hasVer and i.version < s.ver) 5
    else if (not(i.metricsOk)) 6
    else 0

  pure def refuse(s: S, d: int): Out = { s: s, fx: 3, den: d }
  pure def done(s: S, e: int): Out = { s: s, fx: e, den: 0 }

  pure def commitOut(s: S, i: In): Out =
    if (not(s.inCall)) refuse(s, 7)
    else {
      val c = { ...s, inCall: false }
      if (s.phase != 1 or isTerminal(s)) refuse(c, 1)
      else if (s.hasVer and i.version == s.ver) refuse(c, 4)
      else if (s.hasVer and i.version < s.ver) refuse(c, 5)
      else if (s.serial == MAXV) refuse(c, 8)
      else done({
        ...c, hasVer: true, ver: i.version, serial: s.serial + 1,
        pending: true, anc: if (s.pending) s.anc else i.anc,
        commits: s.commits + 1, redraws: s.redraws + 1
      }, 2)
    }

  pure def stepS(s: S, e: str, i: In): Out =
    if (e == "attach") done(if (s.phase == 0) { ...s, phase: 1 } else s, 0)
    else if (e == "begin") {
      val d = admitDen(s, i)
      if (d != 0) refuse({ ...s, refusals: s.refusals + 1 }, d)
      else done({ ...s, inCall: true }, 1)
    }
    else if (e == "commit") commitOut(s, i)
    else if (e == "abort") done({ ...s, inCall: false }, 0)
    else if (e == "work_begin") done({ ...s, work: s.work + 1 }, 0)
    else if (e == "work_end") done({ ...s, work: if (s.work > 0) s.work - 1 else 0 }, 0)
    else if (e == "resize") done(s, 0)
    else if (e == "scroll") done({ ...s, pending: false }, 0)
    else if (e == "publish")
      done(if (i.current and s.pending and i.serial == s.serial) { ...s, pending: false } else s, 0)
    else if (e == "stop") done(if (s.phase <= 1) { ...s, phase: 2 } else s, 0)
    else if (e == "fail") done({ ...s, failed: true, phase: if (s.phase <= 1) 2 else s.phase }, 0)
    else if (e == "quiesce") done({ ...s, phase: if (s.phase != 4) 3 else s.phase }, 0)
    else if (e == "close") done({ ...s, phase: 4, pending: false }, 0)
    else done(s, 0)

  // Uniform-geometry capture and resolve, from the written contract.
  pure def capLineOf(i: In): int = imin(i.top / 10, i.n - 1)
  pure def capIsBottom(i: In): bool = i.top + i.vp >= i.n * 10
  pure def inEntry(i: In, line: int): bool =
    i.eHas and line >= i.eFirst and line < i.eFirst + i.eCount
  pure def capOf(i: In): Anchor =
    if (capIsBottom(i)) bottomAnchor
    else if (i.n == 0) lineAnchor(0, i.top)
    else {
      val line = capLineOf(i)
      val off = i.top - 10 * line
      if (inEntry(i, line)) entryAnchor(line, off, i.eId, line - i.eFirst)
      else lineAnchor(line, off)
    }
  // A saved entry is followed by identity and clamped within itself. An absent or
  // empty entry falls back to the saved absolute line.
  pure def lineOf(a: Anchor, i: In): int =
    if (a.hasE and i.eHas and i.eId == a.id and i.eCount > 0)
      imin(i.eFirst + imin(a.rel, i.eCount - 1), i.n - 1)
    else imin(a.line, i.n - 1)
  pure def targetOf(a: Anchor, i: In): int = {
    val hi = imax(i.n * 10 - i.vp, 0)
    if (a.bottom) hi
    else if (i.n == 0) 0
    else imin(imax(lineOf(a, i) * 10 + a.off, 0), hi)
  }

  // A selection survives only when both entries exist and still hold their
  // offsets. It is never clamped or moved to another entry.
  pure def holds(found: bool, start: int, end: int, off: int): bool =
    found and end >= start and off <= end - start
  pure def keptSel(i: In): bool =
    holds(i.saF, i.saStart, i.saEnd, i.saOff) and holds(i.shF, i.shStart, i.shEnd, i.shOff)

  val cur: S = {
    phase: phase, failed: failed, inCall: inCall, work: work, hasVer: hasVer, ver: ver,
    pending: pending,
    anc: { bottom: pBottom, line: pLine, off: pOff, hasE: pHas, id: pId, rel: pRel },
    serial: serial, commits: commits, refusals: refusals, redraws: redraws
  }

  action init = all {
    op' = "init", version' = 0, metricsOk' = false, busy' = false,
    aBottom' = false, aLine' = 0, aOff' = 0, aHas' = false, aId' = 0, aRel' = 0,
    pubSerial' = 0, current' = false,
    n' = 1, vp' = 10, top' = 0, eHas' = false, eId' = 0, eFirst' = 0, eCount' = 0,
    phase' = 0, failed' = false, inCall' = false, work' = 0, hasVer' = true, ver' = 1,
    pending' = false, pBottom' = false, pLine' = 0, pOff' = 0, pHas' = false, pId' = 0, pRel' = 0,
    serial' = 0, commits' = 0, refusals' = 0, redraws' = 0, fx' = 0, den' = 0,
    capBottom' = capOf(noIn).bottom, capLine' = capOf(noIn).line, capOff' = capOf(noIn).off,
    capHas' = capOf(noIn).hasE, capId' = capOf(noIn).id, capRel' = capOf(noIn).rel,
    target' = targetOf(noAnchor, noIn),
    preTerminal' = false, preInCall' = false, preHas' = true, preVer' = 1, prePending' = false,
    preBottom' = false, preLine' = 0, preOff' = 0, preEntry' = false, preId' = 0, preRel' = 0,
    preSerial' = 0,
    saF' = false, saStart' = 0, saEnd' = 0, saOff' = 0, shF' = false, shStart' = 0, shEnd' = 0,
    shOff' = 0, selKept' = false, selA' = 0, selH' = 0
  }

  action ev(e: str, i: In): bool = {
    val r = stepS(cur, e, i)
    all {
      op' = e, version' = i.version, metricsOk' = i.metricsOk, busy' = i.busy,
      aBottom' = i.anc.bottom, aLine' = i.anc.line, aOff' = i.anc.off,
      aHas' = i.anc.hasE, aId' = i.anc.id, aRel' = i.anc.rel,
      pubSerial' = i.serial, current' = i.current, n' = i.n, vp' = i.vp, top' = i.top,
      eHas' = i.eHas, eId' = i.eId, eFirst' = i.eFirst, eCount' = i.eCount,
      phase' = r.s.phase, failed' = r.s.failed, inCall' = r.s.inCall, work' = r.s.work,
      hasVer' = r.s.hasVer, ver' = r.s.ver, pending' = r.s.pending,
      pBottom' = r.s.anc.bottom, pLine' = r.s.anc.line, pOff' = r.s.anc.off,
      pHas' = r.s.anc.hasE, pId' = r.s.anc.id, pRel' = r.s.anc.rel,
      serial' = r.s.serial, commits' = r.s.commits, refusals' = r.s.refusals,
      redraws' = r.s.redraws, fx' = r.fx, den' = r.den,
      capBottom' = capOf(i).bottom, capLine' = capOf(i).line, capOff' = capOf(i).off,
      capHas' = capOf(i).hasE, capId' = capOf(i).id, capRel' = capOf(i).rel,
      target' = targetOf(if (r.s.pending) r.s.anc else i.anc, i),
      preTerminal' = isTerminal(cur), preInCall' = inCall, preHas' = hasVer, preVer' = ver,
      prePending' = pending, preBottom' = pBottom, preLine' = pLine, preOff' = pOff,
      preEntry' = pHas, preId' = pId, preRel' = pRel, preSerial' = serial,
      saF' = i.saF, saStart' = i.saStart, saEnd' = i.saEnd, saOff' = i.saOff,
      shF' = i.shF, shStart' = i.shStart, shEnd' = i.shEnd, shOff' = i.shOff,
      selKept' = keptSel(i),
      selA' = if (keptSel(i)) i.saStart + i.saOff else 0,
      selH' = if (keptSel(i)) i.shStart + i.shOff else 0
    }
  }

  val EVENTS: Set[str] = Set(
    "attach", "begin", "commit", "abort", "work_begin", "work_end", "resize", "scroll",
    "publish", "stop", "fail", "quiesce", "close"
  )

  action step = {
    nondet e = EVENTS.oneOf()
    nondet vers = Set(0, 1, 2, 3, 4, 5, MAXV).oneOf()
    nondet m = Set(true, true, true, false).oneOf()
    nondet b = Set(false, false, false, true).oneOf()
    nondet bt = Set(false, true).oneOf()
    nondet ln = 0.to(4).oneOf()
    nondet off = 0.to(25).oneOf()
    nondet sr = 0.to(6).oneOf()
    nondet cu = Set(true, true, false).oneOf()
    nondet gn = 0.to(5).oneOf()
    nondet gv = 1.to(40).oneOf()
    nondet gt = 0.to(70).oneOf()
    nondet ah = Set(false, true).oneOf()
    nondet aid = 1.to(2).oneOf()
    nondet arel = 0.to(3).oneOf()
    nondet eh = Set(false, true, true).oneOf()
    nondet eid = 1.to(2).oneOf()
    nondet ef = 0.to(3).oneOf()
    nondet ec = 0.to(3).oneOf()
    nondet af = Set(false, true, true, true).oneOf()
    nondet ast = 0.to(20).oneOf()
    nondet aln = 0.to(8).oneOf()
    nondet aof = 0.to(9).oneOf()
    nondet hf = Set(false, true, true, true).oneOf()
    nondet hst = 0.to(20).oneOf()
    nondet hln = 0.to(8).oneOf()
    nondet hof = 0.to(9).oneOf()
    // Commit and publish mostly reuse live values so that long transactions are reachable.
    val serialPick = if (sr == 6) serial else sr
    ev(e, {
      version: vers, metricsOk: m, busy: b,
      anc: { bottom: bt, line: ln, off: off, hasE: ah, id: aid, rel: arel },
      serial: serialPick, current: cu, n: gn, vp: gv, top: gt,
      eHas: eh, eId: eid, eFirst: ef, eCount: ec,
      saF: af, saStart: ast, saEnd: ast + aln, saOff: aof,
      shF: hf, shStart: hst, shEnd: hst + hln, shOff: hof
    })
  }

  // ---- invariants -----------------------------------------------------------

  // Only a strict increase commits and a refusal never consumes a version.
  val inv_strict = not(op == "commit" and fx == 2) or (preInCall and (not(preHas) or ver > preVer))
  val inv_refusal_keeps_identity =
    fx != 3 or (ver == preVer and hasVer == preHas and pending == prePending)
  // Refused begin never opens a transaction and a refused commit closes it.
  val inv_begin_proceed = (fx == 1) == (op == "begin" and inCall and not(preInCall))
  val inv_commit_needs_begin = not(op == "commit" and fx == 2) or preInCall
  val inv_refusal_has_reason = (fx == 3) == (den != 0)
  // Terminal is permanent and revokes new work.
  val inv_terminal_sticky = not(preTerminal) or phase >= 2 or failed
  val inv_terminal_no_work = not(preTerminal) or (fx != 1 and fx != 2)
  // The original origin survives commits, resize and obsolete publication.
  val inv_origin_kept =
    not(prePending and pending and op != "begin") or
    (pBottom == preBottom and pLine == preLine and pOff == preOff and
      pHas == preEntry and pId == preId and pRel == preRel)
  val inv_clear_reasons =
    not(prePending and not(pending)) or
    (op == "scroll" or op == "close" or (op == "publish" and current and pubSerial == preSerial))
  val inv_serial_monotone = serial >= preSerial
  val inv_nested_never_opens = not(op == "begin" and preInCall) or (fx == 3 and inCall)
  val inv_resolve_in_range = target >= 0 and target <= imax(n * 10 - vp, 0)
  val inv_selection_in_entries =
    if (selKept) saF and shF and selA >= saStart and selA <= saEnd and selH >= shStart and selH <= shEnd
    else selA == 0 and selH == 0
  val safe = inv_selection_in_entries and inv_strict and inv_refusal_keeps_identity and inv_begin_proceed and
    inv_commit_needs_begin and inv_refusal_has_reason and inv_terminal_sticky and
    inv_terminal_no_work and inv_origin_kept and inv_clear_reasons and inv_serial_monotone and
    inv_nested_never_opens and inv_resolve_in_range

  // Witnesses: each must be violated by some reachable state.
  val witness_no_commit = commits == 0
  val witness_no_stale = den != 5
  val witness_no_duplicate = den != 4
  val witness_no_nested = den != 2
  val witness_no_blocked = den != 3
  val witness_no_publish_clear = not(op == "publish" and prePending and not(pending))
  val witness_no_scroll_clear = not(op == "scroll" and prePending and not(pending))
  val witness_no_terminal_refusal = not(preTerminal and fx == 3)
  val witness_no_entry_follow = not(pending and pHas and eHas and eCount > 0 and eId == pId)
  val witness_no_entry_absent = not(pending and pHas and not(eHas and eId == pId))

  val witness_no_selection_kept = not(selKept and selA > selH)
  val witness_no_selection_cleared = not(saF and shF and not(selKept))

  // ---- directed traces ------------------------------------------------------------

  pure val ok: In = { ...noIn, metricsOk: true }
  pure def v(x: int): In = { ...ok, version: x }
  pure def vv(x: int): In = v(x)
  pure def va(x: int, a: Anchor): In = { ...ok, version: x, anc: a }
  // Twelve lines of 10 points in a 40 point viewport, with entry id at first.
  pure def withEntry(id: int, first: int, count: int): In =
    { ...ok, n: 12, vp: 40, eHas: true, eId: id, eFirst: first, eCount: count }
  pure val withoutEntry: In = { ...ok, n: 12, vp: 40 }

  run commitTest = init.then(ev("attach", ok)).then(ev("begin", v(3)))
    .expect(fx == 1 and inCall)
    .then(ev("commit", va(3, lineAnchor(2, 7))))
    .expect(fx == 2 and ver == 3 and pending and pLine == 2 and pOff == 7 and not(inCall) and serial == 1)

  run orderingTest = init.then(ev("attach", ok))
    .then(ev("begin", v(3))).then(ev("commit", v(3)))
    .then(ev("begin", v(2))).expect(den == 5 and ver == 3 and not(inCall))
    .then(ev("begin", v(3))).expect(den == 4 and ver == 3)
    .then(ev("begin", v(4))).then(ev("commit", v(4))).expect(ver == 4)
    .then(ev("begin", v(MAXV))).then(ev("commit", v(MAXV))).expect(ver == MAXV)
    .then(ev("begin", v(MAXV))).expect(den == 4)
    .then(ev("begin", v(5))).expect(den == 5)

  run firstVersionTest = init.then(ev("attach", ok))
    .then(ev("begin", v(1))).expect(den == 4)
    .then(ev("begin", v(0))).expect(den == 5)

  run nestedTest = init.then(ev("attach", ok)).then(ev("begin", v(3)))
    .then(ev("begin", v(4))).expect(fx == 3 and den == 2 and inCall and ver == 1)
    .then(ev("abort", ok)).expect(not(inCall) and ver == 1)

  run blockedTest = init.then(ev("attach", ok)).then(ev("work_begin", ok))
    .then(ev("begin", v(3))).expect(den == 3 and not(inCall))
    .then(ev("work_end", ok)).then(ev("begin", { ...v(3), busy: true })).expect(den == 3)
    .then(ev("begin", v(3))).expect(fx == 1)

  run metricsTest = init.then(ev("attach", ok))
    .then(ev("begin", { ...v(3), metricsOk: false })).expect(den == 6 and not(inCall))
    .then(ev("begin", v(3))).expect(fx == 1)

  run notLiveTest = init.then(ev("begin", v(3))).expect(den == 1)
    .then(ev("attach", ok)).then(ev("quiesce", ok)).then(ev("begin", v(3))).expect(den == 1 and phase == 3)

  run quiesceInFlightTest = init.then(ev("attach", ok)).then(ev("begin", v(3)))
    .then(ev("quiesce", ok)).then(ev("commit", v(3)))
    .expect(fx == 3 and den == 1 and ver == 1 and not(inCall) and not(pending))

  run commitWithoutBeginTest = init.then(ev("attach", ok)).then(ev("commit", v(3)))
    .expect(fx == 3 and den == 7 and ver == 1)

  run failureTest = init.then(ev("attach", ok)).then(ev("fail", ok)).expect(failed and phase == 2)
    .then(ev("begin", v(3))).expect(den == 1)
    .then(ev("close", ok)).expect(phase == 4 and failed)

  run stopTest = init.then(ev("attach", ok)).then(ev("stop", ok)).expect(phase == 2)
    .then(ev("begin", v(3))).expect(den == 1)

  run originTest = init.then(ev("attach", ok))
    .then(ev("begin", v(3))).then(ev("commit", va(3, lineAnchor(2, 7))))
    .then(ev("begin", v(4))).then(ev("commit", va(4, bottomAnchor)))
    .expect(pLine == 2 and pOff == 7 and not(pBottom) and serial == 2)
    .then(ev("resize", ok)).expect(pending)
    .then(ev("publish", { ...ok, serial: 1, current: true })).expect(pending)
    .then(ev("publish", { ...ok, serial: 2, current: false })).expect(pending)
    .then(ev("publish", { ...ok, serial: 2, current: true })).expect(not(pending))

  run scrollCancelsTest = init.then(ev("attach", ok))
    .then(ev("begin", v(3))).then(ev("commit", va(3, lineAnchor(1, 2))))
    .expect(pending).then(ev("scroll", ok)).expect(not(pending))

  run closeDuringCorrectionTest = init.then(ev("attach", ok))
    .then(ev("begin", v(3))).then(ev("commit", v(3))).expect(pending)
    .then(ev("close", ok)).expect(not(pending) and phase == 4)

  // Independent fixture: starts 0,20,70,90 are modeled by uniform geometry elsewhere.
  // Here n = 8 lines of 10 points, viewport 40.
  run captureTest = init.then(ev("attach", ok))
    .then(ev("begin", { ...vv(3), n: 8, vp: 40, top: 37 }))
    .expect(not(capBottom) and capLine == 3 and capOff == 7)
    .then(ev("abort", { ...ok, n: 8, vp: 40, top: 39 })).expect(capLine == 3 and capOff == 9)
    .then(ev("abort", { ...ok, n: 8, vp: 40, top: 40 })).expect(capBottom)

  run resolveTest = init.then(ev("attach", ok))
    .then(ev("abort", { ...ok, anc: lineAnchor(2, 7), n: 12, vp: 40 }))
    .expect(target == 27)
    .then(ev("abort", { ...ok, anc: lineAnchor(2, 7), n: 3, vp: 40 }))
    .expect(target == 0)
    .then(ev("abort", { ...ok, anc: lineAnchor(9, 7), n: 8, vp: 40 }))
    .expect(target == 40)
    .then(ev("abort", { ...ok, anc: bottomAnchor, n: 8, vp: 40 }))
    .expect(target == 40)
    .then(ev("abort", { ...ok, anc: lineAnchor(2, 7), n: 0, vp: 40 }))
    .expect(target == 0)

  // Staging reads the position and then refuses. The same version is still newer.
  run refusalAfterCaptureTest = init.then(ev("attach", ok))
    .then(ev("begin", { ...withEntry(9, 2, 3), version: 3, top: 37 }))
    .expect(capLine == 3 and capOff == 7 and capHas and capId == 9 and capRel == 1)
    .then(ev("abort", withEntry(9, 2, 3)))
    .expect(ver == 1 and not(pending) and not(inCall))
    .then(ev("begin", v(3))).expect(fx == 1)

  run busyRetryTest = init.then(ev("attach", ok))
    .then(ev("begin", { ...v(3), busy: true })).expect(den == 3 and ver == 1)
    .then(ev("begin", v(3))).expect(fx == 1)
    .then(ev("commit", v(3))).expect(ver == 3)

  run entryMoveTest = init.then(ev("attach", ok))
    .then(ev("begin", v(3))).then(ev("commit", va(3, entryAnchor(3, 7, 9, 1))))
    .then(ev("abort", withEntry(9, 5, 2))).expect(target == 67)
    .then(ev("abort", withEntry(9, 5, 1))).expect(target == 57)

  run entryReturnTest = init.then(ev("attach", ok))
    .then(ev("begin", v(3))).then(ev("commit", va(3, entryAnchor(3, 7, 9, 1))))
    .then(ev("abort", withoutEntry)).expect(target == 37)
    .then(ev("abort", withEntry(4, 8, 2))).expect(target == 37)
    .then(ev("begin", v(4))).then(ev("commit", { ...va(4, bottomAnchor), n: 3, vp: 40 }))
    .expect(target == 0 and pId == 9 and pRel == 1 and pLine == 3 and pHas)
    .then(ev("abort", withEntry(9, 4, 2))).expect(target == 57)

  run staleEntryPublicationTest = init.then(ev("attach", ok))
    .then(ev("begin", v(3))).then(ev("commit", va(3, entryAnchor(3, 7, 9, 1))))
    .then(ev("begin", v(4))).then(ev("commit", va(4, lineAnchor(1, 0))))
    .then(ev("publish", { ...withEntry(9, 5, 2), serial: 1, current: true }))
    .expect(pending and target == 67)
    .then(ev("publish", { ...withEntry(9, 5, 2), serial: 2, current: true }))
    .expect(not(pending))

  // A backward selection across two entries, then its endpoint after the content.
  pure val moved: In = {
    ...ok, saF: true, saStart: 18, saEnd: 30, saOff: 4, shF: true, shStart: 0, shEnd: 9, shOff: 9
  }
  run selectionMoveTest = init.then(ev("attach", ok))
    .then(ev("abort", moved)).expect(selKept and selA == 22 and selH == 9)
    .then(ev("abort", { ...moved, saOff: 12 })).expect(selKept and selA == 30)

  // One shortened or missing endpoint clears both, and a refusal keeps the version.
  run selectionLostTest = init.then(ev("attach", ok))
    .then(ev("abort", { ...moved, saOff: 13 })).expect(not(selKept) and selA == 0 and selH == 0)
    .then(ev("abort", { ...moved, shF: false })).expect(not(selKept) and selA == 0 and selH == 0)
    .then(ev("begin", { ...moved, version: 3, busy: true })).expect(den == 3 and ver == 1)
    .then(ev("begin", { ...moved, version: 3 })).expect(fx == 1)
}
