// Bounded, implementation-independent model of the odin/text_cache store.
//
// Entities: two shape keys (0, 1), three layout widths (0, 2) per shape, a
// vault of every ticket ever issued (the replay driver keeps the real tickets
// in the same order), three ticket slots and small identity ceilings so that
// exhaustion is reachable. Shape key 2 and layout width 3 stand for a
// malformed key (NaN) and handle indices address the vault, so stale and
// foreign tickets are modelled by reusing an old handle after release,
// invalidation or destroy followed by reinit.
//
// Charges. A node costs base + odin + native with odin = c and native = 2c
// for payload cost index c. SHAPE_BASE and LAYOUT_BASE are the fixed part of
// production (node size plus cloned key bytes); they default to 0 here and the
// checker rewrites them for replay, so the model is also valid on its own.
// The index costs PTR per bucket; its capacity is 0 or a power of two >= MIN_B.
//
// Every action is a pure transition `do_*` over the whole state record. The
// post-state records the operation and all of its inputs, the returned status,
// and the complete observable state: epoch, budget, identities, tickets, edges,
// charges, hit, miss and eviction counters.
module cache {
  pure val SHAPE_BASE: int = 0
  pure val LAYOUT_BASE: int = 0
  pure val PTR: int = 8
  pure val MIN_B: int = 1
  pure val LIM_EPOCH: int = 4
  pure val LIM_SERIAL: int = 10
  pure val LIM_PINS: int = 2
  pure val LIM_ID: int = 6
  pure val LIM_EDGES: int = 2
  pure val LIM_SLOTS: int = 3
  pure val RECENT: int = 2

  // k: 0 absent, 1 shape, 2 layout. par is the parent's id (0 for shapes).
  type Entry = { k: int, sk: int, wk: int, par: int, vis: bool, pins: int, edges: int, last: int, chg: int }
  type Slot = { serial: int, ent: int }
  type Handle = { slot: int, serial: int, owner: int, ent: int }
  type Plan = { fin: bool, ok: bool, vic: List[int], freed: int, cap2: int }
  type Check = { st: str, vic: List[int], cap2: int }

  type S = {
    op: str, a1: int, a2: int, a3: int, fl: int, st: str,
    ready: bool, budget: int, owner: int, epoch: int, next_id: int, serial: int, cap: int,
    ents: List[Entry], slots: List[Slot], vault: List[Handle],
    hs: int, ms: int, hl: int, ml: int, ev: int
  }

  pure val BUDGETS: Set[int] = Set(
    0,
    SHAPE_BASE + 3 + PTR,
    SHAPE_BASE + LAYOUT_BASE + 6 + 2 * PTR,
    2 * SHAPE_BASE + 2 * LAYOUT_BASE + 20 + 4 * PTR,
    4 * SHAPE_BASE + 6 * LAYOUT_BASE + 60 + 8 * PTR
  )
  pure val B_BIG: int = 4 * SHAPE_BASE + 6 * LAYOUT_BASE + 60 + 8 * PTR
  pure val B_ONE: int = SHAPE_BASE + 3 + PTR
  pure val B_TWO: int = SHAPE_BASE + LAYOUT_BASE + 6 + 2 * PTR

  pure val NONE: Entry = { k: 0, sk: 0, wk: 0, par: 0, vis: false, pins: 0, edges: 0, last: 0, chg: 0 }
  pure val FREE: Slot = { serial: 0, ent: 0 }
  pure val IDS: List[int] = range(1, LIM_ID + 1)

  pure val BLANK: S = {
    op: "none", a1: 0, a2: 0, a3: 0, fl: 0, st: "none",
    ready: false, budget: 0, owner: 0, epoch: 0, next_id: 0, serial: 0, cap: 0,
    ents: range(0, LIM_ID).foldl([], (acc, i) => acc.append(NONE)),
    slots: range(0, LIM_SLOTS).foldl([], (acc, i) => acc.append(FREE)),
    vault: [],
    hs: 0, ms: 0, hl: 0, ml: 0, ev: 0
  }

  // ---------------------------------------------------------------- helpers

  pure def max_i(x: int, y: int): int = if (x > y) x else y

  pure def ent(es: List[Entry], id: int): Entry =
    if (id >= 1 and id <= LIM_ID) es.nth(id - 1) else NONE

