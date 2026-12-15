// State model of odin/sprite_cache (design.md "Arithmetic proof and state replay").
//
// Both protection contracts over one key map and one recency order:
//   mode 0  Slots: per-slot pin multiplicities protect an entry until the matching release.
//   mode 1  Frame: Idle -> Preparing -> Pending -> Inflight -> Idle, the protected set is the
//           suffix of entries acquired by the active frame id.
// The model is bounded below machine saturation; counter exhaustion is covered by unit tests.
//
// Keys 0..4 are valid; key 5 is an invalid key. Charges are fixed per key so the replay can
// size fake sprites: 100, 100, 200, 0, 400 (key 4 exceeds the byte limit). The limits are
// capacity 3 and 300 bytes. Handles identify fake sprites (`h`); `gone` is the destroy history
// and survives cache destruction like the fake ledger does.
//
// Failure input `fl` (acquisitions): 1 the backend refuses, 2 it refuses with an allocation
// stage, 3 the key clone allocation fails. For init: 1 fails the first allocation.
//
// Every state records the action name and its inputs, and `st`, the observed result. The
// pseudo action "assert" compares the whole state again without calling production.
module cache {
  type Ent = { k: int, h: int, p0: int, p1: int, s: bool }

  type Res = {
    ord: List[Ent], bytes: int, hits: int, adm: int, evi: int, att: int, suc: int,
    made: int, gone: List[int], st: str
  }

  type Plan = { vs: List[Ent], cnt: int, ret: int, done: bool }

  pure val CAP: int = 3
  pure val MAXB: int = 300
  pure val SLOTS: int = 2

  var ready: bool
  var mode: int
  var ord: List[Ent]
  var phase: int
  var last_id: int
  var active: int
  var bytes: int
  var hits: int
  var adm: int
  var evi: int
  var att: int
  var suc: int
  var made: int
  var gone: List[int]
  var op: str
  var st: str
  var a1: int
  var a2: int
  var a3: int
  var fl: int

  pure def charge(k: int): int =
    if (k == 0) 100 else if (k == 1) 100 else if (k == 2) 200 else if (k == 3) 0 else 400

  pure def valid_key(k: int): bool = k >= 0 and k <= 4

  pure def has(l: List[Ent], k: int): bool = l.indices().exists(i => l[i].k == k)

  pure def entry_of(l: List[Ent], k: int): Ent =
    l.foldl({ k: -1, h: 0, p0: 0, p1: 0, s: false }, (acc, e) => if (e.k == k) e else acc)

  pure def prot(m: int, e: Ent): bool = if (m == 0) e.p0 + e.p1 > 0 else e.s

  pure def fits(cnt: int, ret: int, c: int): bool = cnt < CAP and ret <= MAXB and c <= MAXB - ret

  pure def unstamp(l: List[Ent]): List[Ent] = l.foldl(List(), (a, e) => a.append({ ...e, s: false }))

  pure def total_pins(l: List[Ent]): int = l.foldl(0, (a, e) => a + e.p0 + e.p1)

  pure def handles(l: List[Ent]): List[int] = l.foldl(List(), (a, e) => a.append(e.h))

  pure def pick(sel: int, act: int): int = if (sel == 0) act else if (sel == 1) 0 else act + 1

  // The shortest sufficient prefix of the eligible entries in recency order.
  pure def plan(m: int, l: List[Ent], b: int, c: int): Plan =
    l.foldl(
      { vs: List(), cnt: l.length(), ret: b, done: fits(l.length(), b, c) },
      (p, e) =>
        if (p.done or prot(m, e)) p
        else {
          vs: p.vs.append(e),
          cnt: p.cnt - 1,
          ret: p.ret - charge(e.k),
          done: fits(p.cnt - 1, p.ret - charge(e.k), c)
        }
    )

