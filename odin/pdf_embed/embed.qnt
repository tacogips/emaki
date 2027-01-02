// Two embed slots in one host document, with revisions, same-revision deletion and undo,
// slot selection, retirement, host and slot visibility, generation liveness, pointer capture,
// delayed frame completion, page choice and release.
//
// Slot 0 is a "pdf-page" and slot 1 is a "pdf-book" over the same source, as in the replay
// harness under tests/pdf_embed/replay. Gestures, tools and frames belong to the page slot.
// Page choice and the wheel belong to the book slot. Geometry is abstracted to three layouts:
// 0 is invalid, 1 and 2 are two different valid rectangles.
//
// Every transition is one action that records its explicit inputs in `act`, the next model state
// in `st`, the observable result of the call in `out`, and what a caller can read back from its
// held tokens in `obs` and `fresh`. The replay compares all of them after init and every step.
//
// Assumptions the replay must confirm against the reader (see the handoff of this change):
// a book starts on its first page, choosing a page scrolls to the top of that page, one wheel
// notch inward leaves the first page scrolled, and the opposite notch returns to the top.
module embed {
  pure val maxRev = 3
  pure val maxPoints = 1024
  pure val maxHighlights = 2
  pure val sourceId = 932845
  pure val elementBase = 100
  pure val pageAbs = 1
  pure val bookSlot = 1
  pure val bookPages = 3

  type Mount = {
    uid: int, igen: int, vis: bool, tool: int, laid: bool, geom: int, capSerial: int, cap: bool,
    points: int, page: int, target: int, pending: bool, scrolled: bool, hl: int
  }
  // key is 0 absent, 1 reported and resolvable, 2 reported with an invalid spec.
  // cur is the mount attached to a key of 1. tomb is the one retained for an exact undo.
  type Slot = { key: int, cur: Mount, tomb: Mount }
  type Tok = { uid: int, igen: int }
  type Frame = { slot: int, uid: int, igen: int, geom: int }
  type State = {
    rev: int, hostVisible: bool, released: bool, destroyed: bool, deny: bool,
    nextUid: int, live: int, total: int,
    held: List[Tok], slots: List[Slot], frames: List[Frame]
  }
  type Out = {
    err: str, fb: str, consumed: bool, emitted: int, capOut: int, chose: str,
    selId: int, selSource: int, selPage: int, pending: int
  }
  type Obs = {
    valid: bool, page: int, tool: int, visible: bool, laid: bool, cap: bool,
    points: int, hl: int, canUp: bool
  }
  type Act = { op: str, slot: int, rev: int, ka: int, kb: int, n: int, flag: bool }
  type Step = { st: State, out: Out }

  var act: Act
  var st: State
  var out: Out
  var obs: List[Obs]
  var fresh: List[bool]

  pure val noMount: Mount = {
    uid: 0, igen: 0, vis: true, tool: 0, laid: false, geom: 0, capSerial: 0, cap: false,
    points: 0, page: 0, target: 0, pending: false, scrolled: false, hl: 0
  }
  pure val noTok: Tok = { uid: 0, igen: 0 }
  pure val emptySlot: Slot = { key: 0, cur: noMount, tomb: noMount }
  pure val quiet: Out = {
    err: "none", fb: "", consumed: false, emitted: 0, capOut: 0, chose: "",
    selId: 0, selSource: 0, selPage: 0, pending: 0
  }
  pure val initState: State = {
    rev: 0, hostVisible: true, released: false, destroyed: false, deny: false,
    nextUid: 1, live: 0, total: 0, held: [noTok, noTok], slots: [emptySlot, emptySlot], frames: []
  }

  pure def mkAct(op: str, slot: int, rev: int, ka: int, kb: int, n: int, flag: bool): Act =
    { op: op, slot: slot, rev: rev, ka: ka, kb: kb, n: n, flag: flag }