  pure def put_ent(es: List[Entry], id: int, e: Entry): List[Entry] = es.replaceAt(id - 1, e)

  pure def vis_count(es: List[Entry]): int =
    IDS.foldl(0, (a, i) => if (ent(es, i).k != 0 and ent(es, i).vis) a + 1 else a)

  pure def sum_chg(es: List[Entry]): int = IDS.foldl(0, (a, i) => a + ent(es, i).chg)

  pure def retained(es: List[Entry], cp: int): int = sum_chg(es) + cp * PTR

  // Smallest power of two >= max(n, MIN_B). n never exceeds LIM_ID + 1.
  pure def pow2(n: int): int =
    [1, 2, 4, 8, 16].foldl(0, (acc, p) => if (acc == 0 and p >= n and p >= MIN_B) p else acc)

  pure def free_slot(sl: List[Slot]): int =
    range(0, LIM_SLOTS).foldl(-1, (acc, i) => if (acc < 0 and sl.nth(i).serial == 0) i else acc)

  pure def live_slots(sl: List[Slot]): int = sl.foldl(0, (a, x) => if (x.serial != 0) a + 1 else a)

  pure def base_of(kind: int): int = if (kind == 1) SHAPE_BASE else LAYOUT_BASE

  pure def find_shape(es: List[Entry], k: int): int =
    IDS.foldl(0, (acc, i) => if (acc == 0 and ent(es, i).k == 1 and ent(es, i).vis and ent(es, i).sk == k) i else acc)

  pure def find_layout(es: List[Entry], pr: int, w: int): int =
    IDS.foldl(0, (acc, i) =>
      if (acc == 0 and ent(es, i).k == 2 and ent(es, i).vis and ent(es, i).par == pr and ent(es, i).wk == w) i else acc)

  // Entry id of a live ticket, else 0.
  pure def resolve(s: S, h: int): int = {
    val hd = s.vault.nth(h)
    if (hd.owner == s.owner and s.ready and hd.serial != 0 and s.slots.nth(hd.slot).serial == hd.serial)
      s.slots.nth(hd.slot).ent
    else 0
  }

  pure def can_borrow(s: S, id: int): bool =
    free_slot(s.slots) >= 0 and s.serial < LIM_SERIAL and ent(s.ents, id).pins < LIM_PINS

  pure def issue(s: S, id: int): S = {
    val slot = free_slot(s.slots)
    { ...s,
      serial: s.serial + 1,
      slots: s.slots.replaceAt(slot, { serial: s.serial + 1, ent: id }),
      vault: s.vault.append({ slot: slot, serial: s.serial + 1, owner: s.owner, ent: id }) }
  }

  // ------------------------------------------------------- removal and sweeps

  // Reclaim one entry; a layout drops exactly one edge of its parent.
  pure def drop(es: List[Entry], v: int): List[Entry] = {
    val e = ent(es, v)
    val es2 = put_ent(es, v, NONE)
    if (e.k == 2) put_ent(es2, e.par, { ...ent(es2, e.par), edges: ent(es2, e.par).edges - 1 }) else es2
  }

  pure def drop_all(es: List[Entry], vic: List[int]): List[Entry] = vic.foldl(es, (acc, v) => drop(acc, v))

  pure def retire_children(es: List[Entry], sid: int): List[Entry] =
    IDS.foldl(es, (acc, i) =>
      if (ent(acc, i).k == 2 and ent(acc, i).vis and ent(acc, i).par == sid) put_ent(acc, i, { ...ent(acc, i), vis: false })
      else acc)

  pure def retire_all(es: List[Entry]): List[Entry] =
    IDS.foldl(es, (acc, i) => if (ent(acc, i).k != 0) put_ent(acc, i, { ...ent(acc, i), vis: false }) else acc)

  pure def reclaimable(e: Entry): bool = e.k != 0 and not(e.vis) and e.pins == 0 and e.edges == 0

  // Layouts first, then shapes that lost their last edge.
  pure def sweep(es: List[Entry]): List[Entry] = {
    val p1 = IDS.foldl(es, (acc, i) => if (ent(acc, i).k == 2 and reclaimable(ent(acc, i))) drop(acc, i) else acc)
    IDS.foldl(p1, (acc, i) => if (ent(acc, i).k == 1 and reclaimable(ent(acc, i))) drop(acc, i) else acc)
  }

