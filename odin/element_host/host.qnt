// Independent, bounded model of the element_host host lifecycle (design.md "Model and replay
// correspondence"). It restates the contract with plain list scans and does not mirror the
// Odin data structures.
//
// Fixed routing for every trace: kind 1 ("a") and kind 2 ("b") are routed to contextual table 0
// (A), kind 3 ("c") to the distinct contextual table 1 (B), kind 4 ("x") is unsupported. The
// replay maps kinds to the strings a, b, c, x and payload n to "p<n>".
//
// Two logical positions 0 and 1 hold hosts. A position is closed or open; the serial of its most
// recent token is retained after release, so a stale token can be probed. The post-state `s`
// records the step's status, token, the complete positions and the ordered renderer events of
// this step only. Every other variable (op, inp) is an input record.
//
// Events (field name): "mount", "draw" (on = success), "retire", "vis" (on = new visibility),
// "document" (ids = reported ids in order) and "release_host". Tables are visited A then B.
module host {
  type Key = { id: int, kind: int, pay: int }
  type Row = { key: Key, mount: int }
  type Pos = {
    live: bool,
    serial: int,
    has_rev: bool,
    rev: int,
    visible: bool,
    rows: List[Row],
    fifo: List[Row],
    last_mount: int,
  }
  type Ev = { name: str, tbl: int, host: int, rev: int, id: int, h: int, on: bool, ids: List[int] }
  type In = { p: int, rev: int, keys: List[Key], vis: bool, key: Key, failm: bool, faild: bool }
  type Res = { status: str, token: int }
  type S = { pos: List[Pos], last_serial: int, events: List[Ev], res: Res }
  type Out = { pos: List[Pos], ls: int, evs: List[Ev], res: Res }

  pure val TOMB = 16
  pure val NOKEY: Key = { id: 0, kind: 0, pay: 0 }
  pure val CLOSED: Pos = {
    live: false, serial: 0, has_rev: false, rev: 0, visible: false, rows: [], fifo: [], last_mount: 0,
  }
  pure val NO_RES: Res = { status: "none", token: 0 }
  pure val OK: Res = { status: "ok", token: 0 }
  pure val EMPTY: S = { pos: [CLOSED, CLOSED], last_serial: 0, events: [], res: NO_RES }

  var op: str
  var inp: In
  var s: S

  // ----- pure helpers -----

  pure def min2(a: int, b: int): int = if (a < b) a else b
  pure def mkIn(p: int, rev: int, ks: List[Key], vis: bool, key: Key, fm: bool, fd: bool): In =
    { p: p, rev: rev, keys: ks, vis: vis, key: key, failm: fm, faild: fd }
  pure val NO_IN: In = mkIn(0, 0, [], false, NOKEY, false, false)

  pure def keyEq(a: Key, b: Key): bool = a.id == b.id and a.kind == b.kind and a.pay == b.pay
  pure def routed(k: Key): bool = k.kind >= 1 and k.kind <= 3
  pure def tbl(k: Key): int = if (k.kind == 3) 1 else 0
  pure def inKeys(ks: List[Key], k: Key): bool = ks.foldl(false, (a, x) => a or keyEq(x, k))
  pure def idsOf(ks: List[Key]): List[int] = ks.foldl([], (a, k) => a.append(k.id))
  pure def findRow(rs: List[Row], k: Key): int =
    range(0, length(rs)).foldl(-1, (a, i) => if (a < 0 and keyEq(rs.nth(i).key, k)) i else a)
  pure def dupIds(ks: List[Key]): bool =
    range(0, length(ks)).foldl(false, (a, i) =>
      a or range(0, i).foldl(false, (b, j) => b or ks.nth(i).id == ks.nth(j).id))