  pure def elementId(i: int): int = elementBase + 1 + i
  pure def isBook(i: int): bool = i == bookSlot
  pure def effective(s: State, m: Mount): bool = s.hostVisible and m.vis
  pure def cancelled(m: Mount): Mount = { ...m, cap: false, points: 0 }
  pure def applied(m: Mount): Mount = { ...m, page: m.target, pending: false, scrolled: false }
  pure def synced(s: State, i: int, m: Mount): Mount =
    if (isBook(i) and m.pending and effective(s, m) and m.laid) applied(m) else m
  // A host visibility edge or a restoring show: new interaction generation, capture dropped.
  pure def edge(s: State, i: int, m: Mount): Mount =
    synced(s, i, { ...cancelled(m), igen: m.igen + 1 })
  pure def count(m: Mount): int = if (m.uid > 0) 1 else 0
  pure def mounts(s: State): int =
    count(s.slots[0].cur) + count(s.slots[0].tomb) + count(s.slots[1].cur) + count(s.slots[1].tomb)

  pure def tokenOk(s: State, i: int): bool = {
    val h = s.held[i]
    val m = s.slots[i].cur
    h.uid > 0 and m.uid == h.uid and m.igen == h.igen
  }
  pure def withMount(s: State, i: int, m: Mount): State =
    { ...s, slots: s.slots.replaceAt(i, { ...s.slots[i], cur: m }) }
  pure def done(s: State, o: Out): Step = { st: s, out: o }
  pure def refuse(s: State, e: str): Step = { st: s, out: { ...quiet, err: e } }
  pure def removeAt(l: List[Frame], k: int): List[Frame] =
    l.slice(0, k).concat(l.slice(k + 1, l.length()))

  // --- what a caller can read back --------------------------------------------------------

  pure def observeSlot(s: State, i: int): Obs = {
    val m = s.slots[i].cur
    if (tokenOk(s, i)) {
      {
        valid: true, page: m.page, tool: m.tool, visible: effective(s, m), laid: m.laid,
        cap: m.cap, points: m.points, hl: m.hl,
        canUp: isBook(i) and effective(s, m) and (m.page > 0 or m.scrolled)
      }
    } else {
      { valid: false, page: 0, tool: 0, visible: false, laid: false, cap: false, points: 0, hl: 0, canUp: false }
    }
  }
  pure def observe(s: State): List[Obs] = [observeSlot(s, 0), observeSlot(s, 1)]

  pure def frameFresh(s: State, f: Frame): bool = {
    val m = s.slots[f.slot].cur
    m.uid > 0 and m.uid == f.uid and m.igen == f.igen and effective(s, m) and m.laid and m.geom == f.geom
  }
  pure def freshOf(s: State): List[bool] =
    s.frames.foldl([], (acc, f) => acc.append(frameFresh(s, f)))

  // --- transitions as pure functions ------------------------------------------------------

  // A key that stays reported keeps its mount. A removed key detaches and hides its mount into the
  // undo slot. A key that returns exactly restores that mount with a fresh interaction generation.
  pure def reportSlot(s: State, i: int, nk: int): Slot = {
    val sl = s.slots[i]
    if (nk == sl.key) {
      sl
    } else if (sl.key == 1) {
      if (sl.cur.uid == 0) {
        { ...sl, key: nk }
      } else {
        {
          key: nk, cur: noMount,
          tomb: if (s.hostVisible) { ...cancelled(sl.cur), igen: sl.cur.igen + 1 } else sl.cur
        }
      }
    } else if (nk == 1 and sl.tomb.uid > 0) {
      { key: nk, cur: if (s.hostVisible) edge(s, i, sl.tomb) else sl.tomb, tomb: noMount }
    } else {
      { ...sl, key: nk }
    }
  }

  pure def applyReport(s: State, rev: int, ka: int, kb: int): Step =
    if (s.released or rev < s.rev) {
      refuse(s, "stale")
    } else if (rev > s.rev) {
      // A newer revision retires every mount and tombstone, then starts cold.
      done(
        { ...s, rev: rev, live: s.live - mounts(s),
          slots: [{ key: ka, cur: noMount, tomb: noMount }, { key: kb, cur: noMount, tomb: noMount }] },
        quiet
      )
    } else {
      done({ ...s, slots: [reportSlot(s, 0, ka), reportSlot(s, 1, kb)] }, quiet)
    }

  pure def applyHostVisible(s: State, rev: int, flag: bool): Step =
    if (s.released or s.rev == 0 or rev != s.rev) {
      refuse(s, "stale")
    } else if (flag == s.hostVisible) {
      done(s, quiet)
    } else {
      val n = { ...s, hostVisible: flag }
      done(
        { ...n, slots: [
            { ...s.slots[0], cur: if (s.slots[0].cur.uid > 0) edge(n, 0, s.slots[0].cur) else s.slots[0].cur },
            { ...s.slots[1], cur: if (s.slots[1].cur.uid > 0) edge(n, 1, s.slots[1].cur) else s.slots[1].cur }
          ] },
        quiet
      )
    }

