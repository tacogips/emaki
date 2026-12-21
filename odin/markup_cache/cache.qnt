// State model of odin/markup_cache (design.md "Implementation and replay map").
//
// Ordered records, immutable outcome tokens, reader phases and logical pins,
// independent of the production slot layout except for one deliberate mirror:
// flight slot ids follow the production elect() scan (lowest free slot), so
// the adapter can derive actor-visible flight ids from the actual election.
//
// Replay limits are (count, entry, total) = (2, 18, 27), installed through
// the same private init path the production tests use; public init fixes
// (32, 8 MiB, 16 MiB) and is covered by the native tests and Lean vectors.
// Charges are 0 (negative), 9 and 18 (admissible) and 19 (oversized bypass).
// Four actors request four keys: two bodies ("a"/"b") x two generations.
// Every action records op and all inputs (actor, key, outcome, size class,
// event) in the post-state. Host return/recheck (hostret) and the locked
// resolve are distinct actions; the prepared/staged owner is held by the
// actor across intervening steps. Production transitions are register,
// probe, prepare_flight, resolve_leader, deliver_flight, unpin via deliver,
// invalidate_locked, close_locked and destroy+init (destroy_and_reinit).
//
// Phases: 0 idle, 1 registered, 2 leading, 3 prepared, 4 hostret,
// 5 joined, 6 copyready, 7 waiting, 8 leadercopy, 9 done, 10 hitpin.
// Decisions: 0 pending, 1 done, 2 failed. Outcomes: 0 reply, 1 worker
// failed, 2 temporary, 3 cancelled. Events: 0 none, 1 prepare failure,
// 2 copy failure. Failures and statuses are the production ordinals
// (Failure: None0 Bad_Index1 Out_Of_Memory2 Recursive3 Busy4 Cancelled5
// Closed6 Exhausted7; Status: Text0 Pages1 Unsupported2 Rejected3
// Invalid_Result4 Limited5). hasres marks an actor whose operation produced
// an owned outcome slot that release must account for.
module cache {
  type Qe = { k: int, charge: int, status: int }
  type Flt = {
    used: bool, refs: int, dec: int, fail: int, status: int,
    has_entry: bool, ekey: int, echarge: int, estatus: int, key: int, epoch: int
  }
  type Act = {
    phase: int, key: int, epoch: int, flight: int, fail: int, dstat: int,
    dcharge: int, hasres: bool, ao: int, asize: int, prepfail: int,
    termfail: int, pendstat: int, pendcharge: int, pendfail: int
  }
  type M = {
    epoch: int, closed: bool, ops: int, pins: int, queue: List[Qe],
    active: int, actors: List[Act], flights: List[Flt]
  }

  pure val NCOUNT: int = 2
  pure val NENTRY: int = 18
  pure val NTOTAL: int = 27

  var st: M
  var op: str
  var act: int
  var key: int
  var outc: int
  var sz: int
  var ev: int

  pure val EF: Flt = {
    used: false, refs: 0, dec: 0, fail: 0, status: 0, has_entry: false,
    ekey: -1, echarge: 0, estatus: 0, key: -1, epoch: 0
  }
  pure val EA: Act = {
    phase: 0, key: -1, epoch: 0, flight: -1, fail: 0, dstat: -1,
    dcharge: 0, hasres: false, ao: 0, asize: 0, prepfail: 0, termfail: 0,
    pendstat: -1, pendcharge: 0, pendfail: 0
  }
  pure val FRESH: M = {
    epoch: 0, closed: false, ops: 0, pins: 0, queue: List(), active: -1,
    actors: List(EA, EA, EA, EA), flights: List(EF, EF, EF, EF)
  }

  pure def charge_of(si: int): int =
    if (si == 1) 9 else if (si == 2) 18 else if (si == 3) 19 else 0

  pure def size_idx(c: int): int =
    if (c == 9) 1 else if (c == 18) 2 else if (c == 19) 3 else 0

  pure def qbytes(q: List[Qe]): int =
    q.indices().fold(0, (a, i) => a + q[i].charge)

  pure def qfind(q: List[Qe], k: int): int =
    q.indices().fold(-1, (a, i) => if (a >= 0) a else if (q[i].k == k) i else -1)

