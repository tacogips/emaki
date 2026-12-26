// Key routing, read-only gating, checked formatting and Hop label lifetime of
// the shared code editor. Documents are ASCII code lists and the selection is
// always a cursor. Vim is covered by the package tests.
module code_editor {
  type Entry = { before: List[int], beforeHead: int, after: List[int], afterHead: int }
  type State = {
    doc: List[int], head: int, lang: int, readOnly: bool, note: bool,
    focused: bool, composing: bool, hop: bool, badges: int,
    handled: bool, changed: bool, submitted: bool,
    undoStack: List[Entry], redoStack: List[Entry]
  }
  type Input = { kind: int, key: int, label: int }

  var actionName: str
  var input: Input
  var st: State

  // ab cd ef
  pure val seed: List[int] = [97, 98, 32, 99, 100, 32, 101, 102]
  pure val jsonValid: List[int] = [91, 49, 93]
  pure val jsonBroken: List[int] = [91, 49, 44, 93]
  pure val jsonPretty: List[int] = [91, 10, 32, 32, 49, 10, 93, 10]
  pure val none: Input = { kind: 0, key: 0, label: 0 }

  // Keys: 1 printable x, 2 Backspace, 3 Enter, 4 Escape, 5 Cmd-Z, 6 Cmd-Shift-Z,
  // 7 Cmd-J, 8 Cmd-Enter, 9 Cmd-Shift-F, 10 Right
  pure def chorded(key: int): bool = key >= 5 and key <= 9

  pure def loaded(kind: int): State = {
    val doc = if (kind == 1) seed else if (kind == 2) jsonValid else jsonBroken
    { doc: doc, head: if (kind == 1) 0 else doc.length(), lang: if (kind == 1) 0 else 1,
      readOnly: false, note: false, focused: true, composing: false, hop: false,
      badges: 0, handled: false, changed: false, submitted: false,
      undoStack: [], redoStack: [] }
  }

  pure def quiet(s: State): State =
    s.with("handled", false).with("changed", false).with("submitted", false)

  pure def taken(s: State): State = s.with("handled", true)

  pure def edited(s: State, doc: List[int], cursor: int): State = {
    val entry: Entry = { before: s.doc, beforeHead: s.head, after: doc, afterHead: cursor }
    s.with("doc", doc).with("head", cursor).with("changed", true).with("note", false)
      .with("undoStack", s.undoStack.append(entry)).with("redoStack", [])
  }

  pure def inserted(s: State, code: int): State =
    if (s.readOnly) s
    else edited(s, s.doc.slice(0, s.head).append(code).concat(s.doc.slice(s.head, s.doc.length())), s.head + 1)

  pure def erased(s: State): State =
    if (s.readOnly or s.head == 0) s
    else edited(s, s.doc.slice(0, s.head - 1).concat(s.doc.slice(s.head, s.doc.length())), s.head - 1)

  pure def undone(s: State): State =
    if (s.readOnly or s.undoStack.length() == 0) s
    else {
      val e = s.undoStack[s.undoStack.length() - 1]
      s.with("doc", e.before).with("head", e.beforeHead).with("changed", true).with("note", false)
        .with("undoStack", s.undoStack.slice(0, s.undoStack.length() - 1))
        .with("redoStack", s.redoStack.append(e))
    }

  pure def redone(s: State): State =
    if (s.readOnly or s.redoStack.length() == 0) s
    else {
      val e = s.redoStack[s.redoStack.length() - 1]
      s.with("doc", e.after).with("head", e.afterHead).with("changed", true).with("note", false)
        .with("redoStack", s.redoStack.slice(0, s.redoStack.length() - 1))
        .with("undoStack", s.undoStack.append(e))
    }

  // Whitespace never splits a token here, so only the other codes decide.
  pure def tokens(doc: List[int]): List[int] =
    doc.foldl([], (kept, c) => if (c == 10 or c == 32) kept else kept.append(c))

  pure def formatted(s: State): State =
    if (s.readOnly) s
    else if (tokens(s.doc) != jsonValid) s.with("note", true)
    else if (s.doc == jsonPretty) s.with("note", false)
    else edited(s, jsonPretty, jsonPretty.length())

  pure def shown(s: State): State = s.with("badges", if (s.hop) 2 else 0)

  pure def pressed(before: State, key: int): State = {
    // A chord rolls a composition back before it runs.
    val s = if (chorded(key)) before.with("composing", false) else before
    if (s.hop)
      if (key == 4) taken(s.with("hop", false)) else s
    else if (key == 8) taken(s).with("submitted", true)
    else if (key == 7) taken(s.with("hop", true))
    else if (s.composing) s
    else if (key == 1 or key == 4) s
    else if (key == 2) taken(erased(s))
    else if (key == 3) if (s.readOnly) s else taken(inserted(s, 10))
    else if (key == 5) taken(undone(s))
    else if (key == 6) taken(redone(s))
    else if (key == 9) taken(formatted(s))
    else taken(s.with("head", if (s.head < s.doc.length()) s.head + 1 else s.head))
  }

  pure def committed(s: State): State =
    if (s.composing) s
    else if (s.hop) taken(s.with("hop", false))
    else taken(inserted(s, 120))

  action transition(name: str, req: Input, nextState: State): bool = all {
    actionName' = name, input' = req, st' = shown(nextState)
  }

