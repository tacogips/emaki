// Bounded, implementation-independent model of the diagram_command session: history,
// camera, catalog replacement and the coherence of the prepared scene index.
//
// A document is one integer: the x coordinate of the single element "e". A batch is a list of
// integers: k > 0 moves "e" by k, k <= 0 is an operation that fails (the replay maps it to a
// move of a missing element, which the command layer rejects with not_found at that index).
// The catalog is the integer `cat` in {1, 2}: catalog 1 has port "p" on the shape, catalog 2
// does not. The camera is the integer pan. `ix_cur` and `ix_cat` are what the prepared spatial
// index and the resolved connector end say about the document and catalog they were built for;
// the model builds them together with the state, the replay reads them from the real session.
//
// Every step records its action and inputs in the post-state together with witness copies of
// the pre-state, so each transition property is a state predicate. The model knows nothing
// about the production code. Bounds: undo depth <= 3, generation <= 14, camera <= 3 values,
// nine batch shapes. Action guards bound the exploration; they never reinterpret a step.
module command {
  pure val BATCHES: Set[List[int]] = Set(
    List(),
    List(1),
    List(2),
    List(1, 2),
    List(0),
    List(3, 0),
    List(1, 0, 2),
    List(2, 1, 3),
    List(0, 1)
  )
  pure val CAMERAS: Set[int] = Set(0, 5, -7)
  pure val CATALOGS: Set[int] = Set(1, 2)
  pure val MAX_UNDO: int = 3
  pure val MAX_GEN: int = 14

  type Out = {
    cur: int, undo: List[int], redo: List[int], gen: int, cat: int, cam: int,
    ok: bool, fail_at: int, changed: bool
  }

  var op: str
  var input: List[int]
  var cur: int
  var undo: List[int] // top first
  var redo: List[int] // top first
  var gen: int
  var cat: int
  var cam: int
  var ix_cur: int
  var ix_cat: int
  var ok: bool
  var fail_at: int // zero-based index of the failing operation, else -1
  var changed: bool
  var can_undo: bool
  var can_redo: bool
  var pre_cur: int
  var pre_undo: List[int]
  var pre_redo: List[int]
  var pre_gen: int
  var pre_cat: int
  var pre_cam: int
  var warnings: int // stale-port warnings reported by the step (catalog 2 lacks port "p")

  pure def total(xs: List[int]): int = xs.foldl(0, (acc, x) => acc + x)
  pure def bad_idx(xs: List[int]): Set[int] = xs.indices().filter(i => xs.nth(i) <= 0)
  pure def first_bad(xs: List[int]): int =
    if (bad_idx(xs).size() == 0) -1 else bad_idx(xs).fold(1000, (m, i) => if (i < m) i else m)

  val st: Out = {
    cur: cur, undo: undo, redo: redo, gen: gen, cat: cat, cam: cam,
    ok: true, fail_at: -1, changed: false
  }

  // ----- pure transitions -----

  pure def run_batch(s: Out, xs: List[int]): Out =
    if (length(xs) == 0) { ...s, ok: true, fail_at: -1, changed: false }
    else if (bad_idx(xs).size() == 0) {
      ...s,
      cur: s.cur + total(xs),
      undo: List(s.cur).concat(s.undo),
      redo: List(),
      gen: s.gen + 1,
      ok: true,
      fail_at: -1,
      changed: true,
    }
    else { ...s, ok: false, fail_at: first_bad(xs), changed: false }

  pure def run_undo(s: Out): Out =
    if (length(s.undo) == 0) { ...s, ok: true, fail_at: -1, changed: false }
    else {
      ...s,
      cur: head(s.undo),
      undo: tail(s.undo),
      redo: List(s.cur).concat(s.redo),
      gen: s.gen + 1,
      ok: true,
      fail_at: -1,
      changed: true,
    }

  pure def run_redo(s: Out): Out =
    if (length(s.redo) == 0) { ...s, ok: true, fail_at: -1, changed: false }
    else {
      ...s,
      cur: head(s.redo),
      undo: List(s.cur).concat(s.undo),
      redo: tail(s.redo),
      gen: s.gen + 1,
      ok: true,
      fail_at: -1,
      changed: true,
    }

  // Camera: the camera and nothing else, no history entry, no generation.
  pure def run_camera(s: Out, p: int): Out =
    { ...s, cam: p, ok: true, fail_at: -1, changed: false }

  // Catalog replacement: both stacks and the document stay, the generation advances.
  pure def run_reload(s: Out, c: int): Out =
    { ...s, cat: c, gen: s.gen + 1, ok: true, fail_at: -1, changed: true }