  pure def applyResolve(s: State, i: int, rev: int, probe: int): Step = {
    val sl = s.slots[i]
    if (s.released or s.rev == 0 or rev != s.rev or probe == 0 or probe != sl.key) {
      done(s, { ...quiet, fb: "stale" })
    } else if (not(s.hostVisible)) {
      done(s, { ...quiet, fb: "hidden" })
    } else if (sl.cur.uid > 0) {
      done({ ...s, held: s.held.replaceAt(i, { uid: sl.cur.uid, igen: sl.cur.igen }) }, { ...quiet, fb: "ok" })
    } else if (probe == 2) {
      done(s, { ...quiet, fb: "invalid_spec" })
    } else if (s.deny) {
      done(s, { ...quiet, fb: "unavailable" })
    } else {
      val m = { ...noMount, uid: s.nextUid, igen: 1 }
      done(
        { ...withMount(s, i, m), nextUid: s.nextUid + 1, live: s.live + 1,
          held: s.held.replaceAt(i, { uid: m.uid, igen: m.igen }) },
        { ...quiet, fb: "ok" }
      )
    }
  }

  pure def applyLayout(s: State, i: int, n: int): Step =
    if (not(tokenOk(s, i))) {
      refuse(s, "stale")
    } else {
      val m = s.slots[i].cur
      if (n == 0) {
        done(withMount(s, i, { ...cancelled(m), laid: false }), { ...quiet, err: "invalid" })
      } else if (isBook(i) and m.laid and m.geom == n) {
        done(s, quiet)
      } else {
        val changed = not(m.laid) or m.geom != n
        val base = if (changed) cancelled(m) else m
        val laid = { ...base, laid: true, geom: n }
        val nextMount = if (isBook(i) and laid.pending and effective(s, laid)) applied(laid) else laid
        done(withMount(s, i, nextMount), quiet)
      }
    }

  pure def applySetVisible(s: State, i: int, flag: bool): Step =
    if (not(tokenOk(s, i))) {
      refuse(s, "stale")
    } else {
      val m = s.slots[i].cur
      if (m.vis == flag) done(s, quiet)
      else done(withMount(s, i, synced(s, i, { ...cancelled(m), vis: flag })), quiet)
    }

  pure def applySetTool(s: State, i: int, tool: int): Step =
    if (not(tokenOk(s, i))) refuse(s, "stale")
    else done(withMount(s, i, { ...cancelled(s.slots[i].cur), tool: tool }), quiet)

  pure def applyHighlights(s: State, i: int, n: int): Step =
    if (not(tokenOk(s, i))) refuse(s, "stale")
    else done(withMount(s, i, { ...s.slots[i].cur, hl: n }), quiet)

  pure def chosen(err: str, how: str): Out = { ...quiet, err: err, chose: how }

  pure def applyChoose(s: State, i: int, n: int): Step =
    if (not(tokenOk(s, i))) {
      done(s, chosen("stale", "done"))
    } else if (not(isBook(i))) {
      if (n != 0) done(s, chosen("invalid", "done")) else done(s, chosen("none", "done"))
    } else if (n >= bookPages) {
      done(s, chosen("out_of_range", "done"))
    } else {
      val t = { ...s.slots[i].cur, target: n, pending: true }
      if (not(effective(s, t)) or not(t.laid)) done(withMount(s, i, t), chosen("none", "deferred"))
      else done(withMount(s, i, applied(t)), chosen("none", "done"))
    }

  // The wheel belongs to the book. A blocked notch bubbles with consumed false.
  pure def applyWheel(s: State, i: int, up: bool): Step =
    if (not(tokenOk(s, i))) {
      refuse(s, "stale")
    } else {
      val m = s.slots[i].cur
      if (not(isBook(i)) or not(effective(s, m))) {
        done(s, quiet)
      } else if (up) {
        if (m.scrolled) done(withMount(s, i, { ...m, scrolled: false }), { ...quiet, consumed: true })
        else done(s, quiet)
      } else {
        done(withMount(s, i, { ...m, scrolled: true }), { ...quiet, consumed: true })
      }
    }

