// Tokens 1 and 2 stand for distinct nonempty byte strings. Transcript order
// determines IDs; 3 is the bounded unknown ID. Results and inputs are retained
// after every action for an independent public-API replay.
module composer {
  type Entry = { id: int, role: str, text: List[int], live: bool }
  type State = { kind: int, focus: bool, mark: bool, draft: List[int], entries: List[Entry], next: int }
  type Input = { kind: int, token: int, id: int, fail: bool, flag: bool }
  type Result = { status: str, matched: bool, applied: bool, event: bool, id: int, text: List[int] }
  var op: str
  var inp: Input
  var st: State
  var pre: State
  var res: Result
  pure val I: Input = { kind: 0, token: 0, id: 0, fail: false, flag: false }
  pure val R: Result = { status: "ok", matched: false, applied: false, event: false, id: 0, text: [] }
  pure val S: State = { kind: 0, focus: false, mark: false, draft: [], entries: [], next: 0 }
  pure def hasLive(s: State, id: int): bool = s.entries.foldl(false, (found, e) => found or (e.id == id and e.role == "assistant" and e.live))
  // Within the bounded traces, capacity is 0, 16, 32, or 64 bytes.
  pure def needsGrowth(s: State, id: int): bool = s.entries.foldl(false, (found, e) =>
    found or (e.id == id and (length(e.text) == 0 or length(e.text) == 16 or length(e.text) == 32 or length(e.text) == 64)))
  pure def hasEntry(s: State, id: int): bool = s.entries.foldl(false, (found, e) => found or e.id == id)
  pure def update(es: List[Entry], id: int, token: int, finish: bool): List[Entry] =
    es.foldl([], (a, e) => a.append(if (e.id == id and e.role == "assistant" and (finish or e.live))
      { ...e, live: if (finish) false else e.live, text: if (finish or token == 0) e.text else e.text.append(token) } else e))
  action record(o: str, i: Input, s: State, r: Result): bool = all { op' = o, inp' = i, pre' = st, st' = s, res' = r }
  action init: bool = all { op' = "init", inp' = I, st' = S, pre' = S, res' = R }
  action setKind(k: int): bool = all { st == { ...S, kind: st.kind }, record("kind", { ...I, kind: k }, { ...st, kind: k }, R) }
  action focus(f: bool): bool = record("focus", { ...I, flag: f }, { ...st, focus: f }, R)
  action mark(f: bool): bool = record("mark", { ...I, flag: f }, if (not(f) or st.focus) { ...st, mark: f } else st, R)
  action edit(t: int, shouldFail: bool): bool = {
    val active = st.focus and not(st.mark)
    // Code records a splice only if it removes or inserts bytes. Rich stages
    // a document copy even for an empty edit. All nonempty splices here fit the budget.
    val allocates = st.kind == 1 or t != 0 or length(st.draft) != 0
    val error = active and allocates and shouldFail
    record("edit", { ...I, token: t, fail: shouldFail },
      if (active and not(error)) { ...st, draft: if (t == 0) [] else [t] } else st,
      if (error) { ...R, status: "allocation" } else R)
  }
  action submit(shouldFail: bool): bool = {
    val eligible = st.focus and not(st.mark) and length(st.draft) > 0
    val full = st.next >= 3
    val status = if (not(st.focus)) "unfocused" else if (st.mark) "deferred" else if (length(st.draft) == 0) "empty" else if (full) "bounded" else if (shouldFail) "allocation" else "submitted"
    val success = eligible and not(full) and not(shouldFail)
    val entry: Entry = { id: st.next, role: "user", text: st.draft, live: false }
    record("submit", { ...I, fail: shouldFail },
      if (success) { ...st, draft: [], entries: st.entries.append(entry), next: st.next + 1 } else st,
      if (success) { ...R, status: status, event: true, id: st.next, text: st.draft } else { ...R, status: status })
  }
  action start(shouldFail: bool): bool = {
    val success = st.next < 3 and not(shouldFail)
    val entry: Entry = { id: st.next, role: "assistant", text: [], live: true }
    record("start", { ...I, fail: shouldFail }, if (success) { ...st, entries: st.entries.append(entry), next: st.next + 1 } else st,
      if (success) { ...R, status: "started", id: st.next } else { ...R, status: if (st.next >= 3) "bounded" else "allocation" })
  }
  action appendChunk(id: int, t: int, shouldFail: bool): bool = {
    val matched = hasLive(st, id)
    val error = matched and t != 0 and shouldFail and needsGrowth(st, id)
    record("append", { ...I, id: id, token: t, fail: shouldFail },
      if (matched and not(error)) { ...st, entries: update(st.entries, id, t, false) } else st,
      { ...R, status: if (error) "allocation" else "ok", matched: matched and not(error), applied: matched and not(error) })
  }
  action finish(id: int): bool = {
    val matched = hasEntry(st, id)
    record("finish", { ...I, id: id }, { ...st, entries: update(st.entries, id, 0, true) }, { ...R, matched: matched, applied: matched })
  }
  action step = {
    nondet k = Set(0, 1).oneOf()
    nondet t = Set(0, 1, 2).oneOf()
    nondet id = Set(0, 1, 2, 3).oneOf()
    nondet b = Set(true, false).oneOf()
    nondet f = Set(true, false).oneOf()
    any { setKind(k), focus(b), mark(b), edit(t, f), submit(f), start(f), appendChunk(id, t, f), finish(id) }
  }
  val safe: bool = and {
    st.next == length(st.entries), st.next <= 3,
    st.entries.indices().forall(i => st.entries.nth(i).id == i),
    not(res.event) or (op == "submit" and res.id == pre.next and res.text == pre.draft and st.draft == []),
    not(op == "submit" and res.status == "allocation") or st == pre,
    not(op == "append" and not(res.matched)) or st == pre,
  }
  run submitRetry = init.then(setKind(1)).then(focus(true)).then(edit(1, false))
    .then(mark(true)).then(submit(false)).expect(res.status == "deferred" and safe)
    .then(mark(false)).then(submit(true)).expect(res.status == "allocation" and st.draft == [1] and safe)
    .then(submit(false)).expect(res.event and res.id == 0 and res.text == [1] and safe)
    .then(submit(false)).expect(res.status == "empty" and safe)
  run interleaved = init.then(focus(true)).then(edit(2, false)).then(submit(false))
    .then(start(false)).then(start(false)).then(appendChunk(1, 1, false))
    .then(appendChunk(2, 2, false)).then(finish(1)).then(finish(1))
    .expect(res.matched and safe).then(appendChunk(1, 2, false))
    .expect(not(res.matched) and safe).then(appendChunk(3, 1, false))
    .expect(not(res.matched) and safe)
  run allocationRetry = init.then(start(true)).expect(res.status == "allocation" and safe)
    .then(start(false)).then(appendChunk(0, 1, true)).expect(res.status == "allocation" and safe)
    .then(appendChunk(0, 1, false)).expect(res.matched and res.applied and safe)
  run growthRetry = init.then(start(false)).then(appendChunk(0, 1, false))
    .then(appendChunk(0, 1, true)).expect(res.matched and res.applied and safe)
    .then(appendChunk(0, 1, false)).then(appendChunk(0, 1, false)).then(appendChunk(0, 1, false)).then(appendChunk(0, 1, false)).then(appendChunk(0, 1, false)).then(appendChunk(0, 1, false)).then(appendChunk(0, 1, false)).then(appendChunk(0, 1, false)).then(appendChunk(0, 1, false)).then(appendChunk(0, 1, false)).then(appendChunk(0, 1, false)).then(appendChunk(0, 1, false)).then(appendChunk(0, 1, false)).then(appendChunk(0, 1, false))
    .then(appendChunk(0, 1, true)).expect(res.status == "allocation" and length(st.entries.nth(0).text) == 16 and safe)
    .then(appendChunk(0, 1, false)).expect(res.matched and res.applied and length(st.entries.nth(0).text) == 17 and safe)
  run finishUser = init.then(focus(true)).then(edit(1, false)).then(submit(false))
    .then(finish(0)).expect(res.matched and res.applied and safe)
    .then(finish(1)).expect(not(res.matched) and safe)
  run editRetry = init.then(focus(true)).then(edit(0, true))
    .expect(res.status == "ok" and st.draft == [] and safe)
    .then(edit(1, true)).expect(res.status == "allocation" and st.draft == [] and safe)
    .then(edit(1, false)).then(edit(0, true))
    .expect(res.status == "allocation" and st.draft == [1] and safe)
    .then(edit(0, false)).expect(st.draft == [] and safe)
  run cancelUnfocused = init.then(focus(true)).then(mark(true)).then(focus(false))
    .then(mark(false)).expect(not(st.mark) and safe)
}
