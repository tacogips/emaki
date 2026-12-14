// Bounded, implementation-independent model of the diagram canvas input controller.
//
// Two selectable elements (e1, e2) and one connector c joining them. Coordinates are small
// integers: e1.x in {0,10,20}, e2.x in {200,210,220}. A label is a code: 0 absent, 1 empty text,
// 2 and 3 one and two multibyte scalars. The camera is a discrete pan index. The model knows
// nothing about the production code; odin/diagram_input/replay builds real owners from the
// decoded action fields (op, arg, flag) only and compares every variable after every step.
//
// Every step records its action and inputs in the post-state together with a witness copy of
// the complete pre-state (`pre`), so each transition property is a state predicate. Bounds:
// undo depth <= 3, epochs <= 3. Action guards bound the exploration; they never reinterpret a
// step, and a guard-free action (press_blank, cancel, camera, editable) keeps the model live
// for any number of steps.
module input {
  type Doc = {
    e1: bool, x1: int, f1: bool, l1: int,
    e2: bool, x2: int, f2: bool, l2: int,
    c: bool, l3: int
  }

  type S = {
    doc: Doc, undo: List[Doc], redo: List[Doc], gen: int, sess: int, catv: int,
    editable: bool, sel1: bool, sel2: bool, selc: bool,
    drag: str, dx: int, mq: int, draft: int, dn: int, cam: int, serial: int
  }

  pure val MAX_UNDO: int = 3
  pure val MAX_EPOCH: int = 3

  pure val INIT_DOC: Doc = {
    e1: true, x1: 0, f1: false, l1: 0,
    e2: true, x2: 200, f2: false, l2: 0,
    c: true, l3: 0
  }

  pure val INIT: S = {
    doc: INIT_DOC, undo: List(), redo: List(), gen: 1, sess: 1, catv: 1,
    editable: true, sel1: false, sel2: false, selc: false,
    drag: "none", dx: 0, mq: 0, draft: 0, dn: 0, cam: 0, serial: 0
  }

  var op: str
  var arg: int
  var flag: bool
  var st: str // "ok", "stale" or "read_only"
  var changed: bool // a document revision was published
  var cur: S
  var pre: S
  var pv1: int // preview x of e1 or -1
  var pv2: int

  // ----- pure transitions -----

  // Drops gestures and drafts without touching the selection or the document.
  pure def idle(s: S): S = { ...s, drag: "none", dx: 0, mq: 0, draft: 0, dn: 0 }

  // Invalidates gestures and intersects the selection with the surviving exact IDs.
  pure def sync(s: S): S = {
    ...idle(s),
    sel1: s.sel1 and s.doc.e1,
    sel2: s.sel2 and s.doc.e2,
    selc: s.selc and s.doc.c
  }

  // An accepted nonempty batch: one undo entry, redo cleared, one generation.
  pure def publish(s: S, d: Doc): S = {
    ...sync({ ...s, doc: d }),
    undo: List(s.doc).concat(s.undo),
    redo: List(),
    gen: s.gen + 1
  }

  pure def present(s: S, k: int): bool =
    if (k == 1) s.doc.e1 else if (k == 2) s.doc.e2 else s.doc.c

  pure def selected(s: S, k: int): bool =
    if (k == 1) s.sel1 else if (k == 2) s.sel2 else s.selc

  pure def with_sel(s: S, k: int, v: bool): S =
    if (k == 1) { ...s, sel1: v } else if (k == 2) { ...s, sel2: v } else { ...s, selc: v }

  pure def only(s: S, k: int): S = { ...s, sel1: k == 1, sel2: k == 2, selc: k == 3 }

  // Click on an item. A removing shift click ends the press; a click on an unselected item
  // replaces the selection; moves need at least one selected element.
  pure def press_hit(s: S, k: int, shift: bool): S = {
    val removing = shift and selected(s, k)
    val t =
      if (shift) with_sel(s, k, not(selected(s, k)))
      else if (selected(s, k)) s
      else only(s, k)
    val movable = t.sel1 or t.sel2
    {
      ...t,
      drag: if (removing or not(movable)) "none" else "move",
      dx: 0, mq: 0, draft: 0, dn: 0, serial: s.serial + 1
    }
  }

  pure def press_empty(s: S, shift: bool): S = {
    ...s,
    sel1: shift and s.sel1,
    sel2: shift and s.sel2,
    selc: shift and s.selc,
    drag: "marquee", dx: 0, mq: 0, draft: 0, dn: 0, serial: s.serial + 1
  }

