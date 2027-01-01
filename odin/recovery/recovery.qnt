module recovery {
  // Two programs edit the same document and share one directory.
  // A body is a number: 0 is the stored content, every edit makes a new one.
  type Row = { body: int, lease: int, stamp: int }
  type Proc = {
    live: bool, lease: int, buf: int, stored: int, done: int,
    ref: int, stamp: int, phase: str, job: int, target: int, failed: bool,
    want: int, wantBody: int, wantStamp: int, // a chosen Restore that still waits; 0: none
  }
  type State = {
    recs: int -> Row, procs: int -> Proc, lock: int,
    nextBody: int, nextLease: int, nextName: int, nextStamp: int,
    owed: Set[int], foreign: bool, badOffer: bool, silentEnd: bool,
    overwritten: bool, // a Restore replaced work that no record held
  }
  pure val LOCKED = true
  pure val WAITS = true
  pure val P = Set(1, 2)
  pure val fresh: Proc = {
    live: true, lease: 0, buf: 0, stored: 0, done: 0,
    ref: 0, stamp: 0, phase: "idle", job: 0, target: 0, failed: false,
    want: 0, wantBody: 0, wantStamp: 0,
  }
  pure val empty: State = {
    // A program that was killed left record 1. Lease 0 is held by nobody.
    recs: Map(1 -> { body: 1, lease: 0, stamp: 1 }),
    procs: Map(1 -> { ...fresh, lease: 1 }, 2 -> { ...fresh, lease: 2 }), lock: 0,
    nextBody: 2, nextLease: 3, nextName: 2, nextStamp: 2,
    owed: Set(1), foreign: false, badOffer: false, silentEnd: false, overwritten: false,
  }
  var st: State
  var op: str
  var who: int
  var arg: int

  pure def withProc(s: State, p: int, q: Proc): State = { ...s, procs: s.procs.set(p, q) }
  pure def held(s: State, lease: int): bool =
    P.exists(p => s.procs.get(p).live and s.procs.get(p).lease == lease)
  pure def mine(s: State, q: Proc): bool =
    q.ref != 0 and s.recs.keys().contains(q.ref) and s.recs.get(q.ref).stamp == q.stamp
  pure def without(s: State, name: int): State = { ...s,
    recs: s.recs.keys().exclude(Set(name)).mapBy(n => s.recs.get(n)),
    owed: s.owed.exclude(Set(s.recs.get(name).body)) }
  pure def drop(s: State, q: Proc): State = if (mine(s, q)) without(s, q.ref) else s
  pure def dirty(q: Proc): bool = q.buf != q.stored
  pure def bodies(s: State): Set[int] = s.recs.keys().map(n => s.recs.get(n).body)

  // The lock covers compare and publish; compare chooses the name.
  pure def compared(s: State, p: int): State = {
    val q = s.procs.get(p)
    { ...withProc(s, p, { ...q, phase: "compared", job: q.buf, target: if (mine(s, q)) q.ref else 0 }),
      lock: if (LOCKED) p else 0 }
  }
  pure def published(s: State, p: int): State = {
    val q = s.procs.get(p)
    val name = if (q.target != 0) q.target else s.nextName
    val taken = s.recs.keys().contains(name) and s.recs.get(name).stamp != q.stamp
    // Only the body of the record this program replaces stops being owed.
    val old = if (q.target != 0 and not(taken) and s.recs.keys().contains(name))
      Set(s.recs.get(name).body) else Set()
    val row = { body: q.job, lease: q.lease, stamp: s.nextStamp }
    { ...withProc(s, p, { ...q, phase: "idle", ref: name, stamp: s.nextStamp, done: q.job, failed: false }),
      recs: s.recs.put(name, row), lock: 0, nextStamp: s.nextStamp + 1,
      nextName: if (q.target != 0) s.nextName else s.nextName + 1,
      owed: s.owed.exclude(old).union(Set(q.job)), foreign: s.foreign or taken }
  }

  action update(name: str, p: int, n: int, s: State): bool = all { op' = name, who' = p, arg' = n, st' = s }
  action init = update("init", 0, 0, empty)
  def me(p: int): Proc = st.procs.get(p)
  action edit(p: int): bool = all {
    me(p).live, st.nextBody <= 6,
    update("edit", p, 0, { ...withProc(st, p, { ...me(p), buf: st.nextBody }), nextBody: st.nextBody + 1 }) }
  def canCompare(p: int): bool = all {
    me(p).live, me(p).phase == "idle", dirty(me(p)), me(p).done != me(p).buf, st.lock == 0 }
  action compare(p: int): bool = all {
    canCompare(p), update("compare", p, 0, compared(st, p)) }
  action publish(p: int): bool = all {
    me(p).live, me(p).phase == "compared", update("publish", p, 0, published(st, p)) }
  action refuse(p: int): bool = all {
    me(p).live, me(p).phase == "compared",
    update("refuse", p, 0, { ...withProc(st, p, { ...me(p), phase: "idle", failed: true }), lock: 0 }) }
  // A committed save, or Discard, of the current body takes the record of this program.
  action save(p: int): bool = all {
    me(p).live, me(p).phase == "idle", dirty(me(p)), st.lock == 0,
    { val s = drop(st, me(p))
      update("save", p, 0, withProc(s, p, { ...me(p), stored: me(p).buf, done: 0, ref: 0, stamp: 0, failed: false })) } }
  action discard(p: int): bool = all {
    me(p).live, me(p).phase == "idle", dirty(me(p)), st.lock == 0,
    { val s = drop(st, me(p))
      update("discard", p, 0, withProc(s, p, { ...me(p), live: false, buf: me(p).stored, done: 0, ref: 0, stamp: 0 })) } }
  action crash(p: int): bool = all {
    me(p).live,
    update("crash", p, 0, { ...withProc(st, p, { ...me(p), live: false, phase: "idle" }),
      lock: if (st.lock == p) 0 else st.lock }) }
  // An end the program controls: the current body is kept, or the failure was shown.
  def canFinish(p: int): bool = all {
    me(p).live, me(p).phase == "idle", not(dirty(me(p))) or me(p).done == me(p).buf or me(p).failed }
  action finish(p: int): bool = all {
    canFinish(p),
    update("finish", p, 0, { ...withProc(st, p, { ...me(p), live: false }),
      silentEnd: st.silentEnd or (dirty(me(p)) and not(me(p).failed) and not(bodies(st).contains(me(p).buf))) }) }
  action start(p: int): bool = all {
    not(me(p).live), st.lock == 0, st.nextLease <= 6,
    update("start", p, 0, { ...withProc(st, p, { ...fresh, lease: st.nextLease }), nextLease: st.nextLease + 1 }) }
  def canRestore(p: int, name: int): bool = all {
    me(p).live, st.lock == 0, me(p).phase == "idle", not(dirty(me(p))), me(p).ref == 0,
    st.recs.keys().contains(name), not(held(st, st.recs.get(name).lease)) }
  action restore(p: int, name: int): bool = all {
    canRestore(p, name),
    { val r = st.recs.get(name)
      update("restore", p, name, { ...withProc(st, p, { ...me(p), buf: r.body, ref: name, stamp: r.stamp }),
        badOffer: st.badOffer or held(st, r.lease) }) } }
  // The user chose Restore while this program has work of its own. The row is already read.
  // Nothing is asked again: apply runs as soon as that work is stored or gone.
  action choose(p: int, name: int): bool = all {
    me(p).live, st.lock == 0, me(p).want == 0,
    st.recs.keys().contains(name), not(held(st, st.recs.get(name).lease)),
    { val r = st.recs.get(name)
      update("choose", p, name, withProc(st, p, { ...me(p), want: name, wantBody: r.body, wantStamp: r.stamp })) } }
  def settled(p: int): bool = not(me(p).failed) and (not(dirty(me(p))) or me(p).done == me(p).buf)
  def canApply(p: int): bool = all {
    me(p).live, me(p).phase == "idle", me(p).want != 0, not(WAITS) or settled(p) }
  action apply(p: int): bool = all {
    canApply(p),
    { val q = me(p)
      update("apply", p, 0, { ...withProc(st, p, { ...q, buf: q.wantBody, ref: q.want, stamp: q.wantStamp,
          done: 0, want: 0, wantBody: 0, wantStamp: 0 }),
        overwritten: st.overwritten or (dirty(q) and not(bodies(st).contains(q.buf))) }) } }
  action dismiss(p: int, name: int): bool = all {
    me(p).live, st.lock == 0, st.recs.keys().contains(name), not(held(st, st.recs.get(name).lease)),
    update("dismiss", p, name, without(st, name)) }
  action step = {
    nondet p = P.oneOf()
    nondet name = Set(1, 2, 3, 4).oneOf()
    any { edit(p), edit(p), compare(p), publish(p), refuse(p), save(p), discard(p),
          crash(p), finish(p), start(p), restore(p, name), dismiss(p, name),
          choose(p, name), apply(p) }
  }

  val safe = all {
    st.owed.subseteq(bodies(st)),   // a reported body is in a record until its owner drops it
    not(st.foreign),                // nobody replaces a record that another program changed
    not(st.badOffer),
    not(st.silentEnd),
    not(st.overwritten),
    P.forall(p => me(p).phase == "compared" implies st.lock == p),
  }
  val noRestore = P.forall(p => me(p).ref == 0 or me(p).done != 0)
  val noWait = P.forall(p => me(p).want == 0 or settled(p))
  val noSecondName = st.recs.keys().size() < 2

  // Both programs restored record 1, then both type.
  run shared = init.then(restore(1, 1)).then(restore(2, 1)).then(edit(1)).then(edit(2))
  run raceTest = shared.then(compare(1)).then(publish(1)).then(compare(2)).then(publish(2))
    .expect(bodies(st) == Set(2, 3) and st.recs.get(1).body == 2 and safe)
  run lockTest = shared.then(compare(1)).expect(not(canCompare(2)))
  run killedTest = init.then(edit(1)).then(compare(1)).then(publish(1)).then(edit(1)).then(compare(1))
    .then(crash(1)).then(start(1)).then(restore(1, 2)).expect(me(1).buf == 2 and st.lock == 0 and safe)
  run liveHiddenTest = init.then(edit(1)).then(compare(1)).then(publish(1)).expect(not(canRestore(2, 2)))
  run silentEndTest = init.then(edit(1)).expect(not(canFinish(1)))
  run shownFailureTest = init.then(edit(1)).then(compare(1)).then(refuse(1)).then(finish(1)).expect(safe)
  run saveDropsTest = init.then(edit(1)).then(compare(1)).then(publish(1)).then(save(1))
    .expect(bodies(st) == Set(1) and safe)
  run restoreWritesNothingTest = init.then(restore(2, 1))
    .expect(st.recs.get(1) == { body: 1, lease: 0, stamp: 1 } and me(2).stored == 0 and safe)

  // Program 1 already has work of its own when the user chooses Restore.
  run chosen = init.then(edit(1)).then(choose(1, 1))
  run waitTest = chosen.then(all { assert(not(canApply(1))), compare(1) }).then(all { assert(not(canApply(1))), publish(1) })
    .then(apply(1)).expect(me(1).buf == 1 and me(1).ref == 1 and me(1).want == 0 and bodies(st) == Set(1, 2) and safe)
  run waitFailedTest = chosen.then(compare(1)).then(refuse(1)).then(all { assert(not(canApply(1))), compare(1) })
    .then(publish(1)).then(apply(1)).expect(me(1).buf == 1 and bodies(st) == Set(1, 2) and safe)
  run waitKilledTest = chosen.then(crash(1)).then(start(1)).then(restore(1, 1))
    .expect(me(1).buf == 1 and st.recs.get(1) == { body: 1, lease: 0, stamp: 1 } and safe)
  run waitEndedTest = chosen.then(compare(1)).then(publish(1)).then(finish(1))
    .expect(bodies(st) == Set(1, 2) and st.recs.get(1).lease == 0 and safe)
  run waitRaceTest = init.then(choose(1, 1)).then(choose(2, 1)).then(apply(1)).then(edit(1)).then(compare(1)).then(publish(1))
    .then(apply(2)).then(edit(2)).then(compare(2)).then(publish(2))
    .expect(bodies(st) == Set(2, 3) and st.recs.get(1).body == 2 and safe)
}
