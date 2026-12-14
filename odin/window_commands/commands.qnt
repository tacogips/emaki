// Bounded, implementation-independent model of JSON commands on a live diagram window
// (odin/window_commands/dispatch.odin over odin/diagram_window). The Quint side of
// Commands.lean.
//
// Content model. The document is one element "box" whose x stands for its canonical text.
// `x` starts at 40. A publication (native release commit, JSON move) pushes the old x on
// `undo`, clears `redo`, sets the new x and advances `gen` by exactly one. History steps
// (native key, JSON undo and redo) move one x between the stacks and also advance `gen` by one.
// `bx` is the baseline x (never saved here) and `clean` is exactly `x == bx`.
//
// Window model. `live` is the host phase, `bound` the controller binding, `editable` the open
// mode. A JSON call is admitted only when live and bound; a write additionally needs
// `editable`. `cap` is the native pointer capture with a pending release and `drag` the
// preview offset of the gesture (the document is unchanged until the release). `sel` is the
// selection of the box. `cam` is the controller's pan x.
//
// Replies. rep is "ok" (the bridge succeeded), "denied" (authorization refused the kind),
// "refused" (admission refused the host), "failed" (decode error, state unchanged) or "-" for
// native actions. `dd` is the demand increment of a JSON call (0 or 1), -1 for other actions.
//
// Inputs by op (unused ones are reset to 0/false so a trace row names the whole call):
//   init (b: editable)           down, up, key_undo, key_redo, close, detach
//   drag (a: 10, 20 or 30)       jmove (a: 1..3)         jcam (a: pan 0, 10 or 20)
//   jdup (b: true means {"cmd":"undo","cmd":"export_jsonl"}, false the reverse order)
//   jempty, jundo, jredo, jread, jexport, jbad
// The p* fields are ghosts: the pre-state of the step, so `safe` is checked against an
// independent snapshot and not against the transition functions.
module commands {
  type S = {
    live: bool,
    bound: bool,
    editable: bool,
    x: int,
    undo: List[int],
    redo: List[int],
    gen: int,
    cam: int,
    cap: bool,
    drag: int,
    sel: bool,
    clean: bool,
    bx: int,
    pl: bool,
    pb: bool,
    px: int,
    pundo: List[int],
    predo: List[int],
    pgen: int,
    pcam: int,
    pcap: bool,
    psel: bool,
  }

  type R = { s: S, ok: bool, rep: str, dd: int }

  var op: str
  var a: int
  var b: bool
  var st: S
  var ok: bool
  var rep: str
  var dd: int

  pure def opened(e: bool): S = {
    live: true,
    bound: true,
    editable: e,
    x: 40,
    undo: [],
    redo: [],
    gen: 1,
    cam: 0,
    cap: false,
    drag: 0,
    sel: false,
    clean: true,
    bx: 40,
    pl: true,
    pb: true,
    px: 40,
    pundo: [],
    predo: [],
    pgen: 1,
    pcam: 0,
    pcap: false,
    psel: false,
  }

  // ----- helpers mirroring dispatch.odin -----

  pure def admitted(s: S): bool = s.live and s.bound
  pure def mayWrite(s: S): bool = s.live and s.bound and s.editable
  pure def res(s: S, r: str, d: int): R = { s: s, ok: r == "ok", rep: r, dd: d }
  pure def nat(s: S): R = { s: s, ok: true, rep: "-", dd: -1 }
  // a publication or a camera change cancels the active pointer gesture; selection survives
  pure def interrupt(s: S): S = { ...s, cap: false, drag: 0 }

  pure def publish(s: S, nx: int, nu: List[int], nr: List[int]): S =
    { ...s, x: nx, undo: nu, redo: nr, gen: s.gen + 1, clean: nx == s.bx }

  // ----- JSON calls -----

  pure def jmoveR(s: S, k: int): R =
    if (not(admitted(s))) res(s, "refused", 0)
    else if (not(mayWrite(s))) res(s, "denied", 0)
    else res(publish(interrupt(s), s.x + k, s.undo.append(s.x), []), "ok", 1)