  pure def moved(s: S): Doc = {
    ...s.doc,
    x1: if (s.sel1 and s.doc.e1) s.doc.x1 + s.dx else s.doc.x1,
    x2: if (s.sel2 and s.doc.e2) s.doc.x2 + s.dx else s.doc.x2
  }

  // Marquee targets: 0 hits nothing, 1 hits e1, 2 hits e1 and e2.
  pure def marquee_done(s: S): S = {
    ...idle(s),
    sel1: s.sel1 or (s.doc.e1 and s.mq >= 1),
    sel2: s.sel2 or (s.doc.e2 and s.mq >= 2)
  }

  pure def release_publishes(s: S): bool = s.drag == "move" and s.editable and s.dx != 0

  pure def release(s: S): S =
    if (s.drag == "move") (if (release_publishes(s)) publish(s, moved(s)) else idle(s))
    else if (s.drag == "marquee") marquee_done(s)
    else s

  pure def label_of(d: Doc, k: int): int = if (k == 1) d.l1 else if (k == 2) d.l2 else d.l3

  pure def with_label(d: Doc, k: int, code: int): Doc =
    if (k == 1) { ...d, l1: code } else if (k == 2) { ...d, l2: code } else { ...d, l3: code }

  pure def begin_label(s: S, k: int): S = {
    ...idle(s),
    draft: k,
    dn: if (label_of(s.doc, k) > 1) label_of(s.doc, k) - 1 else 0,
    serial: s.serial + 1
  }

  pure def deleted(s: S): Doc = {
    val e1 = s.doc.e1 and not(s.sel1)
    val e2 = s.doc.e2 and not(s.sel2)
    val c = s.doc.c and not(s.selc) and e1 and e2
    {
      e1: e1, x1: if (e1) s.doc.x1 else -1, f1: e1 and s.doc.f1, l1: if (e1) s.doc.l1 else 0,
      e2: e2, x2: if (e2) s.doc.x2 else -1, f2: e2 and s.doc.f2, l2: if (e2) s.doc.l2 else 0,
      c: c, l3: if (c) s.doc.l3 else 0
    }
  }

  pure def delete_nonempty(s: S): bool = s.sel1 or s.sel2 or s.selc

  pure def flipped(s: S): Doc = {
    ...s.doc,
    f1: if (s.sel1 and s.doc.e1) not(s.doc.f1) else s.doc.f1,
    f2: if (s.sel2 and s.doc.e2) not(s.doc.f2) else s.doc.f2
  }

  pure def flip_nonempty(s: S): bool = s.sel1 or s.sel2

  pure def do_undo(s: S): S = {
    ...sync({ ...s, doc: head(s.undo) }),
    undo: tail(s.undo),
    redo: List(s.doc).concat(s.redo),
    gen: s.gen + 1
  }

  pure def do_redo(s: S): S = {
    ...sync({ ...s, doc: head(s.redo) }),
    undo: List(s.doc).concat(s.undo),
    redo: tail(s.redo),
    gen: s.gen + 1
  }

  // Another party edits the shared session: one history step like any other edit.
  pure def external(s: S): S = publish(s, { ...s.doc, x2: s.doc.x2 + 10 })

  pure def reload(s: S): S = { ...sync(s), catv: s.catv + 1, gen: s.gen + 1 }

  pure def swap(s: S): S = {
    ...INIT,
    sess: s.sess + 1, catv: s.catv, editable: s.editable, cam: s.cam, serial: s.serial
  }

  pure def pv(s: S, k: int): int =
    if (s.drag == "move" and selected(s, k) and present(s, k))
      (if (k == 1) s.doc.x1 + s.dx else s.doc.x2 + s.dx)
    else -1

  // ----- actions -----

  action init: bool = all {
    op' = "init", arg' = 0, flag' = false, st' = "ok", changed' = false,
    cur' = INIT, pre' = INIT, pv1' = -1, pv2' = -1,
  }

  action go(name: str, a: int, f: bool, s2: S, status: str, ch: bool): bool = all {
    op' = name, arg' = a, flag' = f, st' = status, changed' = ch,
    pre' = cur, cur' = s2, pv1' = pv(s2, 1), pv2' = pv(s2, 2),
  }

