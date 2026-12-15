// Bounded, implementation-independent model of the host sequences around
// odin/list_nav: query edits, result publication, outdating, IME composition,
// selection and key delivery. It restates design.md and shares no code with
// the Odin package. odin/list_nav/replay drives the real package with it.
//
// Encodings (matched by replay):
//   query ids: 0 "" (empty), 1 "lean", 2 "leans", 3 "検索", 4 "e"+U+0301,
//     5 U+00E9. Ids are distinct byte strings, so id equality is exactly byte
//     equality.
//   selected: -1 none, otherwise a row index. Stale values (>= visible) are
//     kept on purpose: publishing fewer rows never clears the selection.
//   key: 0 other, 1 up, 2 down, 3 enter. mods: shift 1, control 2, alt 4,
//     platform 8.
//   cmd: 0 pass, 1 up, 2 down, 3 activate. A claimed command without a row has
//     has = false and row = 0; the row is only meaningful when has is true.
//
// Every post-state records the op (initially "init"), all inputs of that
// step (unused inputs canonical zero), the pre-state and the outputs, so
// `safe` is a predicate over one state. Edits change only the committed
// query, publishing sets the shown query, the count and freshness, and
// outdating clears freshness independently of the text. Rows match the typed
// input only when fresh and the text equals the shown text. Only a successful
// arrow step updates the selection; Enter emits a target without opening.
module list_nav {
  type St = { query: int, shown: int, fresh: bool, visible: int, selected: int, composing: bool }
  type In = { q: int, n: int, i: int, key: int, mods: int }
  type Out = { cmd: int, has: bool, row: int }

  var op: str
  var inp: In
  var st: St
  var pre: St
  var res: Out

  pure val NI: In = { q: 0, n: 0, i: 0, key: 0, mods: 0 }
  pure val NOUT: Out = { cmd: 0, has: false, row: 0 }
  pure val S0: St = { query: 0, shown: 0, fresh: false, visible: 0, selected: -1, composing: false }

  pure def imp(a: bool, b: bool): bool = not(a) or b

  // ----- the independent reference semantics -----

  pure def cmdOf(key: int, mods: int, comp: bool): int =
    if (comp) 0
    else if (key == 3) 3
    else if (key == 1 and mods == 0) 1
    else if (key == 2 and mods == 0) 2
    else 0

  // Row after one arrow press, -1 for none. Order of the rows 0..n-1 decides.
  pure def stepTo(sel: int, n: int, fwd: bool): int =
    if (n <= 0) -1
    else if (sel < 0) (if (fwd) 0 else n - 1)
    else if (sel >= n) n - 1
    else if (fwd) (if (sel + 1 < n) sel + 1 else n - 1)
    else (if (sel > 0) sel - 1 else 0)

  pure def matchesRows(s: St): bool = s.fresh and s.query == s.shown

  pure def validSel(s: St): bool = s.selected >= 0 and s.selected < s.visible

  // Row Enter activates, -1 for none.
  pure def actTo(s: St): int =
    if (not(matchesRows(s)) or s.visible <= 0) -1
    else if (validSel(s)) s.selected
    else if (s.query != 0) 0
    else -1

  // ----- actions -----

  action publishStep(o: str, i: In, s: St, u: Out): bool = all {
    op' = o,
    inp' = i,
    pre' = st,
    st' = s,
    res' = u,
  }

  action init: bool = all {
    op' = "init",
    inp' = NI,
    st' = S0,
    pre' = S0,
    res' = NOUT,
  }

  action doEdit(q: int): bool = publishStep("edit", { ...NI, q: q }, { ...st, query: q }, NOUT)
  action doOutdate: bool = publishStep("outdate", NI, { ...st, fresh: false }, NOUT)
  action doPublish(q: int, n: int): bool =
    publishStep("publish", { ...NI, q: q, n: n }, { ...st, shown: q, visible: n, fresh: true }, NOUT)
  action doBegin: bool = publishStep("begin", NI, { ...st, composing: true }, NOUT)
  action doEnd: bool = publishStep("end", NI, { ...st, composing: false }, NOUT)
  action doSelect(i: int): bool = publishStep("select", { ...NI, i: i }, { ...st, selected: i }, NOUT)
  action doClear: bool = publishStep("clear", NI, { ...st, selected: -1 }, NOUT)

