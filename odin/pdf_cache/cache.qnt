// Bounded, implementation-independent model of odin/pdf_cache core.odin.
//
// Two consumers either share source 1 or use sources 1 and 2. Keys range over both sources,
// pages 0..1, both LODs and widths 1..2; the byte weight of a completed key is chosen from
// BYTES. Capacity is (2 entries, 4 bytes) or (3 entries, 5 bytes). A job's generation is the
// clock tick that started it; completions and failures pick any generation 0..CLOCKMAX, so
// delayed old tickets are exercised. Gets and starts advance a clock bounded by CLOCKMAX.
//
// A released slot can register again. Consumer IDs are issued in registration order and
// never reused; a release naming a slot's previous ID must change nothing.
//
// Lod: 0 Thumbnail, 1 Page. Drop reason: 0 Lru, 1 Demand_Pressure, 2 Source_Released.
//
// Each post-state records the operation ("init" first) with ALL of its inputs, the whole
// state and the operation's outputs, so every invariant is checkable on one state. The Odin
// replay feeds only the decoded inputs to the public core and compares every observable.
//
// Scope: a bounded model of the single-writer policy. It says nothing about threads,
// allocation, Page_Source behavior or Metal; those are Odin tests.
module cache {
  type Key = { src: int, pg: int, lod: int, w: int }
  type Cn = { alive: bool, vis: bool, dem: Set[Key] }
  type Ent = { key: Key, gen: int, bytes: int, age: int, painted: bool }
  type Jb = { key: Key, gen: int }
  type Dr = { key: Key, gen: int, reason: int }
  type St = {
    n: int, bb: int, srcs: List[int], cons: List[Cn], ents: List[Ent], jobs: Set[Jb],
    deferred: Set[Key], drops: List[Dr], delivered: List[Dr], discarded: Set[int],
    gone: Set[int], painted: Set[int], cancelled: Set[int], clock: int, live: int,
    ids: List[int], old_ids: List[int], next_id: int, order: List[int]
  }
  type Out = { st: St, jobs: List[Jb], adm: str, look: str }
  type Lp = { s: St, done: bool, refused: bool }

  pure val CLOCKMAX: int = 14
  pure val BYTES: Set[int] = Set(1, 2, 3, 5)

  pure def mk(s: int, p: int, l: int, w: int): Key = { src: s, pg: p, lod: l, w: w }
  pure val NOKEY: Key = mk(0, 0, 0, 0)

  pure val KEYS: Set[Key] =
    Set(1, 2).fold(Set(), (a1, s) =>
      Set(0, 1).fold(a1, (a2, p) =>
        Set(0, 1).fold(a2, (a3, l) =>
          Set(1, 2).fold(a3, (a4, w) => a4.union(Set(mk(s, p, l, w)))))))

  pure val KA: Key = mk(1, 0, 0, 1)
  pure val KB: Key = mk(1, 0, 1, 1)
  pure val KC: Key = mk(1, 1, 0, 2)
  pure val KD: Key = mk(2, 0, 0, 1)
  pure val KE: Key = mk(1, 1, 1, 2)

  pure val DEMS: Set[Set[Key]] = Set(
    Set(),
    Set(KA),
    Set(KA, KB),
    Set(KA, KB, KC),
    Set(KA, KD),
    Set(KD, KE),
    Set(KC, KE),
    Set(KB, KC, KE)
  )

  pure val SRCS: Set[List[int]] = Set([1, 1], [1, 2])
  pure val CFGS: Set[{ n: int, bb: int }] = Set({ n: 2, bb: 4 }, { n: 3, bb: 5 })

  var op: str
  var in_c: int
  var in_keys: Set[Key]
  var in_vis: bool
  var in_key: Key
  var in_gen: int
  var in_bytes: int
  var cfg_n: int
  var cfg_b: int
  var srcs: List[int]
  var cons: List[Cn]
  var ents: List[Ent]
  var jobs: Set[Jb]
  var deferred: Set[Key]
  var drops: List[Dr]
  var delivered: List[Dr]
  var discarded: Set[int]
  var gone: Set[int]
  var painted: Set[int]
  var cancelled: Set[int]
  var clock: int
  var live: int
  var ids: List[int]        // the ID each slot was last registered under
  var old_ids: List[int]    // the ID it held before that release (0: never released)
  var next_id: int          // IDs issued so far
  var order: List[int]      // live slots in registration order
  var out_jobs: List[Jb]
  var out_adm: str
  var out_look: str

  // ----- pure helpers -----

  pure def rank(k: Key): int = k.src * 1000 + k.pg * 100 + k.w * 10 + k.lod

  pure def uni(cs: List[Cn]): Set[Key] =
    cs.foldl(Set(), (a, c) => if (c.alive and c.vis) a.union(c.dem) else a)

  pure def ekeys(es: List[Ent]): Set[Key] = es.foldl(Set(), (a, e) => a.union(Set(e.key)))
  pure def jkeys(js: Set[Jb]): Set[Key] = js.fold(Set(), (a, j) => a.union(Set(j.key)))
  pure def has_key(es: List[Ent], k: Key): bool = es.foldl(false, (a, e) => a or e.key == k)
  pure def sum_bytes(es: List[Ent]): int = es.foldl(0, (a, e) => a + e.bytes)
  pure def wrap(s: St): Out = { st: s, jobs: List(), adm: "", look: "" }

  // Jobs that left the union are cancelled and detached; deferrals are intersected with the
  // union and lose the changed consumer's keys; a resident leaving the union clears them all.
  pure def settle(s: St, oldu: Set[Key], own: Set[Key]): St = {
    val u = uni(s.cons)
    val dead = s.jobs.filter(j => not(u.contains(j.key)))
    val left = ekeys(s.ents).filter(k => oldu.contains(k) and not(u.contains(k))).size() > 0
    val kept = s.deferred.filter(k => u.contains(k) and not(own.contains(k)))
    {
      ...s,
      jobs: s.jobs.exclude(dead),
      cancelled: s.cancelled.union(dead.map(j => j.gen)),
      deferred: if (left) Set() else kept
    }
  }