  pure def mkEv(n: str, t: int, host: int, rev: int, id: int, h: int, on: bool): Ev =
    { name: n, tbl: t, host: host, rev: rev, id: id, h: h, on: on, ids: [] }
  pure def docEv(t: int, host: int, rev: int, ids: List[int]): Ev =
    { name: "document", tbl: t, host: host, rev: rev, id: 0, h: 0, on: true, ids: ids }
  pure def docs(host: int, rev: int, ks: List[Key]): List[Ev] =
    [docEv(0, host, rev, idsOf(ks)), docEv(1, host, rev, idsOf(ks))]
  pure def relEvs(host: int): List[Ev] =
    [mkEv("release_host", 0, host, 0, 0, 0, true), mkEv("release_host", 1, host, 0, 0, 0, true)]
  pure def retireEv(ps: Pos, r: Row): Ev = mkEv("retire", tbl(r.key), ps.serial, ps.rev, r.key.id, r.mount, true)
  pure def visEv(ps: Pos, r: Row, on: bool): Ev = mkEv("vis", tbl(r.key), ps.serial, ps.rev, r.key.id, r.mount, on)

  pure def retireAll(ps: Pos, rs: List[Row]): List[Ev] =
    rs.foldl([], (a, r) => if (r.mount > 0) a.append(retireEv(ps, r)) else a)
  pure def visAll(ps: Pos, rs: List[Row], on: bool): List[Ev] =
    rs.foldl([], (a, r) => if (r.mount > 0) a.append(visEv(ps, r, on)) else a)

  pure def refuse(g: S, status: str): Out = { pos: g.pos, ls: g.last_serial, evs: [], res: { status: status, token: 0 } }
  pure def setPos(g: S, p: int, np: Pos, evs: List[Ev], r: Res): Out =
    { pos: g.pos.replaceAt(p, np), ls: g.last_serial, evs: evs, res: r }

  // ----- transitions (pure) -----

  pure def doOpen(g: S, p: int): Out = {
    val np = { ...CLOSED, live: true, serial: g.last_serial + 1, visible: true }
    { pos: g.pos.replaceAt(p, np), ls: g.last_serial + 1, evs: [], res: OK }
  }

  // Retire mounted rows in report order, then the FIFO front to back, then notify A then B.
  pure def doRelease(g: S, p: int): Out = {
    val ps = g.pos.nth(p)
    if (not(ps.live)) refuse(g, "stale")
    else setPos(g, p, { ...CLOSED, serial: ps.serial },
      retireAll(ps, ps.rows).concat(retireAll(ps, ps.fifo)).concat(relEvs(ps.serial)), OK)
  }

  pure def sameRev(g: S, p: int, rev: int, ks: List[Key]): Out = {
    val ps = g.pos.nth(p)
    val newRows = ks.foldl([], (a, k) => a.append(
      if (findRow(ps.rows, k) >= 0) ps.rows.nth(findRow(ps.rows, k))
      else if (findRow(ps.fifo, k) >= 0) ps.fifo.nth(findRow(ps.fifo, k))
      else { key: k, mount: 0 }))
    val survivors = ps.fifo.select(f => not(inKeys(ks, f.key)))
    val deleted = ps.rows.select(r => r.mount > 0 and not(inKeys(ks, r.key)))
    val restored = newRows.select(r => findRow(ps.rows, r.key) < 0 and findRow(ps.fifo, r.key) >= 0)
    val q = survivors.concat(deleted)
    val excess = length(q) - min2(TOMB, length(q))
    val hides = if (ps.visible) visAll(ps, deleted, false) else []
    val shows = if (ps.visible) visAll(ps, restored, true) else []
    val retires = retireAll(ps, q.slice(0, excess))
    setPos(g, p, { ...ps, rows: newRows, fifo: q.slice(excess, length(q)) },
      hides.concat(shows).concat(retires).concat(docs(ps.serial, rev, ks)), OK)
  }

  pure def higherRev(g: S, p: int, rev: int, ks: List[Key]): Out = {
    val ps = g.pos.nth(p)
    val cold = ks.foldl([], (a, k) => a.append({ key: k, mount: 0 }))
    setPos(g, p, { ...ps, has_rev: true, rev: rev, rows: cold, fifo: [] },
      retireAll(ps, ps.rows).concat(retireAll(ps, ps.fifo)).concat(docs(ps.serial, rev, ks)), OK)
  }

