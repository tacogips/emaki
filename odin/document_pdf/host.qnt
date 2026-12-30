// Mounted PDF panel: one displayed generation, current-only output, at most one terminal
// gesture, no resurrection and balanced retirement.
//
// The model abstracts the document to the number of PDF slots (0, 1 or 2 valid pages), the
// geometry to "configured" and the GPU to the draw protocol of odin/document_pdf/panel.odin:
// draw, submit, commit and settle, or abandon after a refusal. Every transition records its
// explicit inputs in `act`, the next model state in `st`, the result of the call in `out`
// and what a caller can read back from the public Panel in `obs`. The replay under
// tests/document_pdf/replay compares all of them after init and after every step.
//
// Mapping of the replay actions. replace(n) with n = 0, 1 or 2 is a new Markdown snapshot with
// that many valid page directives. visible(flag) hides or shows the panel. up(flag) ends a
// gesture with its own capture (true) or with an earlier capture (false).
module docpdf {
  pure val maxGen = 40

  type State = {
    gen: int, doc: int, hasDoc: bool, configured: bool, vis: bool,
    shown: bool, shownN: int, shownGen: int,
    outstanding: bool, drawGen: int, drawN: int, submitted: bool, committed: bool,
    cap: bool, capSerial: int,
    closing: bool, closed: bool
  }
  type Out = { err: str, display: bool, capOut: int }
  type Obs = { gen: int, frame: bool, shown: int, cap: bool, busy: bool, closed: bool, vis: bool }
  type Act = { op: str, n: int, flag: bool }
  type Step = { st: State, out: Out }

  var act: Act
  var st: State
  var out: Out
  var obs: Obs

  pure val initState: State = {
    gen: 1, doc: 0, hasDoc: false, configured: false, vis: true,
    shown: false, shownN: 0, shownGen: 0,
    outstanding: false, drawGen: 0, drawN: 0, submitted: false, committed: false,
    cap: false, capSerial: 0,
    closing: false, closed: false
  }
  pure val quiet: Out = { err: "none", display: false, capOut: 0 }

  pure def mkAct(op: str, n: int, flag: bool): Act = { op: op, n: n, flag: flag }

  pure def observe(s: State): Obs = {
    gen: if (s.closed) 0 else s.gen,
    frame: s.shown and s.vis and not(s.closing) and not(s.closed),
    shown: if (s.shown) s.shownN else 0,
    cap: s.cap,
    busy: s.outstanding and not(s.closed),
    closed: s.closed,
    vis: s.vis and not(s.closed)
  }

  // invalidate retires the displayed frame and every gesture and asks for a redraw.
  pure def invalidate(s: State): State = {
    ...s, gen: s.gen + 1, shown: false, shownN: 0, cap: false
  }

  pure def refuse(s: State, e: str): Step = { st: s, out: { err: e, display: false, capOut: 0 } }
  pure def accept(s: State): Step = { st: s, out: quiet }

  // Admission: a closed or closing panel refuses everything except the draw protocol.
  pure def gated(s: State): bool = s.closed or s.closing

  pure def tConfigure(s: State): Step =
    if (gated(s)) refuse(s, "closed")
    else accept({ ...invalidate(s), configured: true })

  pure def tReplace(s: State, n: int): Step =
    if (gated(s)) refuse(s, "closed")
    else accept({ ...invalidate(s), doc: n, hasDoc: true })

  pure def tVisible(s: State, v: bool): Step =
    if (gated(s)) refuse(s, "closed")
    else if (s.vis == v) accept(s)
    else accept({ ...invalidate(s), vis: v })

  pure def tDraw(s: State): Step =
    if (gated(s)) refuse(s, "closed")
    else if (not(s.hasDoc) or not(s.configured)) refuse(s, "disagree")
    else if (not(s.vis)) refuse(s, "hidden")
    else if (s.outstanding) refuse(s, "busy")
    else accept({ ...s, outstanding: true, drawGen: s.gen, drawN: s.doc, submitted: false, committed: false })

  // fresh: the draw still belongs to the current generation of a live visible panel.
  pure def fresh(s: State): bool = s.drawGen == s.gen and s.vis and not(s.closing) and not(s.closed)

  // A refused submit is followed by the discard of the harness: the draw ends.
  pure def tSubmit(s: State): Step =
    if (s.closed) refuse(s, "closed")
    else if (not(s.outstanding) or s.committed or s.submitted) refuse(s, "stale")
    else if (not(fresh(s))) refuse({ ...s, outstanding: false }, "stale")
    else accept({ ...s, submitted: true })

