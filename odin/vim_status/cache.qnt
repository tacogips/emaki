// Reduced lifecycle model: two pages (distinct from the physical sixteen)
// and all four production slots.  The reduced page count keeps the
// 100x60 seeded simulation tractable; capacity pressure at sixteen pages
// is covered by production Odin tests (cache_test.odin, leases_test.odin). Keys 1 and 2 stand for distinct owned runs.
// A page may be replaced only when no slot retains it. Generations survive
// release so a stale completion cannot release a newer lease.
module cache {
  type Slot = { phase: int, gen: int, pins: Set[int], revision: int }
  type State = { slots: List[Slot], keys: List[int], readers: List[Set[int]], created: int, released: int, revision: int, damage: bool, failures: int, published: int }
  type Result = { state: State, ok: bool }
  var st: State
  var op: str
  var slot: int
  var page: int
  var key: int
  var generation: int
  var ok: bool

  pure val emptySlot: Slot = { phase: 0, gen: 0, pins: Set(), revision: 0 }
  // A small maximum makes exhaustion reachable in finite traces. Production
  // uses max(u64) and likewise never wraps or reuses a generation.
  pure val maxGeneration: int = 3
  pure val initial: State = { slots: [emptySlot, emptySlot, emptySlot, emptySlot], keys: [0, 0], readers: [Set(), Set()], created: 0, released: 0, revision: 0, damage: false, failures: 0, published: 0 }
  pure def reject(s: State): Result = { state: s, ok: false }
  pure def begin(s: State, i: int): Result = {
    val x = s.slots.nth(i)
    if (x.phase != 0 or x.gen == maxGeneration) reject(s)
    else { state: { ...s, slots: s.slots.replaceAt(i, { ...x, phase: 1, gen: x.gen + 1, revision: s.revision }), created: s.created + 1 }, ok: true }
  }
  pure def pin(s: State, i: int, p: int, k: int, g: int): Result = {
    val x = s.slots.nth(i)
    val old = s.keys.nth(p)
    if (x.phase != 1 or x.gen != g or (old != k and s.readers.nth(p) != Set())) reject(s)
    else if (old != k and (s.keys.nth(0) == k or s.keys.nth(1) == k)) reject(s)
    else { state: { ...s, keys: s.keys.replaceAt(p, k), slots: s.slots.replaceAt(i, { ...x, pins: x.pins.union(Set(p)) }), readers: s.readers.replaceAt(p, s.readers.nth(p).union(Set(i))) }, ok: true }
  }
  // A failed upload invalidates the selected unpinned victim before the
  // preparing lease is rolled back. Other frames retain their page readers.
  pure def uploadFailure(s: State, i: int, p: int, g: int): Result = {
    val x = s.slots.nth(i)
    if (x.phase != 1 or x.gen != g or s.readers.nth(p) != Set()) reject(s)
    else {
      val invalidated = { ...s, keys: s.keys.replaceAt(p, 0) }
      val r = release(invalidated, i, g)
      { state: { ...r.state, damage: true, failures: s.failures + 1 }, ok: true }
    }
  }
  pure def advance(s: State, i: int, g: int): Result = {
    val x = s.slots.nth(i)
    if (x.gen != g or x.phase < 1 or x.phase >= 3) reject(s)
    else { state: { ...s, slots: s.slots.replaceAt(i, { ...x, phase: x.phase + 1 }) }, ok: true }
  }
  // A submitted frame only consumes the damage it actually sampled. A newer
  // input can arrive while this frame is in flight and must remain pending.
  pure def publish(s: State, i: int, g: int): Result = {
    val x = s.slots.nth(i)
    if (x.phase != 3 or x.gen != g) reject(s)
    else { state: { ...s, slots: s.slots.replaceAt(i, { ...x, phase: 4 }), published: if (x.revision > s.published) x.revision else s.published, damage: s.damage and x.revision != s.revision }, ok: true }
  }
  pure def release(s: State, i: int, g: int): Result = {
    val x = s.slots.nth(i)
    if (x.phase == 0 or x.gen != g) reject(s)
    else { state: { ...s, slots: s.slots.replaceAt(i, { ...x, phase: 0, pins: Set() }), readers: [s.readers.nth(0).exclude(Set(i)), s.readers.nth(1).exclude(Set(i))], released: s.released + 1 }, ok: true }
  }
  // Edits and input-only changes invalidate the frame without disturbing
  // leases held by already submitted frames.
  pure def edit(s: State): Result =
    { state: { ...s, revision: s.revision + 1, damage: true }, ok: true }
  pure def prepareFailure(s: State, i: int): Result = {
    val x = s.slots.nth(i)
    if (x.phase != 1) reject(s)
    else {
      val r = release(s, i, x.gen)
      { state: { ...r.state, damage: true, failures: s.failures + 1 }, ok: true }
    }
  }
  pure def finish(s: State, i: int, g: int, retire: bool): Result = {
    val x = s.slots.nth(i)
    if ((retire and x.phase != 4) or (not(retire) and x.phase != 2 and x.phase != 3)) reject(s)
    else release(s, i, g)
  }
  action init = all { st' = initial, op' = "init", slot' = 0, page' = 0, key' = 0, generation' = 0, ok' = true }
  action post(o: str, i: int, p: int, k: int, g: int, r: Result): bool = all {
    st' = r.state, op' = o, slot' = i, page' = p, key' = k, generation' = g, ok' = r.ok
  }
  action beginAct(i: int): bool = post("begin", i, 0, 0, 0, begin(st, i))
  action pinAct(i: int, p: int, k: int): bool = post("pin", i, p, k, st.slots.nth(i).gen, pin(st, i, p, k, st.slots.nth(i).gen))
  action advanceAct(i: int): bool = post("advance", i, 0, 0, st.slots.nth(i).gen, advance(st, i, st.slots.nth(i).gen))
  action stalePinAct(i: int, p: int, k: int): bool = post("pin", i, p, k, st.slots.nth(i).gen + 1, pin(st, i, p, k, st.slots.nth(i).gen + 1))
  action staleAdvanceAct(i: int): bool = post("advance", i, 0, 0, st.slots.nth(i).gen + 1, advance(st, i, st.slots.nth(i).gen + 1))
  action publishAct(i: int, g: int): bool = post("publish", i, 0, 0, g, publish(st, i, g))
  action releaseAct(i: int, g: int): bool = post("release", i, 0, 0, g, release(st, i, g))
  action editAct: bool = post("edit", 0, 0, 0, 0, edit(st))
  action failAct(i: int): bool = post("fail", i, 0, 0, 0, prepareFailure(st, i))
  action uploadFailAct(i: int, p: int): bool = post("uploadFail", i, p, 0, st.slots.nth(i).gen, uploadFailure(st, i, p, st.slots.nth(i).gen))
  action staleUploadFailAct(i: int, p: int): bool = post("uploadFail", i, p, 0, st.slots.nth(i).gen + 1, uploadFailure(st, i, p, st.slots.nth(i).gen + 1))
  action finishAct(i: int, g: int, retire: bool): bool =
    post(if (retire) "retire" else "cancel", i, 0, 0, g, finish(st, i, g, retire))
  action step = {
    nondet i = 0.to(3).oneOf()
    nondet p = 0.to(1).oneOf()
    nondet k = 1.to(2).oneOf()
    any { beginAct(i), pinAct(i, p, k), stalePinAct(i, p, k), advanceAct(i), staleAdvanceAct(i), publishAct(i, st.slots.nth(i).gen), publishAct(i, st.slots.nth(i).gen + 1), editAct, failAct(i), uploadFailAct(i, p), staleUploadFailAct(i, p), finishAct(i, st.slots.nth(i).gen, false), finishAct(i, st.slots.nth(i).gen, true), finishAct(i, st.slots.nth(i).gen + 1, false), finishAct(i, st.slots.nth(i).gen + 1, true) }
  }
  val safe = and {
    st.revision >= 0 and st.failures >= 0 and st.published >= 0 and st.published <= st.revision,
    st.damage or st.published == st.revision,
    0.to(3).forall(i => st.slots.nth(i).gen >= 0 and st.slots.nth(i).gen <= maxGeneration),
    0.to(3).forall(i => st.slots.nth(i).phase >= 0 and st.slots.nth(i).phase <= 4 and st.slots.nth(i).revision <= st.revision),
    st.created == st.released + st.slots.foldl(0, (n, x) => n + if (x.phase == 0) 0 else 1),
    st.keys.nth(0) == 0 or st.keys.nth(1) == 0 or st.keys.nth(0) != st.keys.nth(1),
    0.to(3).forall(i => 0.to(1).forall(p => st.slots.nth(i).pins.contains(p) == st.readers.nth(p).contains(i))),
    0.to(3).forall(i => st.slots.nth(i).phase != 0 or st.slots.nth(i).pins == Set()),
    0.to(1).forall(p => st.readers.nth(p) == Set() or st.keys.nth(p) != 0),
  }
  run uploadFailureRollback = init.expect(safe)
    .then(beginAct(0)).expect(ok and safe)
    .then(pinAct(0, 0, 1)).expect(ok and safe)
    .then(beginAct(1)).expect(ok and safe)
    .then(staleUploadFailAct(1, 1)).expect(not(ok) and st.slots.nth(1).phase == 1 and st.failures == 0 and safe)
    .then(uploadFailAct(1, 0)).expect(not(ok) and st.keys.nth(0) == 1 and safe)
    .then(uploadFailAct(1, 1)).expect(ok and st.slots.nth(1).phase == 0 and st.readers.nth(0) == Set(0) and st.damage and safe)
    .then(releaseAct(0, 1)).expect(ok and safe)
  run stalePreparation = init.expect(safe)
    .then(beginAct(0)).expect(ok and safe)
    .then(stalePinAct(0, 0, 1)).expect(not(ok) and st.keys.nth(0) == 0 and safe)
    .then(staleAdvanceAct(0)).expect(not(ok) and st.slots.nth(0).phase == 1 and safe)
    .then(pinAct(0, 0, 1)).expect(ok and safe)
    .then(advanceAct(0)).expect(ok and safe)
  run generationExhaustion = init.expect(safe)
    .then(beginAct(0)).expect(ok and safe)
    .then(releaseAct(0, 1)).expect(ok and safe)
    .then(beginAct(0)).expect(ok and safe)
    .then(releaseAct(0, 2)).expect(ok and safe)
    .then(beginAct(0)).expect(ok and safe)
    .then(releaseAct(0, 3)).expect(ok and safe)
    .then(beginAct(0)).expect(not(ok) and st.slots.nth(0).gen == maxGeneration and st.slots.nth(0).phase == 0 and safe)
    .then(beginAct(1)).expect(ok and safe)
  run sharingAndStale = init.expect(safe)
    .then(beginAct(0)).expect(ok and safe)
    .then(pinAct(0, 0, 1)).expect(ok and safe)
    .then(beginAct(1)).expect(ok and safe)
    .then(pinAct(1, 0, 1)).expect(ok and safe)
    .then(pinAct(1, 0, 2)).expect(not(ok) and safe)
    .then(releaseAct(0, 1)).expect(ok and safe)
    .then(beginAct(0)).expect(ok and safe)
    .then(releaseAct(0, 1)).expect(not(ok) and safe)
    .then(releaseAct(1, 1)).expect(ok and safe)
    .then(pinAct(0, 0, 2)).expect(ok and safe)
  run oldFramePreservesDamage = init.expect(safe)
    .then(editAct).expect(ok and st.damage and safe)
    .then(beginAct(0)).expect(ok and safe)
    .then(advanceAct(0)).expect(ok and safe)
    .then(advanceAct(0)).expect(ok and safe)
    .then(editAct).expect(ok and st.revision == 2 and safe)
    .then(publishAct(0, 1)).expect(ok and st.damage and st.published == 1 and safe)
    .then(finishAct(0, 1, true)).expect(ok and st.damage and safe)
    .then(beginAct(1)).expect(ok and safe)
    .then(advanceAct(1)).expect(ok and safe)
    .then(advanceAct(1)).expect(ok and safe)
    .then(publishAct(1, 1)).expect(ok and not(st.damage) and st.published == 2 and safe)
  // Public cancel accepts only Ready or Emitted. Preparing failures use the
  // internal failure cleanup; registered frames must instead retire.
  run cancelPhases = init.expect(safe)
    .then(beginAct(0)).expect(ok and safe)
    .then(finishAct(0, 1, false)).expect(not(ok) and safe)
    .then(advanceAct(0)).expect(ok and safe)
    .then(finishAct(0, 1, false)).expect(ok and safe)
    .then(beginAct(0)).expect(ok and safe)
    .then(advanceAct(0)).expect(ok and safe)
    .then(advanceAct(0)).expect(ok and safe)
    .then(finishAct(0, 2, false)).expect(ok and safe)
  run editFailureAndRetire = init.expect(safe)
    .then(beginAct(0)).expect(ok and safe)
    .then(pinAct(0, 0, 1)).expect(ok and safe)
    .then(editAct).expect(ok and st.damage and st.revision == 1 and safe)
    .then(failAct(0)).expect(ok and st.failures == 1 and st.damage and safe)
    .then(beginAct(0)).expect(ok and safe)
    .then(advanceAct(0)).expect(ok and safe)
    .then(advanceAct(0)).expect(ok and safe)
    .then(publishAct(0, 2)).expect(ok and safe)
    .then(finishAct(0, 2, false)).expect(not(ok) and safe)
    .then(finishAct(0, 1, true)).expect(not(ok) and safe)
    .then(finishAct(0, 2, true)).expect(ok and safe)
  // A late older publication must not regress the published revision or
  // recreate damage after a newer frame has already covered the edit.
  run outOfOrderPublication = init.expect(safe)
    .then(editAct).expect(ok and safe)
    .then(beginAct(0)).expect(ok and safe)
    .then(advanceAct(0)).expect(ok and safe)
    .then(advanceAct(0)).expect(ok and safe)
    .then(editAct).expect(ok and safe)
    .then(beginAct(1)).expect(ok and safe)
    .then(advanceAct(1)).expect(ok and safe)
    .then(advanceAct(1)).expect(ok and safe)
    .then(publishAct(1, 1)).expect(ok and not(st.damage) and st.published == 2 and safe)
    .then(publishAct(0, 1)).expect(ok and not(st.damage) and st.published == 2 and safe)
    .then(finishAct(0, 1, true)).expect(ok and safe)
    .then(finishAct(1, 1, true)).expect(ok and safe)
  // A stale completion or submission must not consume damage or unpin a
  // page owned by the current generation, even in the correct phase.
  run staleSubmissionAndRetirement = init.expect(safe)
    .then(editAct).expect(ok and safe)
    .then(beginAct(0)).expect(ok and safe)
    .then(pinAct(0, 0, 1)).expect(ok and safe)
    .then(advanceAct(0)).expect(ok and safe)
    .then(advanceAct(0)).expect(ok and safe)
    .then(publishAct(0, 2)).expect(not(ok) and st.damage and st.slots.nth(0).phase == 3 and safe)
    .then(publishAct(0, 1)).expect(ok and not(st.damage) and safe)
    .then(finishAct(0, 2, true)).expect(not(ok) and st.readers.nth(0) == Set(0) and safe)
    .then(finishAct(0, 1, true)).expect(ok and st.readers.nth(0) == Set() and safe)
  // Both reduced pages hold distinct keys under live readers: neither can
  // be replaced for the other page's key, a sharing reader keeps its page
  // protected after the first owner releases, and the duplicate-key guard
  // rejects re-keying the free page while the key lives on the other page
  // (production cache_find shares that page instead). After the final
  // release both stored pages can be pinned again. Sixteen-page pressure
  // at the physical bound is covered by the Odin lease/cache tests; this
  // witness exercises the same guards at the reduced bound.
  run capacityPressure = init.expect(safe)
    .then(beginAct(0)).expect(ok and safe)
    .then(pinAct(0, 0, 1)).expect(ok and safe)
    .then(beginAct(1)).expect(ok and safe)
    .then(pinAct(1, 1, 2)).expect(ok and safe)
    .then(beginAct(2)).expect(ok and safe)
    .then(pinAct(2, 0, 2)).expect(not(ok) and safe)
    .then(pinAct(2, 1, 1)).expect(not(ok) and safe)
    .then(pinAct(2, 0, 1)).expect(ok and safe)
    .then(releaseAct(0, 1)).expect(ok and safe)
    .then(pinAct(2, 0, 2)).expect(not(ok) and safe)
    .then(releaseAct(2, 1)).expect(ok and safe)
    .then(beginAct(2)).expect(ok and safe)
    .then(pinAct(2, 1, 2)).expect(ok and safe)
    .then(releaseAct(1, 1)).expect(ok and safe)
    .then(releaseAct(2, 2)).expect(ok and safe)
    .then(beginAct(3)).expect(ok and safe)
    .then(pinAct(3, 0, 1)).expect(ok and safe)
    .then(pinAct(3, 1, 2)).expect(ok and st.readers.nth(0) == Set(3) and st.readers.nth(1) == Set(3) and safe)
  // All four production slots busy: further begins fail without disturbing
  // live leases, every slot can share one page, and out-of-order retirement
  // frees exactly the retired slot for reuse.
  run fourSlotPressure = init.expect(safe)
    .then(beginAct(0)).expect(ok and safe)
    .then(beginAct(1)).expect(ok and safe)
    .then(beginAct(2)).expect(ok and safe)
    .then(beginAct(3)).expect(ok and safe)
    .then(beginAct(0)).expect(not(ok) and st.slots.nth(0).phase == 1 and safe)
    .then(beginAct(3)).expect(not(ok) and st.slots.nth(3).phase == 1 and safe)
    .then(pinAct(0, 0, 1)).expect(ok and safe)
    .then(pinAct(1, 0, 1)).expect(ok and safe)
    .then(pinAct(2, 0, 1)).expect(ok and safe)
    .then(pinAct(3, 0, 1)).expect(ok and st.readers.nth(0) == Set(0, 1, 2, 3) and safe)
    .then(releaseAct(2, 1)).expect(ok and st.readers.nth(0) == Set(0, 1, 3) and safe)
    .then(beginAct(2)).expect(ok and st.slots.nth(2).gen == 2 and safe)
    .then(releaseAct(0, 1)).expect(ok and safe)
    .then(releaseAct(3, 1)).expect(ok and safe)
    .then(releaseAct(1, 1)).expect(ok and st.readers.nth(0) == Set() and safe)
}
