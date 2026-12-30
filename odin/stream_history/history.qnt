// The selection, the holds and the offset of the history (selection.odin and the
// placement of index.odin). Content is a list of tokens of one byte each: 1 is a
// letter and 2 a line feed. A line is one point high and the pane shows three.
// Holds: 0 none, 1 drag, 2 lasso, 3 hop. replay/ drives the real stream, index,
// state and copy with these traces.
module history {
  type Entry = { text: List[int], live: bool }
  type Pos = { e: int, b: int }
  type State = {
    entries: List[Entry], anchor: Pos, head: Pos, active: bool, follow: bool, held: int,
    cut: int, // the selected end of entry 0 while it lies inside the range, or -1
    top: Pos, // the start of the line at the top edge
    offset: int,
  }
  type Input = { e: int, b: int, token: int, delta: int, extend: bool }

  var op: str
  var inp: Input
  var st: State
  var pre: State
  // What the replay compares besides the state.
  var shown: { limit: int, copied: List[int] }

  pure val I: Input = { e: 0, b: 0, token: 0, delta: 0, extend: false }
  pure val P: Pos = { e: 0, b: 0 }
  pure val S: State = { entries: [], anchor: P, head: P, active: false, follow: true, held: 0, cut: -1, top: P, offset: 0 }
  pure val PANE: int = 3

  pure def count(text: List[int]): int = text.foldl(1, (n, t) => if (t == 2) n + 1 else n)
  pure def total(es: List[Entry]): int = es.foldl(0, (n, x) => n + count(x.text))
  pure def limit(es: List[Entry]): int = if (total(es) > PANE) total(es) - PANE else 0
  // The lines of entry e before byte b.
  pure def lineOf(text: List[int], b: int): int =
    text.indices().filter(i => i < b and text.nth(i) == 2).size()
  // The first byte of line n.
  pure def startOf(text: List[int], n: int): int =
    if (n == 0) 0 else
      text.indices().filter(i => text.nth(i) == 2 and lineOf(text, i) == n - 1).fold(0, (_, i) => i + 1)
  pure def above(es: List[Entry], e: int): int =
    es.indices().filter(i => i < e).fold(0, (n, i) => n + count(es.nth(i).text))
  pure def rowOf(es: List[Entry], p: Pos): int = above(es, p.e) + lineOf(es.nth(p.e).text, p.b)
  pure def lineAt(es: List[Entry], row: int): Pos = {
    val e = es.indices().filter(i => above(es, i) <= row).fold(0, (m, i) => if (i > m) i else m)
    { e: e, b: startOf(es.nth(e).text, row - above(es, e)) }
  }
  pure def atEnd(s: State): bool = s.offset >= limit(s.entries)

  // One prepare: a following view goes to the end, another keeps the top line.
  pure def place(s: State): State =
    if (s.entries == []) { ...s, offset: 0, top: P }
    else if (s.follow and s.held == 0) { ...s, offset: limit(s.entries), top: lineAt(s.entries, limit(s.entries)) }
    else {
      val kept = rowOf(s.entries, s.top)
      val off = if (kept > limit(s.entries)) limit(s.entries) else kept
      { ...s, offset: off, top: lineAt(s.entries, off) }
    }

  pure def less(a: Pos, b: Pos): bool = a.e < b.e or (a.e == b.e and a.b < b.b)
  pure def lo(s: State): Pos = if (less(s.head, s.anchor)) s.head else s.anchor
  pure def hi(s: State): Pos = if (less(s.head, s.anchor)) s.anchor else s.head

  // freeze: a live entry 0 inside [lo, hi) keeps its cut unless lo passed it.
  pure def frozen(s: State): State =
    if (s.entries == [] or not(lo(s).e == 0 and hi(s).e == 1)) { ...s, cut: -1 }
    else if (s.cut >= 0 and lo(s).b <= s.cut) s
    else if (s.cut >= 0) { ...s, cut: length(s.entries.nth(0).text) }
    else if (s.entries.nth(0).live) { ...s, cut: length(s.entries.nth(0).text) }
    else s

  pure def piece(s: State, i: int): List[int] = {
    val text = s.entries.nth(i).text
    val start = if (i == lo(s).e) lo(s).b else 0
    val end = if (i == hi(s).e) hi(s).b else if (i == 0 and s.cut >= 0 and s.cut < length(text)) s.cut else length(text)
    if (end > start) text.slice(start, end) else []
  }
  pure def copied(s: State): List[int] =
    if (s.entries == []) []
    else range(lo(s).e, hi(s).e + 1).foldl([], (out, i) =>
      (if (i > lo(s).e) out.append(2) else out).concat(piece(s, i)))