  pure def qdrop(q: List[Qe], n: int): List[Qe] =
    q.indices().fold(List(), (acc, i) => if (i >= n) acc.append(q[i]) else acc)

  pure def suffix_bytes(q: List[Qe], n: int): int =
    q.indices().fold(0, (a, i) => if (i >= n) a + q[i].charge else a)

  // Shortest prefix whose removal leaves room for both caps. Quint has no
  // recursion, so this folds over candidate drop counts; -1 (no candidate
  // in range, unreachable for an admissible charge) drops the whole queue.
  pure def plan_drops(q: List[Qe], charge: int): int = {
    val found = q.indices().fold(-1, (a, i) =>
      if (a >= 0) a
      else if (and { q.length() - i < NCOUNT, suffix_bytes(q, i) + charge <= NTOTAL }) i
      else -1)
    if (found >= 0) found else q.length()
  }

  pure def plan_ok(charge: int): bool = charge >= 0 and charge <= NENTRY

  pure def admit_q(q: List[Qe], e: Qe): List[Qe] =
    if (not(plan_ok(e.charge))) q else qdrop(q, plan_drops(q, e.charge)).append(e)

  pure def free_slot(fs: List[Flt]): int =
    fs.indices().fold(-1, (a, i) => if (a >= 0) a else if (not(fs[i].used)) i else -1)

  pure def set_actor(s: M, a: int, na: Act): List[Act] =
    s.actors.indices().fold(List(), (acc, i) => acc.append(if (i == a) na else s.actors[i]))

  pure def set_flight(s: M, slot: int, nf: Flt): List[Flt] =
    s.flights.indices().fold(List(), (acc, i) => acc.append(if (i == slot) nf else s.flights[i]))

  pure def leave_rec(f: Flt): Flt =
    if (f.refs <= 1) { ...f, refs: 0, used: false }
    else { ...f, refs: f.refs - 1 }

  pure def idle_with(s: M, a: int, fv: int): M = {
    ...s, ops: s.ops - 1,
    actors: set_actor(s, a, { ...EA, fail: fv })
  }

  // ---- pure transition mirrors (production index.odin, read-only) ---------------------------------

  pure def probe_next(s: M, a: int, k: int): M =
    if (s.closed or s.actors[a].epoch != s.epoch) {
      idle_with(s, a, if (s.closed) 6 else 5)
    } else if (qfind(s.queue, k) >= 0) {
      val qi = qfind(s.queue, k)
      {
        ...s, pins: s.pins + 1,
        actors: set_actor(s, a, {
          ...s.actors[a], phase: 10, flight: -1,
          pendstat: s.queue[qi].status, pendcharge: s.queue[qi].charge, pendfail: 0
        })
      }
    } else if (s.active < 0) {
      val slot = free_slot(s.flights)
      {
        ...s, active: slot,
        flights: set_flight(s, slot, {
          used: true, refs: 1, dec: 0, fail: 0, status: 0, has_entry: false,
          ekey: -1, echarge: 0, estatus: 0, key: k, epoch: s.epoch
        }),
        actors: set_actor(s, a, { ...s.actors[a], phase: 2, flight: slot })
      }
    } else if (s.flights[s.active].dec == 0
        and s.flights[s.active].epoch == s.epoch and s.flights[s.active].key == k) {
      {
        ...s,
        flights: set_flight(s, s.active, { ...s.flights[s.active], refs: s.flights[s.active].refs + 1 }),
        actors: set_actor(s, a, { ...s.actors[a], phase: 5, flight: s.active })
      }
    } else {
      { ...s, actors: set_actor(s, a, { ...s.actors[a], phase: 7 }) }
    }

