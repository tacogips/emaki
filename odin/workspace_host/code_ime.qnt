// Code pane text session ownership, cancellation, range conversion and
// settlement. See code-ime.md. Documents are lists of Unicode scalars. Ranges
// arrive in UTF-16 units. The Rich owner is an opaque competitor.
module code_ime {
  type Entry = {
    before: List[int], beforeAnchor: int, beforeHead: int,
    after: List[int], afterAnchor: int, afterHead: int
  }
  type State = {
    key: bool, focusKey: int, bound: bool, publication: int, captured: int, pinned: bool,
    revoked: bool, closed: bool, locked: bool, rowFrom: int, rowTo: int,
    committed: List[int], baseAnchor: int, baseHead: int,
    shown: List[int], anchor: int, head: int, markLo: int, markHi: int,
    undoStack: List[Entry], redoStack: List[Entry],
    previewUndo: List[Entry], previewRedo: List[Entry],
    effects: int, refused: bool,
    budget: int
  }
  type Input = {
    payload: int, loc: int, len: int, relLoc: int, relLen: int,
    rowFrom: int, rowTo: int, budget: int
  }
  type Span = { ok: bool, lo: int, hi: int }

  var actionName: str
  var input: Input
  var st: State
  var shownSpan: Span
  var lost: bool

  // A, emoji, e, combining acute, Z
  pure val seed: List[int] = [65, 128512, 101, 769, 90]
  pure val none: Input =
    { payload: 0, loc: -1, len: 0, relLoc: -1, relLen: 0, rowFrom: 0, rowTo: 0, budget: 0 }
  // The observed row in document bytes. The whole seed line at first.
  pure val seedRow: Input = none.with("rowTo", 9)

  pure def payloadText(id: int): List[int] =
    if (id == 1) [12363, 12394]
    else if (id == 2) [12363, 12435, 12376]
    else if (id == 3) [28450, 23383]
    else if (id == 5) [128512, 101, 769]
    else if (id == 6) [10]
    else []

  pure def utf16Size(c: int): int = if (c >= 65536) 2 else 1
  pure def unitsTo(s: List[int], k: int): int =
    s.slice(0, k).foldl(0, (n, c) => n + utf16Size(c))
  // -1 marks a unit inside a surrogate pair or past the end.
  pure def scalarAt(s: List[int], u: int): int =
    range(0, s.length() + 1).foldl(-1, (found, k) => if (unitsTo(s, k) == u) k else found)
  pure def lesser(a: int, b: int): int = if (a < b) a else b
  pure def greater(a: int, b: int): int = if (a > b) a else b

  pure def span(s: List[int], loc: int, len: int): Span = {
    val total = unitsTo(s, s.length())
    if (loc < 0 or loc > total or len > total - loc) { ok: false, lo: 0, hi: 0 }
    else {
      val a = scalarAt(s, loc)
      val b = scalarAt(s, loc + len)
      { ok: a >= 0 and b >= 0, lo: a, hi: b }
    }
  }

  // Explicit range, then the mark, then the ordered selection.
  pure def target(s: State, loc: int, len: int): Span =
    if (loc != -1) span(s.shown, loc, len)
    else if (len != 0) { ok: false, lo: 0, hi: 0 }
    else if (s.markLo >= 0) { ok: true, lo: s.markLo, hi: s.markHi }
    else { ok: true, lo: lesser(s.anchor, s.head), hi: greater(s.anchor, s.head) }

  pure def relative(text: List[int], loc: int, len: int): Span =
    if (loc != -1) span(text, loc, len)
    else { ok: len == 0, lo: text.length(), hi: text.length() }

  pure def splice(s: List[int], a: int, b: int, text: List[int]): List[int] =
    s.slice(0, a).concat(text).concat(s.slice(b, s.length()))

  pure def utf8Size(c: int): int =
    if (c < 128) 1 else if (c < 2048) 2 else if (c < 65536) 3 else 4
  pure def bytesTo(s: List[int], k: int): int =
    s.slice(0, k).foldl(0, (n, c) => n + utf8Size(c))