  action press_a: bool = {
    nondet k = Set(1, 2, 3).oneOf()
    nondet shift = Set(true, false).oneOf()
    all {
      present(cur, k),
      go("press", k, shift, press_hit(cur, k, shift), "ok", false),
    }
  }

  action press_empty_a: bool = {
    nondet shift = Set(true, false).oneOf()
    go("press_blank", 0, shift, press_empty(cur, shift), "ok", false)
  }

  action move_a: bool = {
    nondet d = Set(0, 10).oneOf()
    all {
      cur.drag == "move",
      not(cur.sel1) or cur.doc.x1 + d <= 20,
      not(cur.sel2) or cur.doc.x2 + d <= 220,
      go("move", d, false, { ...cur, dx: d }, "ok", false),
    }
  }

  action move_mq_a: bool = {
    nondet m = Set(0, 1, 2).oneOf()
    all {
      cur.drag == "marquee",
      go("move_mq", m, false, { ...cur, mq: m }, "ok", false),
    }
  }

  action release_a: bool = all {
    length(cur.undo) < MAX_UNDO or not(release_publishes(cur)),
    go("release", 0, false, release(cur), "ok", release_publishes(cur)),
  }

  // A continuation carrying an older interaction token is rejected and changes nothing, for
  // every continuation kind: release (0), outside release (1), Escape (2), Backspace (3),
  // text (4), pointer move (5), focus loss (6).
  action stale_release_a: bool = {
    nondet how = Set(0, 1, 2, 3, 4, 5, 6).oneOf()
    all {
      cur.serial >= 2,
      go("stale_release", how, false, cur, "stale", false),
    }
  }

  // A release that carries a final sample and is rejected (the batch result cannot be
  // allocated) keeps the drag, its preview, the sample and the document exactly.
  action reject_release_a: bool = all {
    release_publishes(cur),
    go("reject_release", 0, false, cur, "rejected", false),
  }

  // Invalid arguments (a nil result or frame allocator) change nothing. 0: event, 1: frame.
  action invalid_a: bool = {
    nondet how = Set(0, 1).oneOf()
    go("invalid", how, false, cur, "invalid", false)
  }

  // The session changes under a gesture (0: move drag, 1: label draft) and the next event
  // arrives before any synchronization: it reports Stale, publishes nothing, and only the
  // external edit is in the history. The drag and the draft are tracked separately.
  action external_lazy_a: bool = {
    nondet how = Set(0, 1).oneOf()
    all {
      cur.doc.e2,
      cur.doc.x2 < 220,
      length(cur.undo) < MAX_UNDO,
      if (how == 0) cur.drag == "move" else cur.draft != 0,
      go("external_lazy", how, false, external(cur), "stale", true),
    }
  }

  // Escape (0) and focus loss (1) cancel the gesture and the draft; an outside release (2)
  // cancels the pointer gesture only. None of them commits.
  action cancel_a: bool = {
    nondet how = Set(0, 1, 2).oneOf()
    go(
      "cancel", how, false,
      if (how == 2) { ...cur, drag: "none", dx: 0, mq: 0 } else idle(cur),
      "ok", false
    )
  }

  action cam_a: bool = {
    nondet d = Set(-1, 1).oneOf()
    all {
      cur.cam + d >= 0,
      cur.cam + d <= 2,
      go("cam", d, false, { ...cur, cam: cur.cam + d }, "ok", false),
    }
  }

  action begin_label_a: bool = {
    nondet k = Set(1, 2, 3).oneOf()
    all {
      cur.editable,
      present(cur, k),
      go("begin_label", k, false, begin_label(cur, k), "ok", false),
    }
  }

  action type_a: bool = all {
    cur.draft != 0,
    cur.dn < 2,
    go("type", 0, false, { ...cur, dn: cur.dn + 1 }, "ok", false),
  }

  action backspace_a: bool = all {
    cur.draft != 0,
    go("backspace", 0, false, { ...cur, dn: if (cur.dn > 0) cur.dn - 1 else 0 }, "ok", false),
  }

  action commit_a: bool = all {
    cur.draft != 0,
    length(cur.undo) < MAX_UNDO,
    go("commit", 0, false, publish(cur, with_label(cur.doc, cur.draft, cur.dn + 1)), "ok", true),
  }