  // One acquisition after every precondition passed. Mirrors the hit, miss, limit, busy,
  // clone-failure and commit paths of acquire().
  pure def acquire(m: int, slot: int, k: int, f: int, o: List[Ent], b: int, h: int, ad: int,
                   ev: int, at: int, su: int, mk: int, go: List[int]): Res = {
    val unchanged = { ord: o, bytes: b, hits: h, adm: ad, evi: ev, att: at, suc: su, made: mk, gone: go, st: "" }
    if (has(o, k)) {
      val e = entry_of(o, k)
      val e2 =
        if (m == 0) { ...e, p0: if (slot == 0) e.p0 + 1 else e.p0, p1: if (slot == 1) e.p1 + 1 else e.p1 }
        else { ...e, s: true }
      { ...unchanged, ord: o.select(x => x.k != k).append(e2), hits: h + 1, st: "ok" }
    } else if (f == 1) {
      { ...unchanged, att: at + 1, st: "failed" }
    } else if (f == 2) {
      { ...unchanged, att: at + 1, st: "allocation" }
    } else {
      val hd = mk + 1
      val c = charge(k)
      val made_ = { ...unchanged, att: at + 1, suc: su + 1, made: hd }
      if (c > MAXB) { ...made_, gone: go.append(hd), st: "limit" }
      else {
        val p = plan(m, o, b, c)
        if (not(p.done)) { ...made_, gone: go.append(hd), st: "busy" }
        else if (f == 3) { ...made_, gone: go.append(hd), st: "allocation" }
        else {
          val kept = o.select(x => not(p.vs.indices().exists(i => p.vs[i].h == x.h)))
          val e0 = {
            k: k, h: hd,
            p0: if (m == 0 and slot == 0) 1 else 0,
            p1: if (m == 0 and slot == 1) 1 else 0,
            s: m == 1
          }
          {
            ...made_,
            ord: kept.append(e0),
            bytes: p.ret + c,
            adm: ad + 1,
            evi: ev + p.vs.length(),
            gone: go.concat(handles(p.vs)),
            st: "ok"
          }
        }
      }
    }
  }

  // ---- actions ------------------------------------------------------------------------------------

  action keep: bool = all {
    ready' = ready, mode' = mode, ord' = ord, phase' = phase, last_id' = last_id, active' = active,
    bytes' = bytes, hits' = hits, adm' = adm, evi' = evi, att' = att, suc' = suc, made' = made,
    gone' = gone
  }

  action reject(o: str, x1: int, x2: int, x3: int, f: int, s: str): bool = all {
    keep, op' = o, a1' = x1, a2' = x2, a3' = x3, fl' = f, st' = s
  }

  // Compares the complete state again; production is not called.
  action check_that(p: bool): bool = all {
    p, keep, op' = "assert", a1' = 0, a2' = 0, a3' = 0, fl' = 0, st' = st
  }

  action fresh(m: int, f: int, mk: int, go: List[int]): bool = all {
    ready' = true, mode' = m, ord' = List(), phase' = 0, last_id' = 0, active' = 0, bytes' = 0,
    hits' = 0, adm' = 0, evi' = 0, att' = 0, suc' = 0, made' = mk, gone' = go,
    op' = "init", st' = "ok", a1' = m, a2' = 0, a3' = 0, fl' = f
  }

  // The initial state is a successful init of one mode with a clean ledger.
  action init: bool = {
    nondet m = oneOf(Set(0, 1))
    fresh(m, 0, 0, List())
  }

  action initMode(m: int): bool = fresh(m, 0, 0, List())

  action doInit(m: int, f: int): bool =
    if (ready) reject("init", m, 0, 0, f, "invalid")
    else if (f == 1) reject("init", m, 0, 0, f, "allocation")
    else fresh(m, f, made, gone)

