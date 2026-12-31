module follow {
  // place: the rectangle the view would report now. seen: the one last told, -1 for none.
  type State = { marked: bool, busy: bool, open: bool, place: int, seen: int, tells: int }
  var st: State
  var before: State
  var op: str
  var at: int
  pure val empty: State = { marked: false, busy: false, open: true, place: 0, seen: -1, tells: 0 }
  pure def presented(s: State): State =
    if (s.busy) s
    else if (not(s.marked)) { ...s, seen: -1 }
    else if (not(s.open) or s.seen == s.place) s
    else { ...s, seen: s.place, tells: s.tells + 1 }

  action update(name: str, n: int, sample: State): bool = all {
    op' = name, at' = n, before' = st, st' = sample,
  }
  action init = all { op' = "init", at' = 0, before' = empty, st' = empty }
  action mark = update("mark", 0, { ...st, marked: true })
  action unmark = update("unmark", 0, { ...st, marked: false })
  action enter = update("enter", 0, { ...st, busy: true })
  action leave = update("leave", 0, { ...st, busy: false })
  action close = update("close", 0, { ...st, open: false })
  action open = update("open", 0, { ...st, open: true })
  action move(n: int): bool = update("move", n, { ...st, place: n })
  action present = update("present", 0, presented(st))
  action step = any {
    mark, unmark, enter, leave, close, open, present,
    nondet n = Set(0, 1, 2).oneOf() move(n),
  }
  val told = st.tells != before.tells
  val safe = all {
    // One notification at most, only for a frame, a mark, an idle client and a new place.
    told implies all {
      op == "present", st.tells == before.tells + 1, before.marked, not(before.busy),
      before.open, before.seen != before.place,
    },
    // After a frame that could look, the input method knows the current place.
    (op == "present" and st.marked and not(st.busy) and st.open) implies st.seen == st.place,
    // Nothing is remembered from an ended composition.
    (op == "present" and not(st.marked) and not(st.busy)) implies st.seen == -1,
  }
  run scrollTest = init.then(mark).then(present).then(move(1)).then(present).then(present)
    .expect(st.tells == 2 and st.seen == 1 and safe)
  run callbackTest = init.then(mark).then(present).then(enter).then(move(2)).then(present)
    .expect(st.tells == 1).then(leave).then(present).expect(st.tells == 2 and st.seen == 2)
  run unansweredTest = init.then(mark).then(present).then(close).then(move(1)).then(present)
    .expect(st.tells == 1 and st.seen == 0).then(open).then(present).expect(st.tells == 2)
  run unmarkedTest = init.then(move(1)).then(present).then(move(2)).then(present)
    .expect(st.tells == 0 and st.seen == -1)
  run againTest = init.then(mark).then(present).then(unmark).then(present).then(mark).then(present)
    .expect(st.tells == 2 and safe)
  run backTest = init.then(mark).then(present).then(move(1)).then(move(0)).then(present)
    .expect(st.tells == 1)
}