  pure def do_demand(s: St, c: int, ks: Set[Key]): St = {
    val cn = s.cons.nth(c)
    if (not(cn.alive)) s
    else {
      val nw = ks.filter(k => k.src == s.srcs.nth(c))
      if (nw == cn.dem) s
      else {
        val oldu = uni(s.cons)
        val s2 = { ...s, cons: s.cons.replaceAt(c, { alive: cn.alive, vis: cn.vis, dem: nw }) }
        settle(s2, oldu, cn.dem.union(nw))
      }
    }
  }

  // Full withdrawal: empty only slot c's demand (even when hidden), cancel jobs
  // outside the new union, and keep exactly the deferrals still in it. No global
  // retry reset when a resident leaves the union. Released or empty slots are no-ops.
  pure def do_withdraw(s: St, c: int): St = {
    val cn = s.cons.nth(c)
    if (not(cn.alive) or cn.dem == Set()) s
    else {
      val s2 = { ...s, cons: s.cons.replaceAt(c, { alive: cn.alive, vis: cn.vis, dem: Set() }) }
      val u = uni(s2.cons)
      val dead = s.jobs.filter(j => not(u.contains(j.key)))
      {
        ...s2,
        jobs: s.jobs.exclude(dead),
        cancelled: s.cancelled.union(dead.map(j => j.gen)),
        deferred: s.deferred.filter(k => u.contains(k))
      }
    }
  }

  pure def do_vis(s: St, c: int, v: bool): St = {
    val cn = s.cons.nth(c)
    if (not(cn.alive) or cn.vis == v) s
    else {
      val oldu = uni(s.cons)
      val s2 = { ...s, cons: s.cons.replaceAt(c, { alive: cn.alive, vis: v, dem: cn.dem }) }
      settle(s2, oldu, cn.dem)
    }
  }

  // Remove one resident. Painted images queue exactly one drop, unpainted ones are only
  // retired. A demand-pressure victim is deferred.
  pure def rem(s: St, e: Ent, r: int): St = {
    val es = s.ents.select(x => x.key != e.key)
    val base = { ...s, ents: es, live: s.live - e.bytes }
    val s2 = if (r == 1) { ...base, deferred: base.deferred.union(Set(e.key)) } else base
    if (e.painted) { ...s2, drops: s2.drops.append({ key: e.key, gen: e.gen, reason: r }) }
    else { ...s2, gone: s2.gone.union(Set(e.gen)) }
  }

  // Class 0 undemanded, 1 demanded Page, 2 demanded Thumbnail; then the lowest age.
  pure def vclass(s: St, e: Ent): int =
    if (not(uni(s.cons).contains(e.key))) 0 else if (e.key.lod == 1) 1 else 2
  pure def vscore(s: St, e: Ent): int = vclass(s, e) * 100000 + e.age
  pure def victims(s: St, before: int): List[Ent] = s.ents.select(e => e.age < before)
  pure def best(s: St, cs: List[Ent]): Ent = {
    val m = cs.foldl(1000000000, (a, e) => if (vscore(s, e) < a) vscore(s, e) else a)
    cs.select(e => vscore(s, e) == m).nth(0)
  }
  pure def vreason(s: St, e: Ent): int = if (vclass(s, e) == 0) 0 else 1

  pure def adm_step(b: int, age: int, k: Key, lp: Lp): Lp =
    if (lp.done) lp
    else if (length(lp.s.ents) < lp.s.n and b <= lp.s.bb - lp.s.live) { ...lp, done: true }
    else {
      val cs = victims(lp.s, age)
      if (length(cs) == 0)
        { s: { ...lp.s, deferred: lp.s.deferred.union(Set(k)) }, done: true, refused: true }
      else {
        val e = best(lp.s, cs)
        { ...lp, s: rem(lp.s, e, vreason(lp.s, e)) }
      }
    }

  pure def mt_step(lp: Lp): Lp =
    if (lp.done) lp
    else if (not(length(lp.s.ents) > lp.s.n or lp.s.live > lp.s.bb)) { ...lp, done: true }
    else {
      val cs = victims(lp.s, 1000000000)
      if (length(cs) == 0) { ...lp, done: true }
      else {
        val e = best(lp.s, cs)
        { ...lp, s: rem(lp.s, e, vreason(lp.s, e)) }
      }
    }

  pure def do_complete(s: St, k: Key, g: int, b: int): Out = {
    val jb = s.jobs.filter(j => j.key == k)
    if (jb.filter(j => j.gen == g).size() == 0)
      { st: s, jobs: List(), adm: "Stale", look: "" }
    else {
      val s1 = { ...s, jobs: s.jobs.exclude(jb) }
      if (not(uni(s1.cons).contains(k)))
        { st: s1, jobs: List(), adm: "Stale", look: "" }
      else if (b > s1.bb)
        { st: { ...s1, deferred: s1.deferred.union(Set(k)) }, jobs: List(), adm: "Refused", look: "" }
      else {
        val r = range(0, 5).foldl({ s: s1, done: false, refused: false }, (lp, _) => adm_step(b, g, k, lp))
        if (r.refused) { st: r.s, jobs: List(), adm: "Refused", look: "" }
        else {
          val ins = { key: k, gen: g, bytes: b, age: g, painted: false }
          { st: { ...r.s, ents: r.s.ents.append(ins), live: r.s.live + b }, jobs: List(), adm: "Inserted", look: "" }
        }
      }
    }
  }

  pure def do_fail(s: St, k: Key, g: int): St =
    if (s.jobs.filter(j => j.key == k and j.gen == g).size() == 0) s
    else { ...s, jobs: s.jobs.filter(j => not(j.key == k and j.gen == g)), deferred: s.deferred.union(Set(k)) }