  // pins - 1; a retired, unreferenced entry is reclaimed, then a retired parent
  // that lost its last edge.
  pure def release_es(es: List[Entry], id: int): List[Entry] = {
    val e = ent(es, id)
    val es1 = put_ent(es, id, { ...e, pins: e.pins - 1 })
    val e1 = ent(es1, id)
    if (not(e1.vis) and e1.pins == 0 and e1.edges == 0) {
      val es2 = drop(es1, id)
      val pr = e1.par
      if (pr != 0 and not(ent(es2, pr).vis) and ent(es2, pr).pins == 0 and ent(es2, pr).edges == 0) drop(es2, pr)
      else es2
    } else es1
  }

  // -------------------------------------------------------- admission planning

  pure def planned_children(es: List[Entry], vic: List[int], pr: int): int =
    vic.foldl(0, (a, v) => if (ent(es, v).par == pr) a + 1 else a)

  pure def is_victim(vic: List[int], i: int): bool = length(vic.select(x => x == i)) > 0

  // (is_recent, is_shape, last_epoch, id) ascending, encoded as one integer.
  pure def score(es: List[Entry], ep: int, i: int): int = {
    val e = ent(es, i)
    val recent = if (ep - e.last <= RECENT) 1 else 0
    val shp = if (e.k == 1) 1 else 0
    ((recent * 2 + shp) * 100 + e.last) * 100 + i
  }

  pure def eligible(es: List[Entry], vic: List[int], i: int): bool = {
    val e = ent(es, i)
    e.k != 0 and e.vis and e.pins == 0 and not(is_victim(vic, i)) and
      (e.k == 2 or e.edges - planned_children(es, vic, i) == 0)
  }

  pure def pick(es: List[Entry], ep: int, vic: List[int]): int =
    IDS.foldl(0, (best, i) =>
      if (not(eligible(es, vic, i))) best
      else if (best == 0) i
      else if (score(es, ep, i) < score(es, ep, best)) i
      else best)

  pure def plan_step(s: S, charge: int, p: Plan): Plan =
    if (p.fin) p
    else {
      val n = vis_count(s.ents) - length(p.vic) + 1
      val cap2 = max_i(s.cap, pow2(n))
      val delta = (cap2 - s.cap) * PTR
      val r = retained(s.ents, s.cap)
      val room = s.budget - (r - p.freed)
      val fits = p.freed <= r and r <= s.budget and charge <= room and delta <= room - charge
      if (fits) { ...p, fin: true, ok: true, cap2: cap2 }
      else {
        val v = pick(s.ents, s.epoch, p.vic)
        if (v == 0) { ...p, fin: true, ok: false }
        else { ...p, vic: p.vic.append(v), freed: p.freed + ent(s.ents, v).chg }
      }
    }

  pure def plan(s: S, charge: int): Plan =
    range(0, LIM_ID + 1).foldl({ fin: false, ok: false, vic: [], freed: 0, cap2: s.cap }, (p, j) => plan_step(s, charge, p))

  // Everything that can reject a publication, in production order, and on
  // success the victims and the new capacity. `limit` is true when the parent
  // already has the maximum number of edges. `fm`: 1 fails the node
  // allocation, 2 fails the replacement bucket array.
  pure def pub_check(s: S, kind: int, c: int, fm: int, limit: bool): Check = {
    val charge = base_of(kind) + 3 * c
    if (s.next_id >= LIM_ID or limit or free_slot(s.slots) < 0 or s.serial >= LIM_SERIAL)
      { st: "exhausted", vic: [], cap2: s.cap }
    else if (s.budget == 0) { st: "zero_budget", vic: [], cap2: s.cap }
    else if (charge > s.budget) { st: "no_room", vic: [], cap2: s.cap }
    else if (fm == 1) { st: "oom", vic: [], cap2: s.cap }
    else {
      val p = plan(s, charge)
      if (not(p.ok)) { st: "no_room", vic: [], cap2: s.cap }
      else if (fm == 2 and p.cap2 > s.cap) { st: "oom", vic: [], cap2: s.cap }
      else { st: "ok", vic: p.vic, cap2: p.cap2 }
    }
  }