  pure def capturing(m: Mount, serial: int): bool = m.cap and serial == m.capSerial and serial != 0

  pure def applyDown(s: State): Step =
    if (not(tokenOk(s, 0))) {
      refuse(s, "stale")
    } else {
      val m = s.slots[0].cur
      if (not(effective(s, m)) or not(m.laid) or m.tool == 0) {
        done(s, quiet)
      } else {
        // A new press supersedes an active capture, and serials never repeat.
        val base = if (m.cap) cancelled(m) else m
        val nextMount = { ...base, capSerial: base.capSerial + 1, cap: true, points: 2 }
        done(withMount(s, 0, nextMount), { ...quiet, consumed: true, capOut: nextMount.capSerial })
      }
    }

  pure def applyMove(s: State, serial: int): Step =
    if (not(tokenOk(s, 0))) {
      refuse(s, "stale")
    } else {
      val m = s.slots[0].cur
      if (not(capturing(m, serial)) or not(effective(s, m)) or not(m.laid)) {
        done(s, quiet)
      } else {
        // A text drag keeps its anchor and the latest point. A lasso keeps ordered points and
        // replaces the last one at the bound.
        val pts = if (m.tool == 1) 2 else if (m.points >= maxPoints) maxPoints else m.points + 1
        done(withMount(s, 0, { ...m, points: pts }), { ...quiet, consumed: true })
      }
    }

  pure def applyUp(s: State, serial: int): Step =
    if (not(tokenOk(s, 0))) {
      refuse(s, "stale")
    } else {
      val m = s.slots[0].cur
      if (not(capturing(m, serial))) {
        done(s, quiet)
      } else if (not(effective(s, m)) or not(m.laid)) {
        done(withMount(s, 0, cancelled(m)), quiet)
      } else {
        // Two samples never form a polygon: a lasso needs a move before the release.
        val emits = if (m.tool == 1) true else m.points >= 3
        val n = if (emits) 1 else 0
        done(
          { ...withMount(s, 0, cancelled(m)), total: s.total + n },
          { ...quiet, consumed: true, emitted: n,
            selId: if (emits) elementId(0) else 0,
            selSource: if (emits) sourceId else 0,
            selPage: if (emits) pageAbs else 0 }
        )
      }
    }

  pure def applyCancel(s: State, i: int): Step =
    if (not(tokenOk(s, i))) {
      refuse(s, "stale")
    } else {
      val m = s.slots[i].cur
      done(withMount(s, i, cancelled(m)), { ...quiet, consumed: m.cap })
    }

  pure def applyPrepare(s: State, i: int): Step =
    if (not(tokenOk(s, i))) {
      refuse(s, "stale")
    } else {
      val m = s.slots[i].cur
      if (isBook(i)) refuse(s, "invalid")
      else if (not(effective(s, m))) refuse(s, "hidden")
      else if (not(m.laid)) refuse(s, "no_layout")
      else done({ ...s, frames: s.frames.append({ slot: i, uid: m.uid, igen: m.igen, geom: m.geom }) }, quiet)
    }

  pure def retireAll(s: State): State =
    { ...s, live: 0,
      slots: [{ key: s.slots[0].key, cur: noMount, tomb: noMount }, { key: s.slots[1].key, cur: noMount, tomb: noMount }] }

  pure def applyRelease(s: State): Step =
    if (s.released) refuse(s, "stale") else done({ ...retireAll(s), released: true }, quiet)

  // --- commit and actions -----------------------------------------------------------------

  action commit(a: Act, r: Step): bool = all {
    act' = a, st' = r.st, out' = r.out, obs' = observe(r.st), fresh' = freshOf(r.st)
  }

  action init = commit(mkAct("init", 0, 0, 0, 0, 0, false), { st: initState, out: quiet })

