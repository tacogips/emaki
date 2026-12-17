// Two independent detached editors. Byte strings are literal UTF-8 octets.
// Each draft is a single insertion so undo and redo have a one-item domain.
// History selection endpoints are directed byte positions; copy joins crossed
// entries with one LF and never moves the endpoints, so later appends past an
// endpoint at the old end stay outside the copied span (left affinity).
module stream_composer {
  type Msg = { id: int, user: bool, live: bool, body: List[int] }
  type Pos = { id: int, off: int }
  type Owner = { rich: bool, opened: bool, epoch: int, focus: bool, marked: bool,
    draft: List[int], redo: List[int], entries: List[Msg], events: List[Msg],
    selOn: bool, first: Pos, last: Pos, clip: List[int] }
  type Input = { op: str, who: int, target: int, token: int, fault: int }
  type Outcome = { changed: bool, receipt: int, failed: bool }

  pure def fresh(r: bool, epoch: int): Owner = { rich: r, opened: true,
    epoch: epoch, focus: true, marked: false, draft: [], redo: [], entries: [], events: [],
    selOn: false, first: {id: 0, off: 0}, last: {id: 0, off: 0}, clip: [] }
  pure def part(body: List[int], lo: int, hi: int): List[int] = {
    val r = body.foldl({i: 0, out: []}, (acc, x) =>
      { ...acc, i: acc.i + 1, out: if (acc.i >= lo and acc.i < hi) acc.out.append(x) else acc.out })
    r.out
  }
  pure def copied(s: Owner): List[int] = {
    val a = if (s.first.id > s.last.id or (s.first.id == s.last.id and s.first.off > s.last.off))
      s.last else s.first
    val b = if (s.first.id > s.last.id or (s.first.id == s.last.id and s.first.off > s.last.off))
      s.first else s.last
    val r = s.entries.foldl({j: 0, out: []}, (acc, e) =>
      { ...acc, j: acc.j + 1, out: if (acc.j >= a.id and acc.j <= b.id)
          acc.out.concat(if (acc.j > a.id) [10] else []).concat(part(e.body,
            if (acc.j == a.id) a.off else 0, if (acc.j == b.id) b.off else e.body.length()))
        else acc.out })
    r.out
  }
  pure def boundary(body: List[int], off: int): bool =
    if (off >= body.length()) off == body.length()
    else if (body.nth(off) < 128) true else body.nth(off) >= 192
  pure def validPos(s: Owner, p: Pos): bool =
    if (p.id >= s.entries.length()) false
    else if (p.off > s.entries.nth(p.id).body.length()) false
    else boundary(s.entries.nth(p.id).body, p.off)
  pure val both = [fresh(false, 1), fresh(true, 1)]
  pure val idle = {changed: false, receipt: -1, failed: false}
  pure val done = { ...idle, changed: true }
  pure def bytes(k: int): List[int] =
    if (k == 0) [] else if (k == 1) [32] else if (k == 2) [230, 188, 162]
    else if (k == 3) [0, 13, 10, 97] else [240, 159, 153, 130]
  var owners: List[Owner]
  var prev: List[Owner]
  var input: Input
  var outcome: Outcome
  var steps: int

  action init = all { owners' = both, prev' = both, steps' = 0,
    input' = {op: "init", who: 0, target: 0, token: 0, fault: 0}, outcome' = idle }

  action change(i: Input, s: Owner, result: Outcome): bool = all {
    prev' = owners, owners' = owners.replaceAt(i.who, s),
    input' = i, outcome' = result, steps' = steps + 1
  }