  // Draft keys take priority over document shortcuts; read-only rejects edits.
  action delete_a: bool = {
    val publishes = cur.draft == 0 and cur.editable and delete_nonempty(cur)
    all {
      length(cur.undo) < MAX_UNDO or not(publishes),
      if (cur.draft != 0) go("delete", 0, false, cur, "ok", false)
      else if (not(cur.editable)) go("delete", 0, false, cur, "read_only", false)
      else if (not(delete_nonempty(cur))) go("delete", 0, false, cur, "ok", false)
      else go("delete", 0, false, publish(cur, deleted(cur)), "ok", true),
    }
  }

  action flip_a: bool = {
    val publishes = cur.draft == 0 and cur.editable and flip_nonempty(cur)
    all {
      length(cur.undo) < MAX_UNDO or not(publishes),
      if (cur.draft != 0) go("flip", 0, false, cur, "ok", false)
      else if (not(cur.editable)) go("flip", 0, false, cur, "read_only", false)
      else if (not(flip_nonempty(cur))) go("flip", 0, false, cur, "ok", false)
      else go("flip", 0, false, publish(cur, flipped(cur)), "ok", true),
    }
  }

  action undo_a: bool =
    if (cur.draft != 0) go("undo", 0, false, cur, "ok", false)
    else if (not(cur.editable)) go("undo", 0, false, cur, "read_only", false)
    else if (length(cur.undo) == 0) go("undo", 0, false, cur, "ok", false)
    else go("undo", 0, false, do_undo(cur), "ok", true)

  action redo_a: bool = all {
    length(cur.undo) < MAX_UNDO or length(cur.redo) == 0 or cur.draft != 0 or not(cur.editable),
    if (cur.draft != 0) go("redo", 0, false, cur, "ok", false)
    else if (not(cur.editable)) go("redo", 0, false, cur, "read_only", false)
    else if (length(cur.redo) == 0) go("redo", 0, false, cur, "ok", false)
    else go("redo", 0, false, do_redo(cur), "ok", true),
  }

  action external_a: bool = all {
    cur.doc.e2,
    cur.doc.x2 < 220,
    length(cur.undo) < MAX_UNDO,
    go("external", 0, false, external(cur), "ok", true),
  }

  action reload_a: bool = all {
    cur.catv < MAX_EPOCH,
    go("reload", 0, false, reload(cur), "ok", false),
  }

  action swap_a: bool = all {
    cur.sess < MAX_EPOCH,
    go("swap", 0, false, swap(cur), "ok", false),
  }

  action editable_a: bool = {
    nondet e = Set(true, false).oneOf()
    all {
      e != cur.editable,
      go("editable", 0, e, if (e) { ...cur, editable: true } else { ...idle(cur), editable: false }, "ok", false),
    }
  }

  action step: bool = any {
    press_a,
    press_empty_a,
    move_a,
    move_mq_a,
    release_a,
    stale_release_a,
    reject_release_a,
    invalid_a,
    external_lazy_a,
    cancel_a,
    cam_a,
    begin_label_a,
    type_a,
    backspace_a,
    commit_a,
    delete_a,
    flip_a,
    undo_a,
    redo_a,
    external_a,
    reload_a,
    swap_a,
    editable_a,
  }

  // ----- properties, each a predicate over the post-state and its pre-state witness -----

  val EDIT_OPS: Set[str] = Set("release", "commit", "delete", "flip")

  val init_ok: bool =
    op == "init" implies and { cur == INIT, pre == INIT, st == "ok", not(changed) }

  // An edit is authorized: editable, current binding (no stale gesture) and one step.
  val authorized_ok: bool =
    (changed and EDIT_OPS.contains(op)) implies and {
      pre.editable,
      op == "release" implies pre.drag == "move",
      op == "commit" implies pre.draft != 0,
    }

  // Anything that did not publish keeps the document and both stacks (a swap replaces them).
  val preserved_ok: bool =
    (not(changed) and op != "swap") implies and {
      cur.doc == pre.doc,
      cur.undo == pre.undo,
      cur.redo == pre.redo,
    }

  // One accepted batch is exactly one history step with redo cleared and one generation.
  val single_step_ok: bool =
    (changed and (EDIT_OPS.contains(op) or op == "external" or op == "external_lazy")) implies and {
      cur.undo == List(pre.doc).concat(pre.undo),
      length(cur.undo) == length(pre.undo) + 1,
      cur.redo == List(),
      cur.gen == pre.gen + 1,
    }