  pure def do_get(s: St, k: Key): Out = {
    val c2 = s.clock + 1
    val s1 = { ...s, clock: c2 }
    if (has_key(s1.ents, k)) {
      val es = s1.ents.foldl(List(), (a, e) => a.append(if (e.key == k) { ...e, age: c2 } else e))
      { st: { ...s1, ents: es }, jobs: List(), adm: "", look: "Ready" }
    } else if (jkeys(s1.jobs).contains(k)) { st: s1, jobs: List(), adm: "", look: "Pending" }
    else if (s1.deferred.contains(k)) { st: s1, jobs: List(), adm: "", look: "Deferred" }
    else { st: s1, jobs: List(), adm: "", look: "Missing" }
  }

  pure def do_paint(s: St, k: Key): St =
    if (not(has_key(s.ents, k))) s
    else {
      val g = s.ents.select(e => e.key == k).nth(0).gen
      val es = s.ents.foldl(List(), (a, e) => a.append(if (e.key == k) { ...e, painted: true } else e))
      { ...s, ents: es, painted: s.painted.union(Set(g)) }
    }

  pure def do_start(s: St): Out = {
    val u = uni(s.cons)
    val ek = ekeys(s.ents)
    val jk = jkeys(s.jobs)
    val elig = u.filter(k => not(ek.contains(k)) and not(jk.contains(k)) and not(s.deferred.contains(k)))
    val n = elig.size()
    val js = elig.map(k => { key: k, gen: s.clock + 1 + elig.filter(x => rank(x) < rank(k)).size() })
    val nothing = { key: NOKEY, gen: 0 }
    val ordered = range(0, n).foldl(List(), (a, i) =>
      a.append(js.filter(j => j.gen == s.clock + 1 + i).fold(nothing, (_, j) => j)))
    { st: { ...s, jobs: s.jobs.union(js), clock: s.clock + n }, jobs: ordered, adm: "", look: "" }
  }

  pure def rm_source(s: St, src: int): St =
    s.ents.foldl(s, (acc, e) => if (e.key.src == src) rem(acc, e, 2) else acc)

  pure def do_release(s: St, c: int): St = {
    val cn = s.cons.nth(c)
    if (not(cn.alive)) s
    else {
      val oldu = uni(s.cons)
      val s2 = { ...s, cons: s.cons.replaceAt(c, { alive: false, vis: cn.vis, dem: Set() }) }
      val s3 = settle(s2, oldu, cn.dem)
      val src = s.srcs.nth(c)
      val others = s3.cons.indices().exists(i => s3.cons.nth(i).alive and s.srcs.nth(i) == src)
      val s4 = if (others) s3 else rm_source(s3, src)
      { ...s4, deferred: Set(), old_ids: s4.old_ids.replaceAt(c, s4.ids.nth(c)),
        order: s4.order.select(x => x != c) }
    }
  }

  // A released slot registers again for its source, visible, without demand.
  pure def do_register(s: St, c: int): St =
    if (s.cons.nth(c).alive) s
    else { ...s, cons: s.cons.replaceAt(c, { alive: true, vis: true, dem: Set() }),
      next_id: s.next_id + 1, ids: s.ids.replaceAt(c, s.next_id + 1), order: s.order.append(c) }

  pure def do_maintain(s: St): St =
    range(0, 5).foldl({ s: s, done: false, refused: false }, (lp, _) => mt_step(lp)).s

  pure def do_pop(s: St): St =
    if (length(s.drops) == 0) s
    else { ...s, delivered: s.delivered.append(s.drops.nth(0)), drops: s.drops.slice(1, length(s.drops)) }

  pure def do_discard(s: St): St =
    { ...s, discarded: s.discarded.union(s.drops.foldl(Set(), (a, d) => a.union(Set(d.gen)))), drops: List() }

  // ----- the recorded state -----

  val cur: St = {
    n: cfg_n, bb: cfg_b, srcs: srcs, cons: cons, ents: ents, jobs: jobs, deferred: deferred,
    drops: drops, delivered: delivered, discarded: discarded, gone: gone, painted: painted,
    cancelled: cancelled, clock: clock, live: live,
    ids: ids, old_ids: old_ids, next_id: next_id, order: order
  }

  action commit(opn: str, c: int, ks: Set[Key], v: bool, k: Key, g: int, b: int, o: Out): bool = all {
    op' = opn,
    in_c' = c,
    in_keys' = ks,
    in_vis' = v,
    in_key' = k,
    in_gen' = g,
    in_bytes' = b,
    cfg_n' = o.st.n,
    cfg_b' = o.st.bb,
    srcs' = o.st.srcs,
    cons' = o.st.cons,
    ents' = o.st.ents,
    jobs' = o.st.jobs,
    deferred' = o.st.deferred,
    drops' = o.st.drops,
    delivered' = o.st.delivered,
    discarded' = o.st.discarded,
    gone' = o.st.gone,
    painted' = o.st.painted,
    cancelled' = o.st.cancelled,
    clock' = o.st.clock,
    live' = o.st.live,
    ids' = o.st.ids,
    old_ids' = o.st.old_ids,
    next_id' = o.st.next_id,
    order' = o.st.order,
    out_jobs' = o.jobs,
    out_adm' = o.adm,
    out_look' = o.look,
  }

  action initWith(sr: List[int], n: int, bb: int): bool = all {
    op' = "init",
    in_c' = 0,
    in_keys' = Set(),
    in_vis' = true,
    in_key' = NOKEY,
    in_gen' = 0,
    in_bytes' = 0,
    cfg_n' = n,
    cfg_b' = bb,
    srcs' = sr,
    cons' = [{ alive: true, vis: true, dem: Set() }, { alive: true, vis: true, dem: Set() }],
    ents' = List(),
    jobs' = Set(),
    deferred' = Set(),
    drops' = List(),
    delivered' = List(),
    discarded' = Set(),
    gone' = Set(),
    painted' = Set(),
    cancelled' = Set(),
    clock' = 0,
    live' = 0,
    ids' = [1, 2],
    old_ids' = [0, 0],
    next_id' = 2,
    order' = [0, 1],
    out_jobs' = List(),
    out_adm' = "",
    out_look' = "",
  }