  pure def doReport(g: S, p: int, rev: int, ks: List[Key]): Out = {
    val ps = g.pos.nth(p)
    if (not(ps.live)) refuse(g, "stale")
    else if (ps.has_rev and rev < ps.rev) refuse(g, "stale")
    else if (dupIds(ks)) refuse(g, "duplicate")
    else if (ps.has_rev and rev == ps.rev) sameRev(g, p, rev, ks)
    else higherRev(g, p, rev, ks)
  }

  pure def doVisible(g: S, p: int, rev: int, vis: bool): Out = {
    val ps = g.pos.nth(p)
    if (not(ps.live) or not(ps.has_rev) or rev != ps.rev) refuse(g, "stale")
    else if (ps.visible == vis) setPos(g, p, ps, [], OK)
    else setPos(g, p, { ...ps, visible: vis }, visAll(ps, ps.rows, vis), OK)
  }

  pure def doRender(g: S, p: int, rev: int, k: Key, fm: bool, fd: bool): Out = {
    val ps = g.pos.nth(p)
    val idx = findRow(ps.rows, k)
    if (not(ps.live) or not(ps.has_rev) or rev != ps.rev) refuse(g, "stale")
    else if (idx < 0) refuse(g, "stale")
    else if (not(ps.visible)) refuse(g, "hidden")
    else if (not(routed(k))) refuse(g, "missing")
    else {
      val row = ps.rows.nth(idx)
      val cand = ps.last_mount + 1
      if (row.mount > 0)
        setPos(g, p, ps, [mkEv("draw", tbl(k), ps.serial, ps.rev, k.id, row.mount, not(fd))],
          if (fd) { status: "callback", token: 0 } else { status: "ok", token: row.mount })
      else if (fm)
        setPos(g, p, ps, [mkEv("mount", tbl(k), ps.serial, ps.rev, k.id, cand, false)], { status: "callback", token: 0 })
      else if (fd)
        setPos(g, p, ps, [
          mkEv("mount", tbl(k), ps.serial, ps.rev, k.id, cand, true),
          mkEv("draw", tbl(k), ps.serial, ps.rev, k.id, cand, false),
          mkEv("retire", tbl(k), ps.serial, ps.rev, k.id, cand, true),
        ], { status: "callback", token: 0 })
      else
        setPos(g, p, { ...ps, last_mount: cand, rows: ps.rows.replaceAt(idx, { key: k, mount: cand }) }, [
          mkEv("mount", tbl(k), ps.serial, ps.rev, k.id, cand, true),
          mkEv("draw", tbl(k), ps.serial, ps.rev, k.id, cand, true),
        ], { status: "ok", token: cand })
    }
  }

  // ----- actions -----

  action apply(o: str, i: In, out: Out): bool = all {
    op' = o,
    inp' = i,
    s' = { pos: out.pos, last_serial: out.ls, events: out.evs, res: out.res },
  }

  action init = all {
    op' = "init",
    inp' = NO_IN,
    s' = EMPTY,
  }

  action openA(p: int): bool = all {
    not(s.pos.nth(p).live),
    apply("open", mkIn(p, 0, [], false, NOKEY, false, false), doOpen(s, p)),
  }

  action releaseA(p: int): bool =
    apply("release", mkIn(p, 0, [], false, NOKEY, false, false), doRelease(s, p))

  action reportA(p: int, rev: int, ks: List[Key]): bool =
    apply("report", mkIn(p, rev, ks, false, NOKEY, false, false), doReport(s, p, rev, ks))

  action visibleA(p: int, rev: int, vis: bool): bool =
    apply("visible", mkIn(p, rev, [], vis, NOKEY, false, false), doVisible(s, p, rev, vis))

  action renderA(p: int, rev: int, k: Key, fm: bool, fd: bool): bool =
    apply("render", mkIn(p, rev, [], false, k, fm, fd), doRender(s, p, rev, k, fm, fd))

  // ----- catalogs for randomized runs -----