  pure def commit(s: S, r: S, chk: Check, kind: int, sk: int, wk: int, pr: int, c: int): S = {
    val id = s.next_id + 1
    val es1 = drop_all(s.ents, chk.vic)
    val ne = { k: kind, sk: sk, wk: wk, par: pr, vis: true, pins: 1, edges: 0, last: s.epoch, chg: base_of(kind) + 3 * c }
    val es2 = put_ent(es1, id, ne)
    val es3 =
      if (kind == 2) put_ent(es2, pr, { ...ent(es2, pr), edges: ent(es2, pr).edges + 1, last: s.epoch })
      else es2
    val r2 = issue({ ...r, ents: es3, next_id: id, cap: chk.cap2, ev: r.ev + length(chk.vic) }, id)
    { ...r2, st: "ok" }
  }

  // -------------------------------------------------------------- transitions

  pure def with_op(s: S, name: str, x1: int, x2: int, x3: int, fm: int): S =
    { ...s, op: name, a1: x1, a2: x2, a3: x3, fl: fm }

  pure def do_init(s: S, b: int): S =
    { ...BLANK, op: "init", a1: b, st: "ok", ready: true, budget: b, owner: s.owner + 1, vault: s.vault }

  pure def do_begin(s: S): S = {
    val r = with_op(s, "begin", 0, 0, 0, 0)
    if (s.epoch >= LIM_EPOCH) { ...r, st: "exhausted" } else { ...r, st: "ok", epoch: s.epoch + 1 }
  }

  pure def do_acq_shape(s: S, k: int): S = {
    val r = with_op(s, "acq_shape", k, 0, 0, 0)
    if (k == 2) { ...r, st: "invalid" }
    else {
      val id = find_shape(s.ents, k)
      if (id == 0) { ...r, st: "miss", ms: s.ms + 1 }
      else if (not(can_borrow(s, id))) { ...r, st: "exhausted" }
      else {
        val e = ent(s.ents, id)
        val r2 = issue(r, id)
        { ...r2, st: "hit", hs: s.hs + 1, ents: put_ent(s.ents, id, { ...e, pins: e.pins + 1, last: s.epoch }) }
      }
    }
  }

  pure def do_acq_layout(s: S, h: int, w: int): S = {
    val r = with_op(s, "acq_layout", h, w, 0, 0)
    if (w == 3) { ...r, st: "invalid" }
    else {
      val pid = resolve(s, h)
      if (pid == 0 or ent(s.ents, pid).k != 1) { ...r, st: "stale" }
      else if (not(ent(s.ents, pid).vis)) { ...r, st: "retired_parent" }
      else {
        val id = find_layout(s.ents, pid, w)
        if (id == 0) { ...r, st: "miss", ml: s.ml + 1 }
        else if (not(can_borrow(s, id))) { ...r, st: "exhausted" }
        else {
          val e = ent(s.ents, id)
          val es1 = put_ent(s.ents, id, { ...e, pins: e.pins + 1, last: s.epoch })
          val es2 = put_ent(es1, pid, { ...ent(es1, pid), last: s.epoch })
          val r2 = issue(r, id)
          { ...r2, st: "hit", hl: s.hl + 1, ents: es2 }
        }
      }
    }
  }

  pure def do_pub_shape(s: S, k: int, c: int, fm: int): S = {
    val r = with_op(s, "pub_shape", k, 0, c, fm)
    if (k == 2) { ...r, st: "invalid" }
    else if (find_shape(s.ents, k) != 0) { ...r, st: "duplicate" }
    else {
      val chk = pub_check(s, 1, c, fm, false)
      if (chk.st != "ok") { ...r, st: chk.st } else commit(s, r, chk, 1, k, 0, 0, c)
    }
  }