  action record(o: str, i: Input, s: State): bool = all {
    op' = o, inp' = i, pre' = st, st' = place(s),
    shown' = { limit: limit(place(s).entries), copied: copied(place(s)) },
  }
  action init: bool = all { op' = "init", inp' = I, st' = S, pre' = S, shown' = { limit: 0, copied: [] } }

  action start: bool = all {
    length(st.entries) < 2,
    record("start", I, { ...st, entries: st.entries.append({ text: [], live: true }) })
  }
  action submit: bool = all {
    length(st.entries) < 2,
    record("submit", I, { ...st, entries: st.entries.append({ text: [1], live: false }) })
  }
  action appendToken(e: int, t: int): bool = all {
    e < length(st.entries), st.entries.nth(e).live,
    length(st.entries.nth(e).text) < 10,
    t != 2 or count(st.entries.nth(e).text) < 6,
    record("append", { ...I, e: e, token: t }, { ...st, entries: st.entries.replaceAt(e, { ...st.entries.nth(e), text: st.entries.nth(e).text.append(t) }) })
  }
  pure def inside(es: List[Entry], e: int, b: int): bool = e < length(es) and b <= length(es.nth(e).text)
  action press(e: int, b: int, extend: bool): bool = all {
    inside(st.entries, e, b),
    val at = { e: e, b: b }
    val keep = extend and (st.active or st.anchor != st.head)
    record("press", { ...I, e: e, b: b, extend: extend },
      frozen({ ...st, anchor: if (keep) st.anchor else at, head: at, held: 1, active: true }))
  }
  action drag(e: int, b: int): bool = all {
    inside(st.entries, e, b),
    record("drag", { ...I, e: e, b: b }, if (st.held == 1) frozen({ ...st, head: { e: e, b: b } }) else st)
  }
  pure def ended(s: State): State = if (s.held == 0) s else { ...s, held: 0, follow: atEnd(s) }
  action release: bool = record("release", I, if (st.held == 1) ended(st) else st)
  action holdEnd: bool = record("holdEnd", I, if (st.held > 1) ended(st) else st)
  action wheel(d: int): bool = all {
    st.entries != [],
    val off = if (st.offset + d < 0) 0 else if (st.offset + d > limit(st.entries)) limit(st.entries) else st.offset + d
    record("wheel", { ...I, delta: d },
      { ...st, offset: off, top: lineAt(st.entries, off), follow: if (st.held == 0) off >= limit(st.entries) else st.follow })
  }
  action move(e: int, b: int, extend: bool): bool = all {
    inside(st.entries, e, b),
    val at = { e: e, b: b }
    record("move", { ...I, e: e, b: b, extend: extend },
      frozen({ ...st, head: at, anchor: if (extend) st.anchor else at, active: true }))
  }
  action selectAll: bool = all {
    st.entries != [],
    val last = length(st.entries) - 1
    record("selectAll", I, frozen({ ...st, anchor: P, head: { e: last, b: length(st.entries.nth(last).text) }, active: true, cut: -1 }))
  }
  action lassoBegin: bool = record("lasso", I, { ...st, held: 2 })
  action hopBegin: bool = record("hop", I, { ...st, held: 3 })
  action leave: bool = record("leave", I, { ...st, active: false })

  action step = {
    nondet e = Set(0, 1).oneOf()
    nondet b = 0.to(10).oneOf()
    nondet t = Set(1, 1, 2).oneOf()
    nondet d = Set(-3, -1, 1, 3).oneOf()
    nondet x = Set(true, false).oneOf()
    any {
      start, submit, appendToken(e, t), appendToken(e, 2), press(e, b, x), drag(e, b), release,
      holdEnd, wheel(d), move(e, b, x), selectAll, lassoBegin, hopBegin, leave,
    }
  }

  val safe: bool = and {
    st.entries == [] or (inside(st.entries, st.anchor.e, st.anchor.b) and inside(st.entries, st.head.e, st.head.b)),
    not(st.follow and st.held == 0 and st.entries != []) or st.offset == limit(st.entries),
    st.offset >= 0, st.offset <= limit(st.entries),
    // New output changes neither the selection nor what it copies, and moves only a following view.
    not(op == "append" or op == "start" or op == "submit") or and {
      st.anchor == pre.anchor, st.head == pre.head, st.active == pre.active, st.held == pre.held, st.follow == pre.follow,
      pre.entries == [] or copied(st) == copied(pre),
      pre.entries == [] or (st.follow and st.held == 0) or st.top == pre.top,
    },
  }

  run selectWhileStreamingTest = init.then(start).then(appendToken(0, 1)).then(appendToken(0, 1))
    .then(start).then(appendToken(1, 1)).then(press(0, 1, false)).then(drag(1, 1)).then(release)
    .then(appendToken(0, 1)).then(appendToken(1, 1)).then(appendToken(0, 2)).expect(safe and copied(st) == [1, 2, 1])
  run dragHoldsViewTest = init.then(start).then(appendToken(0, 2)).then(appendToken(0, 2)).then(appendToken(0, 2))
    .then(press(0, 2, false)).then(appendToken(0, 2)).then(appendToken(0, 2)).then(drag(0, 2))
    .expect(safe and st.offset == 1).then(release).expect(st.follow == false)
  run releaseAfterOutputStopsFollowTest = init.then(start).then(press(0, 0, false))
    .then(appendToken(0, 2)).then(appendToken(0, 2)).then(appendToken(0, 2)).then(release)
    .expect(st.follow == false and st.offset == 0).then(appendToken(0, 2)).expect(safe and st.offset == 0)
    .then(wheel(3)).expect(st.follow)
  run submitScrolledUpTest = init.then(start).then(appendToken(0, 2)).then(appendToken(0, 2)).then(appendToken(0, 2))
    .then(appendToken(0, 2)).then(wheel(-1)).then(submit).expect(safe and st.offset == 1 and not(st.follow))
  run hopHoldsViewTest = init.then(start).then(appendToken(0, 2)).then(appendToken(0, 2)).then(appendToken(0, 2))
    .then(hopBegin).then(appendToken(0, 2)).then(move(0, 1, false)).then(appendToken(0, 2))
    .expect(safe and st.offset == 1).then(holdEnd).expect(st.follow == false)
}