  // ----- actions -----

  action init: bool = all {
    op' = "init",
    input' = List(),
    cur' = 0,
    undo' = List(),
    redo' = List(),
    gen' = 1,
    cat' = 1,
    cam' = 0,
    ix_cur' = 0,
    ix_cat' = 1,
    ok' = true,
    fail_at' = -1,
    changed' = false,
    can_undo' = false,
    can_redo' = false,
    pre_cur' = 0,
    pre_undo' = List(),
    pre_redo' = List(),
    pre_gen' = 1,
    pre_cat' = 1,
    pre_cam' = 0,
    warnings' = 0,
  }

  action commit(name: str, xs: List[int], o: Out): bool = all {
    op' = name,
    input' = xs,
    cur' = o.cur,
    undo' = o.undo,
    redo' = o.redo,
    gen' = o.gen,
    cat' = o.cat,
    cam' = o.cam,
    ix_cur' = o.cur,
    ix_cat' = o.cat,
    ok' = o.ok,
    fail_at' = o.fail_at,
    changed' = o.changed,
    can_undo' = length(o.undo) > 0,
    can_redo' = length(o.redo) > 0,
    pre_cur' = cur,
    pre_undo' = undo,
    pre_redo' = redo,
    pre_gen' = gen,
    pre_cat' = cat,
    pre_cam' = cam,
    warnings' = if (name == "reload" and o.cat == 2) 1 else 0,
  }

  action batch_a(xs: List[int]): bool = all {
    length(undo) < MAX_UNDO,
    gen < MAX_GEN,
    commit("batch", xs, run_batch(st, xs)),
  }

  action undo_a: bool = all {
    gen < MAX_GEN,
    commit("undo", List(), run_undo(st)),
  }

  action redo_a: bool = all {
    gen < MAX_GEN,
    length(undo) < MAX_UNDO,
    commit("redo", List(), run_redo(st)),
  }

  action camera_a(p: int): bool = commit("camera", List(p), run_camera(st, p))

  action reload_a(c: int): bool = all {
    gen < MAX_GEN,
    commit("reload", List(c), run_reload(st, c)),
  }

  action batch: bool = {
    nondet xs = BATCHES.oneOf()
    batch_a(xs)
  }

  action camera_s: bool = {
    nondet p = CAMERAS.oneOf()
    camera_a(p)
  }

  action reload_s: bool = {
    nondet c = CATALOGS.oneOf()
    reload_a(c)
  }

  action step: bool = any {
    batch,
    undo_a,
    redo_a,
    camera_s,
    reload_s,
  }

  // ----- properties -----

  val bounds_ok: bool = and {
    length(undo) <= MAX_UNDO,
    length(redo) <= MAX_UNDO,
    gen >= 1,
    gen <= MAX_GEN,
    cat == 1 or cat == 2,
  }

  val flags_ok: bool = and {
    can_undo == (length(undo) > 0),
    can_redo == (length(redo) > 0),
  }

  // The prepared index always describes the current document and catalog.
  val coherent_ok: bool = and {
    ix_cur == cur,
    ix_cat == cat,
  }

  // The generation moves by exactly one when a revision or a catalog replacement happened and
  // never otherwise (camera and failed commands do not touch it).
  val generation_ok: bool =
    if (changed) gen == pre_gen + 1 else gen == pre_gen

  val unchanged_ok: bool =
    changed or (cur == pre_cur and undo == pre_undo and redo == pre_redo and gen == pre_gen and cat == pre_cat and cam == pre_cam)
    or op == "camera"

  // A failing batch leaves every observable as it was, the redo stack included, and reports the
  // first failing index.
  val atomic_ok: bool =
    op == "batch" and not(ok) implies and {
      cur == pre_cur,
      undo == pre_undo,
      redo == pre_redo,
      gen == pre_gen,
      cat == pre_cat,
      cam == pre_cam,
      not(changed),
      fail_at == first_bad(input),
      fail_at >= 0,
      fail_at < length(input),
    }

  // A successful nonempty batch is one undo entry, redo cleared, document = old + sum.
  val push_ok: bool =
    op == "batch" and ok and length(input) > 0 implies and {
      changed,
      cur == pre_cur + total(input),
      undo == List(pre_cur).concat(pre_undo),
      length(undo) == length(pre_undo) + 1,
      redo == List(),
      fail_at == -1,
      cat == pre_cat,
      cam == pre_cam,
    }