  pure def resolve_next(s: M, a: int): M =
    if (s.actors[a].phase != 4) s
    else {
      val ac = s.actors[a]
      val slot = ac.flight
      val fl = s.flights[slot]
      val fin = if (ac.termfail != 0) ac.termfail
        else if (ac.prepfail != 0) ac.prepfail
        else if (ac.ao == 3) 5 else 0
      val can = and { not(s.closed), fl.epoch == s.epoch, fl.dec == 0 }
      val followers = fl.refs - 1
      val bf = { ...fl, key: -1 }
      val nf1 = if (fl.dec == 0) { ...bf, dec: 2, fail: if (s.closed) 6 else 5 } else bf
      val lf1 = if (fl.dec == 0) nf1.fail else fl.fail
      val admitted = and { plan_ok(ac.asize), ac.ao == 0 }
      if (not(can)) {
        {
          ...s, active: if (s.active == slot) -1 else s.active,
          flights: set_flight(s, slot, leave_rec(nf1)),
          actors: set_actor(s, a, { ...ac, phase: 9, flight: -1, fail: lf1, dstat: -1, hasres: false })
        }
      } else if (fin != 0) {
        {
          ...s, active: if (s.active == slot) -1 else s.active,
          flights: set_flight(s, slot, leave_rec({ ...bf, dec: 2, fail: fin })),
          actors: set_actor(s, a, { ...ac, phase: 9, flight: -1, fail: fin, dstat: -1, hasres: false })
        }
      } else if (ac.ao == 2) {
        {
          ...s, active: if (s.active == slot) -1 else s.active,
          flights: set_flight(s, slot, leave_rec({ ...bf, dec: 1, status: 2 })),
          actors: set_actor(s, a, { ...ac, phase: 9, flight: -1, fail: 0, dstat: 2, dcharge: 0, hasres: false })
        }
      } else if (ac.ao == 1) {
        {
          ...s, active: if (s.active == slot) -1 else s.active,
          queue: admit_q(s.queue, { k: ac.key, charge: 0, status: 3 }),
          flights: set_flight(s, slot, leave_rec({ ...bf, dec: 1, status: 3 })),
          actors: set_actor(s, a, { ...ac, phase: 9, flight: -1, fail: 0, dstat: 3, dcharge: 0, hasres: true })
        }
      } else if (admitted or followers > 0) {
        {
          ...s, active: if (s.active == slot) -1 else s.active,
          queue: if (admitted) admit_q(s.queue, { k: ac.key, charge: ac.asize, status: 1 }) else s.queue,
          pins: s.pins + followers + 1,
          flights: set_flight(s, slot, leave_rec({
            ...bf, dec: 1, status: 1, has_entry: followers > 0,
            ekey: if (followers > 0) ac.key else -1,
            echarge: if (followers > 0) ac.asize else 0,
            estatus: if (followers > 0) 1 else 0
          })),
          actors: set_actor(s, a, { ...ac, phase: 8, flight: -1, fail: 0, dstat: -1, hasres: true })
        }
      } else {
        {
          ...s, active: if (s.active == slot) -1 else s.active,
          flights: set_flight(s, slot, leave_rec({ ...bf, dec: 1, status: 1 })),
          actors: set_actor(s, a, {
            ...ac, phase: 9, flight: -1, fail: 0, dstat: 1, dcharge: ac.asize, hasres: true
          })
        }
      }
    }

  pure def wake_next(s: M, a: int): M =
    if (s.actors[a].phase != 5) s
    else {
      val ac = s.actors[a]
      val fl = s.flights[ac.flight]
      if (fl.dec == 0) s
      else {
        ...s,
        flights: set_flight(s, ac.flight, leave_rec(fl)),
        actors: set_actor(s, a, {
          ...ac, phase: 6, flight: -1, pendstat: fl.status,
          pendfail: if (fl.dec == 2) fl.fail else 0,
          pendcharge: if (fl.has_entry) fl.echarge else 0
        })
      }
    }

  pure def deliver_next(s: M, a: int, e: int): M =
    if (not(or { s.actors[a].phase == 6, s.actors[a].phase == 8, s.actors[a].phase == 10 })) s
    else {
      val ac = s.actors[a]
      val has_pin = or {
        and { ac.phase == 6, ac.pendfail == 0, ac.pendstat == 1 },
        ac.phase == 8,
        ac.phase == 10
      }
      val ok_stat = if (ac.phase == 8) 1 else ac.pendstat
      val ok_charge = if (ac.phase == 8) ac.asize else ac.pendcharge
      if (and { ac.phase == 6, ac.pendfail != 0 }) {
        {
          ...s, actors: set_actor(s, a, {
            ...ac, phase: 9, fail: ac.pendfail, dstat: -1, dcharge: 0, hasres: false
          })
        }
      } else if (e == 2) {
        {
          ...s, pins: if (has_pin) s.pins - 1 else s.pins,
          actors: set_actor(s, a, {
            ...ac, phase: 9, fail: 2, dstat: -1, dcharge: 0, hasres: false
          })
        }
      } else {
        {
          ...s, pins: if (has_pin) s.pins - 1 else s.pins,
          actors: set_actor(s, a, {
            ...ac, phase: 9, fail: 0, dstat: ok_stat, dcharge: ok_charge, hasres: ac.hasres
          })
        }
      }
    }