  pure def do_pub_layout(s: S, h: int, w: int, c: int, fm: int): S = {
    val r = with_op(s, "pub_layout", h, w, c, fm)
    if (w == 3) { ...r, st: "invalid" }
    else {
      val pid = resolve(s, h)
      if (pid == 0 or ent(s.ents, pid).k != 1) { ...r, st: "stale" }
      else if (not(ent(s.ents, pid).vis)) { ...r, st: "retired_parent" }
      else if (find_layout(s.ents, pid, w) != 0) { ...r, st: "duplicate" }
      else {
        val chk = pub_check(s, 2, c, fm, ent(s.ents, pid).edges >= LIM_EDGES)
        if (chk.st != "ok") { ...r, st: chk.st } else commit(s, r, chk, 2, ent(s.ents, pid).sk, w, pid, c)
      }
    }
  }

  pure def do_release(s: S, h: int): S = {
    val r = with_op(s, "release", h, 0, 0, 0)
    val id = resolve(s, h)
    if (id == 0) { ...r, st: "stale" }
    else {
      val hd = s.vault.nth(h)
      { ...r, st: "ok", slots: s.slots.replaceAt(hd.slot, FREE), ents: release_es(s.ents, id) }
    }
  }

  pure def do_invalidate(s: S, k: int): S = {
    val r = with_op(s, "invalidate", k, 0, 0, 0)
    if (k == 2) { ...r, st: "invalid" }
    else {
      val id = find_shape(s.ents, k)
      if (id == 0) { ...r, st: "miss" }
      else {
        val es1 = retire_children(s.ents, id)
        val es2 = sweep(put_ent(es1, id, { ...ent(es1, id), vis: false }))
        { ...r, st: "ok", ents: es2, cap: if (vis_count(es2) == 0) 0 else s.cap }
      }
    }
  }

  pure def do_clear(s: S): S = {
    val r = with_op(s, "clear", 0, 0, 0, 0)
    { ...r, st: "ok", ents: sweep(retire_all(s.ents)), cap: 0 }
  }

  pure def do_destroy(s: S): S = {
    val r = with_op(s, "destroy", 0, 0, 0, 0)
    if (live_slots(s.slots) > 0) { ...r, st: "busy" }
    else { ...BLANK, op: "destroy", st: "ok", owner: s.owner, vault: s.vault }
  }

  // ----------------------------------------------------------- state machine

  var op: str
  var a1: int
  var a2: int
  var a3: int
  var fl: int
  var st: str
  var ready: bool
  var budget: int
  var owner: int
  var epoch: int
  var next_id: int
  var serial: int
  var cap: int
  var ents: List[Entry]
  var slots: List[Slot]
  var vault: List[Handle]
  var hs: int
  var ms: int
  var hl: int
  var ml: int
  var ev: int

  val cur: S = {
    op: op, a1: a1, a2: a2, a3: a3, fl: fl, st: st,
    ready: ready, budget: budget, owner: owner, epoch: epoch, next_id: next_id, serial: serial, cap: cap,
    ents: ents, slots: slots, vault: vault,
    hs: hs, ms: ms, hl: hl, ml: ml, ev: ev
  }

  action apply(r: S): bool = all {
    op' = r.op, a1' = r.a1, a2' = r.a2, a3' = r.a3, fl' = r.fl, st' = r.st,
    ready' = r.ready, budget' = r.budget, owner' = r.owner, epoch' = r.epoch,
    next_id' = r.next_id, serial' = r.serial, cap' = r.cap,
    ents' = r.ents, slots' = r.slots, vault' = r.vault,
    hs' = r.hs, ms' = r.ms, hl' = r.hl, ml' = r.ml, ev' = r.ev
  }

  action init: bool = {
    nondet b = BUDGETS.oneOf()
    apply(do_init(BLANK, b))
  }

  action step: bool = {
    nondet b = BUDGETS.oneOf()
    nondet k = 0.to(2).oneOf()
    nondet w = 0.to(3).oneOf()
    nondet c = 1.to(2).oneOf()
    nondet f = 0.to(2).oneOf()
    nondet h = 0.to(max_i(length(vault) - 1, 0)).oneOf()
    any {
      all { not(ready), apply(do_init(cur, b)) },
      all { ready, apply(do_begin(cur)) },
      all { ready, apply(do_acq_shape(cur, k)) },
      all { ready, length(vault) > 0, apply(do_acq_layout(cur, h, w)) },
      all { ready, apply(do_pub_shape(cur, k, c, f)) },
      all { ready, length(vault) > 0, apply(do_pub_layout(cur, h, w, c, f)) },
      all { ready, length(vault) > 0, apply(do_release(cur, h)) },
      all { ready, apply(do_invalidate(cur, k)) },
      all { ready, apply(do_clear(cur)) },
      all { ready, apply(do_destroy(cur)) }
    }
  }