  action doReport(r: int, ka: int, kb: int): bool = all {
    not(st.destroyed), r >= 1, r <= maxRev, ka >= 0, ka <= 2, kb >= 0, kb <= 2,
    commit(mkAct("report", 0, r, ka, kb, 0, false), applyReport(st, r, ka, kb))
  }
  action doHostVisible(r: int, flag: bool): bool = all {
    not(st.destroyed), r >= 1, r <= maxRev,
    commit(mkAct("host_visible", 0, r, 0, 0, 0, flag), applyHostVisible(st, r, flag))
  }
  action doResolve(i: int, r: int, probe: int): bool = all {
    not(st.destroyed), r >= 1, r <= maxRev, probe >= 1, probe <= 2,
    commit(mkAct("resolve", i, r, probe, 0, 0, false), applyResolve(st, i, r, probe))
  }
  action doDeny(flag: bool): bool = all {
    not(st.destroyed),
    commit(mkAct("deny", 0, 0, 0, 0, 0, flag), done({ ...st, deny: flag }, quiet))
  }
  // A book keeps its scroll position only under an unchanged geometry.
  action doLayout(i: int, n: int): bool = all {
    not(st.destroyed), n >= 0, n <= 2,
    not(isBook(i) and st.slots[i].cur.scrolled and n != 0 and n != st.slots[i].cur.geom),
    commit(mkAct("layout", i, 0, 0, 0, n, false), applyLayout(st, i, n))
  }
  action doSetVisible(i: int, flag: bool): bool = all {
    not(st.destroyed),
    commit(mkAct("set_visible", i, 0, 0, 0, 0, flag), applySetVisible(st, i, flag))
  }
  action doSetTool(i: int, n: int): bool = all {
    not(st.destroyed), n >= 0, n <= 2, i == 0 or n == 0,
    commit(mkAct("set_tool", i, 0, 0, 0, n, false), applySetTool(st, i, n))
  }
  action doHighlights(i: int, n: int): bool = all {
    not(st.destroyed), n >= 0, n <= maxHighlights,
    commit(mkAct("highlights", i, 0, 0, 0, n, false), applyHighlights(st, i, n))
  }
  action doChoose(i: int, n: int): bool = all {
    not(st.destroyed), n >= 0, n <= bookPages,
    commit(mkAct("choose", i, 0, 0, 0, n, false), applyChoose(st, i, n))
  }
  // The wheel is replayed on the first page, where the reader's scroll extent is known.
  action doWheel(i: int, up: bool): bool = all {
    not(st.destroyed),
    st.slots[i].cur.page == 0, up or not(st.slots[i].cur.scrolled),
    commit(mkAct("wheel", i, 0, 0, 0, 0, up), applyWheel(st, i, up))
  }
  action doDown: bool = all {
    not(st.destroyed),
    commit(mkAct("down", 0, 0, 0, 0, 0, false), applyDown(st))
  }
  action doMove(serial: int): bool = all {
    not(st.destroyed), serial >= 0,
    commit(mkAct("move", 0, 0, 0, 0, serial, false), applyMove(st, serial))
  }
  action doUp(serial: int): bool = all {
    not(st.destroyed), serial >= 0,
    commit(mkAct("up", 0, 0, 0, 0, serial, false), applyUp(st, serial))
  }
  action doCancel(i: int): bool = all {
    not(st.destroyed),
    commit(mkAct("cancel", i, 0, 0, 0, 0, false), applyCancel(st, i))
  }
  action doPrepare(i: int): bool = all {
    not(st.destroyed),
    commit(mkAct("prepare", i, 0, 0, 0, 0, false), applyPrepare(st, i))
  }
  // Completion of one submitted frame, in any order.
  action doComplete(k: int): bool = all {
    not(st.destroyed), k >= 0, k < st.frames.length(),
    commit(mkAct("complete", 0, 0, 0, 0, k, false), done({ ...st, frames: removeAt(st.frames, k) }, quiet))
  }
  action doPoll: bool = all {
    not(st.destroyed),
    commit(mkAct("poll", 0, 0, 0, 0, 0, false), done(st, quiet))
  }
  action doRelease: bool = all {
    not(st.destroyed),
    commit(mkAct("release", 0, 0, 0, 0, 0, false), applyRelease(st))
  }
  // Destroy closes remaining hosts and refuses to run with a frame still in flight.
  action doDestroy: bool = all {
    not(st.destroyed), st.frames.length() == 0,
    commit(mkAct("destroy", 0, 0, 0, 0, 0, false), done({ ...retireAll(st), released: true, destroyed: true }, quiet))
  }