  // Expected row coverage from scalar byte membership. A byte is covered when
  // a marked scalar owns it and the row holds it.
  pure def rowCoverage(s: State): Span = {
    val covered: Set[int] =
      if (s.markLo < 0) Set()
      else s.markLo.to(s.markHi - 1)
        .map(k => bytesTo(s.shown, k).to(bytesTo(s.shown, k + 1) - 1))
        .flatten()
        .filter(b => b >= s.rowFrom and b < s.rowTo)
    val lowest = covered.fold(-1, (m, b) => if (m < 0 or b < m) b else m)
    val highest = covered.fold(-1, (m, b) => if (b > m) b else m)
    if (lowest < 0) { ok: false, lo: 0, hi: 0 }
    else { ok: true, lo: lowest - s.rowFrom, hi: highest + 1 - s.rowFrom }
  }

  pure def restored(s: State): State =
    s.with("shown", s.committed).with("anchor", s.baseAnchor).with("head", s.baseHead)
      .with("markLo", -1).with("markHi", -1).with("effects", s.effects + 1)

  // Undo entries are charged 128 bytes plus the removed and the inserted bytes of their one
  // replacement. A settlement follows a recorded state directly, so it bridges nothing.
  pure def changedBytes(before: List[int], after: List[int]): int = {
    val least = lesser(before.length(), after.length())
    val shared = 0.to(least).fold(0, (m, k) =>
      if (k > m and before.slice(0, k) == after.slice(0, k)) k else m)
    val ending = 0.to(least - shared).fold(0, (m, k) =>
      if (k > m and before.slice(before.length() - k, before.length())
          == after.slice(after.length() - k, after.length())) k else m)
    bytesTo(before, before.length() - ending) - bytesTo(before, shared)
      + bytesTo(after, after.length() - ending) - bytesTo(after, shared)
  }
  pure def charge(before: List[int], after: List[int]): int = 128 + changedBytes(before, after)
  pure def trimmed(stack: List[Entry], budget: int): List[Entry] =
    range(0, stack.length()).foldl({ kept: [], left: budget, open: true }, (acc, i) => {
      val e = stack[stack.length() - 1 - i]
      val cost = charge(e.before, e.after)
      if (acc.open and cost <= acc.left) { kept: [e].concat(acc.kept), left: acc.left - cost, open: true }
      else acc.with("open", false)
    }).kept

  // Pending bytes are charged only on the candidate which displays the mark.
  // The oldest undo entries are evicted before any redo entry.
  pure def previewHistory(s: State, bytes: List[int]): State =
    if (bytes == s.committed) s.with("previewUndo", s.undoStack).with("previewRedo", s.redoStack)
    else {
      val left = s.budget - 24 - changedBytes(s.committed, bytes)
      val redoCost = s.redoStack.foldl(0, (n, e) => n + charge(e.before, e.after))
      s.with("previewUndo", trimmed(s.undoStack, left - redoCost))
        .with("previewRedo", trimmed(s.redoStack, left))
    }

  // A change whose own entry does not fit cannot be undone: nothing moves.
  pure def settle(s: State, bytes: List[int], lo: int, hi: int): State =
    if (bytes != s.committed and charge(s.committed, bytes) > s.budget) s.with("refused", true)
    else settled(s, bytes, lo, hi)

  pure def settled(s: State, bytes: List[int], lo: int, hi: int): State = {
    val differs = bytes != s.committed
    val keep = not(differs) and lo == lesser(s.baseAnchor, s.baseHead)
      and hi == greater(s.baseAnchor, s.baseHead)
    val a = if (keep) s.baseAnchor else lo
    val h = if (keep) s.baseHead else hi
    val entry: Entry = {
      before: s.committed, beforeAnchor: s.baseAnchor, beforeHead: s.baseHead,
      after: bytes, afterAnchor: lo, afterHead: hi
    }
    s.with("undoStack", if (differs) trimmed(s.undoStack.append(entry), s.budget) else s.undoStack)
      .with("redoStack", if (differs) [] else s.redoStack)
      .with("committed", bytes).with("shown", bytes)
      .with("anchor", a).with("head", h).with("baseAnchor", a).with("baseHead", h)
      .with("markLo", -1).with("markHi", -1).with("effects", s.effects + 1)
      .with("refused", false)
  }