  // ------------------------------------------------------------- invariants

  pure def forall_ids(f: int => bool): bool = IDS.foldl(true, (a, i) => a and f(i))

  val pins_match: bool = forall_ids(i =>
    ent(ents, i).pins == length(slots.select(x => x.serial != 0 and x.ent == i)))

  val edges_match: bool = forall_ids(i =>
    ent(ents, i).edges == length(IDS.select(j => ent(ents, j).k == 2 and ent(ents, j).par == i)))

  val parents_ok: bool = forall_ids(i =>
    (ent(ents, i).k == 2) implies
      (ent(ents, ent(ents, i).par).k == 1 and (ent(ents, i).vis implies ent(ents, ent(ents, i).par).vis)))

  // Even when both are retired and the parent has no direct pin, a pinned
  // layout keeps one edge on its parent.
  val leased_parent_kept: bool = forall_ids(i =>
    (ent(ents, i).k == 2 and ent(ents, i).pins > 0) implies ent(ents, ent(ents, i).par).edges >= 1)

  val unique_visible: bool = forall_ids(i => forall_ids(j =>
    (i != j and ent(ents, i).k != 0 and ent(ents, i).vis and ent(ents, j).k == ent(ents, i).k and ent(ents, j).vis) implies
      (ent(ents, i).sk != ent(ents, j).sk or ent(ents, i).par != ent(ents, j).par or ent(ents, i).wk != ent(ents, j).wk)))

  val bounded: bool = and {
    retained(ents, cap) <= budget,
    epoch <= LIM_EPOCH,
    serial <= LIM_SERIAL,
    next_id <= LIM_ID,
    forall_ids(i => ent(ents, i).pins <= LIM_PINS and ent(ents, i).edges <= LIM_EDGES)
  }

  val index_ok: bool = and {
    (vis_count(ents) == 0) implies (cap == 0),
    vis_count(ents) <= cap,
    cap == 0 or [1, 2, 4, 8, 16].foldl(false, (a, p) => a or p == cap)
  }

  val ids_ok: bool = forall_ids(i => (ent(ents, i).k != 0) implies (i <= next_id))

  val safe: bool = and {
    pins_match, edges_match, parents_ok, leased_parent_kept, unique_visible, bounded, index_ok, ids_ok,
    ready or (live_slots(slots) == 0 and vis_count(ents) == 0)
  }

  // Reachability witnesses. Each is violated by some trace; the checker runs
  // them with --invariant and requires the violation, so the actions are not
  // vacuous.
  val no_evict: bool = ev == 0
  val no_oom: bool = st != "oom"
  val no_stale: bool = st != "stale"
  val no_exhausted: bool = st != "exhausted"
  val no_busy: bool = st != "busy"
  val no_duplicate: bool = st != "duplicate"
  val no_retired_parent: bool = st != "retired_parent"
  val no_zero_budget: bool = st != "zero_budget"
  val no_no_room: bool = st != "no_room"
  val no_layout_hit: bool = hl == 0
  val no_shape_hit: bool = hs == 0
  val no_growth: bool = cap < 2
  val no_retired: bool = forall_ids(i => not(ent(ents, i).k != 0 and not(ent(ents, i).vis)))
  val no_reinit: bool = owner < 2
  val no_invalid: bool = st != "invalid"

  // ----------------------------------------------------------- directed runs

  action t_init(b: int): bool = apply(do_init(BLANK, b))
  action t_reinit(b: int): bool = apply(do_init(cur, b))
  action t_begin: bool = apply(do_begin(cur))
  action t_acq_s(k: int): bool = apply(do_acq_shape(cur, k))
  action t_acq_l(h: int, w: int): bool = apply(do_acq_layout(cur, h, w))
  action t_pub_s(k: int, c: int, f: int): bool = apply(do_pub_shape(cur, k, c, f))
  action t_pub_l(h: int, w: int, c: int, f: int): bool = apply(do_pub_layout(cur, h, w, c, f))
  action t_rel(h: int): bool = apply(do_release(cur, h))
  action t_inv(k: int): bool = apply(do_invalidate(cur, k))
  action t_clear: bool = apply(do_clear(cur))
  action t_destroy: bool = apply(do_destroy(cur))