  action step = all {
    not(st.destroyed),
    {
      nondet i = 0.to(1).oneOf()
      nondet r = 1.to(maxRev).oneOf()
      nondet ka = 0.to(2).oneOf()
      nondet kb = 0.to(2).oneOf()
      nondet probe = 1.to(2).oneOf()
      nondet n = 0.to(bookPages).oneOf()
      nondet lay = 0.to(2).oneOf()
      nondet flag = Set(true, false).oneOf()
      nondet serial = 0.to(st.slots[0].cur.capSerial + 1).oneOf()
      nondet k = 0.to(st.frames.length()).oneOf()
      any {
        doReport(r, ka, kb), doHostVisible(r, flag), doResolve(i, r, probe), doDeny(flag),
        doLayout(i, lay), doSetVisible(i, flag), doSetTool(i, lay), doHighlights(i, lay),
        doChoose(i, n), doWheel(i, flag), doDown, doMove(serial), doUp(serial), doCancel(i),
        doPrepare(i), doComplete(k), doPoll, doRelease, doDestroy
      }
    }
  }

  // --- invariants -------------------------------------------------------------------------

  pure def mountOk(s: State, m: Mount): bool = and {
    m.points >= 0, m.points <= maxPoints,
    m.uid == 0 or (m.igen >= 1 and m.uid < s.nextUid),
    // A capture needs a live, visible, laid-out mount, and a serial that was issued.
    not(m.cap) or (m.points >= 2 and m.laid and effective(s, m) and m.capSerial >= 1),
    m.cap or m.points == 0,
    m.hl >= 0 and m.hl <= maxHighlights,
    m.page >= 0 and m.page < bookPages
  }
  pure def slotOk(s: State, sl: Slot): bool = and {
    mountOk(s, sl.cur),
    sl.tomb.uid == 0 or (sl.cur.uid == 0 and sl.key != 1),
    sl.cur.uid == 0 or sl.key == 1,
    sl.tomb.uid == 0 or not(sl.tomb.cap)
  }

  val safe = and {
    st.live == mounts(st),
    st.live >= 0,
    slotOk(st, st.slots[0]),
    slotOk(st, st.slots[1]),
    st.slots[0].cur.uid != st.slots[1].cur.uid or st.slots[0].cur.uid == 0,
    st.held[0].uid < st.nextUid and st.held[1].uid < st.nextUid,
    st.frames.length() == fresh.length(),
    st.frames.foldl(true, (ok, f) => ok and f.uid < st.nextUid and (f.slot == 0 or f.slot == 1)),
    // A single emission, only by a release of the current capture of the current binding.
    out.emitted <= 1,
    out.emitted == 0 or (act.op == "up" and obs[0].valid and out.consumed),
    out.selId == 0 or (out.emitted == 1 and out.selId == elementId(0)),
    st.total >= 0,
    // Balanced retirement.
    not(st.released) or st.live == 0,
    not(st.destroyed) or (st.live == 0 and st.frames.length() == 0),
    // Only a visible, laid-out, valid binding reports a capture or a fresh frame.
    not(obs[0].cap) or (obs[0].valid and obs[0].visible and obs[0].laid),
    not(obs[1].cap) or (obs[1].valid and obs[1].visible and obs[1].laid)
  }

  // --- directed witnesses -----------------------------------------------------------------

  // Capture, supersession, stale and duplicate releases, with both slots mounted. 14 states.
  run captureLifecycleTest = init
    .then(doReport(1, 1, 1)).then(doResolve(0, 1, 1)).then(doResolve(1, 1, 1))
    .then(doLayout(0, 1)).then(doSetTool(0, 1))
    .then(doDown).expect(out.capOut == 1 and obs[0].cap and obs[0].points == 2 and safe)
    .then(doMove(1)).then(doUp(1))
    .expect(out.emitted == 1 and out.selId == 101 and out.selSource == sourceId and out.selPage == pageAbs
      and st.total == 1 and not(obs[0].cap) and safe)
    .then(doUp(1)).expect(out.emitted == 0 and not(out.consumed) and st.total == 1 and safe)
    .then(doDown).then(doDown).expect(out.capOut == 3 and safe)
    .then(doUp(2)).expect(out.emitted == 0 and obs[0].cap and safe)
    .then(doUp(3)).expect(out.emitted == 1 and st.total == 2 and safe)