  action init = transition("init", none.with("kind", 1), loaded(1))

  action load(kind: int): bool = transition("load", none.with("kind", kind), loaded(kind))

  action press(key: int): bool = all {
    st.focused,
    key != 7 or st.hop or (st.lang == 0 and st.doc == seed and st.head == 0),
    key != 9 or st.hop or st.lang == 1,
    transition("press", none.with("key", key), pressed(quiet(st), key))
  }

  action commit = all {
    st.focused,
    transition("commit", none, committed(quiet(st)))
  }

  // Label a jumps to byte 3 and label s to byte 6.
  action pickLabel(label: int): bool = all {
    st.focused, st.hop,
    transition("pickLabel", none.with("label", label),
      taken(quiet(st)).with("hop", false).with("head", if (label == 0) 3 else 6))
  }

  // An edit that bypasses dispatch makes a live session stale.
  action externalEdit = all {
    not(st.composing),
    transition("externalEdit", none, {
      val s = inserted(quiet(st), 120)
      if (st.readOnly) s.with("changed", false) else s.with("changed", false).with("hop", false)
    })
  }

  action toggleReadOnly = all {
    not(st.composing),
    transition("toggleReadOnly", none, quiet(st).with("readOnly", not(st.readOnly)))
  }

  action blur = all {
    st.focused,
    transition("blur", none,
      quiet(st).with("focused", false).with("composing", false).with("hop", false))
  }

  action focus = all {
    not(st.focused),
    transition("focus", none, quiet(st).with("focused", true))
  }

  action compose = all {
    st.focused, not(st.readOnly), not(st.composing),
    transition("compose", none, quiet(st).with("composing", true).with("hop", false))
  }

  action cancelCompose = all {
    st.composing,
    transition("cancelCompose", none, quiet(st).with("composing", false))
  }

  action step = {
    nondet kind = 1.to(3).oneOf()
    nondet key = 1.to(10).oneOf()
    nondet label = 0.to(1).oneOf()
    any {
      load(kind), press(key), press(7), commit, pickLabel(label), externalEdit,
      toggleReadOnly, blur, focus, compose, cancelCompose
    }
  }

  val safe =
    (st.badges == 0 or (st.hop and st.focused and not(st.composing))) and
    (not(st.hop) or (st.doc == seed and st.head == 0 and st.badges == 2)) and
    st.head >= 0 and st.head <= st.doc.length() and
    (not(st.readOnly) or not(st.changed))

  run printableDeferNoDoubleInsertTest = init.then(press(1))
    .expect(st.doc == seed and not(st.handled))
    .then(commit)
    .expect(st.doc == [120, 97, 98, 32, 99, 100, 32, 101, 102] and st.head == 1)
    .then(compose).then(press(1)).then(press(4)).then(press(2)).then(press(3)).then(commit)
    .expect(st.composing and not(st.handled) and st.head == 1)
    .then(cancelCompose).then(press(2))
    .expect(st.doc == seed and st.handled)

  run readOnlyBlocksEditTest = init.then(commit).then(toggleReadOnly)
    .then(press(2)).then(press(5)).then(press(3)).then(commit).then(externalEdit)
    .expect(st.doc == [120, 97, 98, 32, 99, 100, 32, 101, 102] and st.head == 1)
    .then(load(2)).then(toggleReadOnly).then(press(9))
    .expect(st.doc == jsonValid and st.handled and not(st.changed))

  run formatDiagnosticPreservesTextTest = init.then(load(3)).then(press(9))
    .expect(st.note and st.doc == jsonBroken and not(st.changed))
    .then(commit)
    .expect(not(st.note))
    .then(load(2)).then(press(9))
    .expect(st.doc == jsonPretty and st.changed)
    .then(press(9))
    .expect(not(st.changed))
    .then(press(5))
    .expect(st.doc == jsonValid and st.head == 3)
    .then(press(6))
    .expect(st.doc == jsonPretty)

  // Two undo entries with different heads, then a new edit that has to drop the redo entry.
  run historyOrderAndRedoClearTest = init.then(commit).then(commit)
    .expect(st.undoStack.length() == 2 and st.undoStack[0].beforeHead == 0 and st.undoStack[1].beforeHead == 1)
    .then(press(5))
    .expect(st.undoStack.length() == 1 and st.redoStack.length() == 1 and st.head == 1)
    .then(commit)
    .expect(st.undoStack.length() == 2 and st.redoStack.length() == 0)

  run hopLifecycleAndStaleClearTest = init.then(press(7))
    .expect(st.hop and st.badges == 2)
    .then(press(10))
    .expect(st.hop and not(st.handled) and st.head == 0)
    .then(press(4))
    .expect(not(st.hop) and st.badges == 0)
    .then(press(7)).then(pickLabel(1))
    .expect(not(st.hop) and st.head == 6)
    .then(load(1)).then(press(7)).then(externalEdit)
    .expect(not(st.hop) and st.badges == 0)
    .then(load(1)).then(press(7)).then(blur)
    .expect(st.badges == 0)
    .then(focus).then(press(7)).then(compose)
    .expect(not(st.hop))
    .then(press(8))
    .expect(st.submitted and not(st.composing))
    .then(press(7)).then(commit)
    .expect(not(st.hop) and st.doc == seed)
}