  action doKey(k: int, m: int): bool = {
    val cmd = cmdOf(k, m, st.composing)
    val arrow = cmd == 1 or cmd == 2
    val r = if (arrow) stepTo(st.selected, st.visible, cmd == 2) else if (cmd == 3) actTo(st) else -1
    val moved = arrow and r >= 0
    publishStep(
      "key",
      { ...NI, key: k, mods: m },
      { ...st, selected: if (moved) r else st.selected },
      { cmd: cmd, has: r >= 0, row: if (r >= 0) r else 0 }
    )
  }

  action step = {
    nondet q = Set(0, 1, 2, 3, 4, 5).oneOf()
    nondet n = Set(0, 1, 2, 3, 4).oneOf()
    nondet i = Set(0, 1, 2, 3, 4, 5, 6).oneOf()
    nondet k = Set(0, 1, 2, 3).oneOf()
    nondet m = Set(0, 1, 2, 4, 8, 6, 15).oneOf()
    any {
      doEdit(q),
      doOutdate,
      doPublish(q, n),
      doBegin,
      doEnd,
      doSelect(i),
      doClear,
      doKey(k, m),
    }
  }

  // ----- safe invariant (independent restatements over one state) -----

  val rangeOk: bool = and {
    st.query >= 0, st.query <= 5, st.shown >= 0, st.shown <= 5,
    st.visible >= 0, st.visible <= 4, st.selected >= -1, st.selected <= 6,
    res.cmd >= 0, res.cmd <= 3,
    imp(not(res.has), res.row == 0),
    imp(res.has, res.row >= 0 and res.row < st.visible),
  }

  // Non-key operations clear the transient result and change exactly one thing.
  val effectOk: bool = and {
    imp(op != "key", res == NOUT),
    imp(op == "init", st == S0),
    imp(op == "edit", st == { ...pre, query: inp.q }),
    imp(op == "outdate", st == { ...pre, fresh: false }),
    imp(op == "publish", st == { ...pre, shown: inp.q, visible: inp.n, fresh: true }),
    imp(op == "begin", st == { ...pre, composing: true }),
    imp(op == "end", st == { ...pre, composing: false }),
    imp(op == "select", st == { ...pre, selected: inp.i }),
    imp(op == "clear", st == { ...pre, selected: -1 }),
  }

  val routeOk: bool = and {
    imp(st.composing, res.cmd == 0 and not(res.has)),
    imp(not(st.composing) and inp.key == 3, res.cmd == 3),
    imp(res.cmd == 1, not(st.composing) and inp.key == 1 and inp.mods == 0),
    imp(res.cmd == 2, not(st.composing) and inp.key == 2 and inp.mods == 0),
    imp(not(st.composing) and inp.key != 3 and inp.mods != 0, res.cmd == 0),
    imp(not(st.composing) and inp.key == 0, res.cmd == 0),
    imp(res.cmd == 0, not(res.has)),
  }

  val arrowOk: bool = and {
    imp(res.cmd == 1 or res.cmd == 2, res.has == (st.visible > 0)),
    imp((res.cmd == 1 or res.cmd == 2) and res.has, st.selected == res.row),
    imp((res.cmd == 1 or res.cmd == 2) and not(res.has), st.selected == pre.selected),
    imp(res.cmd == 1 and res.has and pre.selected < 0, res.row == st.visible - 1),
    imp(res.cmd == 2 and res.has and pre.selected < 0, res.row == 0),
    imp(res.cmd == 1 and res.has and pre.selected >= st.visible, res.row == st.visible - 1),
  }

  val activateOk: bool = and {
    imp(res.cmd == 3, st.selected == pre.selected),
    // Stale rows never activate, whatever the selection and the text.
    imp(res.cmd == 3 and (not(st.fresh) or st.query != st.shown or st.visible <= 0), not(res.has)),
    imp(res.cmd == 3 and res.has, st.fresh and st.query == st.shown and st.visible > 0),
    imp(res.cmd == 3 and res.has and validSel(st), res.row == st.selected),
    imp(res.cmd == 3 and res.has and not(validSel(st)), st.query != 0 and res.row == 0),
    imp(res.cmd == 3 and matchesRows(st) and st.visible > 0 and not(validSel(st)),
        res.has == (st.query != 0)),
    imp(res.cmd == 3 and matchesRows(st) and st.visible > 0 and validSel(st), res.has),
  }