  val undo_ok: bool =
    op == "undo" implies (
      if (changed) and {
        length(pre.undo) > 0,
        cur.doc == head(pre.undo),
        cur.undo == tail(pre.undo),
        cur.redo == List(pre.doc).concat(pre.redo),
        cur.gen == pre.gen + 1,
      } else and { cur.gen == pre.gen, cur.doc == pre.doc }
    )

  val redo_ok: bool =
    op == "redo" implies (
      if (changed) and {
        length(pre.redo) > 0,
        cur.doc == head(pre.redo),
        cur.redo == tail(pre.redo),
        cur.undo == List(pre.doc).concat(pre.undo),
        cur.gen == pre.gen + 1,
      } else and { cur.gen == pre.gen, cur.doc == pre.doc }
    )

  // Generations only move forward by one per published revision; swaps restart at one.
  val generation_ok: bool =
    if (op == "swap") cur.gen == 1
    else if (changed or op == "reload") cur.gen == pre.gen + 1
    else cur.gen == pre.gen

  // A preview or draft never outlives the key it was captured under.
  val lifetime_ok: bool =
    (cur.gen != pre.gen or cur.sess != pre.sess or cur.catv != pre.catv) implies
      and { cur.drag == "none", cur.draft == 0 }

  // Cancellation commits nothing and keeps the selection.
  val cancel_ok: bool =
    op == "cancel" implies and {
      not(changed),
      cur.doc == pre.doc,
      cur.undo == pre.undo,
      cur.redo == pre.redo,
      cur.gen == pre.gen,
      cur.sel1 == pre.sel1, cur.sel2 == pre.sel2, cur.selc == pre.selc,
      cur.drag == "none",
      arg == 2 or cur.draft == 0,
    }

  val stale_ok: bool =
    op == "stale_release" implies and { st == "stale", not(changed), cur == pre }

  // A rejected release or invalid argument is not a transition at all (full state equality,
  // including the drag, its preview and the selection).
  val rejected_ok: bool =
    (op == "reject_release" or op == "invalid") implies and {
      st == (if (op == "invalid") "invalid" else "rejected"),
      not(changed),
      cur == pre,
      op == "invalid" or pre.drag == "move",
    }

  val external_lazy_ok: bool =
    op == "external_lazy" implies and {
      st == "stale",
      changed,
      cur.drag == "none",
      cur.draft == 0,
      cur.undo == List(pre.doc).concat(pre.undo),
    }

  val read_only_ok: bool =
    st == "read_only" implies and { not(cur.editable), not(changed), cur == pre }

  val swap_ok: bool =
    op == "swap" implies and {
      cur.undo == List(), cur.redo == List(), cur.gen == 1, cur.doc == INIT_DOC,
      not(cur.sel1), not(cur.sel2), not(cur.selc),
      cur.drag == "none", cur.draft == 0, cur.sess == pre.sess + 1,
    }

  // The selection only names live items; a draft needs editability; moves need an element.
  val selection_ok: bool = and {
    cur.sel1 implies cur.doc.e1,
    cur.sel2 implies cur.doc.e2,
    cur.selc implies cur.doc.c,
    cur.draft != 0 implies cur.editable,
    cur.drag == "move" implies (cur.sel1 or cur.sel2),
    cur.draft != 0 implies (cur.drag == "none"),
  }

  val preview_ok: bool = and {
    cur.drag != "move" implies (pv1 == -1 and pv2 == -1),
    pv1 == pv(cur, 1),
    pv2 == pv(cur, 2),
  }

  val bounds_ok: bool = and {
    length(cur.undo) <= MAX_UNDO,
    length(cur.redo) <= MAX_UNDO,
    cur.gen >= 1,
    cur.cam >= 0,
    cur.cam <= 2,
  }

  val safe: bool = and {
    init_ok, authorized_ok, preserved_ok, single_step_ok, undo_ok, redo_ok,
    generation_ok, lifetime_ok, cancel_ok, stale_ok, rejected_ok, external_lazy_ok,
    read_only_ok, swap_ok,
    selection_ok, preview_ok, bounds_ok,
  }

  // Flipping the first rectangle sends the connector across its center.
  // The replay must still target the rectangle for a label edit.
  run flippedLabelTest = init
    .then(go("press", 1, false, press_hit(cur, 1, false), "ok", false))
    .then(flip_a)
    .then(go("begin_label", 1, false, begin_label(cur, 1), "ok", false))
    .expect(cur.doc.f1 and cur.draft == 1 and safe)
}