  action acqSlot(k: int, s: int, f: int): bool =
    if (not(ready)) reject("acq_slot", k, s, 0, f, "invalid")
    else if (mode != 0) reject("acq_slot", k, s, 0, f, "state")
    else if (s < 0 or s >= SLOTS or not(valid_key(k))) reject("acq_slot", k, s, 0, f, "invalid")
    else {
      val r = acquire(mode, s, k, f, ord, bytes, hits, adm, evi, att, suc, made, gone)
      all {
        ready' = ready, mode' = mode, phase' = phase, last_id' = last_id, active' = active,
        ord' = r.ord, bytes' = r.bytes, hits' = r.hits, adm' = r.adm, evi' = r.evi, att' = r.att,
        suc' = r.suc, made' = r.made, gone' = r.gone,
        op' = "acq_slot", a1' = k, a2' = s, a3' = 0, fl' = f, st' = r.st
      }
    }

  action relSlot(k: int, s: int): bool =
    if (not(ready) or mode != 0 or s < 0 or s >= SLOTS or not(has(ord, k)))
      reject("rel_slot", k, s, 0, 0, "none")
    else {
      val e = entry_of(ord, k)
      val n = if (s == 0) e.p0 else e.p1
      if (n == 0) reject("rel_slot", k, s, 0, 0, "none")
      else {
        val e2 = { ...e, p0: if (s == 0) e.p0 - 1 else e.p0, p1: if (s == 1) e.p1 - 1 else e.p1 }
        all {
          ready' = ready, mode' = mode, phase' = phase, last_id' = last_id, active' = active,
          ord' = ord.foldl(List(), (a, x) => a.append(if (x.k == k) e2 else x)),
          bytes' = bytes, hits' = hits, adm' = adm, evi' = evi, att' = att, suc' = suc,
          made' = made, gone' = gone,
          op' = "rel_slot", a1' = k, a2' = s, a3' = 0, fl' = 0, st' = "ok"
        }
      }
    }

  action beginF: bool =
    if (not(ready)) reject("begin", 0, 0, 0, 0, "invalid")
    else if (mode != 1 or phase != 0) reject("begin", 0, 0, 0, 0, "state")
    else all {
      ready' = ready, mode' = mode, ord' = unstamp(ord), phase' = 1, last_id' = last_id + 1,
      active' = last_id + 1, bytes' = bytes, hits' = hits, adm' = adm, evi' = evi, att' = att,
      suc' = suc, made' = made, gone' = gone,
      op' = "begin", a1' = 0, a2' = 0, a3' = 0, fl' = 0, st' = "ok"
    }

  action acqFrame(k: int, sel: int, f: int): bool =
    if (not(ready)) reject("acq_frame", k, 0, sel, f, "invalid")
    else if (mode != 1 or phase != 1 or pick(sel, active) == 0 or pick(sel, active) != active)
      reject("acq_frame", k, 0, sel, f, "state")
    else if (not(valid_key(k))) reject("acq_frame", k, 0, sel, f, "invalid")
    else {
      val r = acquire(mode, 0, k, f, ord, bytes, hits, adm, evi, att, suc, made, gone)
      all {
        ready' = ready, mode' = mode, phase' = phase, last_id' = last_id, active' = active,
        ord' = r.ord, bytes' = r.bytes, hits' = r.hits, adm' = r.adm, evi' = r.evi, att' = r.att,
        suc' = r.suc, made' = r.made, gone' = r.gone,
        op' = "acq_frame", a1' = k, a2' = 0, a3' = sel, fl' = f, st' = r.st
      }
    }

  // abort: 1 -> 0, seal: 1 -> 2, discard: 2 -> 0, submit: 2 -> 3, complete: 3 -> 0.
  action trans(o: str, sel: int, src: int, dst: int): bool =
    if (not(ready)) reject(o, 0, 0, sel, 0, "invalid")
    else if (mode != 1 or phase != src or pick(sel, active) == 0 or pick(sel, active) != active)
      reject(o, 0, 0, sel, 0, "state")
    else all {
      ready' = ready, mode' = mode, phase' = dst, last_id' = last_id,
      active' = if (dst == 0) 0 else active,
      ord' = if (dst == 0) unstamp(ord) else ord,
      bytes' = bytes, hits' = hits, adm' = adm, evi' = evi, att' = att, suc' = suc, made' = made,
      gone' = gone,
      op' = o, a1' = 0, a2' = 0, a3' = sel, fl' = 0, st' = "ok"
    }

