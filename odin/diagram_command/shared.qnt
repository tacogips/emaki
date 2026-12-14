// Bounded, implementation-independent model of two writers sharing one edit session through
// the borrowed bridge: the JSON command layer (`j_*` ops, execute_json_borrowed) and the
// diagram_input controller (`c_*` ops), alternating between calls as the Metal window will.
//
// A document is one integer: the x coordinate of the single element "element-one". The
// history is the same pair of stacks (top first) and the generation as in command.qnt. The
// camera is one integer (pan). A pointer gesture is `gs` (0 none, 1 dragging) with the
// generation `cap` captured at the press and the previewed offset `dx`; the preview never
// touches the document. A release commits only when the captured generation is still current,
// so an edit by the other writer in the middle of a drag makes the release stale: it commits
// nothing and ends the gesture.
//
// Failures (`ok` false) are a rejected batch (`j_fail`), a binding to the wrong catalog
// (`j_badcat`) and an allocation failure after the candidate was prepared (`j_oom`). They leave
// every observable as it was, the redo stack and the camera included. A read (`j_read`)
// observes the latest committed document, also after direct controller edits.
//
// Every step records its op and inputs in the post-state together with witness copies of the
// pre-state, so each transition property is a state predicate. The model knows nothing about the
// production code. Bounds: undo depth <= 3, generation <= 14, two move sizes, two drag
// offsets, three cameras.
module shared {
  pure val MOVES: Set[int] = Set(1, 2)
  pure val DRAGS: Set[int] = Set(1, 3)
  pure val CAMERAS: Set[int] = Set(0, 5, -7)
  pure val MAX_UNDO: int = 3
  pure val MAX_GEN: int = 14
  pure val NA: int = -1

  type Out = {
    cur: int, undo: List[int], redo: List[int], gen: int, cam: int,
    gs: int, cap: int, dx: int, ok: bool, changed: bool, reply: int
  }

  var op: str
  var input: List[int]
  var cur: int
  var undo: List[int] // top first
  var redo: List[int] // top first
  var gen: int
  var cam: int
  var gs: int
  var cap: int
  var dx: int
  var ok: bool
  var changed: bool
  var can_undo: bool
  var can_redo: bool
  var reply: int
  var pre_cur: int
  var pre_undo: List[int]
  var pre_redo: List[int]
  var pre_gen: int
  var pre_cam: int
  var pre_gs: int
  var pre_cap: int
  var pre_dx: int

  val st: Out = {
    cur: cur, undo: undo, redo: redo, gen: gen, cam: cam,
    gs: gs, cap: cap, dx: dx, ok: true, changed: false, reply: NA
  }

  // ----- pure transitions -----

  // A committed revision by either writer: one undo entry, redo cleared, next generation.
  pure def commit_edit(s: Out, k: int): Out = {
    ...s,
    cur: s.cur + k,
    undo: List(s.cur).concat(s.undo),
    redo: List(),
    gen: s.gen + 1,
    ok: true,
    changed: true,
    reply: NA,
  }

  pure def do_undo(s: Out): Out =
    if (length(s.undo) == 0) { ...s, ok: true, changed: false, reply: NA }
    else {
      ...s,
      cur: head(s.undo),
      undo: tail(s.undo),
      redo: List(s.cur).concat(s.redo),
      gen: s.gen + 1,
      ok: true,
      changed: true,
      reply: NA,
    }

  pure def do_redo(s: Out): Out =
    if (length(s.redo) == 0) { ...s, ok: true, changed: false, reply: NA }
    else {
      ...s,
      cur: head(s.redo),
      undo: List(s.cur).concat(s.undo),
      redo: tail(s.redo),
      gen: s.gen + 1,
      ok: true,
      changed: true,
      reply: NA,
    }

  // Every failure publishes nothing.
  pure def do_fail(s: Out): Out = { ...s, ok: false, changed: false, reply: NA }

  pure def do_camera(s: Out, p: int): Out = { ...s, cam: p, ok: true, changed: false, reply: NA }

  pure def do_read(s: Out): Out = { ...s, ok: true, changed: false, reply: s.cur }

  pure def do_down(s: Out): Out =
    { ...s, gs: 1, cap: s.gen, dx: 0, ok: true, changed: false, reply: NA }

  pure def do_drag(s: Out, d: int): Out = { ...s, dx: d, ok: true, changed: false, reply: NA }

  // Release: commit the preview only when the press generation is still current.
  pure def do_up(s: Out): Out =
    if (s.cap == s.gen and s.dx > 0) { ...commit_edit(s, s.dx), gs: 0, dx: 0 }
    else { ...s, gs: 0, dx: 0, ok: true, changed: false, reply: NA }

  // ----- actions -----