  // Assertion steps preserve the cache. Use distinct metadata so ITF replay
  // cannot apply the preceding mutation twice.
  action check_that(p: bool): bool = all {
    p,
    op' = "assert", a1' = 0, a2' = 0, a3' = 0, fl' = 0, st' = st, ready' = ready, budget' = budget,
    owner' = owner, epoch' = epoch, next_id' = next_id, serial' = serial, cap' = cap,
    ents' = ents, slots' = slots, vault' = vault, hs' = hs, ms' = ms, hl' = hl, ml' = ml, ev' = ev
  }


  // S/A, S/B, A pinned twice, direct S released, invalidation, reinsertion and
  // both release orders. Handles: 0 S, 1 A, 2 B, 3 second pin of A, 4 fresh S.
  run lifecycleTest = {
    t_init(B_BIG)
      .then(t_pub_s(0, 1, 0))
      .then(t_pub_l(0, 0, 1, 0))
      .then(t_pub_l(0, 1, 1, 0))
      .then(t_rel(2))
      .then(t_acq_l(0, 0))
      .then(t_rel(0))
      .then(t_inv(0))
      .then(check_that(st == "ok" and vis_count(ents) == 0 and cap == 0 and not(no_retired)))
      .then(t_pub_s(0, 1, 0))
      .then(t_rel(4))
      .then(t_rel(1))
      .then(t_rel(3))
      .then(check_that(st == "ok" and no_retired))
      .then(t_clear)
      .then(check_that(st == "ok" and sum_chg(ents) == 0))
  }

  // Publication through a retired parent that is still pinned.
  run retiredParentTest = {
    t_init(B_BIG)
      .then(t_pub_s(0, 1, 0))
      .then(t_pub_l(0, 0, 1, 0))
      .then(t_inv(0))
      .then(t_pub_l(0, 1, 1, 0))
      .then(check_that(st == "retired_parent"))
      .then(t_acq_l(0, 0))
      .then(check_that(st == "retired_parent"))
      .then(t_rel(0))
      .then(t_rel(1))
      .then(check_that(st == "ok" and sum_chg(ents) == 0))
  }

  // Both are retired; the parent has no direct pin and one edge.
  run retiredChildKeepsParentTest = {
    t_init(B_BIG)
      .then(t_pub_s(0, 1, 0))
      .then(t_pub_l(0, 0, 1, 0))
      .then(t_rel(0))
      .then(t_clear)
      .then(check_that(cap == 0 and not(no_retired) and sum_chg(ents) > 0))
      .then(t_rel(1))
      .then(check_that(sum_chg(ents) == 0))
  }

  run duplicateTest = {
    t_init(B_BIG)
      .then(t_pub_s(0, 1, 0))
      .then(t_pub_s(0, 1, 0))
      .then(check_that(st == "duplicate"))
      .then(t_pub_l(0, 0, 1, 0))
      .then(t_pub_l(0, 0, 1, 0))
      .then(check_that(st == "duplicate" and next_id == 2))
  }

  // Three slots in use: a further acquire or publication is exhausted.
  run slotsFullTest = {
    t_init(B_BIG)
      .then(t_pub_s(0, 1, 0))
      .then(t_pub_s(1, 1, 0))
      .then(t_acq_s(0))
      .then(t_acq_s(1))
      .then(check_that(st == "exhausted"))
      .then(t_pub_l(0, 0, 1, 0))
      .then(check_that(st == "exhausted"))
      .then(t_destroy)
      .then(check_that(st == "busy"))
  }

  // A released ticket saved before destroy is rejected after reinit although
  // its slot and serial are reissued.
  run staleAfterReinitTest = {
    t_init(B_BIG)
      .then(t_pub_s(0, 1, 0))
      .then(t_rel(0))
      .then(t_destroy)
      .then(check_that(st == "ok" and not(ready)))
      .then(t_reinit(B_BIG))
      .then(t_pub_s(0, 1, 0))
      .then(check_that(owner == 2))
      .then(t_rel(0))
      .then(check_that(st == "stale"))
      .then(t_rel(1))
      .then(check_that(st == "ok"))
  }