  action abortF(sel: int): bool = trans("abort", sel, 1, 0)
  action sealF(sel: int): bool = trans("seal", sel, 1, 2)
  action discardF(sel: int): bool = trans("discard", sel, 2, 0)
  action submitF(sel: int): bool = trans("submit", sel, 2, 3)
  action completeF(sel: int): bool = trans("complete", sel, 3, 0)

  action destroyC: bool =
    if (not(ready)) reject("destroy", 0, 0, 0, 0, "ok")
    else if (total_pins(ord) > 0 or phase != 0) reject("destroy", 0, 0, 0, 0, "refused")
    else all {
      ready' = false, mode' = 0, ord' = List(), phase' = 0, last_id' = 0, active' = 0, bytes' = 0,
      hits' = 0, adm' = 0, evi' = 0, att' = 0, suc' = 0, made' = made,
      gone' = gone.concat(handles(ord)),
      op' = "destroy", a1' = 0, a2' = 0, a3' = 0, fl' = 0, st' = "ok"
    }

  // Biased id selector: mostly the active id, sometimes zero or a wrong id.
  pure def sel_of(r: int): int = if (r < 6) 0 else if (r == 6) 1 else 2

  action step: bool = {
    nondet k = oneOf(0.to(5))
    nondet s = oneOf(0.to(2))
    nondet f = oneOf(0.to(3))
    nondet r = oneOf(0.to(7))
    nondet m = oneOf(Set(0, 1))
    any {
      acqSlot(k, s, f),
      acqSlot(k, s, 0),
      relSlot(k, s),
      beginF,
      acqFrame(k, sel_of(r), f),
      acqFrame(k, 0, 0),
      abortF(sel_of(r)),
      sealF(sel_of(r)),
      discardF(sel_of(r)),
      submitF(sel_of(r)),
      completeF(sel_of(r)),
      completeF(0),
      destroyC,
      doInit(m, f)
    }
  }

  // ---- invariants 1-5 -------------------------------------------------------------------------------

  val unique_keys = ord.indices().forall(i => ord.indices().forall(j => i == j or ord[i].k != ord[j].k))
  val sum_bytes = ord.foldl(0, (a, e) => a + charge(e.k))
  val live_handles = handles(ord)
  val handles_ok = ord.indices().forall(i =>
    ord[i].h >= 1 and ord[i].h <= made and not(gone.indices().exists(j => gone[j] == ord[i].h)))
  val gone_unique = gone.indices().forall(i => gone.indices().forall(j => i == j or gone[i] != gone[j]))
  val live_unique = live_handles.indices().forall(i =>
    live_handles.indices().forall(j => i == j or live_handles[i] != live_handles[j]))
  val pins_ok = ord.indices().forall(i => ord[i].p0 >= 0 and ord[i].p1 >= 0)
  // Frame protection is a suffix of the recency order.
  val suffix_ok = ord.indices().forall(i =>
    ord.indices().forall(j => not(i < j and ord[i].s and not(ord[j].s))))
  val modes_ok = and {
    mode == 0 or total_pins(ord) == 0,
    mode == 1 or ord.indices().forall(i => not(ord[i].s)),
    phase == 0 or mode == 1,
    (phase == 0) == (active == 0),
    ord.indices().forall(i => phase != 0 or not(ord[i].s))
  }
  val safe = and {
    ord.length() <= CAP,
    unique_keys,
    bytes == sum_bytes,
    bytes >= 0 and bytes <= MAXB,
    made == gone.length() + ord.length(),
    handles_ok,
    gone_unique,
    live_unique,
    pins_ok,
    suffix_ok,
    modes_ok,
    active <= last_id,
    evi <= adm,
    adm <= suc,
    suc <= att,
    ready or (ord.length() == 0 and bytes == 0)
  }

  // ---- reachability witnesses (each is expected to be violated) -------------------------------