  action init: bool = all {
    op' = "init",
    input' = List(),
    cur' = 0,
    undo' = List(),
    redo' = List(),
    gen' = 1,
    cam' = 0,
    gs' = 0,
    cap' = 0,
    dx' = 0,
    ok' = true,
    changed' = false,
    can_undo' = false,
    can_redo' = false,
    reply' = NA,
    pre_cur' = 0,
    pre_undo' = List(),
    pre_redo' = List(),
    pre_gen' = 1,
    pre_cam' = 0,
    pre_gs' = 0,
    pre_cap' = 0,
    pre_dx' = 0,
  }

  action record(name: str, xs: List[int], o: Out): bool = all {
    op' = name,
    input' = xs,
    cur' = o.cur,
    undo' = o.undo,
    redo' = o.redo,
    gen' = o.gen,
    cam' = o.cam,
    gs' = o.gs,
    cap' = o.cap,
    dx' = o.dx,
    ok' = o.ok,
    changed' = o.changed,
    can_undo' = length(o.undo) > 0,
    can_redo' = length(o.redo) > 0,
    reply' = o.reply,
    pre_cur' = cur,
    pre_undo' = undo,
    pre_redo' = redo,
    pre_gen' = gen,
    pre_cam' = cam,
    pre_gs' = gs,
    pre_cap' = cap,
    pre_dx' = dx,
  }

  action j_move_a(k: int): bool = all {
    length(undo) < MAX_UNDO,
    gen < MAX_GEN,
    record("j_move", List(k), commit_edit(st, k)),
  }

  action j_undo_a: bool = all {
    gen < MAX_GEN,
    record("j_undo", List(), do_undo(st)),
  }

  action j_redo_a: bool = all {
    gen < MAX_GEN,
    length(undo) < MAX_UNDO,
    record("j_redo", List(), do_redo(st)),
  }

  action j_cam_a(p: int): bool = record("j_cam", List(p), do_camera(st, p))

  action j_read_a: bool = record("j_read", List(), do_read(st))

  // A rejected batch (input 0 stands for a move of a missing element).
  action j_fail_a: bool = record("j_fail", List(0), do_fail(st))

  // The call is bound to a second, separately loaded catalog: nothing is built or changed.
  action j_badcat_a: bool = record("j_badcat", List(), do_fail(st))

  // The reply bytes cannot be allocated after the candidate was prepared.
  action j_oom_a: bool = all {
    length(undo) < MAX_UNDO,
    gen < MAX_GEN,
    record("j_oom", List(1), do_fail(st)),
  }

  action c_down_a: bool = all {
    gs == 0,
    record("c_down", List(), do_down(st)),
  }

  action c_move_a(d: int): bool = all {
    gs == 1,
    record("c_move", List(d), do_drag(st, d)),
  }

  action c_up_a: bool = all {
    gs == 1,
    length(undo) < MAX_UNDO,
    gen < MAX_GEN,
    record("c_up", List(), do_up(st)),
  }

  action c_undo_a: bool = all {
    gs == 0,
    gen < MAX_GEN,
    record("c_undo", List(), do_undo(st)),
  }

  action c_redo_a: bool = all {
    gs == 0,
    gen < MAX_GEN,
    length(undo) < MAX_UNDO,
    record("c_redo", List(), do_redo(st)),
  }

  action j_move: bool = {
    nondet k = MOVES.oneOf()
    j_move_a(k)
  }

  action j_cam: bool = {
    nondet p = CAMERAS.oneOf()
    j_cam_a(p)
  }

  action c_move: bool = {
    nondet d = DRAGS.oneOf()
    c_move_a(d)
  }

  action step: bool = any {
    j_move,
    j_undo_a,
    j_redo_a,
    j_cam,
    j_read_a,
    j_fail_a,
    j_badcat_a,
    j_oom_a,
    c_down_a,
    c_move,
    c_up_a,
    c_undo_a,
    c_redo_a,
  }

  // ----- properties -----

  val same_hist: bool = and {
    cur == pre_cur,
    undo == pre_undo,
    redo == pre_redo,
    gen == pre_gen,
  }

  val bounds_ok: bool = and {
    length(undo) <= MAX_UNDO,
    length(redo) <= MAX_UNDO,
    gen >= 1,
    gen <= MAX_GEN,
    gs == 0 or gs == 1,
  }

  val flags_ok: bool = and {
    can_undo == (length(undo) > 0),
    can_redo == (length(redo) > 0),
  }

  // The generation moves by exactly one when a revision was published, never otherwise.
  val generation_ok: bool =
    if (changed) gen == pre_gen + 1 else gen == pre_gen

  // A failure of any kind preserves history, camera and generation, redo included.
  val failure_ok: bool =
    not(ok) implies and {
      not(changed),
      same_hist,
      cam == pre_cam,
      gs == pre_gs,
      cap == pre_cap,
      dx == pre_dx,
    }