  action init = {
    nondet sr = SRCS.oneOf()
    nondet cf = CFGS.oneOf()
    initWith(sr, cf.n, cf.bb)
  }

  // ----- parameterized actions (also used by the *_run cases) -----

  action a_demand(c: int, ks: Set[Key]): bool =
    commit("set_demand", c, ks, true, NOKEY, 0, 0, wrap(do_demand(cur, c, ks)))
  action a_vis(c: int, v: bool): bool =
    commit("set_visible", c, Set(), v, NOKEY, 0, 0, wrap(do_vis(cur, c, v)))
  action a_withdraw(c: int): bool =
    commit("withdraw_demand", c, Set(), true, NOKEY, 0, 0, wrap(do_withdraw(cur, c)))
  action a_start = all {
    do_start(cur).st.clock <= CLOCKMAX,
    commit("start", 0, Set(), true, NOKEY, 0, 0, do_start(cur)),
  }
  action a_complete(k: Key, g: int, b: int): bool =
    commit("complete", 0, Set(), true, k, g, b, do_complete(cur, k, g, b))
  action a_fail(k: Key, g: int): bool =
    commit("fail", 0, Set(), true, k, g, 0, wrap(do_fail(cur, k, g)))
  action a_get(k: Key): bool = all {
    cur.clock < CLOCKMAX,
    commit("get", 0, Set(), true, k, 0, 0, do_get(cur, k)),
  }
  action a_paint(k: Key): bool =
    commit("paint", 0, Set(), true, k, 0, 0, wrap(do_paint(cur, k)))
  action a_release(c: int): bool =
    commit("release", c, Set(), true, NOKEY, 0, 0, wrap(do_release(cur, c)))
  action a_register(c: int): bool =
    commit("register", c, Set(), true, NOKEY, 0, 0, wrap(do_register(cur, c)))
  // Releases the ID the slot held before: the core no longer knows it.
  action a_release_old(c: int): bool =
    commit("release_old", c, Set(), true, NOKEY, 0, 0, wrap(cur))
  action a_maintain =
    commit("maintain", 0, Set(), true, NOKEY, 0, 0, wrap(do_maintain(cur)))
  action a_pop =
    commit("pop", 0, Set(), true, NOKEY, 0, 0, wrap(do_pop(cur)))
  action a_discard =
    commit("discard", 0, Set(), true, NOKEY, 0, 0, wrap(do_discard(cur)))

  action s_demand = {
    nondet c = 0.to(1).oneOf()
    nondet ks = DEMS.oneOf()
    a_demand(c, ks)
  }

  action s_vis = {
    nondet c = 0.to(1).oneOf()
    nondet v = Set(true, false).oneOf()
    a_vis(c, v)
  }

  action s_complete_live = {
    nondet j = cur.jobs.oneOf()
    nondet b = BYTES.oneOf()
    a_complete(j.key, j.gen, b)
  }

  action s_complete_any = {
    nondet k = KEYS.oneOf()
    nondet g = 0.to(CLOCKMAX).oneOf()
    nondet b = BYTES.oneOf()
    a_complete(k, g, b)
  }

  action s_fail_live = {
    nondet j = cur.jobs.oneOf()
    a_fail(j.key, j.gen)
  }

  action s_fail_any = {
    nondet k = KEYS.oneOf()
    nondet g = 0.to(CLOCKMAX).oneOf()
    a_fail(k, g)
  }

  action s_get = {
    nondet k = KEYS.oneOf()
    a_get(k)
  }

  action s_paint = {
    nondet k = KEYS.oneOf()
    a_paint(k)
  }

  action s_release = {
    nondet c = 0.to(1).oneOf()
    a_release(c)
  }

  action s_register = {
    nondet c = 0.to(1).oneOf()
    a_register(c)
  }

  action s_release_old = {
    nondet c = 0.to(1).oneOf()
    a_release_old(c)
  }

  action s_withdraw = {
    nondet c = 0.to(1).oneOf()
    a_withdraw(c)
  }

  action step = any {
    s_demand,
    s_demand,
    s_vis,
    a_start,
    s_complete_live,
    s_complete_live,
    s_complete_any,
    s_fail_live,
    s_fail_any,
    s_get,
    s_paint,
    s_paint,
    s_release,
    s_register,
    s_register,
    s_release_old,
    s_withdraw,
    a_maintain,
    a_pop,
    a_discard,
  }

  // ----- independent invariants -----

  pure def gens_of_jobs(js: Set[Jb]): Set[int] = js.map(j => j.gen)
  pure def gens_of_ents(es: List[Ent]): Set[int] = es.foldl(Set(), (a, e) => a.union(Set(e.gen)))
  pure def gens_of_drops(ds: List[Dr]): Set[int] = ds.foldl(Set(), (a, d) => a.union(Set(d.gen)))

  // Jobs and deferrals stay inside the union of visible demand.
  val inv_union: bool = and {
    jkeys(jobs).subseteq(uni(cons)),
    deferred.subseteq(uni(cons)),
  }

  // Resident, job and deferred keys are pairwise disjoint; at most one job and one
  // resident per key.
  val inv_disjoint: bool = and {
    ekeys(ents).intersect(jkeys(jobs)) == Set(),
    ekeys(ents).intersect(deferred) == Set(),
    jkeys(jobs).intersect(deferred) == Set(),
    ekeys(ents).size() == length(ents),
    jkeys(jobs).size() == jobs.size(),
  }

