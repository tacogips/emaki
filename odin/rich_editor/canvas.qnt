// Canvas press authority across generations: two anchors of one canvas, a held press, a
// remembered (delayed) stamp, focus, layout and document generations, published changes and
// one pinned painter frame. canvas_test.odin replays every step through the panel.
// Route 0 is a two point pen stroke and route 1 the toolbar Undo cell.
module canvas {
  type Stamp = { on: bool, press: int, doc: int, epoch: int, elem: int, route: int }
  type World = {
    focus: bool, doc: int, epoch: int, issued: int, held: Stamp, late: Stamp,
    shapes: int, depth: int, changed: bool, pubs: int, pending: bool
  }

  pure val IDLE: Stamp = { on: false, press: 0, doc: 0, epoch: 0, elem: 0, route: 0 }

  var op: str
  var elem: int
  var route: int
  var focus: bool
  var doc: int
  var epoch: int
  var issued: int
  var held: Stamp
  var late: Stamp
  var shapes: int
  var depth: int
  var changed: bool
  var pubs: int
  var pending: bool

  def cur: World = {
    focus: focus, doc: doc, epoch: epoch, issued: issued, held: held, late: late,
    shapes: shapes, depth: depth, changed: changed, pubs: pubs, pending: pending
  }

  action emit(o: str, e: int, r: int, w: World): bool = all {
    op' = o, elem' = e, route' = r,
    focus' = w.focus, doc' = w.doc, epoch' = w.epoch, issued' = w.issued, held' = w.held,
    late' = w.late, shapes' = w.shapes, depth' = w.depth, changed' = w.changed,
    pubs' = w.pubs, pending' = w.pending
  }

  action init = all {
    op' = "init", elem' = 0, route' = 0,
    focus' = true, doc' = 1, epoch' = 0, issued' = 0, held' = IDLE, late' = IDLE,
    shapes' = 0, depth' = 0, changed' = false, pubs' = 0, pending' = false
  }

  // Consume the held press and publish its change. Publication invalidates the layout.
  pure def publish(w: World): World =
    if (not(w.held.on)) w
    else {
      val delta = if (w.held.route == 1) -1 else 1
      { ...w, held: IDLE, shapes: w.shapes + delta, depth: w.depth + delta,
        changed: true, pubs: w.pubs + 1, epoch: w.epoch + 1 }
    }

  // A press replaces any held one. A disabled Undo and an unfocused press capture nothing.
  action pressAt(e: int, r: int): bool = {
    val base = { ...cur, held: IDLE }
    val accepted = focus and (r == 0 or depth > 0)
    val acceptedPress = { on: true, press: issued + 1, doc: doc, epoch: epoch, elem: e, route: r }
    emit("press", e, r, if (accepted) { ...base, issued: issued + 1, held: acceptedPress } else base)
  }

  action rememberStamp: bool = emit("remember", 0, 0, { ...cur, late: held })
  action releaseHeld: bool = emit("release", 0, 0, publish(cur))

  // A delayed delivery acts only when it is exactly the held press.
  action deliverLate: bool =
    emit("deliver", 0, 0, if (held.on and late == held) publish(cur) else cur)

  action cancelGesture: bool = emit("cancel", 0, 0, { ...cur, held: IDLE })

  action blurFocus: bool =
    emit("blur", 0, 0, if (focus) { ...cur, focus: false, held: IDLE, epoch: epoch + 1 } else cur)

  action regainFocus: bool =
    emit("focus", 0, 0, if (focus) cur else { ...cur, focus: true, held: IDLE, epoch: epoch + 1 })

  action rescaleView: bool =
    emit("rescale", 0, 0, { ...cur, held: IDLE, epoch: epoch + 1 })

  // A successful load of the current bytes: a new document with fresh history.
  action reloadDoc: bool =
    emit("reload", 0, 0, { ...cur, held: IDLE, doc: doc + 1, epoch: epoch + 1, depth: 0, changed: false })

  action encodeFrame: bool = all {
    not(pending),
    emit("encode", 0, 0, { ...cur, pending: true })
  }

  action retireStale: bool = all {
    pending,
    emit("stale", 0, 0, cur)
  }

  action retireFrame: bool = all {
    pending,
    emit("retire", 0, 0, { ...cur, pending: false })
  }

  action closeBusy: bool = all {
    pending,
    emit("close", 0, 0, { ...cur, held: IDLE })
  }

  action step = {
    nondet e = 0.to(1).oneOf()
    nondet r = 0.to(1).oneOf()
    any {
      pressAt(e, r),
      pressAt(e, r),
      rememberStamp,
      releaseHeld,
      releaseHeld,
      deliverLate,
      cancelGesture,
      blurFocus,
      regainFocus,
      rescaleView,
      reloadDoc,
      encodeFrame,
      retireStale,
      retireFrame,
      closeBusy,
    }
  }

  val safe: bool = and {
    held.on implies (focus and held.doc == doc and held.epoch == epoch and held.press == issued),
    held.on or held == IDLE,
    late.press <= issued,
    pubs <= issued,
    0 <= depth, depth <= shapes,
  }

  run success_run = init
    .then(pressAt(0, 0)).then(releaseHeld)
    .then(all { assert(shapes == 1 and changed), pressAt(1, 1) })
    .then(releaseHeld)
    .then(all { assert(shapes == 0 and pubs == 2 and not(held.on)), pressAt(0, 1) })
    .then(all { assert(not(held.on)), releaseHeld })

  run revoke_run = init
    .then(pressAt(0, 0)).then(blurFocus).then(releaseHeld)
    .then(all { assert(shapes == 0 and not(focus)), pressAt(0, 0) })
    .then(all { assert(not(held.on)), regainFocus })
    .then(pressAt(1, 0)).then(rescaleView).then(releaseHeld)
    .then(pressAt(0, 0)).then(reloadDoc).then(releaseHeld)
    .then(pressAt(0, 0)).then(cancelGesture).then(releaseHeld)
    .then(all { assert(shapes == 0 and pubs == 0), rememberStamp })

  run stale_recapture_run = init
    .then(pressAt(0, 0)).then(rememberStamp).then(reloadDoc)
    .then(pressAt(0, 0)).then(deliverLate)
    .then(all { assert(held.on and shapes == 0), releaseHeld })
    .then(all { assert(shapes == 1), deliverLate })

  run duplicate_run = init
    .then(pressAt(1, 0)).then(rememberStamp).then(deliverLate)
    .then(all { assert(shapes == 1 and not(held.on)), deliverLate })
    .then(all { assert(shapes == 1 and pubs == 1), releaseHeld })

  run drain_run = init
    .then(encodeFrame).then(pressAt(0, 0)).then(closeBusy)
    .then(all { assert(pending and not(held.on)), releaseHeld })
    .then(retireStale)
    .then(all { assert(pending), retireFrame })
    .then(all { assert(not(pending)), encodeFrame })
    .then(retireFrame)
}