  pure val kA1: Key = { id: 1, kind: 1, pay: 0 }
  pure val kB2: Key = { id: 2, kind: 2, pay: 0 }
  pure val kC3: Key = { id: 3, kind: 3, pay: 0 }
  pure val kX4: Key = { id: 4, kind: 4, pay: 0 }
  pure val kA1p: Key = { id: 1, kind: 1, pay: 1 }
  pure val kA5: Key = { id: 5, kind: 1, pay: 0 }
  pure val kB6: Key = { id: 6, kind: 2, pay: 0 }
  pure val kC7: Key = { id: 7, kind: 3, pay: 0 }
  pure val KEYS: List[Key] = [kA1, kB2, kC3, kX4, kA1p, kA5, kB6, kC7]
  pure val REPORTS: List[List[Key]] = [
    [], [kA1], [kA1, kB2, kC3, kX4], [kB2, kC3], [kA1p, kB2], [kA1, kA1p], [kA1, kA5, kB6], [kC7, kX4],
  ]
  pure def bulkKey(i: int): Key = { id: 100 + i, kind: 1 + i % 3, pay: 0 }
  pure def bulk(n: int): List[Key] = range(0, n).foldl([], (a, i) => a.append(bulkKey(i)))

  // 4/6 current revision, 1/6 next, 1/6 previous (stale; 0 when there is none).
  pure def pickRev(cur: int, sel: int): int =
    if (sel <= 3) cur else if (sel == 4) cur + 1 else if (cur > 0) cur - 1 else 0

  action step = {
    nondet p = 0.to(1).oneOf()
    nondet rsel = 0.to(5).oneOf()
    // Revisions track the host's current one most of the time so mounted rows can be hidden and shown;
    // the remaining picks are a newer revision or a stale one.
    nondet rep = 0.to(7).oneOf()
    nondet kk = 0.to(7).oneOf()
    nondet v = Set(true, false).oneOf()
    nondet fm = Set(true, false).oneOf()
    nondet fd = Set(true, false).oneOf()
    any {
      openA(p),
      releaseA(p),
      reportA(p, pickRev(s.pos.nth(p).rev, rsel), REPORTS.nth(rep)),
      visibleA(p, pickRev(s.pos.nth(p).rev, rsel), v),
      renderA(p, pickRev(s.pos.nth(p).rev, rsel), KEYS.nth(kk), fm, fd),
    }
  }

  // ----- invariants -----

  pure def posOk(ps: Pos): bool = {
    val both = ps.rows.concat(ps.fifo)
    length(ps.fifo) <= TOMB and
    (not(ps.live) implies (length(ps.rows) == 0 and length(ps.fifo) == 0 and not(ps.visible) and ps.last_mount == 0)) and
    ps.fifo.indices().forall(i => ps.fifo.nth(i).mount > 0) and
    both.indices().forall(i => both.nth(i).mount <= ps.last_mount) and
    both.indices().forall(i => both.indices().forall(j =>
      i == j or both.nth(i).mount == 0 or both.nth(i).mount != both.nth(j).mount)) and
    both.indices().forall(i => both.indices().forall(j => i == j or not(keyEq(both.nth(i).key, both.nth(j).key)))) and
    ps.rows.indices().forall(i => ps.rows.indices().forall(j => i == j or ps.rows.nth(i).key.id != ps.rows.nth(j).key.id))
  }

  val safe = s.pos.indices().forall(i => posOk(s.pos.nth(i))) and s.last_serial >= 0

  // ----- directed runs -----

  run aliasRoutingTest = init
    .then(openA(0))
    .then(reportA(0, 1, [kA1, kB2, kC3, kX4]))
    .expect(s.events == docs(1, 1, [kA1, kB2, kC3, kX4]))
    .then(renderA(0, 1, kA1, false, false))
    .expect(s.res.status == "ok" and s.res.token == 1)
    .then(renderA(0, 1, kB2, false, false))
    .expect(s.res.token == 2)
    .then(renderA(0, 1, kC3, false, false))
    .expect(s.res.token == 3 and s.events.nth(0).tbl == 1)
    .then(renderA(0, 1, kX4, false, false))
    .expect(s.res.status == "missing" and length(s.events) == 0)
    .then(reportA(0, 1, []))
    .then(releaseA(0))
    .expect(s.events.nth(length(s.events) - 2).name == "release_host" and s.events.nth(length(s.events) - 1).tbl == 1)

