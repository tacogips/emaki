// Bounded, implementation-independent model of the diagram_edit session history.
//
// A document is one integer: the x coordinate of the single element "e". A batch is a list of
// integers: k > 0 moves "e" by k, k < 0 is an operation that fails (the replay maps it to a
// move of a missing element, which the production reducer rejects with NotFound at that
// index). The model knows nothing about the production code; the Odin replay builds real
// sessions from the action fields (op, input) and compares every variable after every step.
//
// Stacks hold documents, top first. Every step records its action and inputs in the
// post-state together with witness copies of the pre-state, so each transition property is a
// state predicate. Bounds: undo depth <= 3, generation <= 14, eight batch shapes. Action guards
// bound the exploration; they never reinterpret a step.
module reducer {
  pure val BATCHES: Set[List[int]] = Set(
    List(),
    List(1),
    List(2),
    List(1, 2),
    List(-1),
    List(3, -1),
    List(1, -1, 2),
    List(2, 1, 3)
  )
  pure val MAX_UNDO: int = 3
  pure val MAX_GEN: int = 14

  type Out = {
    cur: int, undo: List[int], redo: List[int], gen: int, ok: bool, fail_at: int, changed: bool
  }

  var op: str
  var input: List[int]
  var cur: int
  var undo: List[int] // top first
  var redo: List[int] // top first
  var gen: int
  var ok: bool
  var fail_at: int // zero-based index of the failing operation, else -1
  var changed: bool
  var can_undo: bool
  var can_redo: bool
  var pre_cur: int
  var pre_undo: List[int]
  var pre_redo: List[int]
  var pre_gen: int

  pure def total(xs: List[int]): int = xs.foldl(0, (acc, x) => acc + x)
  pure def bad_idx(xs: List[int]): Set[int] = xs.indices().filter(i => xs.nth(i) < 0)
  pure def first_bad(xs: List[int]): int =
    if (bad_idx(xs).size() == 0) -1 else bad_idx(xs).fold(1000, (m, i) => if (i < m) i else m)

  val st: Out = { cur: cur, undo: undo, redo: redo, gen: gen, ok: true, fail_at: -1, changed: false }

  // ----- pure transitions -----

  pure def run_batch(s: Out, xs: List[int]): Out =
    if (length(xs) == 0) { ...s, ok: true, fail_at: -1, changed: false }
    else if (bad_idx(xs).size() == 0) {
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
      cur: head(s.redo),
      undo: List(s.cur).concat(s.undo),
      redo: tail(s.redo),
      gen: s.gen + 1,
      ok: true,
      fail_at: -1,
      changed: true,
    }

  pure def run_clear(s: Out): Out = {
    ...s,
    undo: List(),
    redo: List(),
    ok: true,
    fail_at: -1,
    changed: length(s.undo) > 0 or length(s.redo) > 0,
  }

  // ----- actions -----

  action init: bool = all {
    op' = "init",
    input' = List(),
    cur' = 0,
    undo' = List(),
    redo' = List(),
    gen' = 1,
    ok' = true,
    fail_at' = -1,
    changed' = false,
    can_undo' = false,
    can_redo' = false,
    pre_cur' = 0,
    pre_undo' = List(),
    pre_redo' = List(),
    pre_gen' = 1,
  }

  action commit(name: str, xs: List[int], o: Out): bool = all {
    op' = name,
    input' = xs,
    cur' = o.cur,
    undo' = o.undo,
    redo' = o.redo,
    gen' = o.gen,
    ok' = o.ok,
    fail_at' = o.fail_at,
    changed' = o.changed,
    can_undo' = length(o.undo) > 0,
    can_redo' = length(o.redo) > 0,
    pre_cur' = cur,
    pre_undo' = undo,
    pre_redo' = redo,
    pre_gen' = gen,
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

  action clear_a: bool = commit("clear", List(), run_clear(st))

  action batch: bool = {
    nondet xs = BATCHES.oneOf()
    batch_a(xs)
  }

  action step: bool = any {
    batch,
    undo_a,
    redo_a,
    clear_a,
  }

  // ----- properties -----

  val bounds_ok: bool = and {
    length(undo) <= MAX_UNDO,
    length(redo) <= MAX_UNDO,
    gen >= 1,
    gen <= MAX_GEN,
  }

  val flags_ok: bool = and {
    can_undo == (length(undo) > 0),
    can_redo == (length(redo) > 0),
  }

  // The generation moves by exactly one when a document revision happened and never otherwise;
  // clear is the one changing action that keeps it.
  val generation_ok: bool =
    if (changed and op != "clear") gen == pre_gen + 1 else gen == pre_gen

  val unchanged_ok: bool =
    changed or (cur == pre_cur and undo == pre_undo and redo == pre_redo and gen == pre_gen)

  // A failing batch leaves every observable as it was and reports the first failing index.
  val atomic_ok: bool =
    op == "batch" and not(ok) implies and {
      cur == pre_cur,
      undo == pre_undo,
      redo == pre_redo,
      gen == pre_gen,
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
    op == "undo" implies (
      if (length(pre_undo) == 0) not(changed)
      else and {
        changed,
        cur == head(pre_undo),
        undo == tail(pre_undo),
        redo == List(pre_cur).concat(pre_redo),
      }
    )

  val redo_ok: bool =
    op == "redo" implies (
      if (length(pre_redo) == 0) not(changed)
      else and {
        changed,
        cur == head(pre_redo),
        redo == tail(pre_redo),
        undo == List(pre_cur).concat(pre_undo),
      }
    )

  val clear_ok: bool =
    op == "clear" implies and {
      cur == pre_cur,
      undo == List(),
      redo == List(),
      gen == pre_gen,
      changed == (length(pre_undo) > 0 or length(pre_redo) > 0),
    }

  val init_ok: bool =
    op == "init" implies and {
      cur == 0,
      undo == List(),
      redo == List(),
      gen == 1,
      not(changed),
    }

  val safe: bool = and {
    bounds_ok,
    flags_ok,
    generation_ok,
    unchanged_ok,
    atomic_ok,
    push_ok,
    empty_ok,
    undo_ok,
    redo_ok,
    clear_ok,
    init_ok,
  }

  // ----- deterministic traces, one per branch (replayable witnesses) -----

  run late_failure_run = init
    .then(batch_a(List(1, 2)))
    .then(batch_a(List(1, -1, 2)))
    .expect(fail_at == 1 and cur == 3 and length(undo) == 1)

  run first_op_failure_run = init
    .then(batch_a(List(-1)))
    .expect(fail_at == 0 and cur == 0 and length(undo) == 0 and gen == 1)

  run empty_keeps_redo_run = init
    .then(batch_a(List(1)))
    .then(undo_a)
    .then(batch_a(List()))
    .expect(length(redo) == 1 and cur == 0 and gen == 3)

  run failure_keeps_redo_run = init
    .then(batch_a(List(2)))
    .then(undo_a)
    .then(batch_a(List(3, -1)))
    .expect(length(redo) == 1 and cur == 0 and not(ok))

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

  run clear_both_stacks_run = init
    .then(batch_a(List(1)))
    .then(batch_a(List(2)))
    .then(undo_a)
    .then(clear_a)
    .expect(changed and undo == List() and redo == List() and cur == 1 and gen == 4)

  run clear_empty_run = init
    .then(clear_a)
    .expect(not(changed) and gen == 1)

  run unavailable_run = init
    .then(undo_a)
    .then(redo_a)
    .expect(not(changed) and gen == 1)
}