  // Generations are fresh: unique, issued by the clock, never both live and cancelled.
  val inv_generations: bool = and {
    gens_of_jobs(jobs).forall(g => g >= 1 and g <= clock),
    gens_of_ents(ents).forall(g => g >= 1 and g <= clock),
    gens_of_jobs(jobs).size() == jobs.size(),
    gens_of_ents(ents).size() == length(ents),
    gens_of_jobs(jobs).intersect(gens_of_ents(ents)) == Set(),
    gens_of_jobs(jobs).intersect(cancelled) == Set(),
    ents.foldl(true, (a, e) => a and e.age >= e.gen and e.age <= clock),
    clock <= CLOCKMAX,
  }

  // Both limits hold after every transition and the live sum is exact.
  val inv_bounds: bool = and {
    length(ents) <= cfg_n,
    live <= cfg_b,
    live == sum_bytes(ents),
    ents.foldl(true, (a, e) => a and e.bytes >= 1 and e.bytes <= cfg_b),
  }

  // Exactly one drop event per painted identity across live, queued, delivered and discarded
  // images; unpainted removals never produce one.
  val live_painted: Set[int] = ents.foldl(Set(), (a, e) => if (e.painted) a.union(Set(e.gen)) else a)
  val inv_painted: bool = and {
    painted == live_painted.union(gens_of_drops(drops)).union(gens_of_drops(delivered)).union(discarded),
    live_painted.size() + length(drops) + length(delivered) + discarded.size() == painted.size(),
    gens_of_drops(drops).size() == length(drops),
    gens_of_drops(delivered).size() == length(delivered),
    gone.intersect(painted) == Set(),
    gone.intersect(gens_of_ents(ents)) == Set(),
    drops.indices().forall(i => drops.nth(i).reason >= 0 and drops.nth(i).reason <= 2),
    delivered.indices().forall(i => delivered.nth(i).reason >= 0 and delivered.nth(i).reason <= 2),
  }

  // The outputs of the recorded operation.
  val inv_outputs: bool = and {
    op == "init" implies and { clock == 0, ents == List(), jobs == Set(), live == 0 },
    op == "start" implies and {
      out_jobs.indices().forall(i => out_jobs.nth(i).gen == clock - length(out_jobs) + 1 + i),
      out_jobs.indices().forall(i =>
        out_jobs.indices().forall(j => i < j implies rank(out_jobs.nth(i).key) < rank(out_jobs.nth(j).key))),
      out_jobs.foldl(true, (a, j) => a and jobs.contains(j)),
    },
    op == "complete" implies (out_adm == "Inserted" or out_adm == "Refused" or out_adm == "Stale"),
    (op == "complete" and out_adm == "Inserted") implies and {
      has_key(ents, in_key),
      ents.select(e => e.key == in_key).nth(0).gen == in_gen,
      ents.select(e => e.key == in_key).nth(0).age == in_gen,
      not(ents.select(e => e.key == in_key).nth(0).painted),
    },
    (op == "complete" and out_adm == "Refused") implies and {
      not(has_key(ents, in_key)),
      deferred.contains(in_key),
    },
    (op == "complete" and out_adm == "Stale") implies not(has_key(ents, in_key) and deferred.contains(in_key)),
    op == "withdraw_demand" implies and {
      cons.nth(in_c).dem == Set(), out_jobs == List(), out_adm == "", out_look == "",
    },
    op == "fail" implies not(jobs.contains({ key: in_key, gen: in_gen })),
    op == "get" implies out_look != "",
  }

  // IDs are fresh and the registration order names exactly the live slots.
  val inv_registrations: bool = and {
    next_id >= 2,
    ids.indices().forall(i => ids.nth(i) >= 1 and ids.nth(i) <= next_id and old_ids.nth(i) <= ids.nth(i)),
    ids.nth(0) != ids.nth(1),
    length(order) == cons.indices().filter(i => cons.nth(i).alive).size(),
    order.indices().forall(i => cons.nth(order.nth(i)).alive),
    order.indices().forall(i =>
      order.indices().forall(j => i < j implies ids.nth(order.nth(i)) < ids.nth(order.nth(j)))),
  }

  val safe: bool = and {
    inv_registrations,
    inv_union,
    inv_disjoint,
    inv_generations,
    inv_bounds,
    inv_painted,
    inv_outputs,
  }

  // ----- bounded scenarios, replayed against the real core -----

  // Two consumers on one source: shared demand, one cancellation, hidden consumers keep the
  // source until the last release.
  run shared_run =
    initWith([1, 1], 3, 5).expect(safe)
      .then(a_demand(0, Set(KA))).expect(safe and jobs.size() == 0)
      .then(a_demand(1, Set(KA, KB))).expect(safe)
      .then(a_start).expect(safe and out_jobs == [{ key: KA, gen: 1 }, { key: KB, gen: 2 }] and clock == 2)
      .then(a_complete(KA, 1, 1)).expect(safe and out_adm == "Inserted")
      .then(a_complete(KB, 2, 2)).expect(safe and out_adm == "Inserted" and live == 3)
      .then(a_paint(KA)).expect(safe)
      .then(a_paint(KB)).expect(safe)
      .then(a_vis(1, false)).expect(safe and length(ents) == 2 and deferred == Set())
      .then(a_release(0)).expect(safe and length(ents) == 2 and length(drops) == 0)
      .then(a_release(1)).expect(safe and length(ents) == 0 and live == 0 and length(drops) == 2
        and drops.nth(0).reason == 2 and drops.nth(1).reason == 2 and drops.nth(0).key == KA)
      .then(a_release(1)).expect(safe and length(drops) == 2)