  pure def cancel_active(s: M, fv: int): M =
    if (s.active < 0) s
    else {
      val fl = s.flights[s.active]
      if (fl.dec == 0) { ...s, flights: set_flight(s, s.active, { ...fl, dec: 2, fail: fv }) }
      else s
    }

  // ---- actions ------------------------------------------------------------------------------------

  action keep: bool = all { st' = st }

  action init: bool = all {
    st' = FRESH, op' = "init", act' = 0, key' = 0, outc' = 0, sz' = 0, ev' = 0
  }

  action register(a: int, k: int): bool = {
    val ns = if (st.closed) { ...st, actors: set_actor(st, a, { ...EA, fail: 6 }) }
      else {
        ...st, ops: st.ops + 1,
        actors: set_actor(st, a, { ...EA, phase: 1, key: k, epoch: st.epoch })
      }
    all {
      a >= 0 and a <= 3, k >= 0 and k <= 3, st.actors[a].phase == 0,
      st' = ns, op' = "register", act' = a, key' = k, outc' = 0, sz' = 0, ev' = 0
    }
  }

  action probe(a: int, k: int): bool = {
    val ns = probe_next(st, a, k)
    all {
      a >= 0 and a <= 3, k >= 0 and k <= 3,
      or { st.actors[a].phase == 1, st.actors[a].phase == 7 },
      st.actors[a].key == k,
      st' = ns, op' = "probe", act' = a, key' = k, outc' = 0, sz' = 0, ev' = 0
    }
  }

  action prepare(a: int, k: int, e: int): bool = {
    val pf = if (st.actors[a].flight < 0) 0
      else if (st.flights[st.actors[a].flight].dec != 0) st.flights[st.actors[a].flight].fail
      else if (e == 1) 2 else 0
    all {
      a >= 0 and a <= 3, k >= 0 and k <= 3, or { e == 0, e == 1 },
      st.actors[a].phase == 2, st.actors[a].key == k,
      st' = { ...st, actors: set_actor(st, a, { ...st.actors[a], phase: 3, prepfail: pf }) },
      op' = "prepare", act' = a, key' = k, outc' = 0, sz' = 0, ev' = e
    }
  }

  action hostret(a: int, k: int, o: int, s: int): bool = {
    val tf = if (st.actors[a].flight < 0) 0
      else if (st.flights[st.actors[a].flight].dec != 0) st.flights[st.actors[a].flight].fail else 0
    all {
      a >= 0 and a <= 3, k >= 0 and k <= 3, o >= 0 and o <= 3, s >= 0 and s <= 3,
      st.actors[a].phase == 3, st.actors[a].key == k,
      or { o != 0, and { s >= 1, s <= 3 } },
      or { o == 0, s == 0 },
      st' = { ...st, actors: set_actor(st, a, {
        ...st.actors[a], phase: 4, ao: o, asize: charge_of(s), termfail: tf
      }) },
      op' = "hostret", act' = a, key' = k, outc' = o, sz' = s, ev' = 0
    }
  }

  action resolve(a: int, k: int, o: int, s: int): bool = {
    val ns = resolve_next(st, a)
    all {
      a >= 0 and a <= 3, k >= 0 and k <= 3,
      st.actors[a].phase == 4, st.actors[a].key == k,
      st.actors[a].ao == o, st.actors[a].asize == charge_of(s),
      st' = ns, op' = "resolve", act' = a, key' = k, outc' = o, sz' = s, ev' = 0
    }
  }

  action wake(a: int, k: int): bool = {
    val ns = wake_next(st, a)
    all {
      a >= 0 and a <= 3, k >= 0 and k <= 3,
      st.actors[a].phase == 5, st.actors[a].key == k,
      st' = ns, op' = "wake", act' = a, key' = k, outc' = 0, sz' = 0, ev' = 0
    }
  }

  action deliver(a: int, k: int, e: int): bool = {
    val ns = deliver_next(st, a, e)
    all {
      a >= 0 and a <= 3, k >= 0 and k <= 3, or { e == 0, e == 2 },
      or { st.actors[a].phase == 6, st.actors[a].phase == 8, st.actors[a].phase == 10 },
      st.actors[a].key == k,
      st' = ns, op' = "deliver", act' = a, key' = k, outc' = 0, sz' = 0, ev' = e
    }
  }

  action release(a: int, k: int): bool = all {
    a >= 0 and a <= 3, k >= 0 and k <= 3,
    st.actors[a].phase == 9, st.actors[a].key == k,
    st' = { ...st, ops: st.ops - 1, actors: set_actor(st, a, EA) },
    op' = "release", act' = a, key' = k, outc' = 0, sz' = 0, ev' = 0
  }

  action invalidate: bool = all {
    not(st.closed),
    st' = { ...cancel_active(st, 5), epoch: st.epoch + 1, queue: List() },
    op' = "invalidate", act' = 0, key' = 0, outc' = 0, sz' = 0, ev' = 0
  }

  action close: bool = all {
    not(st.closed),
    st' = { ...cancel_active(st, 6), closed: true, queue: List() },
    op' = "close", act' = 0, key' = 0, outc' = 0, sz' = 0, ev' = 0
  }

  action destroy_and_reinit: bool = all {
    st.closed, st.ops == 0, st.active == -1, st.pins == 0,
    st.actors.indices().forall(i => st.actors[i].phase == 0),
    st' = FRESH,
    op' = "destroy_and_reinit", act' = 0, key' = 0, outc' = 0, sz' = 0, ev' = 0
  }

  action check_that(p: bool): bool = all {
    p, keep, op' = "assert", act' = 0, key' = 0, outc' = 0, sz' = 0, ev' = 0
  }

  action step: bool = {
    nondet a = oneOf(0.to(3))
    nondet k = oneOf(0.to(3))
    nondet o = oneOf(0.to(3))
    nondet s = oneOf(0.to(3))
    nondet e = oneOf(0.to(2))
    any {
      register(a, k),
      probe(a, k),
      prepare(a, k, e),
      hostret(a, k, o, s),
      resolve(a, k, o, s),
      wake(a, k),
      deliver(a, k, e),
      release(a, k),
      invalidate,
      close,
      destroy_and_reinit
    }
  }

  // Guided driver used only by the reachability witnesses. Unguided random
  // steps rarely line up the actor, key, outcome and size arguments needed to
  // reach a queued entry. This driver reuses the very same actions but derives
  // the key and outcome arguments from the chosen actor, so every witness is
  // reachable by simulation instead of only by directed traces.
  action drive: bool = {
    nondet a = oneOf(0.to(3))
    nondet k = oneOf(0.to(3))
    nondet o = oneOf(0.to(3))
    nondet s = oneOf(0.to(3))
    nondet e = oneOf(0.to(2))
    // Invalidate and close are always enabled, so ungated they would take most
    // early steps and close the cache before any entry is admitted. The draw
    // g keeps each of them rare while the reader actions stay uniform.
    nondet g = oneOf(0.to(31))
    val ak = st.actors[a].key
    // Derive arguments that satisfy each action guard so the chosen actor
    // always has an enabled step and a sample never stops on a bad draw.
    val pe = e % 2
    val de = if (e == 1) 0 else e
    val hs = if (o == 0) 1 + (s % 3) else 0
    val rs = size_idx(st.actors[a].asize)
    any {
      register(a, k),
      probe(a, ak),
      prepare(a, ak, pe),
      hostret(a, ak, o, hs),
      resolve(a, ak, st.actors[a].ao, rs),
      wake(a, ak),
      deliver(a, ak, de),
      release(a, ak),
      all { g == 0, invalidate },
      all { g == 1, close },
      destroy_and_reinit
    }
  }

  // ---- invariants -----------------------------------------------------------------------------------

  val ops_count = st.actors.indices().fold(0, (acc, i) => if (st.actors[i].phase >= 1) acc + 1 else acc)

  val safe = and {
    st.queue.length() <= NCOUNT,
    qbytes(st.queue) <= NTOTAL,
    st.queue.indices().forall(i => st.queue[i].charge <= NENTRY),
    st.queue.indices().forall(i => st.queue.indices().forall(j =>
      or { i >= j, st.queue[i].k != st.queue[j].k })),
    or { st.active == -1, st.flights[st.active].used },
    st.ops == ops_count,
    st.pins >= 0,
    st.flights.indices().forall(i => or { not(st.flights[i].used), st.flights[i].refs >= 1 }),
    st.epoch >= 0
  }

  // ---- reachability witnesses (each is expected to be violated) -----------------------------------

  val no_queue = st.queue.length() == 0
  val no_flight = st.flights.indices().forall(i => not(st.flights[i].used))
  val no_pins = st.pins == 0
  val no_closed = not(st.closed)
  val no_rejected = st.queue.indices().forall(i => st.queue[i].status != 3)
  val no_epoch = st.epoch == 0

  // ---- directed traces ------------------------------------------------------------------------------

  // Prime a negative k1, park a cold k0 leader with a joined duplicate, and
  // finish the warm k1 hit while the cold job is still in flight.
  run warmHitTest = {
    init
      .then(register(0, 1)).then(probe(0, 1)).then(prepare(0, 1, 0))
      .then(hostret(0, 1, 1, 0)).then(resolve(0, 1, 1, 0)).then(release(0, 1))
      .then(register(0, 0)).then(probe(0, 0)).then(prepare(0, 0, 0)).then(hostret(0, 0, 0, 1))
      .then(register(1, 0)).then(probe(1, 0))
      .then(register(2, 1)).then(probe(2, 1)).then(deliver(2, 1, 0)).then(release(2, 1))
      .then(check_that(and {
        st.queue == List({ k: 1, charge: 0, status: 3 }),
        st.pins == 0, st.active >= 0,
        st.actors[0].phase == 4, st.actors[1].phase == 5
      }))
      .then(resolve(0, 0, 0, 1)).then(wake(1, 0))
      .then(deliver(1, 0, 0)).then(deliver(0, 0, 0))
      .then(check_that(and {
        st.queue == List({ k: 1, charge: 0, status: 3 }, { k: 0, charge: 9, status: 1 }),
        st.actors[0].dstat == 1, st.actors[0].dcharge == 9,
        st.actors[1].dstat == 1, st.actors[1].dcharge == 9, st.pins == 0
      }))
      .then(release(0, 0)).then(release(1, 0))
  }

  // Pin the oldest negative, evict it by count with a third negative, and
  // keep delivering the pinned entry afterwards.
  run countEvictionPinTest = {
    init
      .then(register(0, 0)).then(probe(0, 0)).then(prepare(0, 0, 0))
      .then(hostret(0, 0, 1, 0)).then(resolve(0, 0, 1, 0)).then(release(0, 0))
      .then(register(0, 1)).then(probe(0, 1)).then(prepare(0, 1, 0))
      .then(hostret(0, 1, 1, 0)).then(resolve(0, 1, 1, 0)).then(release(0, 1))
      .then(register(1, 0)).then(probe(1, 0))
      .then(register(0, 2)).then(probe(0, 2)).then(prepare(0, 2, 0))
      .then(hostret(0, 2, 1, 0)).then(resolve(0, 2, 1, 0)).then(release(0, 2))
      .then(check_that(and {
        st.queue == List({ k: 1, charge: 0, status: 3 }, { k: 2, charge: 0, status: 3 }),
        st.pins == 1, st.actors[1].phase == 10
      }))
      .then(deliver(1, 0, 0))
      .then(check_that(and { st.actors[1].dstat == 3, st.pins == 0 }))
      .then(release(1, 0))
  }

  // Inserting 18 after 18 evicts by bytes although the count has space.
  run byteEvictionTest = {
    init
      .then(register(0, 0)).then(probe(0, 0)).then(prepare(0, 0, 0))
      .then(hostret(0, 0, 0, 2)).then(resolve(0, 0, 0, 2)).then(deliver(0, 0, 0)).then(release(0, 0))
      .then(register(0, 1)).then(probe(0, 1)).then(prepare(0, 1, 0))
      .then(hostret(0, 1, 0, 2)).then(resolve(0, 1, 0, 2)).then(deliver(0, 1, 0))
      .then(check_that(and {
        st.queue == List({ k: 1, charge: 18, status: 1 }),
        qbytes(st.queue) == 18
      }))
      .then(release(0, 1))
  }

  // Two readers of one oversized (19) publication: shared, never indexed.
  run oversizedJoinTest = {
    init
      .then(register(0, 0)).then(probe(0, 0)).then(prepare(0, 0, 0)).then(hostret(0, 0, 0, 3))
      .then(register(1, 0)).then(probe(1, 0))
      .then(resolve(0, 0, 0, 3)).then(wake(1, 0))
      .then(deliver(1, 0, 0)).then(deliver(0, 0, 0))
      .then(check_that(and {
        st.queue.length() == 0,
        st.actors[0].dstat == 1, st.actors[0].dcharge == 19,
        st.actors[1].dstat == 1, st.actors[1].dcharge == 19, st.pins == 0
      }))
      .then(release(0, 0)).then(release(1, 0))
  }

  // A success staged after the host recheck is discarded by invalidation
  // before resolve; the follower is cancelled and a fresh cycle publishes.
  run stalePublicationTest = {
    init
      .then(register(0, 0)).then(probe(0, 0)).then(prepare(0, 0, 0)).then(hostret(0, 0, 0, 1))
      .then(register(1, 0)).then(probe(1, 0))
      .then(invalidate)
      .then(resolve(0, 0, 0, 1))
      .then(check_that(and {
        st.queue.length() == 0, st.actors[0].fail == 5, st.active == -1
      }))
      .then(wake(1, 0)).then(deliver(1, 0, 0))
      .then(check_that(and { st.actors[1].fail == 5 }))
      .then(release(0, 0)).then(release(1, 0))
      .then(register(0, 0)).then(probe(0, 0)).then(prepare(0, 0, 0))
      .then(hostret(0, 0, 0, 1)).then(resolve(0, 0, 0, 1)).then(deliver(0, 0, 0))
      .then(check_that(and { st.queue == List({ k: 0, charge: 9, status: 1 }) }))
      .then(release(0, 0))
  }

  // Cancellation releases the joined waiter before the leader resolves.
  run cancelledWaiterTest = {
    init
      .then(register(0, 0)).then(probe(0, 0)).then(prepare(0, 0, 0)).then(hostret(0, 0, 0, 1))
      .then(register(1, 0)).then(probe(1, 0))
      .then(invalidate)
      .then(wake(1, 0)).then(deliver(1, 0, 0))
      .then(check_that(and { st.actors[1].fail == 5, st.actors[0].phase == 4 }))
      .then(resolve(0, 0, 0, 1))
      .then(check_that(and { st.actors[0].fail == 5, st.queue.length() == 0 }))
      .then(release(0, 0)).then(release(1, 0))
  }

  // Close wakes the joined reader as Closed, the late leader is discarded,
  // everything drains, and destroy+init publishes afresh.
  run closeDrainTest = {
    init
      .then(register(0, 0)).then(probe(0, 0)).then(prepare(0, 0, 0)).then(hostret(0, 0, 0, 1))
      .then(register(1, 0)).then(probe(1, 0))
      .then(close)
      .then(wake(1, 0)).then(deliver(1, 0, 0))
      .then(check_that(and { st.actors[1].fail == 6, st.closed }))
      .then(resolve(0, 0, 0, 1))
      .then(check_that(and { st.actors[0].fail == 6 }))
      .then(release(0, 0)).then(release(1, 0))
      .then(destroy_and_reinit)
      .then(check_that(and { not(st.closed), st.epoch == 0, st.queue.length() == 0 }))
      .then(register(0, 0)).then(probe(0, 0)).then(prepare(0, 0, 0))
      .then(hostret(0, 0, 0, 1)).then(resolve(0, 0, 0, 1)).then(deliver(0, 0, 0)).then(release(0, 0))
  }

  // A different-key waiter survives a spurious recheck, then retries and
  // becomes the next single leader after the first flight resolves.
  run differentKeyRetryTest = {
    init
      .then(register(0, 0)).then(probe(0, 0)).then(prepare(0, 0, 0)).then(hostret(0, 0, 0, 1))
      .then(register(1, 1)).then(probe(1, 1))
      .then(check_that(and { st.actors[1].phase == 7 }))
      .then(probe(1, 1))
      .then(check_that(and { st.actors[1].phase == 7 }))
      .then(resolve(0, 0, 0, 1)).then(deliver(0, 0, 0))
      .then(probe(1, 1))
      .then(check_that(and { st.actors[1].phase == 2 }))
      .then(prepare(1, 1, 0)).then(hostret(1, 1, 0, 1)).then(resolve(1, 1, 0, 1)).then(deliver(1, 1, 0))
      .then(check_that(and {
        st.queue == List({ k: 0, charge: 9, status: 1 }, { k: 1, charge: 9, status: 1 })
      }))
      .then(release(0, 0)).then(release(1, 1))
  }

  // A deterministic worker failure is cached status-only per key.
  run workerFailedCachedTest = {
    init
      .then(register(0, 0)).then(probe(0, 0)).then(prepare(0, 0, 0))
      .then(hostret(0, 0, 1, 0)).then(resolve(0, 0, 1, 0)).then(release(0, 0))
      .then(register(1, 0)).then(probe(1, 0)).then(deliver(1, 0, 0))
      .then(check_that(and {
        st.actors[1].dstat == 3, st.actors[1].dcharge == 0,
        st.queue == List({ k: 0, charge: 0, status: 3 })
      }))
      .then(release(1, 0))
  }

  // A temporary failure is visible to its flight only and never indexed.
  run temporaryRetryTest = {
    init
      .then(register(0, 0)).then(probe(0, 0)).then(prepare(0, 0, 0))
      .then(hostret(0, 0, 2, 0)).then(resolve(0, 0, 2, 0))
      .then(check_that(and { st.actors[0].dstat == 2, st.queue.length() == 0 }))
      .then(release(0, 0))
      .then(register(0, 0)).then(probe(0, 0)).then(prepare(0, 0, 0))
      .then(hostret(0, 0, 0, 1)).then(resolve(0, 0, 0, 1)).then(deliver(0, 0, 0))
      .then(check_that(and { st.queue == List({ k: 0, charge: 9, status: 1 }) }))
      .then(release(0, 0))
  }

  // A leader copy failure after admission is local: the entry stays ready.
  run copyFailureTest = {
    init
      .then(register(0, 0)).then(probe(0, 0)).then(prepare(0, 0, 0))
      .then(hostret(0, 0, 0, 1)).then(resolve(0, 0, 0, 1)).then(deliver(0, 0, 2))
      .then(check_that(and {
        st.actors[0].fail == 2, st.pins == 0,
        st.queue == List({ k: 0, charge: 9, status: 1 })
      }))
      .then(release(0, 0))
      .then(register(1, 0)).then(probe(1, 0)).then(deliver(1, 0, 0))
      .then(check_that(and { st.actors[1].dstat == 1, st.actors[1].dcharge == 9 }))
      .then(release(1, 0))
  }

  // Key preparation failure resolves the flight as Out_Of_Memory and frees
  // the single provider slot for a fresh publication.
  run prepareFailureTest = {
    init
      .then(register(0, 0)).then(probe(0, 0)).then(prepare(0, 0, 1))
      .then(hostret(0, 0, 0, 1)).then(resolve(0, 0, 0, 1))
      .then(check_that(and {
        st.actors[0].fail == 2, st.queue.length() == 0, st.active == -1
      }))
      .then(release(0, 0))
      .then(register(0, 0)).then(probe(0, 0)).then(prepare(0, 0, 0))
      .then(hostret(0, 0, 0, 1)).then(resolve(0, 0, 0, 1)).then(deliver(0, 0, 0)).then(release(0, 0))
  }
}
