// Bounded, implementation-independent model of the odin/page_images publication,
// lease, cancellation and release protocol.
//
// Two pages, three lease slots, tokens as cancellation cells (cell 0 is the nil token that
// is never cancelled, fresh cells get new ids), and distinguishable immutable generations.
// Every publication attempt (successful or not) consumes the next generation id and records
// it in its inputs. A lease slot holds the generation it acquired; an independent frozen
// record of each acquisition lets `leaseStable` detect any mutation of a held lease.
//
// Each post-state records the operation ("init" first) with ALL of its inputs, the whole
// state and the operation's outputs, so every invariant is checkable on one state. The Odin
// replay feeds only the decoded inputs to the public deck and page operations and compares
// every observable, including the set of reclaimed generation ids, which it derives from a
// per-publication tracking allocator.
//
// Scope: a model of the protocol. It says nothing about decoding, pixels beyond the
// outcome class, threads, or allocator internals; those are Odin tests.
module images {
  type Lease = { gen: int, page: int }

  pure val PAGES: Set[int] = Set(0, 1)
  pure val RPAGES: Set[int] = Set(0, 1, 2)
  pure val SLOTS: Set[int] = Set(0, 1, 2)
  pure val KINDS: Set[str] = Set("ok", "invalid", "oom")
  pure val WIDTHS: Set[int] = Set(0, 1, 99)
  pure val GMAX: int = 8
  pure val TMAX: int = 3
  pure val NOLEASE: Lease = { gen: 0, page: 0 }

  // inputs of the last operation
  var op: str
  var in_page: int
  var in_gen: int
  var in_slot: int
  var in_kind: str
  var in_tok: int
  var in_w: int
  // state
  var open: bool
  var cur: int -> int
  var meta: int -> bool
  var nextGen: int
  var alive: Set[int]
  var reclaimed: Set[int]
  var leases: int -> Lease
  var frozen: int -> Lease
  var toks: Set[int]
  var tok_next: int
  // outputs
  var status: str
  var out_px: bool
  var out_read: int
  // pre-state snapshots for rollback and monotonicity invariants
  var prev_cur: int -> int
  var prev_alive: Set[int]
  var prev_toks: Set[int]

  pure def referenced(g: int, c: int -> int, ls: int -> Lease, o: bool): bool =
    (o and c.keys().exists(p => c.get(p) == g)) or ls.keys().exists(s => ls.get(s).gen == g)

  // One transition. a1 is the set of live generations before reclamation; every generation
  // that is no longer referenced by a slot (while open) or by a lease is reclaimed here.
  action trans(nop: str, pg: int, g: int, sl: int, kd: str, tk: int, w: int,
               ncur: int -> int, nmeta: int -> bool, nnext: int, a1: Set[int],
               nleases: int -> Lease, nfrozen: int -> Lease, ntoks: Set[int], ntn: int,
               nstatus: str, npx: bool, nread: int, nopen: bool): bool = {
    val gone = a1.filter(x => not(referenced(x, ncur, nleases, nopen)))
    all {
      op' = nop,
      in_page' = pg,
      in_gen' = g,
      in_slot' = sl,
      in_kind' = kd,
      in_tok' = tk,
      in_w' = w,
      open' = nopen,
      cur' = ncur,
      meta' = nmeta,
      nextGen' = nnext,
      alive' = a1.exclude(gone),
      reclaimed' = reclaimed.union(gone),
      leases' = nleases,
      frozen' = nfrozen,
      toks' = ntoks,
      tok_next' = ntn,
      status' = nstatus,
      out_px' = npx,
      out_read' = nread,
      prev_cur' = cur,
      prev_alive' = alive,
      prev_toks' = toks,
    }
  }

  action init: bool = all {
    op' = "init",
    in_page' = 0,
    in_gen' = 0,
    in_slot' = 0,
    in_kind' = "",
    in_tok' = 0,
    in_w' = 0,
    open' = true,
    cur' = PAGES.mapBy(p => 0),
    meta' = PAGES.mapBy(p => false),
    nextGen' = 1,
    alive' = Set(),
    reclaimed' = Set(),
    leases' = SLOTS.mapBy(s => NOLEASE),
    frozen' = SLOTS.mapBy(s => NOLEASE),
    toks' = Set(),
    tok_next' = 1,
    status' = "ok",
    out_px' = false,
    out_read' = 0,
    prev_cur' = PAGES.mapBy(p => 0),
    prev_alive' = Set(),
    prev_toks' = Set(),
  }