  val keyOk: bool = imp(op == "key", and {
    routeOk, arrowOk, activateOk,
    st.query == pre.query, st.shown == pre.shown, st.fresh == pre.fresh,
    st.visible == pre.visible, st.composing == pre.composing,
    res.cmd == cmdOf(inp.key, inp.mods, pre.composing),
  })

  val safe: bool = and { rangeOk, effectOk, keyOk }

  // ----- named runs: the witnesses replay must count -----

  // Composition owns every key; modified arrows stay with the editor; any
  // modified Enter is claimed once the IME is done.
  run composingTest = init
    .then(doEdit(1))
    .then(doPublish(1, 3))
    .then(doSelect(1))
    .then(doBegin)
    .then(doKey(3, 8))
    .expect(res == NOUT and safe)
    .then(doKey(2, 0))
    .expect(res == NOUT and st.selected == 1 and safe)
    .then(doEnd)
    .then(doKey(1, 2))
    .expect(res == NOUT and st.selected == 1 and safe)
    .then(doKey(3, 1))
    .expect(res == { cmd: 3, has: true, row: 1 } and safe)

  // Edited text, outdated rows with identical text, republication.
  run staleEnterTest = init
    .then(doEdit(1))
    .then(doPublish(1, 3))
    .then(doSelect(2))
    .then(doEdit(2))
    .then(doKey(3, 0))
    .expect(res == { cmd: 3, has: false, row: 0 } and safe)
    .then(doEdit(1))
    .then(doOutdate)
    .then(doKey(3, 0))
    .expect(res == { cmd: 3, has: false, row: 0 } and st.query == st.shown and safe)
    .then(doPublish(1, 3))
    .then(doKey(3, 0))
    .expect(res == { cmd: 3, has: true, row: 2 } and safe)

  // Identical text, nonempty, three rows, a valid selection, but the rows were
  // outdated by a newer generation: Enter is claimed and opens nothing.
  run outdatedTest = init
    .then(doEdit(1))
    .then(doPublish(1, 3))
    .then(doSelect(2))
    .then(doOutdate)
    .then(doKey(3, 0))
    .expect(res == { cmd: 3, has: false, row: 0 } and st.query == st.shown and not(st.fresh) and st.visible == 3 and st.selected == 2 and safe)

  // Blank input opens only an explicit selection; clearing falls back to row 0
  // only for text.
  run blankTest = init
    .then(doPublish(0, 3))
    .then(doKey(3, 0))
    .expect(res == { cmd: 3, has: false, row: 0 } and safe)
    .then(doSelect(1))
    .then(doKey(3, 0))
    .expect(res == { cmd: 3, has: true, row: 1 } and safe)
    .then(doClear)
    .then(doKey(3, 0))
    .expect(res == { cmd: 3, has: false, row: 0 } and safe)
    .then(doEdit(1))
    .then(doPublish(1, 3))
    .then(doSelect(2))
    .then(doClear)
    .then(doKey(3, 0))
    .expect(res == { cmd: 3, has: true, row: 0 } and safe)

  // Initial direction, both clamps.
  run stepTest = init
    .then(doPublish(0, 3))
    .then(doKey(2, 0))
    .expect(res == { cmd: 2, has: true, row: 0 } and st.selected == 0 and safe)
    .then(doKey(1, 0))
    .expect(res == { cmd: 1, has: true, row: 0 } and st.selected == 0 and safe)
    .then(doKey(2, 0))
    .then(doKey(2, 0))
    .then(doKey(2, 0))
    .expect(res == { cmd: 2, has: true, row: 2 } and st.selected == 2 and safe)
    .then(doClear)
    .then(doKey(1, 0))
    .expect(res == { cmd: 1, has: true, row: 2 } and st.selected == 2 and safe)

  // A shrinking publication keeps the stale selection; the next arrow repairs
  // it. An empty list claims arrows and Enter without a row.
  run shrinkTest = init
    .then(doPublish(0, 4))
    .then(doSelect(3))
    .then(doPublish(0, 2))
    .expect(st.selected == 3 and st.visible == 2 and safe)
    .then(doKey(1, 0))
    .expect(res == { cmd: 1, has: true, row: 1 } and st.selected == 1 and safe)
    .then(doPublish(0, 0))
    .then(doKey(2, 0))
    .expect(res == { cmd: 2, has: false, row: 0 } and st.selected == 1 and safe)
    .then(doKey(3, 0))
    .expect(res == { cmd: 3, has: false, row: 0 } and safe)
}