  // Entry pressure: the demanded Page image goes before the older Thumbnail and is deferred.
  run pressure_run =
    initWith([1, 1], 2, 4).expect(safe)
      .then(a_demand(0, Set(KA, KB, KC))).expect(safe)
      .then(a_start).expect(safe and length(out_jobs) == 3)
      .then(a_complete(KA, 1, 1)).expect(safe and out_adm == "Inserted")
      .then(a_complete(KB, 2, 2)).expect(safe and out_adm == "Inserted" and live == 3)
      .then(a_paint(KB)).expect(safe)
      .then(a_complete(KC, 3, 2)).expect(safe and out_adm == "Inserted" and length(ents) == 2
        and live == 3 and deferred == Set(KB) and length(drops) == 1 and drops.nth(0).reason == 1)
      .then(a_get(KB)).expect(safe and out_look == "Deferred")
      .then(a_start).expect(safe and out_jobs == List())

  // Partial refusal: only the older thumbnail is eligible. It leaves and stays deferred, the
  // newer resident stays, and the unplaced key is deferred too.
  run refusal_run =
    initWith([1, 1], 2, 4).expect(safe)
      .then(a_demand(0, Set(KA, KB, KC))).expect(safe)
      .then(a_start).expect(safe and out_jobs == [{ key: KA, gen: 1 }, { key: KB, gen: 2 }, { key: KC, gen: 3 }])
      .then(a_complete(KA, 1, 1)).expect(safe and out_adm == "Inserted")
      .then(a_complete(KC, 3, 3)).expect(safe and out_adm == "Inserted" and live == 4)
      .then(a_complete(KB, 2, 2)).expect(safe and out_adm == "Refused" and length(ents) == 1
        and ents.nth(0).key == KC and ents.nth(0).bytes == 3 and live == 3 and deferred == Set(KA, KB)
        and length(drops) == 0 and gone == Set(1))
      .then(a_get(KA)).expect(safe and out_look == "Deferred")
      .then(a_get(KB)).expect(safe and out_look == "Deferred")
      .then(a_get(KC)).expect(safe and out_look == "Ready")

  // A delayed old ticket cannot disturb a replacement job.
  run late_run =
    initWith([1, 1], 3, 5).expect(safe)
      .then(a_demand(0, Set(KA))).expect(safe)
      .then(a_start).expect(safe and out_jobs == [{ key: KA, gen: 1 }])
      .then(a_demand(0, Set())).expect(safe and cancelled == Set(1) and jobs == Set())
      .then(a_demand(0, Set(KA))).expect(safe)
      .then(a_start).expect(safe and out_jobs == [{ key: KA, gen: 2 }])
      .then(a_complete(KA, 1, 1)).expect(safe and out_adm == "Stale" and length(ents) == 0)
      .then(a_complete(KA, 2, 1)).expect(safe and out_adm == "Inserted" and length(ents) == 1)
      .then(a_complete(KA, 2, 1)).expect(safe and out_adm == "Stale" and length(ents) == 1)

  // A failure defers the key; unchanged demand never retries, a meaningful change does.
  run failure_run =
    initWith([1, 1], 3, 5).expect(safe)
      .then(a_demand(0, Set(KA))).expect(safe)
      .then(a_start).expect(safe and out_jobs == [{ key: KA, gen: 1 }])
      .then(a_fail(KA, 7)).expect(safe and jobs.size() == 1)
      .then(a_fail(KA, 1)).expect(safe and deferred == Set(KA) and jobs.size() == 0)
      .then(a_get(KA)).expect(safe and out_look == "Deferred")
      .then(a_demand(0, Set(KA))).expect(safe and deferred == Set(KA))
      .then(a_start).expect(safe and out_jobs == List())
      .then(a_demand(0, Set())).expect(safe and deferred == Set())
      .then(a_demand(0, Set(KA))).expect(safe)
      .then(a_start).expect(safe and out_jobs == [{ key: KA, gen: 3 }])

  // Source release queues the painted drop; pop delivers it; a closed window discards the
  // next one without delivery.
  run close_run =
    initWith([1, 2], 3, 5).expect(safe)
      .then(a_demand(0, Set(KA))).expect(safe)
      .then(a_start).expect(safe)
      .then(a_complete(KA, 1, 1)).expect(safe and out_adm == "Inserted")
      .then(a_paint(KA)).expect(safe)
      .then(a_release(0)).expect(safe and length(drops) == 1 and drops.nth(0).reason == 2)
      .then(a_pop).expect(safe and length(drops) == 0 and length(delivered) == 1)
      .then(a_demand(1, Set(KD))).expect(safe)
      .then(a_start).expect(safe and out_jobs == [{ key: KD, gen: 2 }])
      .then(a_complete(KD, 2, 1)).expect(safe and out_adm == "Inserted")
      .then(a_paint(KD)).expect(safe)
      .then(a_release(1)).expect(safe and length(drops) == 1)
      .then(a_discard).expect(safe and length(drops) == 0 and discarded == Set(2) and length(delivered) == 1)
      .then(a_pop).expect(safe and length(delivered) == 1)

  // Withdrawal keeps the shared deferral, drops the exclusive one, and is idempotent.
  run shared_deferred_run =
    initWith([1, 1], 2, 4).expect(safe)
      .then(a_demand(0, Set(KA, KB))).expect(safe)
      .then(a_demand(1, Set(KA))).expect(safe)
      .then(a_start).expect(safe and out_jobs == [{ key: KA, gen: 1 }, { key: KB, gen: 2 }] and clock == 2)
      .then(a_fail(KA, 1)).expect(safe and deferred == Set(KA))
      .then(a_fail(KB, 2)).expect(safe and deferred == Set(KA, KB))
      .then(a_withdraw(0)).expect(safe and cons.nth(0).dem == Set() and deferred == Set(KA)
        and jobs == Set() and cancelled == Set() and clock == 2)
      .then(a_withdraw(0)).expect(safe and cons.nth(0).dem == Set() and deferred == Set(KA) and cancelled == Set())
      .then(a_start).expect(safe and out_jobs == List() and clock == 2)