  // A lasso keeps at most maxPoints ordered points and still emits once. 1037 states.
  run lassoSaturationTest = init
    .then(doReport(1, 1, 0)).then(doResolve(0, 1, 1)).then(doLayout(0, 2)).then(doSetTool(0, 2))
    .then(doDown)
    .then(1030.reps(_ => doMove(1)))
    .expect(obs[0].points == maxPoints and obs[0].cap and safe)
    .then(doUp(1))
    .expect(out.emitted == 1 and obs[0].points == 0 and st.total == 1 and safe)

  // Same-revision deletion and undo, then a newer revision with a failed replacement. 16 states.
  run revisionAndUndoTest = init
    .then(doReport(1, 1, 1)).then(doResolve(0, 1, 1)).then(doLayout(0, 1)).then(doSetTool(0, 1))
    .then(doDown)
    .then(doReport(1, 0, 1))
    .expect(not(obs[0].valid) and st.live == 1 and st.slots[0].tomb.uid == 1 and safe)
    .then(doUp(1)).expect(out.err == "stale" and out.emitted == 0 and st.total == 0 and safe)
    .then(doReport(1, 1, 1))
    .expect(st.slots[0].cur.uid == 1 and st.slots[0].cur.igen == 3 and not(obs[0].valid) and safe)
    .then(doResolve(0, 1, 1))
    .expect(out.fb == "ok" and st.held[0].uid == 1 and st.held[0].igen == 3 and st.live == 1 and safe)
    .then(doDown)
    .then(doReport(2, 1, 2)).expect(st.live == 0 and not(obs[0].valid) and safe)
    .then(doUp(2)).expect(out.err == "stale" and out.emitted == 0 and safe)
    .then(doResolve(0, 2, 1)).expect(out.fb == "ok" and st.held[0].uid == 2 and st.live == 1 and safe)
    .then(doResolve(1, 2, 2)).expect(out.fb == "invalid_spec" and safe)
    .then(doReport(1, 1, 1)).expect(out.err == "stale" and st.rev == 2 and safe)

  // Page choice while hidden, unlaid and shown, wheel bubbling and host hide. 16 states.
  run hideShowAndChoiceTest = init
    .then(doReport(1, 0, 1)).then(doResolve(1, 1, 1))
    .then(doChoose(1, 2)).expect(out.chose == "deferred" and obs[1].page == 0 and safe)
    .then(doLayout(1, 1)).expect(obs[1].page == 2 and safe)
    .then(doChoose(1, 3)).expect(out.err == "out_of_range" and obs[1].page == 2 and safe)
    .then(doSetVisible(1, false))
    .then(doChoose(1, 0)).expect(out.chose == "deferred" and obs[1].page == 2 and not(obs[1].visible) and safe)
    .then(doSetVisible(1, true)).expect(obs[1].page == 0 and obs[1].visible and safe)
    .then(doWheel(1, true)).expect(not(out.consumed) and not(obs[1].canUp) and safe)
    .then(doWheel(1, false)).expect(out.consumed and obs[1].canUp and safe)
    .then(doSetVisible(1, false))
    .then(doWheel(1, true)).expect(not(out.consumed) and safe)
    .then(doHostVisible(1, false)).expect(not(obs[1].valid) and safe)
    .then(doHostVisible(1, true))
    .then(doResolve(1, 1, 1)).expect(out.fb == "ok" and st.held[1].igen == 3 and safe)

  // Missing context, unavailable source, bad spec, stale resolver, swapped payload, retry,
  // hidden host and a released host. 16 states.
  run failuresAndRetryTest = init
    .then(doResolve(0, 1, 1)).expect(out.fb == "stale" and safe)
    .then(doReport(1, 1, 2)).then(doDeny(true))
    .then(doResolve(0, 1, 1)).expect(out.fb == "unavailable" and st.live == 0 and not(obs[0].valid) and safe)
    .then(doResolve(0, 2, 1)).expect(out.fb == "stale" and safe)
    .then(doResolve(0, 1, 2)).expect(out.fb == "stale" and safe)
    .then(doResolve(1, 1, 2)).expect(out.fb == "invalid_spec" and safe)
    .then(doDeny(false))
    .then(doResolve(0, 1, 1)).expect(out.fb == "ok" and st.live == 1 and obs[0].valid and safe)
    .then(doDeny(true))
    .then(doResolve(0, 1, 1)).expect(out.fb == "ok" and st.live == 1 and safe)
    .then(doHostVisible(1, false))
    .then(doResolve(0, 1, 1)).expect(out.fb == "hidden" and safe)
    .then(doRelease).expect(st.live == 0 and safe)
    .then(doResolve(0, 1, 1)).expect(out.fb == "stale" and safe)