  action applyOne(w: int, cmd: str, id: int, k: int, fault: int): bool = {
    val s = owners.nth(w)
    val i = {op: cmd, who: w, target: id, token: k, fault: fault}
    val n = s.entries.length()
    val b = bytes(k)
    val permitted = s.opened and s.focus
    val noop = { ...idle, changed: false }
    if (cmd == "open")
      all { not(s.opened), change(i, fresh(s.rich, s.epoch + 1), done) }
    else if (not(s.opened)) change(i, s, noop)
    else if (cmd == "close")
      change(i, { ...fresh(s.rich, s.epoch), opened: false, focus: false }, done)
    else if (cmd == "focus") change(i, { ...s, focus: not(s.focus), marked: false }, done)
    else if (cmd == "start") {
      val entry = {id: n, user: false, live: true, body: []}
      all { n < 4, change(i, { ...s, entries: s.entries.append(entry) }, { ...done, receipt: n }) }
    } else if (cmd == "append" or cmd == "finish") {
      if (id >= n) change(i, s, noop)
      else {
        val entry = s.entries.nth(id)
        val nextEntry = if (cmd == "append") { ...entry, body: entry.body.concat(b) }
          else { ...entry, live: false }
        if (not(entry.live)) change(i, s, noop)
        else change(i, { ...s, entries: s.entries.replaceAt(id, nextEntry) }, done)
      }
    } else if ((cmd == "select" or cmd == "selectrev") and not(s.marked)) {
      if (id >= n) change(i, s, noop)
      else {
        val len = s.entries.nth(id).body.length()
        val f = if (cmd == "select") {id: id, off: 0} else {id: id, off: len}
        val l = if (cmd == "select") {id: id, off: len} else {id: id, off: 0}
        val moved = s.focus or not(s.selOn) or s.first != f or s.last != l
        change(i, { ...s, focus: false, selOn: true, first: f, last: l },
          if (moved) done else noop)
      }
    } else if (cmd == "selectall" and not(s.marked)) {
      if (n == 0) change(i, s, noop)
      else {
        val f = {id: 0, off: 0}
        val l = {id: n - 1, off: s.entries.nth(n - 1).body.length()}
        val moved = s.focus or not(s.selOn) or s.first != f or s.last != l
        change(i, { ...s, focus: false, selOn: true, first: f, last: l },
          if (moved) done else noop)
      }
    } else if (cmd == "copy") {
      if (not(s.focus) and s.selOn and s.first != s.last)
        change(i, { ...s, clip: copied(s) }, noop)
      else change(i, s, noop)
    } else if (not(permitted)) change(i, s, noop)
    else if (cmd == "mark") all {
      s.draft == [], s.redo == [], change(i, { ...s, draft: bytes(2), marked: true }, done)
    }
    else if (cmd == "unmark") all { s.marked, change(i, { ...s, marked: false }, done) }
    else if (cmd == "hostkey") change(i, s, noop)
    else if (s.marked) all { cmd == "submit", change(i, s, noop) }
    else if (cmd == "insert") all {
      s.draft == [], k != 0, change(i, { ...s, draft: b, redo: [] }, done)
    }
    else if (cmd == "undo" and s.draft != [])
      change(i, { ...s, redo: s.draft, draft: [] }, done)
    else if (cmd == "redo" and s.redo != [])
      change(i, { ...s, draft: s.redo, redo: [] }, done)
    else if (cmd == "submit" and s.draft != []) {
      val entry = {id: n, user: true, live: false, body: s.draft}
      if (fault != 0) change(i, s, { ...idle, failed: true })
      else all { n < 4, change(i, { ...s, entries: s.entries.append(entry),
        events: s.events.append(entry), draft: [], redo: [] }, { ...done, receipt: n }) }
    } else change(i, s, noop)
  }

  action step = {
    nondet w = Set(0,1).oneOf()
    nondet k = 1.to(4).oneOf()
    nondet id = Set(0,1,2,3,4,99).oneOf()
    nondet f = Set(0,1,2).oneOf()
    any {
      applyOne(w,"insert",0,k,0), applyOne(w,"submit",0,0,f),
      applyOne(w,"submit",0,0,0), applyOne(w,"start",0,0,0),
      applyOne(w,"append",id,k,0), applyOne(w,"finish",id,0,0),
      applyOne(w,"focus",0,0,0), applyOne(w,"undo",0,0,0), applyOne(w,"redo",0,0,0),
      applyOne(w,"select",id,0,0), applyOne(w,"selectrev",id,0,0),
      applyOne(w,"selectall",0,0,0), applyOne(w,"copy",0,0,0),
      applyOne(w,"mark",0,0,0), applyOne(w,"unmark",0,0,0), applyOne(w,"hostkey",0,0,0),
      applyOne(w,"open",0,0,0), applyOne(w,"close",0,0,0)
    }
  }