  run twoHostIsolationTest = init
    .then(openA(0))
    .then(openA(1))
    .expect(s.pos.nth(0).serial == 1 and s.pos.nth(1).serial == 2)
    .then(reportA(0, 1, [kA1, kC3]))
    .then(reportA(1, 1, [kA1, kC3]))
    .then(renderA(0, 1, kA1, false, false))
    .then(renderA(1, 1, kA1, false, false))
    .expect(s.res.token == 1 and s.pos.nth(1).rows.nth(0).mount == 1)
    .then(releaseA(0))
    .expect(length(s.pos.nth(1).rows) == 2 and s.pos.nth(1).rows.nth(0).mount == 1 and not(s.pos.nth(0).live))
    .then(visibleA(1, 1, false))
    .then(renderA(1, 1, kA1, false, false))
    .expect(s.res.status == "hidden")

  run releaseReopenTest = init
    .then(openA(0))
    .then(reportA(0, 1, [kA1]))
    .then(renderA(0, 1, kA1, false, false))
    .then(releaseA(0))
    .expect(s.res.status == "ok" and s.events.nth(0).name == "retire")
    .then(releaseA(0))
    .expect(s.res.status == "stale" and length(s.events) == 0)
    .then(reportA(0, 2, [kA1]))
    .expect(s.res.status == "stale" and length(s.events) == 0)
    .then(renderA(0, 1, kA1, false, false))
    .expect(s.res.status == "stale")
    .then(openA(0))
    .expect(s.pos.nth(0).serial == 2 and not(s.pos.nth(0).has_rev))
    .then(reportA(0, 1, [kA1]))
    .then(renderA(0, 1, kA1, false, false))
    .expect(s.res.token == 1)

  run revisionOrderTest = init
    .then(openA(0))
    .then(renderA(0, 0, kA1, false, false))
    .expect(s.res.status == "stale")
    .then(reportA(0, 5, [kA1]))
    .then(reportA(0, 4, [kA1]))
    .expect(s.res.status == "stale" and length(s.events) == 0)
    .then(renderA(0, 6, kA1, false, false))
    .expect(s.res.status == "stale")
    .then(renderA(0, 5, kA1, false, false))
    .then(visibleA(0, 4, false))
    .expect(s.res.status == "stale")
    .then(reportA(0, 7, [kA1]))
    .expect(s.events.nth(0).name == "retire" and s.pos.nth(0).rows.nth(0).mount == 0 and length(s.pos.nth(0).fifo) == 0)
    .then(renderA(0, 7, kA1, false, false))
    .expect(s.res.token == 2)

  run payloadChangeTest = init
    .then(openA(0))
    .then(reportA(0, 1, [kA1]))
    .then(renderA(0, 1, kA1, false, false))
    .then(reportA(0, 1, [kA1p]))
    .expect(length(s.pos.nth(0).fifo) == 1 and s.events.nth(0).name == "vis" and not(s.events.nth(0).on))
    .then(renderA(0, 1, kA1, false, false))
    .expect(s.res.status == "stale")
    .then(renderA(0, 1, kA1p, false, false))
    .expect(s.res.token == 2)
    .then(reportA(0, 1, [kA1]))
    .expect(s.pos.nth(0).rows.nth(0).mount == 1 and length(s.pos.nth(0).fifo) == 1)

  run hiddenUndoTest = init
    .then(openA(0))
    .then(reportA(0, 1, [kA1, kB2]))
    .then(renderA(0, 1, kA1, false, false))
    .then(renderA(0, 1, kB2, false, false))
    .then(reportA(0, 1, [kB2]))
    .expect(s.events.nth(0).name == "vis" and not(s.events.nth(0).on) and s.events.nth(0).id == 1)
    .then(visibleA(0, 1, false))
    .expect(length(s.events) == 1 and s.events.nth(0).id == 2 and not(s.events.nth(0).on))
    .then(reportA(0, 1, [kA1, kB2]))
    .expect(s.pos.nth(0).rows.nth(0).mount == 1 and length(s.events) == 2)
    .then(visibleA(0, 1, true))
    .expect(length(s.events) == 2 and s.events.nth(0).on)
    .then(visibleA(0, 1, true))
    .expect(length(s.events) == 0)