  run pressureTest = {
    t_init(B_TWO)
      .then(t_pub_s(0, 1, 0))
      .then(t_pub_l(0, 0, 1, 0))
      .then(t_rel(1))
      .then(t_begin)
      .then(t_begin)
      .then(t_begin)
      .then(t_pub_l(0, 1, 1, 0))
      .then(check_that(st == "ok" and ev >= 1))
  }

  run exactFitTest = {
    t_init(B_ONE)
      .then(t_pub_s(0, 1, 0))
      .then(check_that(st == "ok" and retained(ents, cap) == B_ONE))
      .then(t_rel(0))
      .then(t_pub_s(1, 1, 0))
      .then(check_that(st == "ok" and ev == 1))
  }

  run zeroBudgetTest = {
    t_init(0)
      .then(t_pub_s(0, 1, 0))
      .then(check_that(st == "zero_budget" and sum_chg(ents) == 0 and cap == 0))
  }

  run allocationFailureTest = {
    t_init(B_BIG)
      .then(t_pub_s(0, 1, 1))
      .then(check_that(st == "oom" and next_id == 0))
      .then(t_pub_s(0, 1, 0))
      .then(t_pub_s(1, 1, 2))
      .then(check_that(st == "oom" and cap == 1 and vis_count(ents) == 1))
      .then(t_pub_s(1, 1, 0))
      .then(check_that(st == "ok" and cap == 2))
  }

  run epochExhaustionTest = {
    t_init(B_BIG)
      .then(t_begin).then(t_begin).then(t_begin).then(t_begin)
      .then(check_that(epoch == LIM_EPOCH))
      .then(t_begin)
      .then(check_that(st == "exhausted" and epoch == LIM_EPOCH))
  }

  run idExhaustionTest = {
    t_init(B_BIG)
      .then(t_pub_s(0, 1, 0)).then(t_rel(0)).then(t_inv(0))
      .then(t_pub_s(0, 1, 0)).then(t_rel(1)).then(t_inv(0))
      .then(t_pub_s(0, 1, 0)).then(t_rel(2)).then(t_inv(0))
      .then(t_pub_s(0, 1, 0)).then(t_rel(3)).then(t_inv(0))
      .then(t_pub_s(0, 1, 0)).then(t_rel(4)).then(t_inv(0))
      .then(t_pub_s(0, 1, 0)).then(t_rel(5)).then(t_inv(0))
      .then(check_that(next_id == LIM_ID))
      .then(t_pub_s(0, 1, 0))
      .then(check_that(st == "exhausted"))
  }

  run edgeExhaustionTest = {
    t_init(B_BIG)
      .then(t_pub_s(0, 1, 0))
      .then(t_pub_l(0, 0, 1, 0))
      .then(t_rel(1))
      .then(t_pub_l(0, 1, 1, 0))
      .then(t_rel(2))
      .then(t_pub_l(0, 2, 1, 0))
      .then(check_that(st == "exhausted" and next_id == 3))
  }

  run invalidInputsTest = {
    t_init(B_BIG)
      .then(t_pub_s(0, 1, 0))
      .then(t_acq_s(2))
      .then(check_that(st == "invalid" and hs == 0 and ms == 0))
      .then(t_acq_l(0, 3))
      .then(check_that(st == "invalid" and ml == 0))
      .then(t_pub_s(2, 1, 0))
      .then(check_that(st == "invalid" and next_id == 1))
  }

  // Growth: the index doubles with leases held, and a failed bucket
  // allocation leaves membership and charges unchanged.
  run indexGrowthTest = {
    t_init(B_BIG)
      .then(t_pub_s(0, 1, 0))
      .then(check_that(cap == 1))
      .then(t_pub_l(0, 0, 1, 0))
      .then(check_that(cap == 2))
      .then(t_rel(1))
      .then(t_pub_l(0, 1, 1, 2))
      .then(check_that(st == "oom" and cap == 2 and vis_count(ents) == 2))
      .then(t_pub_l(0, 1, 1, 0))
      .then(check_that(st == "ok" and cap == 4))
  }
}