  pure def consistent(s: Owner): bool = and {
    s.entries.length() <= 4,
    s.marked implies (s.opened and s.focus and s.draft == bytes(2)),
    s.draft == [] or s.redo == [],
    s.entries.indices().forall(j => and {
      s.entries.nth(j).id == j,
      s.entries.nth(j).user implies not(s.entries.nth(j).live)
    }),
    s.events == s.entries.foldl([], (acc,m) => if (m.user) acc.append(m) else acc),
    not(s.selOn) or (validPos(s, s.first) and validPos(s, s.last)),
    not(s.opened) implies (not(s.focus) and s.entries == [] and s.draft == [] and not(s.selOn))
  }
  val safe = and {
    owners.indices().forall(j => consistent(owners.nth(j))),
    owners.nth(1-input.who) == prev.nth(1-input.who),
    outcome.failed implies (prev == owners and outcome.receipt == -1),
    (input.op == "submit" and outcome.changed) implies and {
      owners.nth(input.who).draft == [],
      owners.nth(input.who).events.length() == prev.nth(input.who).events.length()+1,
      outcome.receipt == prev.nth(input.who).entries.length()
    }
  }
  run compositionTest = init
    .then(applyOne(0,"mark",0,0,0)).then(applyOne(1,"mark",0,0,0))
    .then(applyOne(0,"hostkey",0,0,0)).then(applyOne(1,"hostkey",0,0,0))
    .then(applyOne(0,"submit",0,0,0)).then(applyOne(1,"submit",0,0,0))
    .then(applyOne(0,"unmark",0,0,0)).then(applyOne(1,"focus",0,0,0))
    .then(applyOne(0,"submit",0,0,0)).then(applyOne(1,"focus",0,0,0))
    .then(applyOne(1,"submit",0,0,0))
  run atomicTest = init
    .then(applyOne(0,"insert",0,2,0)).then(applyOne(0,"submit",0,0,1))
    .then(applyOne(0,"submit",0,0,2)).then(applyOne(0,"submit",0,0,0))
    .then(applyOne(0,"undo",0,0,0)).then(applyOne(0,"append",0,2,0))
  run richTest = init
    .then(applyOne(1,"insert",0,1,0)).then(applyOne(1,"undo",0,0,0))
    .then(applyOne(1,"redo",0,0,0)).then(applyOne(1,"submit",0,0,2))
    .then(applyOne(1,"submit",0,0,0)).then(applyOne(1,"insert",0,3,0))
    .then(applyOne(1,"submit",0,0,0))
  run interleaveTest = init
    .then(applyOne(0,"start",0,0,0)).then(applyOne(0,"start",0,0,0))
    .then(applyOne(0,"append",1,2,0)).then(applyOne(0,"append",0,4,0))
    .then(applyOne(0,"append",0,0,0)).then(applyOne(0,"finish",1,0,0))
    .then(applyOne(0,"append",1,3,0)).then(applyOne(0,"finish",99,0,0))
  run selectionTest = init
    .then(applyOne(0,"insert",0,2,0)).then(applyOne(0,"submit",0,0,0))
    .then(applyOne(0,"start",0,0,0)).then(applyOne(0,"append",1,2,0))
    .then(applyOne(0,"append",1,2,0)).then(applyOne(0,"focus",0,0,0))
    .then(applyOne(0,"select",0,0,0)).then(applyOne(0,"copy",0,0,0))
    .then(applyOne(0,"selectrev",1,0,0)).then(applyOne(0,"selectall",0,0,0))
    .then(applyOne(0,"copy",0,0,0)).then(applyOne(0,"select",99,0,0))
    .then(applyOne(0,"append",1,2,0)).then(applyOne(0,"copy",0,0,0))
  run lifecycleTest = init
    .then(applyOne(0,"insert",0,4,0)).then(applyOne(1,"insert",0,2,0))
    .then(applyOne(0,"focus",0,0,0)).then(applyOne(0,"submit",0,0,0))
    .then(applyOne(1,"submit",0,0,0)).then(applyOne(0,"close",0,0,0))
    .then(applyOne(0,"submit",0,0,0)).then(applyOne(0,"open",0,0,0))
    .then(applyOne(0,"start",0,0,0))
}