  val no_busy = st != "busy"
  val no_limit = st != "limit"
  val no_eviction = evi == 0
  val no_alloc_rollback = st != "allocation"
  val no_inflight = phase != 3
  val no_frame_reject = not(op == "seal" and st == "state")
  val no_shared_pin = not(ord.indices().exists(i => ord[i].p0 > 0 and ord[i].p1 > 0))
  val no_destroy_refused = st != "refused"
  val no_frame_protect = not(ord.indices().exists(i => ord[i].s))

  // ---- directed traces ------------------------------------------------------------------------------

  run slotLifecycleTest = {
    initMode(0)
      .then(acqSlot(0, 0, 0))
      .then(acqSlot(0, 0, 0))
      .then(acqSlot(0, 1, 0))
      .then(relSlot(0, 1))
      .then(relSlot(0, 0))
      .then(relSlot(0, 0))
      .then(relSlot(0, 0))
      .then(check_that(st == "none"))
      .then(acqSlot(1, 1, 0))
      .then(relSlot(1, 1))
      .then(check_that(hits == 2 and adm == 2 and st == "ok"))
  }

  run slotBusyTest = {
    initMode(0)
      .then(acqSlot(0, 0, 0))
      .then(acqSlot(1, 1, 0))
      .then(acqSlot(2, 0, 0))
      .then(check_that(st == "busy" and evi == 0))
      .then(relSlot(0, 0))
      .then(acqSlot(2, 0, 0))
      .then(check_that(st == "ok" and evi == 1))
  }

  run slotCrossSlotTest = {
    initMode(0)
      .then(acqSlot(0, 0, 0))
      .then(acqSlot(0, 1, 0))
      .then(acqSlot(0, 0, 0))
      .then(relSlot(0, 1))
      .then(relSlot(0, 0))
      .then(acqSlot(1, 0, 0))
      .then(acqSlot(2, 1, 0))
      .then(check_that(st == "busy"))
      .then(relSlot(0, 0))
      .then(destroyC)
      .then(check_that(st == "refused"))
      .then(relSlot(1, 0))
      .then(destroyC)
      .then(check_that(st == "ok" and not(ready)))
      .then(destroyC)
  }

  run slotRollbackTest = {
    initMode(0)
      .then(acqSlot(0, 0, 0))
      .then(relSlot(0, 0))
      .then(acqSlot(1, 0, 0))
      .then(relSlot(1, 0))
      .then(acqSlot(2, 0, 1))
      .then(check_that(st == "failed"))
      .then(acqSlot(2, 0, 2))
      .then(check_that(st == "allocation"))
      .then(acqSlot(2, 0, 3))
      .then(check_that(st == "allocation" and gone.length() == 1))
      .then(acqSlot(4, 0, 0))
      .then(check_that(st == "limit"))
      .then(acqSlot(2, 0, 0))
      .then(check_that(st == "ok"))
  }

  run slotEvictOrderTest = {
    initMode(0)
      .then(acqSlot(0, 0, 0))
      .then(relSlot(0, 0))
      .then(acqSlot(1, 0, 0))
      .then(relSlot(1, 0))
      .then(acqSlot(3, 0, 0))
      .then(relSlot(3, 0))
      .then(acqSlot(0, 1, 0))
      .then(relSlot(0, 1))
      .then(acqSlot(2, 0, 0))
      .then(check_that(st == "ok" and evi == 1))
  }

  run frameLifecycleTest = {
    initMode(1)
      .then(beginF)
      .then(acqFrame(0, 0, 0))
      .then(acqFrame(0, 0, 0))
      .then(acqFrame(1, 0, 0))
      .then(sealF(0))
      .then(submitF(0))
      .then(check_that(phase == 3))
      .then(completeF(0))
      .then(beginF)
      .then(acqFrame(2, 0, 0))
      .then(sealF(0))
      .then(discardF(0))
      .then(beginF)
      .then(abortF(0))
      .then(check_that(phase == 0 and st == "ok"))
  }