  // Publication attempt: "ok" replaces the page's layer, "invalid" (validation failure)
  // and "oom" (allocator refusal) leave everything unchanged. A replaced generation stays
  // alive exactly while a lease holds it.
  action doPublish(pg: int, g: int, kd: str): bool = {
    val ok = kd == "ok"
    val ncur = if (ok) cur.set(pg, g) else cur
    val a1 = if (ok) alive.union(Set(g)) else alive
    val nmeta = if (ok) meta.set(pg, true) else meta
    // MUTATION_POINT: held leases keep their generation across a replacement
    val publishLeases = leases
    all {
      open,
      g == nextGen,
      g <= GMAX,
      PAGES.contains(pg),
      KINDS.contains(kd),
      trans("publish", pg, g, 0, kd, 0, 0, ncur, nmeta, nextGen + 1, a1, publishLeases, frozen, toks, tok_next, kd, false, 0, open),
    }
  }

  action doAcquire(pg: int, s: int): bool = {
    val g = cur.get(pg)
    val has = g != 0
    val rec: Lease = { gen: g, page: pg }
    all {
      open,
      PAGES.contains(pg),
      SLOTS.contains(s),
      leases.get(s).gen == 0,
      trans("acquire", pg, 0, s, "", 0, 0, cur, meta, nextGen, alive,
            if (has) leases.set(s, rec) else leases,
            if (has) frozen.set(s, rec) else frozen,
            toks, tok_next, if (has) "ok" else "absent", false, 0, open),
    }
  }

  // Reading a held lease remains possible after close.
  action doRead(s: int): bool = all {
    SLOTS.contains(s),
    leases.get(s).gen != 0,
    trans("read", leases.get(s).page, 0, s, "", 0, 0, cur, meta, nextGen, alive, leases, frozen, toks, tok_next, "ok", false, leases.get(s).gen, open),
  }

  action doRelease(s: int): bool = all {
    SLOTS.contains(s),
    leases.get(s).gen != 0,
    trans("release", leases.get(s).page, 0, s, "", 0, 0, cur, meta, nextGen, alive, leases.set(s, NOLEASE), frozen.set(s, NOLEASE), toks, tok_next, "ok", false, 0, open),
  }

  action doCancel(tk: int): bool = all {
    tk >= 1,
    tk < tok_next,
    trans("cancel", 0, 0, 0, "", tk, 0, cur, meta, nextGen, alive, leases, frozen, toks.union(Set(tk)), tok_next, "ok", false, 0, open),
  }

  // A fresh token is a new cell; no cell is ever reset.
  action doFresh: bool = all {
    tok_next < TMAX,
    trans("fresh", 0, 0, 0, "", tok_next, 0, cur, meta, nextGen, alive, leases, frozen, toks, tok_next + 1, "ok", false, 0, open),
  }

  // Render outcome classes in precedence order: cancelled, bad page, zero axis (a backend
  // error), over a limit (a resource overflow), otherwise pixels.
  action doRender(pg: int, tk: int, w: int): bool = {
    val st =
      if (toks.contains(tk)) "cancelled"
      else if (pg == 2) "range"
      else if (w == 0) "backend"
      else if (w >= 99) "overflow"
      else "ok"
    all {
      open,
      RPAGES.contains(pg),
      WIDTHS.contains(w),
      tk == 0 or (tk >= 1 and tk < tok_next),
      trans("render", pg, 0, 0, "", tk, w, cur, meta, nextGen, alive, leases, frozen, toks, tok_next, st, st == "ok", 0, open),
    }
  }

  // Close detaches every slot reference. Held leases stay readable and releasable.
  action doClose: bool = all {
    open,
    trans("close", 0, 0, 0, "", 0, 0, PAGES.mapBy(p => 0), PAGES.mapBy(p => false), nextGen, alive, leases, frozen, toks, tok_next, "ok", false, 0, false),
  }

  // Terminal no-op after closure and draining, so the model cannot deadlock.
  action doIdle: bool = all {
    not(open),
    SLOTS.forall(s => leases.get(s).gen == 0),
    trans("idle", 0, 0, 0, "", 0, 0, cur, meta, nextGen, alive, leases, frozen, toks, tok_next, "ok", false, 0, open),
  }

  action stepPublish = {
    nondet pg = PAGES.oneOf()
    nondet kd = KINDS.oneOf()
    doPublish(pg, nextGen, kd)
  }

  action stepAcquire = {
    nondet pg = PAGES.oneOf()
    nondet s = SLOTS.oneOf()
    doAcquire(pg, s)
  }