  pure def admitted(s: State): bool =
    s.bound and not(s.revoked) and s.captured == s.publication

  // Permission loss rolls a composition back and refuses the request.
  pure def denied(s: State): State =
    (if (s.markLo >= 0) restored(s) else s).with("refused", true)

  pure def marked(s: State, req: Input): State = {
    val text = payloadText(req.payload)
    val t = target(s, req.loc, req.len)
    val r = relative(text, req.relLoc, req.relLen)
    if (not(admitted(s))) s.with("refused", true)
    else if (s.locked) denied(s)
    else if (not(t.ok) or not(r.ok)) s.with("refused", true)
    else {
      val bytes = splice(s.shown, t.lo, t.hi, text)
      if (text.length() == 0) settle(s, bytes, t.lo, t.lo)
      else previewHistory(s, bytes).with("shown", bytes).with("anchor", t.lo + r.lo).with("head", t.lo + r.hi)
        .with("markLo", t.lo).with("markHi", t.lo + text.length())
        .with("effects", s.effects + 1).with("refused", false)
    }
  }

  pure def inserted(s: State, req: Input): State = {
    val text = payloadText(req.payload)
    val t = target(s, req.loc, req.len)
    if (not(admitted(s))) s.with("refused", true)
    else if (s.locked) denied(s)
    else if (not(t.ok)) s.with("refused", true)
    else settle(s, splice(s.shown, t.lo, t.hi, text), t.lo + text.length(), t.lo + text.length())
  }

  pure def commitPreview(s: State): State =
    if (s.shown == s.committed) settle(s, s.shown, s.markHi, s.markHi)
    else settle(s, s.shown, lesser(s.anchor, s.head), greater(s.anchor, s.head))

  pure def unmarked(s: State): State =
    if (not(admitted(s))) s.with("refused", true)
    else if (s.markLo < 0) s.with("refused", false)
    else if (s.locked) denied(s)
    else commitPreview(s)

  pure def cancelled(s: State): State =
    if (not(admitted(s))) s.with("refused", true)
    else (if (s.markLo >= 0) restored(s) else s).with("refused", false)

  pure def hostCommit(s: State): State =
    if (s.markLo < 0) s
    else if (s.locked) s.with("refused", true)
    else commitPreview(s)

  // A control character or a newline command never replaces the mark. The marked text is
  // committed first, the caret goes behind it, and only then the line break follows.
  // Payload 6 is a line break. Payload 7 is a control character without a text meaning.
  pure def controlled(s: State, id: int): State =
    if (not(admitted(s))) s.with("refused", true)
    else if (s.locked) denied(s)
    else {
      val at = s.markHi
      val kept = hostCommit(s.with("refused", false))
      if (kept.refused) kept
      else {
        val behind = kept.with("anchor", at).with("head", at).with("baseAnchor", at).with("baseHead", at)
        if (id != 6) behind
        else settle(behind, splice(behind.shown, at, at, payloadText(6)), at + 1, at + 1)
      }
    }

  pure def drain(s: State): State = {
    val result = hostCommit(s)
    if (not(result.refused)) result.with("bound", false)
    else if (s.closed) restored(s).with("bound", false).with("refused", true)
    else result.with("focusKey", 1).with("revoked", false)
  }

  pure def revoke(s: State): State =
    if (not(s.bound)) s
    else if (s.pinned) s.with("revoked", true)
    else drain(s.with("revoked", true))

  pure val initial: State = {
    key: true, focusKey: 1, bound: true, publication: 1, captured: 0, pinned: false,
    revoked: false, closed: false, locked: false, rowFrom: 0, rowTo: 9,
    committed: seed, baseAnchor: 4, baseHead: 2,
    shown: seed, anchor: 4, head: 2, markLo: -1, markHi: -1,
    undoStack: [], redoStack: [], previewUndo: [], previewRedo: [], effects: 0, refused: false, budget: 33554432
  }