  pure def tCommit(s: State): Step =
    if (s.closed) refuse(s, "closed")
    else if (not(s.outstanding) or not(s.submitted) or s.committed) refuse(s, "stale")
    else accept({ ...s, committed: true })

  // Only a successful and current completion replaces the displayed frame.
  pure def tSettle(s: State): Step =
    if (s.closed) refuse(s, "closed")
    else if (not(s.outstanding) or not(s.committed)) refuse(s, "stale")
    else {
      val ok = fresh(s)
      val done = { ...s, outstanding: false, submitted: false, committed: false }
      if (ok) {
        { st: { ...done, shown: true, shownN: s.drawN, shownGen: s.gen }, out: { err: "none", display: true, capOut: 0 } }
      } else {
        accept(done)
      }
    }

  pure def tAbandon(s: State): Step =
    if (s.closed) refuse(s, "closed")
    else if (not(s.outstanding) or s.committed) refuse(s, "stale")
    else accept({ ...s, outstanding: false, submitted: false })

  // A down on a displayed PDF slot starts a gesture bound to the panel generation.
  pure def tDown(s: State): Step =
    if (gated(s)) refuse(s, "closed")
    else if (not(s.hasDoc)) refuse(s, "disagree")
    else if (not(s.shown)) refuse(s, "no_frame")
    else if (s.cap) refuse(s, "stale")
    else { st: { ...s, cap: true, capSerial: s.capSerial + 1 }, out: { err: "none", display: false, capOut: s.capSerial + 1 } }

  pure def tUp(s: State, cur: bool): Step =
    if (gated(s)) refuse(s, "closed")
    else if (not(s.hasDoc)) refuse(s, "disagree")
    else if (not(s.shown)) refuse(s, "no_frame")
    else if (cur and s.cap) accept({ ...s, cap: false })
    else refuse(s, "stale")

  // A wheel over a page pans the document and invalidates the frame.
  pure def tWheel(s: State): Step =
    if (gated(s)) refuse(s, "closed")
    else if (not(s.hasDoc)) refuse(s, "disagree")
    else if (not(s.shown)) refuse(s, "no_frame")
    else if (s.cap) refuse(s, "stale")
    else accept(invalidate(s))

  // close with an outstanding draw closes admission, cancels the gesture and stays busy.
  pure def tClose(s: State): Step =
    if (s.closed) accept(s)
    else if (s.outstanding) refuse({ ...s, closing: true, cap: false, shown: false, shownN: 0 }, "busy")
    else accept({ ...s, closed: true, shown: false, shownN: 0, cap: false })

  action commit(a: Act, step: Step): bool = all {
    act' = a,
    st' = step.st,
    out' = step.out,
    obs' = observe(step.st)
  }

  action init = commit(mkAct("init", 0, false), { st: initState, out: quiet })

  action doConfigure = commit(mkAct("configure", 0, false), tConfigure(st))
  action doReplace(n: int): bool = commit(mkAct("replace", n, false), tReplace(st, n))
  action doVisible(v: bool): bool = commit(mkAct("visible", 0, v), tVisible(st, v))
  action doDraw = commit(mkAct("draw", 0, false), tDraw(st))
  action doSubmit = commit(mkAct("submit", 0, false), tSubmit(st))
  action doCommit = commit(mkAct("commit", 0, false), tCommit(st))
  action doSettle = commit(mkAct("settle", 0, true), tSettle(st))
  action doAbandon = commit(mkAct("abandon", 0, false), tAbandon(st))
  action doDown = commit(mkAct("down", 0, false), tDown(st))
  action doUp(cur: bool): bool = commit(mkAct("up", 0, cur), tUp(st, cur))
  // The harness only presses on a displayed PDF slot and only has an earlier capture to
  // replay when one was issued. Directed runs may bypass these guards.
  pure def canDown(s: State): bool = not(s.shown) or s.shownN > 0
  // A frame whose handles are registered with a command is never abandoned uncommitted: it
  // completes and settles. Only a refused or unsubmitted draw is discarded.
  pure def canAbandon(s: State): bool = s.outstanding and not(s.submitted)
  pure def canUp(s: State, cur: bool): bool =
    if (cur) s.cap else s.capSerial >= (if (s.cap) 2 else 1)
  action doWheel = commit(mkAct("wheel", 0, false), tWheel(st))
  action doClose = commit(mkAct("close", 0, false), tClose(st))

