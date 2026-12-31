module undo_cases {
  import editor.* from "./editor"
  action edit(r: bool, a: int, b: int, i: List[int], x: int, y: int): bool = {
    val res = repl(st, 5, r, a, b, i, x, y)
    all { res.cap, emit("replace", 5, r, a, b, i, x, y, 0, res) }
  }
  action pick(a: int, h: int): bool = emit("set_selection", 0, false, 0, 0, List(), a, h, 0,
    { st: norm({ ...st, sa: clamp_b(st.text, a), sh: clamp_b(st.text, h) }), ok: true, cap: true })
  action load(i: List[int]): bool = emit("set_doc", 0, false, 0, 0, i, 0, 0, 0, do_set_doc(st, i))
  run unrecordedBetweenTest = init.then(load([0, 2, 0])).then(pick(3, 1))
    .then(edit(true, 1, 3, [0], 2, 2)).then(edit(false, 0, 0, [1], 0, 0))
    .then(undo_a).expect(st.text == [0, 2, 0] and st.sa == 3 and st.sh == 1)
    .then(edit(false, 0, 0, [2], 0, 0)).then(redo_a).expect(st.text == [0, 0, 0] and st.sa == 2)

  // Two recorded entries with a bridge between them: both undos and both redos cross it.
  run bridgeBothWaysTest = init.then(edit(true, 0, 0, [0], 1, 1)).then(edit(false, 1, 1, [2], 3, 0))
    .then(edit(true, 0, 1, [1], 1, 1)).then(edit(false, 0, 3, [], 0, 0))
    .then(undo_a).expect(st.text == [0, 2]).then(edit(false, 0, 0, [1], 0, 0))
    .then(undo_a).expect(st.text == [])
    .then(edit(false, 0, 0, [2], 0, 0)).then(redo_a).expect(st.text == [0])
    .then(edit(false, 1, 1, [1], 0, 0)).then(redo_a).expect(st.text == [1, 2])
  // A recorded edit made after an undo replaces redo and joins the old bridge to the pending edits.
  run branchAfterUndoTest = init.then(edit(true, 0, 0, [0], 1, 1)).then(edit(false, 1, 1, [2], 3, 3))
    .then(edit(true, 0, 1, [1], 1, 1)).then(undo_a).then(edit(false, 0, 0, [1], 0, 0))
    .then(edit(true, 1, 2, [2, 2], 5, 1)).expect(st.text == [1, 2, 2, 2] and st.undone == [])
    .then(undo_a).expect(st.text == [1, 0, 2]).then(undo_a).expect(st.text == [])
    .then(redo_a).then(redo_a).expect(st.text == [1, 2, 2, 2])
  // A load keeps both stacks.
  run loadBetweenTest = init.then(edit(true, 0, 0, [0, 1], 2, 2)).then(edit(true, 1, 2, [2], 3, 3)).then(undo_a)
    .then(load([0, 1, 1, 0, 2, 1])).then(redo_a).expect(st.text == [0, 2])
    .then(load([])).then(undo_a).expect(st.text == [0, 1]).then(undo_a).expect(st.text == [])

  // Denser random sequences: every edit is on scalar boundaries, recorded or not.
  action start = init
  action mix = {
    nondet r = Set(true, false).oneOf()
    nondet x = 0.to(length(st.text)).oneOf()
    nondet y = 0.to(length(st.text)).oneOf()
    nondet i = INS.oneOf()
    nondet a = 0.to(8).oneOf()
    nondet h = 0.to(8).oneOf()
    val lo = bytes(st.text.slice(0, lo2(x, y)))
    val hi = bytes(st.text.slice(0, hi2(x, y)))
    any { edit(r, lo, hi, i, a, h), edit(false, lo, hi, i, a, h), undo_a, redo_a, pick(a, h), load(i) }
  }
  val safeCases: bool = safe
}