  run emptyResetTest = init
    .then(openA(0))
    .then(reportA(0, 1, [kA1, kB2]))
    .then(renderA(0, 1, kA1, false, false))
    .then(reportA(0, 2, []))
    .expect(length(s.pos.nth(0).rows) == 0 and length(s.pos.nth(0).fifo) == 0 and s.events.nth(0).name == "retire")
    .then(reportA(0, 2, []))
    .expect(length(s.events) == 2 and s.res.status == "ok")
    .then(reportA(0, 3, [kA1]))
    .then(renderA(0, 3, kA1, false, false))
    .expect(s.res.token == 2)

  run failureRetryTest = init
    .then(openA(0))
    .then(reportA(0, 1, [kA1]))
    .then(renderA(0, 1, kA1, true, false))
    .expect(s.res.status == "callback" and s.events == [mkEv("mount", 0, 1, 1, 1, 1, false)])
    .then(renderA(0, 1, kA1, false, true))
    .expect(s.res.status == "callback" and length(s.events) == 3 and s.events.nth(2).name == "retire" and s.events.nth(2).h == 1)
    .then(renderA(0, 1, kA1, false, false))
    .expect(s.res.token == 1 and s.pos.nth(0).last_mount == 1)
    .then(renderA(0, 1, kA1, false, true))
    .expect(s.res.status == "callback" and s.pos.nth(0).rows.nth(0).mount == 1 and length(s.events) == 1)
    .then(renderA(0, 1, kA1, false, false))
    .expect(s.res.token == 1)

  // A report with a repeated id is refused before staging: no effects and the old rows stay.
  run duplicateReportTest = init
    .then(openA(0))
    .then(reportA(0, 1, [kA1]))
    .then(renderA(0, 1, kA1, false, false))
    .then(reportA(0, 1, [kA1, kA1p]))
    .expect(s.res.status == "duplicate" and length(s.events) == 0 and
            length(s.pos.nth(0).rows) == 1 and s.pos.nth(0).rows.nth(0).mount == 1)
    .then(reportA(0, 2, [kA1, kA1p]))
    .expect(s.res.status == "duplicate" and s.pos.nth(0).rev == 1)
    .then(reportA(0, 1, [kA1, kB2]))
    .expect(s.res.status == "ok" and length(s.pos.nth(0).rows) == 2 and s.pos.nth(0).rows.nth(0).mount == 1)

  run seventeenDeletionsTest = init
    .then(openA(0))
    .then(reportA(0, 1, bulk(17)))
    .then(17.reps(i => renderA(0, 1, bulkKey(i), false, false)))
    .expect(s.res.token == 17 and s.pos.nth(0).last_mount == 17)
    .then(reportA(0, 1, []))
    .expect(
      length(s.pos.nth(0).fifo) == 16 and length(s.events) == 20 and
      s.events.nth(17).name == "retire" and s.events.nth(17).id == 100 and s.events.nth(17).h == 1 and
      s.pos.nth(0).fifo.nth(0).mount == 2
    )
    .then(reportA(0, 1, [bulkKey(0)]))
    .expect(s.pos.nth(0).rows.nth(0).mount == 0 and length(s.pos.nth(0).fifo) == 16)
    .then(reportA(0, 1, [bulkKey(1)]))
    .expect(s.pos.nth(0).rows.nth(0).mount == 2 and length(s.pos.nth(0).fifo) == 15)

  run restoreEvictTest = init
    .then(openA(0))
    .then(reportA(0, 1, bulk(18)))
    .then(18.reps(i => renderA(0, 1, bulkKey(i), false, false)))
    .then(reportA(0, 1, [bulkKey(16), bulkKey(17)]))
    .expect(length(s.pos.nth(0).fifo) == 16 and length(s.events) == 2 + 16 + 0)
    .then(reportA(0, 1, [bulkKey(0)]))
    .expect(
      s.pos.nth(0).rows.nth(0).mount == 1 and length(s.pos.nth(0).fifo) == 16 and
      s.events.select(e => e.name == "retire").length() == 1 and
      s.events.select(e => e.name == "retire").nth(0).id == 101
    )
}