  // A resident leaving the union does not clear a peer deferral that remains demanded.
  run resident_loss_run =
    initWith([1, 1], 2, 4).expect(safe)
      .then(a_demand(0, Set(KA, KB, KC))).expect(safe)
      .then(a_demand(1, Set(KA, KB))).expect(safe)
      .then(a_start).expect(safe and out_jobs == [{ key: KA, gen: 1 }, { key: KB, gen: 2 }, { key: KC, gen: 3 }])
      .then(a_complete(KA, 1, 1)).expect(safe and out_adm == "Inserted")
      .then(a_complete(KB, 2, 2)).expect(safe and out_adm == "Inserted" and live == 3)
      .then(a_paint(KB)).expect(safe)
      .then(a_complete(KC, 3, 2)).expect(safe and out_adm == "Inserted" and length(ents) == 2
        and live == 3 and deferred == Set(KB) and length(drops) == 1 and drops.nth(0).reason == 1)
      .then(a_withdraw(0)).expect(safe and cons.nth(0).dem == Set() and deferred == Set(KB)
        and length(drops) == 1 and live == 3 and length(ents) == 2 and cancelled == Set())

  // Only the job outside the new union is cancelled; a late completion is stale.
  run pending_cancel_run =
    initWith([1, 1], 2, 4).expect(safe)
      .then(a_demand(0, Set(KA, KB, KC))).expect(safe)
      .then(a_demand(1, Set(KA, KB))).expect(safe)
      .then(a_start).expect(safe and out_jobs == [{ key: KA, gen: 1 }, { key: KB, gen: 2 }, { key: KC, gen: 3 }])
      .then(a_withdraw(0)).expect(safe and cancelled == Set(3)
        and jobs == Set({ key: KA, gen: 1 }, { key: KB, gen: 2 }) and clock == 3)
      .then(a_complete(KC, 3, 1)).expect(safe and out_adm == "Stale" and jobs.size() == 2 and length(ents) == 0)
      .then(a_withdraw(0)).expect(safe and cancelled == Set(3) and jobs.size() == 2)

  // Disjoint peer: withdrawing it cancels its pending job, keeps its resident,
  // and preserves the other slot's peer-only deferral under pressure.
  run disjoint_pressure_run =
    initWith([1, 1], 2, 4).expect(safe)
      .then(a_demand(0, Set(KA, KB))).expect(safe)
      .then(a_demand(1, Set(KC, KE))).expect(safe)
      .then(a_start).expect(safe and out_jobs == [{ key: KA, gen: 1 }, { key: KB, gen: 2 }, { key: KC, gen: 3 }, { key: KE, gen: 4 }])
      .then(a_complete(KA, 1, 1)).expect(safe and out_adm == "Inserted")
      .then(a_complete(KB, 2, 2)).expect(safe and out_adm == "Inserted" and live == 3)
      .then(a_paint(KB)).expect(safe)
      .then(a_complete(KC, 3, 2)).expect(safe and out_adm == "Inserted" and length(ents) == 2
        and live == 3 and deferred == Set(KB) and length(drops) == 1)
      .then(a_withdraw(1)).expect(safe and cons.nth(1).dem == Set() and cancelled == Set(4)
        and deferred == Set(KB) and live == 3 and length(ents) == 2 and length(drops) == 1 and jobs == Set())

  // Hidden demand is stored, withdrawn while hidden, and showing cannot restore it.
  run hidden_withdraw_run =
    initWith([1, 1], 2, 4).expect(safe)
      .then(a_demand(0, Set(KA, KB, KC))).expect(safe)
      .then(a_demand(1, Set(KA, KB))).expect(safe)
      .then(a_vis(0, false)).expect(safe and cons.nth(0).dem == Set(KA, KB, KC) and not(cons.nth(0).vis))
      .then(a_start).expect(safe and out_jobs == [{ key: KA, gen: 1 }, { key: KB, gen: 2 }] and clock == 2)
      .then(a_fail(KA, 1)).expect(safe and deferred == Set(KA) and jobs == Set({ key: KB, gen: 2 }))
      .then(a_withdraw(0)).expect(safe and cons.nth(0).dem == Set() and not(cons.nth(0).vis)
        and deferred == Set(KA) and jobs == Set({ key: KB, gen: 2 }) and cancelled == Set() and clock == 2)
      .then(a_vis(0, true)).expect(safe and cons.nth(0).dem == Set() and cons.nth(0).vis
        and deferred == Set(KA) and jobs == Set({ key: KB, gen: 2 }) and cancelled == Set() and clock == 2)
      .then(a_start).expect(safe and out_jobs == List() and clock == 2 and deferred == Set(KA))

  // Late fail/complete of a withdrawn generation stay inert before and after a
  // fresh demand restarts the same key at a new generation.
  run withdraw_restart_run =
    initWith([1, 1], 2, 4).expect(safe)
      .then(a_demand(0, Set(KA, KB))).expect(safe)
      .then(a_demand(1, Set(KA))).expect(safe)
      .then(a_start).expect(safe and out_jobs == [{ key: KA, gen: 1 }, { key: KB, gen: 2 }] and clock == 2)
      .then(a_withdraw(0)).expect(safe and cancelled == Set(2)
        and jobs == Set({ key: KA, gen: 1 }) and deferred == Set() and clock == 2)
      .then(a_fail(KB, 2)).expect(safe and deferred == Set() and jobs == Set({ key: KA, gen: 1 }))
      .then(a_complete(KB, 2, 1)).expect(safe and out_adm == "Stale" and jobs == Set({ key: KA, gen: 1 })
        and length(ents) == 0)
      .then(a_demand(0, Set(KB))).expect(safe)
      .then(a_start).expect(safe and out_jobs == [{ key: KB, gen: 3 }] and clock == 3)
      .then(a_complete(KB, 2, 1)).expect(safe and out_adm == "Stale"
        and jobs == Set({ key: KA, gen: 1 }, { key: KB, gen: 3 }) and length(ents) == 0)
      .then(a_fail(KB, 2)).expect(safe and deferred == Set()
        and jobs == Set({ key: KA, gen: 1 }, { key: KB, gen: 3 }))
      .then(a_complete(KB, 3, 1)).expect(safe and out_adm == "Inserted" and length(ents) == 1)

