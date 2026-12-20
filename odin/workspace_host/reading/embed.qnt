module embed {
  var op: str
  var button: int
  var held: int
  var selected: int
  action init = all { op' = "init", button' = 0, held' = 0, selected' = 0 }
  action press(d: int): bool = all {
    held == 0, op' = "press", button' = d, held' = d, selected' = selected
  }
  action release(d: int): bool = all {
    op' = "release", button' = d, held' = 0,
    selected' = if (held == d and selected + d >= 0 and selected + d < 2) selected + d else selected
  }
  action hide = all { op' = "hide", button' = 0, held' = 0, selected' = selected }
  action step = any { press(1), press(-1), release(0), release(-1), release(1), hide }
  val safe = selected >= 0 and selected < 2 and held >= -1 and held <= 1
  run embedRangeTest = init.then(press(-1)).then(release(-1)).expect(selected == 0)
    .then(press(1)).then(release(1)).then(press(1)).then(release(1)).expect(selected == 1)
    .then(hide).then(press(-1)).then(release(-1)).expect(selected == 0)
  run embedCancelTest = init.then(press(1)).then(hide).then(release(1))
    .then(press(1)).then(release(-1)).then(press(1)).then(release(0)).expect(selected == 0)
}