  action step = all {
    st.gen < maxGen,
    not(st.closed),
    any {
      doConfigure,
      doReplace(0), doReplace(1), doReplace(2),
      doVisible(false), doVisible(true),
      doDraw, doSubmit, doCommit, doSettle,
      all { canAbandon(st), doAbandon },
      all { canDown(st), doDown },
      all { canUp(st, true), doUp(true) },
      all { canUp(st, false), doUp(false) },
      doWheel, doClose
    }
  }

  // Current-only output, one terminal gesture, no resurrection.
  val safe = and {
    st.shown implies st.vis,
    st.shown implies (st.shownGen == st.gen),
    st.shown implies not(st.closed),
    st.cap implies st.shown,
    st.cap implies (st.capSerial >= 1),
    st.submitted implies st.outstanding,
    st.committed implies st.submitted,
    st.closed implies not(st.outstanding),
    st.closed implies not(st.shown),
    out.display implies st.shown,
    obs.frame implies (obs.shown >= 0 and st.shown),
    obs == observe(st)
  }

  // Replace, redraw and a late completion across a change: the old frame never shows.
  run delayedCompletionTest = init
    .then(doConfigure).then(doReplace(1))
    .then(doDraw).then(doSubmit).then(doCommit)
    .then(doReplace(1))
    .then(doSettle).expect(not(out.display) and not(obs.frame) and safe)
    .then(doDraw).then(doSubmit).then(doCommit).then(doSettle)
    .expect(out.display and obs.frame and obs.shown == 1 and safe)

  // A refused submit after a hide, then show, redraw and the full gesture lifecycle.
  run hideShowAndGestureTest = init
    .then(doConfigure).then(doReplace(2)).then(doDraw).then(doSubmit).then(doCommit).then(doSettle)
    .expect(obs.frame and obs.shown == 2 and safe)
    .then(doDown).expect(out.capOut == 1 and obs.cap and safe)
    .then(doUp(true)).expect(not(obs.cap) and out.err == "none" and safe)
    .then(doDown).expect(out.capOut == 2 and safe)
    .then(doVisible(false)).expect(not(obs.cap) and not(obs.frame) and safe)
    .then(doUp(true)).expect(out.err == "no_frame" and safe)
    .then(doDraw).expect(out.err == "hidden" and safe)
    .then(doVisible(true)).then(doDraw).then(doSubmit).then(doCommit).then(doSettle)
    .then(doUp(false)).expect(out.err == "stale" and safe)
    .then(doDown).expect(out.capOut == 3 and safe)
    .then(doUp(false)).expect(out.err == "stale" and obs.cap and safe)
    .then(doUp(true)).expect(out.err == "none" and not(obs.cap) and safe)

  // Edit, deletion and undo each get a fresh generation. A pan retires the frame.
  run editDeleteUndoTest = init
    .then(doConfigure).then(doReplace(1)).then(doDraw).then(doSubmit).then(doCommit).then(doSettle)
    .then(doReplace(0)).expect(not(obs.frame) and obs.gen > 3 and safe)
    .then(doDraw).then(doSubmit).then(doCommit).then(doSettle)
    .expect(obs.frame and obs.shown == 0 and safe)
    .then(doReplace(1)).then(doDraw).then(doSubmit).then(doCommit).then(doSettle)
    .expect(obs.frame and obs.shown == 1 and safe)
    .then(doWheel).expect(out.err == "none" and not(obs.frame) and safe)
    .then(doWheel).expect(out.err == "no_frame" and safe)

  // A stale submit is refused and ends its draw. Close is busy during a draw and complete after.
  run releaseTest = init
    .then(doConfigure).then(doReplace(1)).then(doDraw)
    .then(doConfigure).then(doSubmit).expect(out.err == "stale" and not(obs.busy) and safe)
    .then(doDraw).then(doClose).expect(out.err == "busy" and obs.busy and safe)
    .then(doConfigure).expect(out.err == "closed" and safe)
    .then(doAbandon).expect(not(obs.busy) and safe)
    .then(doClose).expect(obs.closed and obs.gen == 0 and not(obs.vis) and safe)
    .then(doDown).expect(out.err == "closed" and safe)

  // Before the first replace there is no document for the Host and the embeds to agree on.
  run inputBeforeDocumentTest = init
    .then(doDown).expect(out.err == "disagree" and safe)
    .then(doWheel).expect(out.err == "disagree" and safe)
    .then(doReplace(1)).then(doDown).expect(out.err == "no_frame" and safe)
    .then(doWheel).expect(out.err == "no_frame" and safe)
}