  // Empty, already-withdrawn, and released slots are no-ops; registrations stay.
  run withdraw_noop_run =
    initWith([1, 1], 2, 4).expect(safe)
      .then(a_demand(0, Set(KA))).expect(safe)
      .then(a_withdraw(1)).expect(safe and cons.nth(1).dem == Set() and clock == 0)
      .then(a_start).expect(safe and out_jobs == [{ key: KA, gen: 1 }] and clock == 1)
      .then(a_release(1)).expect(safe and not(cons.nth(1).alive) and jobs == Set({ key: KA, gen: 1 }))
      .then(a_withdraw(1)).expect(safe and not(cons.nth(1).alive) and cons.nth(1).dem == Set()
        and jobs == Set({ key: KA, gen: 1 }) and cancelled == Set() and clock == 1)
      .then(a_withdraw(0)).expect(safe and cons.nth(0).dem == Set() and cons.nth(0).vis
        and cancelled == Set(1) and jobs == Set() and clock == 1)
      .then(a_withdraw(0)).expect(safe and cancelled == Set(1) and jobs == Set() and clock == 1)

  // A hidden peer does not retain the target's jobs: P(k) needs a visible peer.
  // The hidden peer keeps its stored demand, and showing it starts fresh work.
  run withdraw_hidden_peer_run =
    initWith([1, 1], 2, 4).expect(safe)
      .then(a_demand(0, Set(KA, KB))).expect(safe)
      .then(a_demand(1, Set(KA))).expect(safe)
      .then(a_vis(1, false)).expect(safe and cons.nth(1).dem == Set(KA) and not(cons.nth(1).vis))
      .then(a_start).expect(safe and out_jobs == [{ key: KA, gen: 1 }, { key: KB, gen: 2 }] and clock == 2)
      .then(a_withdraw(0)).expect(safe and cons.nth(0).dem == Set() and cons.nth(1).dem == Set(KA)
        and not(cons.nth(1).vis) and cancelled == Set(1, 2) and jobs == Set() and clock == 2)
      .then(a_vis(1, true)).expect(safe and cons.nth(1).dem == Set(KA) and cons.nth(1).vis
        and cancelled == Set(1, 2) and jobs == Set() and clock == 2)
      .then(a_start).expect(safe and out_jobs == [{ key: KA, gen: 3 }] and clock == 3)
      .then(a_complete(KA, 1, 1)).expect(safe and out_adm == "Stale" and jobs == Set({ key: KA, gen: 3 }))
      .then(a_complete(KA, 3, 1)).expect(safe and out_adm == "Inserted" and length(ents) == 1)

  // Every exclusive job cancels at once; only the visibly shared job survives.
  run withdraw_multi_cancel_run =
    initWith([1, 1], 2, 4).expect(safe)
      .then(a_demand(0, Set(KA, KB, KC, KE))).expect(safe)
      .then(a_demand(1, Set(KA))).expect(safe)
      .then(a_start).expect(safe and out_jobs == [{ key: KA, gen: 1 }, { key: KB, gen: 2 },
        { key: KC, gen: 3 }, { key: KE, gen: 4 }] and clock == 4)
      .then(a_withdraw(0)).expect(safe and cons.nth(0).dem == Set() and cons.nth(1).dem == Set(KA)
        and cancelled == Set(2, 3, 4) and jobs == Set({ key: KA, gen: 1 }) and clock == 4)
      .then(a_withdraw(0)).expect(safe and cancelled == Set(2, 3, 4) and jobs == Set({ key: KA, gen: 1 }))
      .then(a_start).expect(safe and out_jobs == List() and clock == 4)
      .then(a_complete(KB, 2, 1)).expect(safe and out_adm == "Stale" and jobs == Set({ key: KA, gen: 1 }))
      .then(a_complete(KA, 1, 1)).expect(safe and out_adm == "Inserted" and length(ents) == 1)

  // Releasing source 1's only consumer cancels its job. Registered again while source 2
  // stays live, the same key gets a new job that neither the old completion nor the old
  // ID can disturb.
  run reregister_run =
    initWith([1, 2], 3, 5).expect(safe)
      .then(a_demand(0, Set(KA))).expect(safe)
      .then(a_demand(1, Set(KD))).expect(safe)
      .then(a_start).expect(safe and out_jobs == [{ key: KA, gen: 1 }, { key: KD, gen: 2 }])
      .then(a_release(0)).expect(safe and cancelled == Set(1) and order == [1] and jobs == Set({ key: KD, gen: 2 }))
      .then(a_register(0)).expect(safe and ids == [3, 2] and old_ids == [1, 0] and order == [1, 0])
      .then(a_demand(0, Set(KA))).expect(safe)
      .then(a_start).expect(safe and out_jobs == [{ key: KA, gen: 3 }])
      .then(a_complete(KA, 1, 1)).expect(safe and out_adm == "Stale" and jobs.size() == 2 and length(ents) == 0)
      .then(a_release_old(0)).expect(safe and cons.nth(0).alive and cons.nth(0).dem == Set(KA)
        and jobs == Set({ key: KA, gen: 3 }, { key: KD, gen: 2 }) and cancelled == Set(1))
      .then(a_complete(KA, 3, 1)).expect(safe and out_adm == "Inserted" and length(ents) == 1)
      .then(a_complete(KA, 3, 1)).expect(safe and out_adm == "Stale" and length(ents) == 1)
}