  val move_ok: bool =
    op == "j_move" implies and {
      ok,
      changed,
      cur == pre_cur + input.nth(0),
      undo == List(pre_cur).concat(pre_undo),
      redo == List(),
      cam == pre_cam,
    }

  val undo_ok: bool =
    (op == "j_undo" or op == "c_undo") implies and {
      cam == pre_cam,
      if (length(pre_undo) == 0) and { not(changed), same_hist }
      else and {
        changed,
        cur == head(pre_undo),
        undo == tail(pre_undo),
        redo == List(pre_cur).concat(pre_redo),
      },
    }

  val redo_ok: bool =
    (op == "j_redo" or op == "c_redo") implies and {
      cam == pre_cam,
      if (length(pre_redo) == 0) and { not(changed), same_hist }
      else and {
        changed,
        cur == head(pre_redo),
        redo == tail(pre_redo),
        undo == List(pre_cur).concat(pre_undo),
      },
    }

  // The camera is independent of history and generation.
  val camera_ok: bool =
    op == "j_cam" implies and {
      not(changed),
      same_hist,
      input == List(cam),
    }

  // A read sees the latest committed document and changes nothing.
  val read_ok: bool =
    op == "j_read" implies and {
      not(changed),
      same_hist,
      cam == pre_cam,
      reply == cur,
    }

  // Press and preview never touch the document; the press captures the live generation.
  val gesture_ok: bool = and {
    op == "c_down" implies and { not(changed), same_hist, gs == 1, cap == pre_gen, dx == 0 },
    op == "c_move" implies and { not(changed), same_hist, gs == 1, cap == pre_cap, dx == input.nth(0) },
  }

  // Release: a fresh gesture commits exactly one revision, a stale or empty one nothing.
  val release_ok: bool =
    op == "c_up" implies and {
      gs == 0,
      dx == 0,
      cam == pre_cam,
      if (pre_cap == pre_gen and pre_dx > 0) and {
        changed,
        cur == pre_cur + pre_dx,
        undo == List(pre_cur).concat(pre_undo),
        redo == List(),
      }
      else and { not(changed), same_hist },
    }

  val init_ok: bool =
    op == "init" implies and {
      cur == 0,
      undo == List(),
      redo == List(),
      gen == 1,
      cam == 0,
      not(changed),
      ok,
    }

  val safe: bool = and {
    bounds_ok,
    flags_ok,
    generation_ok,
    failure_ok,
    move_ok,
    undo_ok,
    redo_ok,
    camera_ok,
    read_ok,
    gesture_ok,
    release_ok,
    init_ok,
  }

  // ----- deterministic witnesses (replayable) -----

  // Alternating writers on one history.
  run alternating_run = init
    .then(c_down_a)
    .then(c_move_a(1))
    .then(c_up_a)
    .then(j_move_a(2))
    .then(c_undo_a)
    .then(j_undo_a)
    .then(c_redo_a)
    .then(j_redo_a)
    .expect(cur == 3 and gen == 7 and undo == List(1, 0) and redo == List())

  // An edit by the other writer in the middle of a drag makes the release stale.
  run stale_release_run = init
    .then(c_down_a)
    .then(c_move_a(3))
    .then(j_move_a(1))
    .then(c_up_a)
    .expect(cur == 1 and gen == 2 and gs == 0 and length(undo) == 1 and not(changed))

  // Failed calls keep the redo chain: rejected batch, wrong catalog, failed publication.
  run failures_keep_redo_run = init
    .then(j_move_a(2))
    .then(j_undo_a)
    .then(j_fail_a)
    .then(j_badcat_a)
    .then(j_oom_a)
    .expect(length(redo) == 1 and cur == 0 and gen == 3 and not(ok))

  // A read after a direct controller edit sees it.
  run read_after_direct_edit_run = init
    .then(c_down_a)
    .then(c_move_a(3))
    .then(c_up_a)
    .then(j_read_a)
    .expect(reply == 3 and cur == 3 and gen == 2)

  // A read in the middle of a drag leaves the gesture usable.
  run read_during_drag_run = init
    .then(c_down_a)
    .then(c_move_a(1))
    .then(j_read_a)
    .then(c_up_a)
    .expect(cur == 1 and gen == 2 and changed)

  // A controller branch after a JSON undo discards redo.
  run controller_branch_run = init
    .then(j_move_a(1))
    .then(j_undo_a)
    .then(c_down_a)
    .then(c_move_a(3))
    .then(c_up_a)
    .expect(redo == List() and cur == 3 and gen == 4)

  // The camera is untouched by history and gestures.
  run camera_across_history_run = init
    .then(j_cam_a(5))
    .then(c_down_a)
    .then(c_move_a(1))
    .then(c_up_a)
    .then(j_undo_a)
    .expect(cam == 5 and cur == 0 and gen == 3 and length(redo) == 1)
}