  // The empty batch changes nothing, including redo.
  val empty_ok: bool =
    op == "batch" and length(input) == 0 implies and {
      ok,
      not(changed),
      redo == pre_redo,
      undo == pre_undo,
    }

  val undo_ok: bool =
    op == "undo" implies and {
      cat == pre_cat,
      cam == pre_cam,
      if (length(pre_undo) == 0) not(changed)
      else and {
        changed,
        cur == head(pre_undo),
        undo == tail(pre_undo),
        redo == List(pre_cur).concat(pre_redo),
      },
    }

  val redo_ok: bool =
    op == "redo" implies and {
      cat == pre_cat,
      cam == pre_cam,
      if (length(pre_redo) == 0) not(changed)
      else and {
        changed,
        cur == head(pre_redo),
        redo == tail(pre_redo),
        undo == List(pre_cur).concat(pre_undo),
      },
    }

  // The camera is independent of history, generation, catalog and index.
  val camera_ok: bool =
    op == "camera" implies and {
      not(changed),
      cur == pre_cur,
      undo == pre_undo,
      redo == pre_redo,
      gen == pre_gen,
      cat == pre_cat,
      input == List(cam),
    }

  // Catalog replacement keeps the document and both stacks and takes the next generation.
  val reload_ok: bool =
    op == "reload" implies and {
      changed,
      cur == pre_cur,
      undo == pre_undo,
      redo == pre_redo,
      cam == pre_cam,
      gen == pre_gen + 1,
      input == List(cat),
    }

  // Only a replacement with catalog 2 reports the stale port warning, exactly one.
  val warnings_ok: bool =
    if (op == "reload" and cat == 2) warnings == 1 else warnings == 0

  val init_ok: bool =
    op == "init" implies and {
      cur == 0,
      undo == List(),
      redo == List(),
      gen == 1,
      cat == 1,
      cam == 0,
      not(changed),
    }

  val safe: bool = and {
    bounds_ok,
    flags_ok,
    coherent_ok,
    generation_ok,
    unchanged_ok,
    atomic_ok,
    push_ok,
    empty_ok,
    undo_ok,
    redo_ok,
    camera_ok,
    reload_ok,
    warnings_ok,
    init_ok,
  }

  // ----- deterministic traces, one per branch (replayable witnesses) -----

  run late_failure_run = init
    .then(batch_a(List(1, 2)))
    .then(batch_a(List(1, 0, 2)))
    .expect(fail_at == 1 and cur == 3 and length(undo) == 1)

  run first_op_failure_run = init
    .then(batch_a(List(0)))
    .expect(fail_at == 0 and cur == 0 and length(undo) == 0 and gen == 1)

  run empty_keeps_redo_run = init
    .then(batch_a(List(1)))
    .then(undo_a)
    .then(batch_a(List()))
    .expect(length(redo) == 1 and cur == 0 and gen == 3)

  // Rollback with redo pending: the failing batch must not discard the redo entry.
  run failure_keeps_redo_run = init
    .then(batch_a(List(2)))
    .then(undo_a)
    .then(batch_a(List(3, 0)))
    .expect(length(redo) == 1 and cur == 0 and not(ok) and gen == 3)

  run branch_discards_redo_run = init
    .then(batch_a(List(1)))
    .then(batch_a(List(2)))
    .then(undo_a)
    .then(batch_a(List(3)))
    .expect(redo == List() and undo == List(1, 0) and cur == 4)

  run undo_redo_round_trip_run = init
    .then(batch_a(List(2, 1)))
    .then(undo_a)
    .then(redo_a)
    .expect(cur == 3 and length(undo) == 1 and redo == List() and gen == 4)

  // Reload, then undo: the undone revision is shown with the new catalog.
  run reload_then_undo_run = init
    .then(batch_a(List(4)))
    .then(reload_a(2))
    .then(undo_a)
    .expect(cat == 2 and ix_cat == 2 and cur == 0 and length(redo) == 1 and gen == 4)

  // Reload keeps a pending redo entry.
  run reload_keeps_redo_run = init
    .then(batch_a(List(4)))
    .then(undo_a)
    .then(reload_a(2))
    .then(redo_a)
    .expect(cat == 2 and cur == 4 and ix_cur == 4 and gen == 5)

  // The camera survives every history step and does not consume generations.
  run camera_across_history_run = init
    .then(camera_a(5))
    .then(batch_a(List(1)))
    .then(undo_a)
    .then(camera_a(-7))
    .then(redo_a)
    .expect(cam == -7 and cur == 1 and gen == 4)

  run unavailable_run = init
    .then(undo_a)
    .then(redo_a)
    .expect(not(changed) and gen == 1)
}
