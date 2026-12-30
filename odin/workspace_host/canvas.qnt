// Two canvas panes of one workspace and a third pane without a canvas.
// `held` is the pane that got the last Down and has not seen its Up. A cancelled
// gesture has route "none" while `held` still names its pane, so the rest of the
// press reaches nobody. `undo` counts committed edits, `redo` undone ones.
module canvas {
  type Pane = { undo: int, redo: int, route: str, space: bool }
  var panes: str -> Pane
  var focus: str
  var held: str
  var op: str
  var arg: str
  var actor: str
  var changed: Set[str]

  pure val PANES = Set("draw", "diagram")
  pure val IDLE = { undo: 0, redo: 0, route: "none", space: false }
  pure def dropGesture(p: Pane): Pane =
    if (p.route == "canvas" or p.route == "pan") p.with("route", "none") else p
  pure def undone(p: Pane): Pane =
    if (p.undo > 0) p.with("undo", p.undo - 1).with("redo", p.redo + 1) else p
  pure def redone(p: Pane): Pane =
    if (p.redo > 0) p.with("undo", p.undo + 1).with("redo", p.redo - 1) else p
  pure def added(p: Pane): Pane = p.with("undo", p.undo + 1).with("redo", 0)
  pure def edits(a: Pane, b: Pane): bool = a.undo != b.undo or a.redo != b.redo

  action init = all {
    panes' = PANES.mapBy(_ => IDLE), focus' = "draw", held' = "none",
    op' = "init", arg' = "", actor' = "none", changed' = Set(),
  }
  action publish(name: str, a: str, who: str, result: str -> Pane): bool = all {
    op' = name, arg' = a, actor' = who, panes' = result,
    changed' = PANES.filter(p => edits(panes.get(p), result.get(p))),
  }
  // Blur ends the gesture and Space of the pane that loses the focus.
  action focusOn(p: str): bool = all {
    p != focus,
    focus' = p, held' = held,
    publish("focus", p, "none", PANES.mapBy(q =>
      if (q == p) panes.get(q) else panes.get(q).with("route", "none").with("space", false))),
  }
  action down = all {
    PANES.contains(focus), held == "none", panes.get(focus).undo < 3,
    focus' = focus, held' = focus,
    publish("down", focus, focus, panes.setBy(focus, p => p.with("route", if (p.space) "pan" else "canvas"))),
  }
  // A press on the Undo tool. It acts on release, over the same tool.
  action press = all {
    PANES.contains(focus), held == "none",
    focus' = focus, held' = focus,
    publish("press", focus, focus, panes.setBy(focus, p => p.with("route", "button"))),
  }
  action move = all {
    held != "none", focus' = focus, held' = held, publish("move", held, held, panes),
  }
  action up(over: bool): bool = all {
    held != "none",
    focus' = focus, held' = "none",
    publish("up", if (over) "same" else "away", held, panes.setBy(held, p =>
      val rest = p.with("route", "none")
      if (p.route == "canvas") added(rest)
      else if (p.route == "button" and over) undone(rest)
      else rest)),
  }
  action key(name: str): bool = all {
    focus' = focus, held' = held,
    publish("key", name, focus, if (not(PANES.contains(focus))) panes else panes.setBy(focus, p =>
      if (name == "undo") undone(dropGesture(p))
      else if (name == "redo") redone(dropGesture(p))
      else if (name == "space") p.with("space", true)
      else p.with("route", "none").with("space", false))),
  }
  // The release of Space belongs to the pane that armed it.
  action spaceUp = all {
    focus' = focus, held' = held,
    publish("spaceUp", "", "none", panes.keys().mapBy(q => panes.get(q).with("space", false))),
  }
  action step = any {
    nondet p = oneOf(Set("draw", "diagram", "other"))
    focusOn(p),
    down, press, move, up(true), up(false),
    key("undo"), key("redo"), key("space"), key("escape"), spaceUp,
  }

  val owned = PANES.forall(p => panes.get(p).route != "none" implies (held == p and focus == p))
  val armed = PANES.forall(p => panes.get(p).space implies focus == p)
  val isolated = changed.subseteq(Set(actor))
  val counted = PANES.forall(p => panes.get(p).undo >= 0 and panes.get(p).redo >= 0)
  val safe = owned and armed and isolated and counted

  run blurTest = init.then(down).then(move).then(focusOn("diagram")).then(up(true))
    .expect(panes.get("draw").undo == 0 and panes.get("diagram").undo == 0 and held == "none")
  run isolationTest = init.then(down).then(up(true)).then(focusOn("diagram")).then(key("undo"))
    .expect(panes.get("draw").undo == 1 and panes.get("diagram").redo == 0)
    .then(down).then(up(true)).then(key("undo"))
    .expect(panes.get("draw").undo == 1 and panes.get("diagram").redo == 1)
  run undoInDragTest = init.then(down).then(up(true)).then(down).then(move).then(key("undo"))
    .expect(panes.get("draw").undo == 0 and panes.get("draw").redo == 1 and panes.get("draw").route == "none")
    .then(move).then(up(true)).expect(panes.get("draw").undo == 0 and panes.get("draw").redo == 1)
  run toolTest = init.then(down).then(up(true)).then(press).then(up(false)).expect(panes.get("draw").undo == 1)
    .then(press).then(up(true)).expect(panes.get("draw").undo == 0 and panes.get("draw").redo == 1)
  run panTest = init.then(focusOn("diagram")).then(key("space")).then(down).then(spaceUp)
    .expect(panes.get("diagram").route == "pan").then(up(true)).expect(panes.get("diagram").undo == 0)
  // Undo and Redo end a drag and a pan even when there is nothing to undo or redo.
  run emptyUndoTest = init.then(focusOn("diagram")).then(down).then(move).then(key("undo"))
    .expect(panes.get("diagram") == IDLE).then(up(true)).expect(panes.get("diagram") == IDLE)
    .then(key("space")).then(down).then(key("redo"))
    .expect(panes.get("diagram") == IDLE.with("space", true)).then(up(true))
    .expect(panes.get("diagram") == IDLE.with("space", true))
  // Escape also ends a pressed tool, so its release does nothing.
  run escapeTest = init.then(focusOn("diagram")).then(down).then(up(true)).then(press).then(key("escape"))
    .expect(panes.get("diagram").route == "none").then(up(true)).expect(panes.get("diagram").undo == 1)
  run otherTest = init.then(down).then(up(true)).then(focusOn("other")).then(key("undo"))
    .expect(panes.get("draw").undo == 1)
}