  run frameRejectTest = {
    initMode(1)
      .then(sealF(0))
      .then(check_that(st == "state"))
      .then(beginF)
      .then(beginF)
      .then(check_that(st == "state"))
      .then(acqFrame(0, 1, 0))
      .then(check_that(st == "state"))
      .then(acqFrame(0, 2, 0))
      .then(check_that(st == "state"))
      .then(acqFrame(5, 0, 0))
      .then(check_that(st == "invalid"))
      .then(submitF(0))
      .then(check_that(st == "state"))
      .then(sealF(1))
      .then(check_that(st == "state"))
      .then(sealF(0))
      .then(acqFrame(0, 0, 0))
      .then(check_that(st == "state"))
      .then(abortF(0))
      .then(check_that(st == "state"))
      .then(completeF(0))
      .then(check_that(st == "state"))
      .then(destroyC)
      .then(check_that(st == "refused"))
      .then(submitF(0))
      .then(discardF(0))
      .then(check_that(st == "state"))
      .then(sealF(0))
      .then(check_that(st == "state"))
      .then(completeF(0))
      .then(destroyC)
      .then(check_that(st == "ok" and not(ready)))
  }

  run frameBusyAbortTest = {
    initMode(1)
      .then(beginF)
      .then(acqFrame(0, 0, 0))
      .then(acqFrame(1, 0, 0))
      .then(acqFrame(2, 0, 0))
      .then(check_that(st == "busy"))
      .then(abortF(0))
      .then(beginF)
      .then(acqFrame(2, 0, 0))
      .then(check_that(st == "ok" and evi == 1))
  }

  run frameSuffixTest = {
    initMode(1)
      .then(beginF)
      .then(acqFrame(0, 0, 0))
      .then(acqFrame(1, 0, 0))
      .then(acqFrame(3, 0, 0))
      .then(sealF(0))
      .then(submitF(0))
      .then(completeF(0))
      .then(beginF)
      .then(acqFrame(0, 0, 0))
      .then(acqFrame(2, 0, 0))
      .then(check_that(st == "ok" and evi == 1))
      .then(sealF(0))
      .then(submitF(0))
      .then(completeF(0))
      .then(destroyC)
      .then(check_that(made == gone.length()))
  }

  run frameRollbackTest = {
    initMode(1)
      .then(beginF)
      .then(acqFrame(0, 0, 1))
      .then(check_that(st == "failed"))
      .then(acqFrame(0, 0, 3))
      .then(check_that(st == "allocation"))
      .then(acqFrame(4, 0, 0))
      .then(check_that(st == "limit"))
      .then(acqFrame(0, 0, 0))
      .then(check_that(st == "ok"))
      .then(abortF(0))
  }

  run reinitTest = {
    initMode(0)
      .then(doInit(1, 0))
      .then(check_that(st == "invalid" and mode == 0))
      .then(acqSlot(0, 0, 0))
      .then(destroyC)
      .then(check_that(st == "refused"))
      .then(relSlot(0, 0))
      .then(destroyC)
      .then(check_that(st == "ok" and not(ready)))
      .then(doInit(1, 1))
      .then(check_that(st == "allocation" and not(ready)))
      .then(acqSlot(0, 0, 0))
      .then(check_that(st == "invalid"))
      .then(beginF)
      .then(check_that(st == "invalid"))
      .then(doInit(1, 0))
      .then(check_that(st == "ok" and mode == 1))
  }

  run invalidInputsTest = {
    initMode(0)
      .then(acqSlot(5, 0, 0))
      .then(check_that(st == "invalid"))
      .then(acqSlot(0, 2, 0))
      .then(check_that(st == "invalid"))
      .then(beginF)
      .then(check_that(st == "state"))
      .then(acqFrame(0, 0, 0))
      .then(check_that(st == "state"))
      .then(sealF(0))
      .then(check_that(st == "state"))
      .then(relSlot(3, 0))
      .then(check_that(st == "none"))
      .then(relSlot(0, 5))
      .then(check_that(st == "none"))
  }
}