  // Frames outlive layout, visibility and revision changes and complete in any order. 17 states.
  run framesAndDelayedCompletionTest = init
    .then(doReport(1, 1, 0)).then(doResolve(0, 1, 1))
    .then(doPrepare(0)).expect(out.err == "no_layout" and st.frames.length() == 0 and safe)
    .then(doLayout(0, 1))
    .then(doPrepare(0)).expect(out.err == "none" and fresh == [true] and safe)
    .then(doLayout(0, 2)).expect(fresh == [false] and safe)
    .then(doPrepare(0)).expect(fresh == [false, true] and safe)
    .then(doLayout(0, 1)).expect(fresh == [true, false] and safe)
    .then(doSetVisible(0, false)).expect(fresh == [false, false] and safe)
    .then(doPrepare(0)).expect(out.err == "hidden" and safe)
    .then(doComplete(1)).expect(st.frames.length() == 1 and safe)
    .then(doSetVisible(0, true)).expect(fresh == [true] and safe)
    .then(doReport(2, 1, 0)).expect(fresh == [false] and st.frames.length() == 1 and safe)
    .then(doComplete(0)).then(doPoll).then(doDestroy)
    .expect(st.destroyed and st.live == 0 and safe)

  // Two simultaneous instances stay independent through deletion, undo and release. 18 states.
  run twoInstancesTest = init
    .then(doReport(1, 1, 1)).then(doResolve(0, 1, 1)).then(doResolve(1, 1, 1))
    .expect(st.live == 2 and st.held[0].uid != st.held[1].uid and safe)
    .then(doLayout(0, 1)).then(doLayout(1, 2)).then(doHighlights(0, 2)).then(doHighlights(1, 1))
    .expect(obs[0].hl == 2 and obs[1].hl == 1 and safe)
    .then(doSetTool(0, 1)).then(doSetVisible(1, false))
    .expect(obs[0].visible and not(obs[1].visible) and obs[0].tool == 1 and obs[1].tool == 0 and safe)
    .then(doDown)
    .then(doReport(1, 1, 0)).expect(obs[0].cap and not(obs[1].valid) and st.live == 2 and safe)
    .then(doMove(1)).then(doUp(1)).expect(out.emitted == 1 and out.selId == 101 and safe)
    .then(doReport(1, 1, 1))
    .expect(st.slots[1].cur.uid == st.held[1].uid and not(obs[1].valid) and safe)
    .then(doResolve(1, 1, 1)).expect(obs[1].valid and obs[1].hl == 1 and not(obs[1].visible) and safe)
    .then(doRelease).expect(st.live == 0 and not(obs[0].valid) and not(obs[1].valid) and safe)
    .then(doDestroy)

  // Tool switch, resize, hide, cancel, browse, degenerate lasso and a delayed release after a
  // newer press. 22 states.
  run staleCaptureAcrossStatesTest = init
    .then(doReport(1, 1, 0)).then(doResolve(0, 1, 1)).then(doLayout(0, 1)).then(doSetTool(0, 2))
    .then(doDown)
    .then(doUp(1)).expect(out.consumed and out.emitted == 0 and st.total == 0 and safe)
    .then(doDown).then(doMove(2))
    .then(doSetTool(0, 1))
    .then(doUp(2)).expect(not(out.consumed) and out.emitted == 0 and safe)
    .then(doDown)
    .then(doLayout(0, 2)).expect(not(obs[0].cap) and safe)
    .then(doDown)
    .then(doSetVisible(0, false))
    .then(doDown).expect(out.capOut == 0 and not(out.consumed) and safe)
    .then(doSetVisible(0, true))
    .then(doDown)
    .then(doCancel(0)).expect(out.consumed and not(obs[0].cap) and safe)
    .then(doUp(5)).expect(out.emitted == 0 and not(out.consumed) and safe)
    .then(doSetTool(0, 0))
    .then(doDown).expect(not(out.consumed) and out.capOut == 0 and safe)
}
