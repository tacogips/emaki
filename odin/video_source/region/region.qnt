// Independent two-slot region ownership model. Observations are inputs; the
// transition derives binding and cleanup rather than accepting an outcome.
module region {
  type Slot = { phase: int, gen: int, stamp: int }
  type State = { a: Slot, b: Slot, imports: int, retired: int, binds: int,
                 commands: int, current: int, published: int }
  var s: State
  var op: str
  var index: int
  var ok: bool
  var encoded: bool
  var cleanup: bool

  pure def empty(g: int): Slot = { phase: 0, gen: g, stamp: 0 }
  pure def initial: State = { a: empty(0), b: empty(0), imports: 0, retired: 0,
    binds: 0, commands: 0, current: 1, published: 0 }
  pure def slot(x: State, i: int): Slot = if (i == 0) x.a else x.b
  pure def replaceSlot(x: State, i: int, t: Slot): State =
    if (i == 0) {...x, a: t} else {...x, b: t}
  pure def num(b: bool): int = if (b) 1 else 0
  action record(name: str, i: int, o: bool, e: bool, c: bool, x: State): bool = all {
    s' = x, op' = name, index' = i, ok' = o, encoded' = e, cleanup' = c
  }
  action init = record("init", 0, false, false, false, initial)
  action draw(i: int, o: bool, e: bool, c: bool): bool = {
    val t = slot(s, i)
    val bind = o and e
    val retire = not(bind) and c
    val nextSlot = if (bind) { phase: 2, gen: t.gen + 1, stamp: s.current }
      else if (retire) empty(t.gen + 1)
      else { phase: 1, gen: t.gen + 1, stamp: s.current }
    val updated = replaceSlot(s, i, nextSlot)
    all { t.phase == 0,
      record("draw", i, o, e, c, {...updated, imports: s.imports + 1,
        retired: s.retired + num(retire), binds: s.binds + num(bind),
        commands: s.commands + num(bind)}) }
  }
  action cancel(i: int, c: bool): bool = {
    val t = slot(s, i)
    val updated = if (c) replaceSlot(s, i, empty(t.gen)) else s
    all { t.phase > 0,
      record("cancel", i, false, false, c, {...updated,
        retired: s.retired + num(c), commands: s.commands - num(c and t.phase == 2)}) }
  }
  action finish(i: int, success: bool): bool = {
    val t = slot(s, i)
    val updated = replaceSlot(s, i, empty(t.gen))
    all { t.phase == 2,
      record("finish", i, success, false, false, {...updated,
        retired: s.retired + 1, commands: s.commands - 1,
        published: s.published + num(success and t.stamp == s.current)}) }
  }
  // A pending poll leaves the ticket, command debt and publication untouched.
  action pending(i: int): bool = all {
    slot(s, i).phase == 2,
    record("pending", i, false, false, false, s)
  }
  action seek = record("seek", 0, false, false, false, {...s, current: s.current + 1})
  action step = any {
    draw(0, true, true, false), draw(1, true, true, false),
    draw(0, true, false, true), draw(1, true, false, false),
    draw(0, false, false, true), draw(1, false, false, false),
    cancel(0, true), cancel(1, true), cancel(0, false), cancel(1, false),
    finish(0, true), finish(1, true), finish(0, false), finish(1, false),
    pending(0), pending(1), seek
  }
  pure def live(t: Slot): int = num(t.phase != 0)
  pure def bound(t: Slot): int = num(t.phase == 2)
  pure def legal(t: Slot): bool = and {
    t.phase >= 0, t.phase <= 2, t.gen >= 0,
    (t.phase == 0) == (t.stamp == 0)
  }
  val safe = and {
    legal(s.a), legal(s.b), s.imports - s.retired == live(s.a) + live(s.b),
    s.commands == bound(s.a) + bound(s.b), s.commands >= 0,
    s.published <= s.retired, s.binds >= s.commands
  }
  run skipRetryTest = init.expect(safe)
    .then(draw(0, true, false, false)).expect(safe and s.a.phase == 1 and s.commands == 0)
    .then(cancel(0, false)).expect(safe and s.a.phase == 1 and s.retired == 0)
    .then(cancel(0, true)).expect(safe and s.a.phase == 0 and s.retired == 1)
    .then(draw(0, true, true, false)).expect(safe and s.a.phase == 2 and s.a.gen == 2)
    .then(finish(0, true)).expect(safe and s.a.phase == 0 and s.published == 1)
  run sharedSkipTest = init.expect(safe)
    .then(draw(0, true, true, false)).expect(safe and s.a.phase == 2 and s.commands == 1)
    .then(draw(1, true, false, true)).expect(safe and s.a.phase == 2 and s.b.phase == 0 and s.commands == 1)
    .then(pending(0)).expect(safe and s.a.phase == 2 and s.commands == 1 and s.retired == 1)
    .then(seek).expect(safe and s.a.phase == 2)
    .then(finish(0, true)).expect(safe and s.commands == 0 and s.published == 0)
}