  pure def jemptyR(s: S): R =
    if (not(admitted(s))) res(s, "refused", 0)
    else if (not(mayWrite(s))) res(s, "denied", 0)
    else res(s, "ok", 0)

  pure def jundoR(s: S): R = {
    val n = s.undo.length()
    if (not(admitted(s))) res(s, "refused", 0)
    else if (not(mayWrite(s))) res(s, "denied", 0)
    else if (n == 0) res(s, "ok", 0)
    else res(publish(interrupt(s), s.undo.nth(n - 1), s.undo.slice(0, n - 1), s.redo.append(s.x)), "ok", 1)
  }

  pure def jredoR(s: S): R = {
    val n = s.redo.length()
    if (not(admitted(s))) res(s, "refused", 0)
    else if (not(mayWrite(s))) res(s, "denied", 0)
    else if (n == 0) res(s, "ok", 0)
    else res(publish(interrupt(s), s.redo.nth(n - 1), s.undo.append(s.x), s.redo.slice(0, n - 1)), "ok", 1)
  }

  pure def jreadR(s: S): R = if (admitted(s)) res(s, "ok", 0) else res(s, "refused", 0)

  pure def jcamR(s: S, c: int): R =
    if (not(admitted(s))) res(s, "refused", 0)
    else if (c == s.cam) res(s, "ok", 0)
    else res({ ...interrupt(s), cam: c }, "ok", 1)

  pure def jbadR(s: S): R = if (admitted(s)) res(s, "failed", 0) else res(s, "refused", 0)

  // The last duplicate key decides the kind: true is a query, false is an undo.
  pure def jdupR(s: S, queryLast: bool): R = if (queryLast) jreadR(s) else jundoR(s)

  // ----- native input (headless production hooks), enabled only for a live editable host -----

  pure def downR(s: S): R = nat({ ...s, cap: true, drag: 0, sel: true })
  pure def dragR(s: S, k: int): R = nat({ ...s, drag: k })

  // The release commits the previewed move, or is an orphan and changes nothing.
  pure def upR(s: S): R =
    if (not(s.cap)) nat(s)
    else nat({ ...publish(s, s.x + s.drag, s.undo.append(s.x), []), cap: false, drag: 0 })

  pure def keyUndoR(s: S): R = {
    val n = s.undo.length()
    if (n == 0) nat(s)
    else nat(publish(s, s.undo.nth(n - 1), s.undo.slice(0, n - 1), s.redo.append(s.x)))
  }

  pure def keyRedoR(s: S): R = {
    val n = s.redo.length()
    if (n == 0) nat(s)
    else nat(publish(s, s.redo.nth(n - 1), s.undo.append(s.x), s.redo.slice(0, n - 1)))
  }

  pure def closeR(s: S): R = nat({ ...s, live: false })
  pure def detachR(s: S): R = nat({ ...s, bound: false, sel: false })

  // ----- actions -----