  action stepRead = {
    nondet s = SLOTS.oneOf()
    doRead(s)
  }

  action stepRelease = {
    nondet s = SLOTS.oneOf()
    doRelease(s)
  }

  action stepCancel = {
    nondet tk = 1.to(TMAX).oneOf()
    doCancel(tk)
  }

  action stepRender = {
    nondet pg = RPAGES.oneOf()
    nondet tk = 0.to(TMAX).oneOf()
    nondet w = WIDTHS.oneOf()
    doRender(pg, tk, w)
  }

  action step = any {
    stepPublish,
    stepAcquire,
    stepRead,
    stepRelease,
    stepCancel,
    doFresh,
    stepRender,
    doClose,
    doIdle,
  }

  // ---- invariants, written independently of the implementation ----

  // Every occupied lease still equals the independent record taken at acquisition.
  val leaseStable = SLOTS.forall(s => leases.get(s).gen == 0 or leases.get(s) == frozen.get(s))

  // Metadata (has_ocr) agrees with the presence of the current layer.
  val metaAgrees = PAGES.forall(p => meta.get(p) == (cur.get(p) != 0))

  // Nothing referenced is reclaimed; nothing unreferenced stays alive; ids are unique.
  val noPremature = and {
    alive.intersect(reclaimed) == Set(),
    PAGES.forall(p => cur.get(p) == 0 or alive.contains(cur.get(p))),
    SLOTS.forall(s => leases.get(s).gen == 0 or alive.contains(leases.get(s).gen)),
  }
  val noLeak = alive.forall(g => referenced(g, cur, leases, open))
  val idsBounded = alive.union(reclaimed).forall(g => g >= 1 and g < nextGen)

  // A failed publication changes neither the current layers nor the live generations.
  val rollbackOk = (op == "publish" and status != "ok") implies (cur == prev_cur and alive == prev_alive)

  // Cancellation of a cell is one way.
  val cancelOneWay = prev_toks.subseteq(toks)

  // No pixels accompany an error.
  val noPixelsOnError = out_px implies (op == "render" and status == "ok")

  val safe = and {
    leaseStable,
    metaAgrees,
    noPremature,
    noLeak,
    idsBounded,
    rollbackOk,
    cancelOneWay,
    noPixelsOnError,
  }

  // ---- directed runs: each must succeed and together witness every action and outcome ----

  // Two leases on A, failed publications (invalid then oom), successful B, a B lease,
  // close, a read after close and staggered drops, ending in the terminal idle.
  run twoLeasesFailedThenSuccessTest = init
    .then(doPublish(0, 1, "ok"))
    .then(doAcquire(0, 0))
    .then(doAcquire(0, 1))
    .then(doPublish(0, 2, "invalid"))
    .then(doPublish(0, 3, "oom"))
    .then(doPublish(0, 4, "ok"))
    .then(doAcquire(0, 2))
    .then(doRead(0))
    .then(doClose)
    .then(doRead(2))
    .then(doRelease(0))
    .then(doRelease(1))
    .then(doRelease(2))
    .then(doIdle)

  // An absent acquisition, then an unleased replacement on the second page that is
  // reclaimed immediately, a render and a close that reclaims the rest.
  run unleasedReplacementTest = init
    .then(doAcquire(0, 0))
    .then(doPublish(1, 1, "ok"))
    .then(doPublish(1, 2, "ok"))
    .then(doRender(1, 0, 1))
    .then(doClose)
    .then(doIdle)

  // A pre-cancelled token with an invalid page and a zero axis is Cancelled; a fresh
  // token then renders successfully.
  run cancelInvalidThenFreshTest = init
    .then(doPublish(0, 1, "ok"))
    .then(doFresh)
    .then(doCancel(1))
    .then(doRender(2, 1, 0))
    .then(doFresh)
    .then(doRender(0, 2, 1))
    .then(doClose)
    .then(doIdle)

  // Every non-cancelled render outcome class.
  run renderOutcomesTest = init
    .then(doPublish(0, 1, "ok"))
    .then(doRender(0, 0, 0))
    .then(doRender(0, 0, 99))
    .then(doRender(2, 0, 1))
    .then(doRender(0, 0, 1))
    .then(doClose)
    .then(doIdle)

  // Close with a held lease, then read and release it.
  run closeThenReleaseTest = init
    .then(doPublish(0, 1, "ok"))
    .then(doAcquire(0, 0))
    .then(doClose)
    .then(doRead(0))
    .then(doRelease(0))
    .then(doIdle)
}