  action init = all {
    actionName' = "init",
    input' = seedRow,
    st' = initial,
    shownSpan' = rowCoverage(initial), lost' = false
  }

  action transition(name: str, req: Input, nextState: State): bool = all {
    actionName' = name, input' = req, st' = nextState,
    shownSpan' = rowCoverage(nextState),
    lost' = ((st.markLo >= 0 and
      (Set("pressText", "digitFocus", "handoff", "returnFocus", "windowLost", "windowBack").contains(name)
        or (name == "endScope" and not(st.closed))) and
      not((nextState.markLo >= 0 and nextState.shown == st.shown) or nextState.committed == st.shown))
      or (st.markLo >= 0 and name == "controlText" and not(st.locked) and
        not((nextState.markLo >= 0 and nextState.shown == st.shown) or nextState.committed == st.shown
          or nextState.committed == splice(st.shown, st.markHi, st.markHi, [10]))))
  }

  // The painter asks about one visible row of the displayed text.
  action showRow(start: int, stop: int): bool =
    transition("showRow", none.with("rowFrom", start).with("rowTo", stop),
      st.with("rowFrom", start).with("rowTo", stop).with("refused", false))

  action beginScope = all {
    st.bound, not(st.revoked), st.focusKey == 1, not(st.pinned),
    transition("beginScope", none,
      st.with("pinned", true).with("captured", st.publication).with("refused", false))
  }
  action endScope = all {
    st.pinned,
    transition("endScope", none, {
      val s = st.with("pinned", false).with("refused", false)
      if (s.revoked and s.bound) drain(s) else s
    })
  }
  action markText(payload: int, loc: int, len: int, relLoc: int, relLen: int): bool = {
    val req = none.with("payload", payload).with("loc", loc).with("len", len)
      .with("relLoc", relLoc).with("relLen", relLen)
    transition("markText", req, marked(st, req))
  }
  action insertText(payload: int, loc: int, len: int): bool = {
    val req = none.with("payload", payload).with("loc", loc).with("len", len)
    transition("insertText", req, inserted(st, req))
  }
  action unmarkText = transition("unmarkText", none, unmarked(st))
  action cancelText = transition("cancelText", none, cancelled(st))

  action pressText = all {
    st.bound, not(st.revoked), not(st.pinned), st.markLo >= 0,
    transition("pressText", none, hostCommit(st.with("refused", false)))
  }
  action controlText(payload: int): bool = all {
    st.markLo >= 0,
    transition("controlText", none.with("payload", payload), controlled(st, payload))
  }
  // Command with a pane digit: one commit, then the change of pane. A refusal keeps both.
  action digitFocus = all {
    st.bound, not(st.revoked), not(st.pinned), st.focusKey == 1, not(st.closed),
    transition("digitFocus", none, {
      val s = hostCommit(st.with("refused", false))
      if (s.refused) s else revoke(s.with("focusKey", 2))
    })
  }
  action windowLost = all {
    st.key,
    transition("windowLost", none, st.with("key", false))
  }
  action windowBack = all {
    not(st.key),
    transition("windowBack", none, st.with("key", true))
  }
  action undoMarked = all {
    st.bound, not(st.revoked), not(st.pinned), st.markLo >= 0,
    transition("undoMarked", none, {
      val finish = st.committed.length() - (st.shown.length() - st.markHi)
      val at = if (st.markLo <= finish and st.shown.slice(0, st.markLo) == st.committed.slice(0, st.markLo)
        and st.shown.slice(st.markHi, st.shown.length()) == st.committed.slice(finish, st.committed.length()))
        st.markLo
      else 0.to(lesser(st.committed.length(), st.shown.length())).fold(0, (n, k) =>
        if (k > n and st.shown.slice(0, k) == st.committed.slice(0, k)) k else n)
      restored(st).with("anchor", at).with("head", at)
        .with("baseAnchor", at).with("baseHead", at).with("refused", false)
    })
  }

  action undoEdit = all {
    st.bound, not(st.revoked), st.focusKey == 1, not(st.pinned), st.markLo < 0,
    st.undoStack.length() > 0,
    transition("undoEdit", none, {
      val e = st.undoStack[st.undoStack.length() - 1]
      st.with("committed", e.before).with("shown", e.before)
        .with("anchor", e.beforeAnchor).with("head", e.beforeHead)
        .with("baseAnchor", e.beforeAnchor).with("baseHead", e.beforeHead)
        .with("undoStack", st.undoStack.slice(0, st.undoStack.length() - 1))
        .with("redoStack", st.redoStack.append(e)).with("refused", false)
    })
  }
  action redoEdit = all {
    st.bound, not(st.revoked), st.focusKey == 1, not(st.pinned), st.markLo < 0,
    st.redoStack.length() > 0,
    transition("redoEdit", none, {
      val e = st.redoStack[st.redoStack.length() - 1]
      st.with("committed", e.after).with("shown", e.after)
        .with("anchor", e.afterAnchor).with("head", e.afterHead)
        .with("baseAnchor", e.afterAnchor).with("baseHead", e.afterHead)
        .with("redoStack", st.redoStack.slice(0, st.redoStack.length() - 1))
        .with("undoStack", st.undoStack.append(e)).with("refused", false)
    })
  }

  action handoff = all {
    st.focusKey == 1,
    transition("handoff", none, revoke(st.with("focusKey", 2).with("refused", false)))
  }
  action returnFocus = all {
    st.focusKey == 2, not(st.closed),
    transition("returnFocus", none, st.with("focusKey", 1).with("refused", false))
  }
  action rebind = all {
    st.focusKey == 1, not(st.bound), not(st.closed),
    transition("rebind", none,
      st.with("bound", true).with("revoked", false)
        .with("publication", st.publication + 1).with("refused", false))
  }
  action closeCode = all {
    not(st.closed),
    transition("closeCode", none, {
      val s = st.with("refused", false)
      val result = if (s.pinned) s else hostCommit(s)
      if (result.refused) result
      else revoke(result.with("closed", true).with("focusKey", if (st.focusKey == 1) 0 else st.focusKey))
    })
  }
  action setBudget(budget: int): bool =
    transition("setBudget", none.with("budget", budget), st.with("budget", budget).with("refused", false))
  action toggleLock =
    transition("toggleLock", none, st.with("locked", not(st.locked)).with("refused", false))

  action step = {
    nondet payload = 1.to(5).oneOf()
    nondet loc = (-1).to(8).oneOf()
    nondet len = 0.to(3).oneOf()
    nondet relLoc = (-1).to(3).oneOf()
    nondet relLen = 0.to(2).oneOf()
    nondet budget = Set(0, 132, 270, 33554432).oneOf()
    nondet rowStart = 0.to(16).oneOf()
    nondet rowWidth = 0.to(12).oneOf()
    any {
      showRow(rowStart, rowStart + rowWidth),
      beginScope, endScope,
      markText(payload, loc, len, relLoc, relLen),
      markText(payload, -1, 0, -1, 0),
      insertText(payload, loc, len),
      insertText(payload, -1, 0),
      controlText(6), controlText(7), digitFocus,
      unmarkText, cancelText, undoEdit, redoEdit, pressText, undoMarked, windowLost, windowBack,
      handoff, returnFocus, rebind, closeCode, toggleLock, setBudget(budget)
    }
  }

  val safe =
    not(lost) and
    (st.markLo >= 0 or st.shown == st.committed) and
    (st.markLo < 0 or st.bound) and
    (not(st.revoked and st.bound) or st.pinned) and
    st.anchor >= 0 and st.anchor <= st.shown.length() and
    st.head >= 0 and st.head <= st.shown.length() and
    (not(shownSpan.ok) or (st.markLo >= 0 and shownSpan.lo >= 0 and shownSpan.lo < shownSpan.hi
      and st.rowFrom + shownSpan.hi <= st.rowTo))

  run japaneseTest = init.then(beginScope)
    .then(markText(1, -1, 0, 1, 1))
    .expect(st.shown == [65, 128512, 12363, 12394, 90] and st.anchor == 3 and st.head == 4
      and st.markLo == 2 and st.markHi == 4 and st.committed == seed)
    .then(markText(2, -1, 0, -1, 0))
    .then(insertText(3, -1, 0))
    .expect(st.committed == [65, 128512, 28450, 23383, 90] and st.anchor == 4
      and st.undoStack.length() == 1)
    .then(endScope).then(undoEdit)
    .expect(st.committed == seed and st.anchor == 4 and st.head == 2)
    .then(redoEdit)
    .expect(st.anchor == 4 and st.head == 4)

  run cancelTest = init.then(beginScope).then(insertText(3, -1, 0)).then(endScope)
    .then(undoEdit).then(beginScope).then(markText(1, -1, 0, -1, 0))
    .then(cancelText).then(cancelText).then(unmarkText).then(endScope)
    .expect(st.shown == seed and st.anchor == 4 and st.head == 2
      and st.redoStack.length() == 1 and st.undoStack.length() == 0)

  run replaceTest = init.then(beginScope).then(markText(1, -1, 0, -1, 0))
    .then(markText(1, -1, 0, -1, 0)).then(markText(5, 0, 1, -1, 0)).then(unmarkText)
    .expect(st.markLo == -1 and st.undoStack.length() == 1)
    .then(markText(4, -1, 0, -1, 0))

  run emptyMarkTest = init.then(beginScope).then(markText(4, -1, 0, -1, 0))
    .expect(st.committed == [65, 128512, 90] and st.undoStack.length() == 1)

  run invalidTest = init.then(beginScope)
    .then(insertText(3, 2, 0)).expect(st.refused and st.shown == seed)
    .then(markText(1, 0, 2, -1, 0)).then(insertText(3, -1, 1)).then(insertText(3, 6, 1))
    .then(insertText(3, 7, 0)).then(markText(5, -1, 0, 1, 0)).then(markText(1, -1, 0, -1, 1))
    .expect(st.refused and st.shown == seed and st.effects == 0)

  pure val kana = [65, 128512, 12363, 12394, 90]

  run pressTest = init.then(beginScope).then(markText(1, -1, 0, -1, 0)).then(endScope)
    .then(pressText).expect(safe and st.committed == kana and st.undoStack.length() == 1)
    .then(undoEdit).expect(st.committed == seed)

  run refusedPressTest = init.then(beginScope).then(markText(1, -1, 0, -1, 0)).then(endScope)
    .then(setBudget(0)).then(pressText).expect(safe and st.refused and st.shown == kana)
    .then(setBudget(33554432)).then(toggleLock).then(pressText)
    .expect(safe and st.refused and st.shown == kana)
    .then(toggleLock).then(pressText).expect(st.committed == kana)

  // The clause か is selected inside the mark. Neither kana is replaced.
  run staleReturnTest = init.then(beginScope).then(markText(1, -1, 0, 0, 1)).then(endScope)
    .then(windowLost).then(windowBack).then(beginScope).then(controlText(6))
    .expect(safe and st.committed == [65, 128512, 12363, 12394, 10, 90] and st.markLo == -1
      and st.anchor == 5 and st.head == 5 and st.undoStack.length() == 2)
    .then(endScope).then(undoEdit).expect(st.committed == kana)
    .then(undoEdit).expect(st.committed == seed)

  run staleControlTest = init.then(beginScope).then(markText(1, -1, 0, 0, 1)).then(controlText(7))
    .expect(safe and st.committed == kana and st.markLo == -1 and st.anchor == 4 and st.head == 4
      and st.undoStack.length() == 1)

  run refusedReturnTest = init.then(beginScope).then(markText(1, -1, 0, -1, 0))
    .then(setBudget(0)).then(controlText(6))
    .expect(safe and st.refused and st.shown == kana and st.markLo == 2 and st.committed == seed)
    .then(setBudget(33554432)).then(controlText(6))
    .expect(st.committed == [65, 128512, 12363, 12394, 10, 90])

  run digitFocusTest = init.then(beginScope).then(markText(1, -1, 0, -1, 0)).then(endScope)
    .then(digitFocus).expect(safe and st.focusKey == 2 and not(st.bound) and st.committed == kana
      and st.undoStack.length() == 1)

  run refusedDigitTest = init.then(beginScope).then(markText(1, -1, 0, -1, 0)).then(endScope)
    .then(setBudget(0)).then(digitFocus)
    .expect(safe and st.refused and st.focusKey == 1 and st.bound and st.shown == kana)
    .then(setBudget(33554432)).then(digitFocus).expect(st.focusKey == 2 and st.committed == kana)

  run keyRoundTripTest = init.then(beginScope).then(markText(1, -1, 0, -1, 0)).then(endScope)
    .then(windowLost).expect(safe and st.markLo == 2 and st.committed == seed)
    .then(windowBack).expect(safe and st.shown == kana)
    .then(pressText).expect(st.committed == kana and st.undoStack.length() == 1)

  run undoMarkedTest = init.then(beginScope).then(markText(1, -1, 0, -1, 0)).then(endScope)
    .then(undoMarked).expect(st.shown == seed and st.anchor == 2 and st.head == 2
      and st.undoStack.length() == 0 and st.redoStack.length() == 0)

  run refusedHandoffTest = init.then(beginScope).then(markText(1, -1, 0, -1, 0))
    .then(setBudget(0)).then(handoff).then(endScope)
    .expect(safe and st.refused and st.focusKey == 1 and st.bound and not(st.revoked))
    .then(handoff).expect(safe and st.focusKey == 1 and st.bound and st.refused)
    .then(closeCode).expect(st.refused and not(st.closed) and st.bound)
    .then(setBudget(33554432)).then(handoff).expect(st.committed == kana and not(st.bound))

  run handoffTest = init.then(beginScope).then(endScope)
    .then(beginScope).then(markText(1, -1, 0, -1, 0)).then(endScope)
    .then(handoff)
    .expect(not(st.bound) and st.shown == kana)
    .then(insertText(3, -1, 0)).then(returnFocus).then(rebind)
    .then(insertText(3, -1, 0))
    .expect(st.refused and st.committed == kana)
    .then(beginScope).then(insertText(3, -1, 0))
    .expect(not(st.refused) and st.publication == 2)
    .then(endScope).then(handoff).then(returnFocus).then(rebind)
    .expect(st.publication == 3)

  run abaTest = init.then(beginScope).then(markText(1, -1, 0, -1, 0))
    .then(handoff).then(returnFocus)
    .then(insertText(3, -1, 0))
    .expect(st.refused and st.bound and st.pinned and st.markLo >= 0)
    .then(endScope)
    .expect(not(st.bound) and st.shown == kana)
    .then(rebind).then(beginScope).then(insertText(3, -1, 0))
    .expect(st.publication == 2 and st.undoStack.length() == 2)

  run busyCloseTest = init.then(beginScope).then(markText(1, -1, 0, -1, 0))
    .then(closeCode).then(insertText(3, -1, 0))
    .expect(st.refused and st.bound)
    .then(endScope)
    .expect(not(st.bound) and st.shown == kana)
    .then(insertText(3, -1, 0))

  run lockedTest = init.then(beginScope).then(markText(1, -1, 0, -1, 0))
    .then(toggleLock).then(unmarkText)
    .expect(st.refused and st.shown == seed and st.undoStack.length() == 0)
    .then(unmarkText).then(toggleLock).then(insertText(5, -1, 0))

  // Capture, lock and close on their own: no later request can reveal a wrong one.
  run scopeCaptureTest = init.then(beginScope)
    .expect(st.captured == 1 and st.pinned and not(st.refused))
    .then(endScope)

  run lockOnlyTest = init.then(toggleLock).expect(st.locked)
    .then(toggleLock).expect(not(st.locked))

  run closeAfterHandoffTest = init.then(handoff).expect(not(st.bound) and not(st.closed))
    .then(closeCode).expect(st.closed and st.focusKey == 2)

  // Settlement under the undo budget: a refusal keeps the preview until retry or cancellation.
  run budgetRetryTest = init.then(beginScope).then(markText(1, -1, 0, -1, 0))
    .then(setBudget(0)).then(unmarkText)
    .expect(st.refused and st.markLo == 2 and st.committed == seed and st.undoStack.length() == 0
      and st.effects == 1)
    .then(insertText(3, -1, 0)).expect(st.refused and st.markLo == 2 and st.effects == 1)
    .then(setBudget(33554432)).then(unmarkText)
    .expect(not(st.refused) and st.markLo == -1 and st.undoStack.length() == 1 and st.effects == 2)

  run budgetCancelTest = init.then(beginScope).then(markText(1, -1, 0, -1, 0))
    .then(setBudget(0)).then(unmarkText).expect(st.refused)
    .then(setBudget(33554432)).then(cancelText)
    .expect(st.shown == seed and st.markLo == -1 and st.undoStack.length() == 0 and st.effects == 2)

  // The second entry costs 134 bytes: it stays and the first, older one is evicted.
  run budgetEvictTest = init.then(beginScope).then(insertText(3, -1, 0))
    .then(markText(1, -1, 0, -1, 0)).then(setBudget(134)).then(unmarkText)
    .expect(not(st.refused) and st.undoStack.length() == 1
      and st.undoStack[0].before == [65, 128512, 28450, 23383, 90])

  run previewBudgetTest = init.then(beginScope).then(insertText(3, -1, 0))
    .then(setBudget(137)).then(markText(1, -1, 0, -1, 0))
    .expect(st.undoStack.length() == 1 and st.previewUndo.length() == 0 and st.markLo >= 0)
    .then(cancelText).expect(st.undoStack.length() == 1 and st.markLo == -1)

  // Marking the text that is already there settles without an entry, at any budget.
  run budgetEqualTest = init.then(beginScope).then(markText(5, 1, 4, 0, 4))
    .then(setBudget(0)).then(unmarkText)
    .expect(not(st.refused) and st.committed == seed and st.undoStack.length() == 0 and st.effects == 2
      and st.anchor == 4 and st.head == 4)

  // The first mark below replaces e plus the accent, document bytes 5 to 11.
  run rowContactTest = init.then(beginScope).then(markText(1, -1, 0, -1, 0))
    .expect(shownSpan == { ok: true, lo: 5, hi: 9 })
    .then(showRow(0, 5)).expect(not(shownSpan.ok))
    .then(showRow(11, 12)).expect(not(shownSpan.ok))
    .then(showRow(5, 5)).expect(not(shownSpan.ok))
    .then(showRow(5, 6)).expect(shownSpan == { ok: true, lo: 0, hi: 1 })
    .then(showRow(10, 12)).expect(shownSpan == { ok: true, lo: 0, hi: 1 })

  run rowPartialTest = init.then(beginScope).then(markText(1, -1, 0, -1, 0))
    .then(showRow(0, 8)).expect(shownSpan == { ok: true, lo: 5, hi: 8 })
    .then(showRow(8, 20)).expect(shownSpan == { ok: true, lo: 0, hi: 3 })
    .then(showRow(0, 12)).expect(shownSpan == { ok: true, lo: 5, hi: 11 })

  // A replacement outside the old mark moves the whole span.
  run rowReplaceTest = init.then(beginScope).then(markText(1, -1, 0, -1, 0))
    .then(showRow(0, 24))
    .then(markText(1, 0, 1, -1, 0))
    .expect(shownSpan == { ok: true, lo: 0, hi: 6 })
    .then(showRow(6, 24)).expect(not(shownSpan.ok))

  run rowScrollTest = init.then(beginScope).then(markText(1, -1, 0, -1, 0))
    .then(showRow(7, 12)).expect(shownSpan == { ok: true, lo: 0, hi: 4 })

  run rowSettleTest = init.then(beginScope).then(markText(1, -1, 0, -1, 0))
    .then(showRow(2, 20)).expect(shownSpan == { ok: true, lo: 3, hi: 9 })
    .then(insertText(3, -1, 0)).expect(not(shownSpan.ok))
    .then(markText(1, -1, 0, -1, 0)).expect(shownSpan.ok)
    .then(cancelText).expect(not(shownSpan.ok))
    .then(markText(1, -1, 0, -1, 0)).then(unmarkText).expect(not(shownSpan.ok))
}