  action post(o: str, x_: int, y_: bool, r: R): bool = all {
    op' = o,
    a' = x_,
    b' = y_,
    st' = {
      ...r.s,
      pl: st.live,
      pb: st.bound,
      px: st.x,
      pundo: st.undo,
      predo: st.redo,
      pgen: st.gen,
      pcam: st.cam,
      pcap: st.cap,
      psel: st.sel,
    },
    ok' = r.ok,
    rep' = r.rep,
    dd' = r.dd,
  }

  action initWith(e: bool): bool = all {
    op' = "init",
    a' = 0,
    b' = e,
    st' = opened(e),
    ok' = true,
    rep' = "-",
    dd' = -1,
  }

  action init = nondet e = Set(true, false).oneOf()
    initWith(e)

  // The press point and the release stay inside the 400 x 300 canvas of the headless host.
  action downAct: bool = all { mayWrite(st), not(st.cap), st.x <= 250, post("down", 0, false, downR(st)) }
  action dragAct(k: int): bool = all { admitted(st), st.editable, st.cap, post("drag", k, false, dragR(st, k)) }
  action upAct: bool = all {
    admitted(st),
    st.editable,
    or { not(st.cap), st.drag > 0 },
    post("up", 0, false, upR(st)),
  }
  action keyUndoAct: bool = all { mayWrite(st), not(st.cap), post("key_undo", 0, false, keyUndoR(st)) }
  action keyRedoAct: bool = all { mayWrite(st), not(st.cap), post("key_redo", 0, false, keyRedoR(st)) }
  action closeAct: bool = all { st.live, post("close", 0, false, closeR(st)) }
  action detachAct: bool = all { st.live, st.bound, not(st.cap), post("detach", 0, false, detachR(st)) }

  action jmoveAct(k: int): bool = post("jmove", k, false, jmoveR(st, k))
  action jemptyAct: bool = post("jempty", 0, false, jemptyR(st))
  action jundoAct: bool = post("jundo", 0, false, jundoR(st))
  action jredoAct: bool = post("jredo", 0, false, jredoR(st))
  action jreadAct: bool = post("jread", 0, false, jreadR(st))
  action jexportAct: bool = post("jexport", 0, false, jreadR(st))
  action jcamAct(c: int): bool = post("jcam", c, false, jcamR(st, c))
  action jdupAct(q: bool): bool = post("jdup", 0, q, jdupR(st, q))
  action jbadAct: bool = post("jbad", 0, false, jbadR(st))

  action drag_n = nondet k = Set(10, 20, 30).oneOf()
    dragAct(k)
  action jmove_n = nondet k = 1.to(3).oneOf()
    jmoveAct(k)
  action jcam_n = nondet c = Set(0, 10, 20).oneOf()
    jcamAct(c)
  action jdup_n = nondet q = Set(true, false).oneOf()
    jdupAct(q)

  action step = any {
    all { not(st.live), init },
    // Native gestures are weighted up (twice the other ops) so that committing releases
    // interleave with the JSON commands, close and detach in the replayed traces.
    downAct,
    downAct,
    drag_n,
    drag_n,
    upAct,
    upAct,
    keyUndoAct,
    keyRedoAct,
    closeAct,
    detachAct,
    jmove_n,
    jmove_n,
    jemptyAct,
    jundoAct,
    jundoAct,
    jredoAct,
    jreadAct,
    jexportAct,
    jcam_n,
    jdup_n,
    jbadAct,
  }

  // ----- invariants (independent of the transition functions above) -----

  pure val JSON_OPS: Set[str] = Set("jmove", "jempty", "jundo", "jredo", "jread", "jexport", "jcam", "jdup", "jbad")

  pure def isJson(o: str): bool = JSON_OPS.contains(o)

  // The kinds a read-only or unadmitted call must never run: apply, undo, redo, and a
  // duplicate-key request whose last key is undo.
  pure def isWriter(o: str, flag: bool): bool =
    o == "jmove" or o == "jempty" or o == "jundo" or o == "jredo" or (o == "jdup" and not(flag))

  pure def unchanged(s: S): bool = and {
    s.x == s.px,
    s.undo == s.pundo,
    s.redo == s.predo,
    s.gen == s.pgen,
    s.cam == s.pcam,
    s.cap == s.pcap,
    s.sel == s.psel,
  }

  // One generation step moved the history exactly as a push, an undo or a redo does.
  pure def histStep(s: S): bool = {
    val nu = s.pundo.length()
    val nr = s.predo.length()
    val isPush = s.undo == s.pundo.append(s.px) and s.redo == [] and s.x != s.px
    val isUndo =
      if (nu > 0) (s.x == s.pundo.nth(nu - 1) and s.undo == s.pundo.slice(0, nu - 1) and s.redo == s.predo.append(s.px))
      else false
    val isRedo =
      if (nr > 0) (s.x == s.predo.nth(nr - 1) and s.redo == s.predo.slice(0, nr - 1) and s.undo == s.pundo.append(s.px))
      else false
    isPush or isUndo or isRedo
  }

  val changed: bool = st.gen != st.pgen or st.cam != st.pcam

  val safe: bool = and {
    st.clean == (st.x == st.bx),
    st.bx == 40,
    st.gen >= 1,
    st.cam == 0 or st.cam == 10 or st.cam == 20,
    // a read-only document never changes its content, history or generation
    st.editable or (st.x == 40 and st.gen == 1 and st.undo.length() == 0 and st.redo.length() == 0),
    // exactly one generation step per publication
    op == "init" or st.gen == st.pgen or st.gen == st.pgen + 1,
    op == "init" or st.gen != st.pgen or (st.x == st.px and st.undo == st.pundo and st.redo == st.predo),
    op == "init" or st.gen == st.pgen or histStep(st),
    // a host that was not live and bound is never touched by JSON and always refuses
    not(isJson(op)) or (st.pl and st.pb) or (rep == "refused" and unchanged(st)),
    // writers need permission: read-only, closed and unbound hosts are inert
    not(isWriter(op, b)) or (st.pl and st.pb and st.editable) or
      ((rep == "denied" or rep == "refused") and unchanged(st)),
    // denial is by kind, whether or not the write would have changed anything
    not(isJson(op)) or not(rep == "denied") or (st.pl and st.pb and not(st.editable) and isWriter(op, b)),
    // the camera moves only by an explicit JSON navigation
    op == "init" or st.cam == st.pcam or op == "jcam",
    // an orphan or stale release commits nothing
    op != "up" or st.pcap or (st.gen == st.pgen and st.x == st.px),
    // JSON publications and camera changes cancel the gesture; reads, denials and failures keep it
    not(isJson(op)) or not(changed) or not(st.cap),
    not(isJson(op)) or changed or st.cap == st.pcap,
    // the selection of surviving IDs is never lost by a JSON call
    not(isJson(op)) or st.sel == st.psel,
    // damage advances once, exactly for an effective change
    not(isJson(op)) or dd == (if (changed) 1 else 0),
    // the host never reopens without init
    op == "init" or not(st.live) or st.pl,
  }

  // ----- witnesses: scenarios and the states they must reach -----

  // Native and JSON writers interleave on one set of stacks (the design's ordering table).
  run writer_order_run =
    initWith(true).expect(safe)
      .then(downAct).expect(safe and st.cap and st.sel)
      .then(dragAct(20)).expect(safe and st.cap and st.x == 40)
      .then(jreadAct).expect(safe and rep == "ok" and st.cap and st.gen == 1 and dd == 0)
      .then(upAct).expect(safe and not(st.cap) and st.x == 60 and st.gen == 2)
      .then(jmoveAct(5)).expect(safe and rep == "ok" and st.x == 65 and st.gen == 3 and dd == 1)
      .then(keyUndoAct).expect(safe and st.x == 60 and st.gen == 4)
      .then(jundoAct).expect(safe and st.x == 40 and st.gen == 5 and st.clean)
      .then(keyRedoAct).expect(safe and st.x == 60 and st.gen == 6 and not(st.clean))
      .then(jredoAct).expect(safe and st.x == 65 and st.gen == 7 and st.undo.length() == 2)

  // A JSON publication during a drag wins; the stale release changes nothing.
  run json_first_run =
    initWith(true).expect(safe)
      .then(downAct).expect(safe and st.cap)
      .then(dragAct(10)).expect(safe and st.cap)
      .then(jmoveAct(5)).expect(safe and st.x == 45 and st.gen == 2 and not(st.cap) and st.sel and dd == 1)
      .then(upAct).expect(safe and st.x == 45 and st.gen == 2)
      .then(downAct).expect(safe and st.cap)
      .then(dragAct(20)).expect(safe)
      .then(upAct).expect(safe and st.x == 65 and st.gen == 3)

  // Branch after undo from either side clears redo.
  run branch_after_undo_run =
    initWith(true).expect(safe)
      .then(jmoveAct(1)).expect(safe and st.gen == 2)
      .then(jmoveAct(2)).expect(safe and st.gen == 3 and st.x == 43)
      .then(jundoAct).expect(safe and st.x == 41 and st.redo.length() == 1)
      .then(jmoveAct(3)).expect(safe and st.x == 44 and st.redo.length() == 0)
      .then(keyUndoAct).expect(safe and st.x == 41 and st.redo.length() == 1)
      .then(downAct).expect(safe)
      .then(dragAct(10)).expect(safe)
      .then(upAct).expect(safe and st.redo.length() == 0 and st.x == 51)

  // The last duplicate key decides: a decoy never bypasses read-only, and an export decoy
  // before an undo key is still authorized as an undo.
  run duplicate_key_run =
    initWith(false).expect(safe)
      .then(jdupAct(false)).expect(safe and rep == "denied" and st.gen == 1)
      .then(jdupAct(true)).expect(safe and rep == "ok" and st.gen == 1)
      .then(initWith(true)).expect(safe)
      .then(jmoveAct(1)).expect(safe and st.gen == 2)
      .then(jdupAct(true)).expect(safe and rep == "ok" and st.gen == 2)
      .then(jdupAct(false)).expect(safe and rep == "ok" and st.gen == 3 and st.x == 40)

  // A camera change interrupts the gesture; an identical camera changes nothing.
  run camera_interrupt_run =
    initWith(true).expect(safe)
      .then(downAct).expect(safe and st.cap)
      .then(dragAct(10)).expect(safe)
      .then(jbadAct).expect(safe and rep == "failed" and st.cap and dd == 0)
      .then(jcamAct(10)).expect(safe and rep == "ok" and not(st.cap) and st.cam == 10 and dd == 1 and st.sel)
      .then(jcamAct(10)).expect(safe and dd == 0 and st.cam == 10)
      .then(downAct).expect(safe and st.cap)
      .then(jemptyAct).expect(safe and rep == "ok" and st.cap and dd == 0)
      .then(jredoAct).expect(safe and rep == "ok" and st.cap and dd == 0)

  // Close during a capture: later JSON is refused and nothing moves; only init reopens.
  run close_during_capture_run =
    initWith(true).expect(safe)
      .then(downAct).expect(safe and st.cap)
      .then(closeAct).expect(safe and not(st.live) and st.cap)
      .then(jmoveAct(1)).expect(safe and rep == "refused" and st.gen == 1 and st.x == 40 and dd == 0)
      .then(jreadAct).expect(safe and rep == "refused")
      .then(jcamAct(10)).expect(safe and rep == "refused" and st.cam == 0)
      .then(initWith(true)).expect(safe and st.live and not(st.cap))

  // Read-only: queries, exports and navigation work; every writer is denied by kind.
  run read_only_run =
    initWith(false).expect(safe)
      .then(jmoveAct(1)).expect(safe and rep == "denied" and st.gen == 1)
      .then(jemptyAct).expect(safe and rep == "denied")
      .then(jundoAct).expect(safe and rep == "denied")
      .then(jredoAct).expect(safe and rep == "denied")
      .then(jreadAct).expect(safe and rep == "ok")
      .then(jexportAct).expect(safe and rep == "ok")
      .then(jcamAct(20)).expect(safe and rep == "ok" and st.cam == 20 and dd == 1)
      .then(jbadAct).expect(safe and rep == "failed")

  // A detached controller refuses everything and keeps the document.
  run detach_run =
    initWith(true).expect(safe)
      .then(jmoveAct(2)).expect(safe and st.x == 42)
      .then(detachAct).expect(safe and not(st.bound) and not(st.sel))
      .then(jundoAct).expect(safe and rep == "refused" and st.x == 42)
      .then(jexportAct).expect(safe and rep == "refused")
}
