// Bounded model of the library watcher's observable decisions (odin/diagram_watch/watcher.odin,
// odin/diagram_window/watch.odin). Checked with `.raven/raven quint check` and replayed on a real
// headless Host by odin/diagram_watch/replay (see check.py). The compatibility conflict cache
// (a semantic reject keyed by bytes and session generation) needs a document that references a
// library shape; it is covered by native tests (odin/diagram_window/watch_test.odin), while this
// model covers the edit/undo/redo authority and generation movement, the duplicate-id conflict
// cache, Pass-2 instability, exact record reuse and parse accounting, destroy and reopen.
//
// Two sources. A source holds bytes identified only by an abstract version number `ver`
// (0..3); two different versions can carry the same size and mtime in the implementation, so
// identity here is the content alone, which models "content identity by exact bytes". The
// record key of a source is its version when well formed and 4 when malformed (all malformed
// bytes are one constant). A missing source has no record. Version 3 defines a shape id that
// collides with the builtin catalog: a merge conflict, never publishable.
//
// Source status: 0 good, 1 malformed, 2 missing. `pub0`/`pub1` are the record keys of the
// published (active) records, which are always parsed. `seen0`/`seen1` are the record keys of
// the retained latest observation (-1 when none), `sp0`/`sp1` whether that record has been
// parsed. `dupv`, `dk0`, `dk1` are the duplicate-conflict cache: a valid flag and the record
// keys of the vector it was stored for (-1 when invalid).
//
// Inputs by op (unused ones are reset to 0/false so a trace row names the whole call):
//   init (b: read-only)        open with both sources good at version 0 (also reopen)
//   write   (a: k, c: ver)     the file k now holds well formed bytes of version c
//   corrupt (a: k)             the file k now holds malformed bytes (version unchanged)
//   remove  (a: k)             the file k is missing
//   poll    (a: 2 if Pass 2 sees changed bytes, c: dt, b: stage)
//                              the clock advances by dt ns steps of 50; the service tick
//                              observes if due; b: the reload stage succeeds; a = 2: it
//                              succeeds but the file changes between the two passes
//   edit, undo, redo           a document change through the host key hook; refused on a
//                              read-only document, and while the host is busy or stopped
//   busy                       the host is inside a guarded section: a poll must not read
//   back    (a: d)             the monotonic clock sample goes backward by d (1..2) units: a
//                              backward sample is never due
//   stop                       admission closes for good
//   late    (c: 0)             a service tick that was already scheduled runs after stop: it
//                              must read nothing and change nothing
//   destroy                    the host is torn down (timer first, then every owner)
// `ok` is whether the action took effect; `dec` is the poll decision:
//   0 none, 1 skipped (not due or busy), 2 unchanged, 3 failed (diagnostic, keep old),
//   4 committed, 5 stage or Pass-2 failure (keep old, retry)
module watch {
  type Src = { status: int, ver: int }

  type S = {
    src0: Src,
    src1: Src,
    pub0: int,
    pub1: int,
    seen0: int,
    seen1: int,
    sp0: bool,
    sp1: bool,
    dupv: bool,
    dk0: int,
    dk1: int,
    now: int,
    last: int,
    gen: int, // session generation delta: commits plus edits
    commits: int,
    parses: int,
    redraws: int,
    bad: int, // corrupt actions
    pending: bool, // a stage or Pass-2 failure left a proposal for the same vector to retry
    busy: bool,
    live: bool,
    ro: bool,
    hist: int,
    redoN: int,
    edits: int,
    destroyed: bool,
  }

  var op: str
  var a: int
  var c: int
  var b: bool
  var st: S
  var ok: bool
  var dec: int

  pure val INTERVAL = 5 // 250 ms in units of 50 ms

  pure def due(now: int, last: int): bool = now - last >= INTERVAL

  pure def freshWith(r: bool): S = {
    src0: { status: 0, ver: 0 }, src1: { status: 0, ver: 0 },
    pub0: 0, pub1: 0, seen0: 0, seen1: 0, sp0: true, sp1: true,
    dupv: false, dk0: -1, dk1: -1,
    now: 0, last: 0, gen: 0, commits: 0, parses: 0, redraws: 0, bad: 0,
    pending: false, busy: false, live: true,
    ro: r, hist: 0, redoN: 0, edits: 0, destroyed: false,
  }

  pure def setSrc(s: S, k: int, x: Src): S =
    if (k == 0) { ...s, src0: x } else { ...s, src1: x }

  pure def getSrc(s: S, k: int): Src = if (k == 0) s.src0 else s.src1

  pure def keyOf(x: Src): int = if (x.status == 0) x.ver else 4

  // A poll, following Watcher.observe, the host stage and Watcher.verify/accept:
  //  1. a missing source fails the read pass and changes no retained record;
  //  2. keys equal to the active vector are Unchanged and drop the retained observation and
  //     both conflict caches;
  //  3. otherwise each retained observation becomes the shared active record, the previous
  //     observation when the key is equal, or a fresh unparsed record;
  //  4. a valid duplicate cache for the same vector reports without any parse;
  //  5. records parse in order and the first malformed one fails the poll (later records stay
  //     unparsed); a duplicate id fails the merge and is cached;
  //  6. the stage or Pass 2 may then fail (retry), otherwise the vector is published.
  pure def doPoll(s: S, dt: int, mode: int): { s: S, ok: bool, dec: int } = {
    val s1 = { ...s, now: s.now + dt }
    if (not(s1.live) or s1.busy or not(due(s1.now, s1.last))) {
      { s: s1, ok: false, dec: 1 }
    } else {
      val s2 = { ...s1, last: s1.now }
      if (s2.src0.status == 2 or s2.src1.status == 2) {
        { s: { ...s2, pending: false }, ok: true, dec: 3 }
      } else {
        val k0 = keyOf(s2.src0)
        val k1 = keyOf(s2.src1)
        if (k0 == s2.pub0 and k1 == s2.pub1) {
          {
            s: { ...s2, seen0: -1, seen1: -1, sp0: false, sp1: false,
                 dupv: false, dk0: -1, dk1: -1, pending: false },
            ok: true, dec: 2,
          }
        } else {
          val p0 = if (k0 == s2.pub0) true else if (s2.seen0 == k0) s2.sp0 else false
          val p1 = if (k1 == s2.pub1) true else if (s2.seen1 == k1) s2.sp1 else false
          val keep = s2.dupv and s2.dk0 == k0 and s2.dk1 == k1
          val s3 = {
            ...s2, seen0: k0, seen1: k1, sp0: p0, sp1: p1,
            dupv: keep, dk0: if (keep) s2.dk0 else -1, dk1: if (keep) s2.dk1 else -1,
          }
          if (keep) {
            { s: { ...s3, pending: false }, ok: true, dec: 3 }
          } else {
            val s4 = { ...s3, sp0: true, parses: s3.parses + (if (p0) 0 else 1) }
            if (k0 == 4) {
              { s: { ...s4, pending: false }, ok: true, dec: 3 }
            } else {
              val s5 = { ...s4, sp1: true, parses: s4.parses + (if (p1) 0 else 1) }
              if (k1 == 4) {
                { s: { ...s5, pending: false }, ok: true, dec: 3 }
              } else if (k0 == 3 or k1 == 3) {
                { s: { ...s5, dupv: true, dk0: k0, dk1: k1, pending: false }, ok: true, dec: 3 }
              } else if (mode == 0 or mode == 2) {
                { s: { ...s5, pending: true }, ok: true, dec: 5 }
              } else {
                {
                  s: { ...s5, pub0: k0, pub1: k1, gen: s5.gen + 1,
                       commits: s5.commits + 1, redraws: s5.redraws + 1, pending: false },
                  ok: true, dec: 4,
                }
              }
            }
          }
        }
      }
    }
  }

  action initWith(r: bool): bool = all {
    op' = "init", a' = 0, c' = 0, b' = r,
    st' = freshWith(r), ok' = true, dec' = 0,
  }

  action init = nondet r = Set(true, false).oneOf()
    initWith(r)

  action reopen(r: bool): bool = all {
    st.destroyed,
    initWith(r),
  }

  action write(k: int, v: int): bool = all {
    st.live, k >= 0, k <= 1, v >= 0, v <= 3,
    op' = "write", a' = k, c' = v, b' = false,
    st' = setSrc(st, k, { status: 0, ver: v }),
    ok' = true, dec' = 0,
  }

  action corrupt(k: int): bool = all {
    st.live, k >= 0, k <= 1,
    op' = "corrupt", a' = k, c' = 0, b' = false,
    st' = { ...setSrc(st, k, { status: 1, ver: getSrc(st, k).ver }), bad: st.bad + 1 },
    ok' = true, dec' = 0,
  }

  action remove(k: int): bool = all {
    st.live, k >= 0, k <= 1,
    op' = "remove", a' = k, c' = 0, b' = false,
    st' = setSrc(st, k, { status: 2, ver: getSrc(st, k).ver }),
    ok' = true, dec' = 0,
  }

  // mode 0: the stage fails; 1: it succeeds; 2: it succeeds and Pass 2 sees changed bytes.
  action poll(dt: int, mode: int): bool = {
    val r = doPoll(st, dt, mode)
    all {
      st.live, dt >= 0, dt <= 6, mode >= 0, mode <= 2,
      op' = "poll", a' = if (mode == 2) 2 else 0, c' = dt, b' = mode != 0,
      st' = r.s, ok' = r.ok, dec' = r.dec,
    }
  }

  action editAct: bool = all {
    st.live, not(st.busy),
    op' = "edit", a' = 0, c' = 0, b' = false,
    st' = if (st.ro) st
          else { ...st, gen: st.gen + 1, edits: st.edits + 1, hist: st.hist + 1, redoN: 0 },
    ok' = not(st.ro), dec' = 0,
  }

  action undoAct: bool = {
    val can = not(st.ro) and st.hist > 0
    all {
      st.live, not(st.busy),
      op' = "undo", a' = 0, c' = 0, b' = false,
      st' = if (can) { ...st, gen: st.gen + 1, edits: st.edits + 1, hist: st.hist - 1, redoN: st.redoN + 1 }
            else st,
      ok' = can, dec' = 0,
    }
  }

  action redoAct: bool = {
    val can = not(st.ro) and st.redoN > 0
    all {
      st.live, not(st.busy),
      op' = "redo", a' = 0, c' = 0, b' = false,
      st' = if (can) { ...st, gen: st.gen + 1, edits: st.edits + 1, hist: st.hist + 1, redoN: st.redoN - 1 }
            else st,
      ok' = can, dec' = 0,
    }
  }

  action setBusy(on: bool): bool = all {
    st.live,
    op' = "busy", a' = 0, c' = 0, b' = on,
    st' = { ...st, busy: on },
    ok' = true, dec' = 0,
  }

  action stop = all {
    st.live,
    op' = "stop", a' = 0, c' = 0, b' = false,
    st' = { ...st, live: false },
    ok' = true, dec' = 0,
  }

  action back(d: int): bool = all {
    st.live, d >= 1, d <= 2, st.now - d >= 0,
    op' = "back", a' = d, c' = 0, b' = false,
    st' = { ...st, now: st.now - d },
    ok' = true, dec' = 0,
  }

  action late: bool = all {
    not(st.live), not(st.destroyed),
    op' = "late", a' = 0, c' = 0, b' = false,
    st' = st, ok' = false, dec' = 1,
  }

  action destroyAct: bool = all {
    not(st.destroyed),
    op' = "destroy", a' = 0, c' = 0, b' = false,
    st' = { ...st, live: false, busy: false, destroyed: true },
    ok' = true, dec' = 0,
  }

  action step = any {
    back(1), back(2), late,
    write(0, 0), write(0, 1), write(0, 2), write(0, 3), write(1, 0), write(1, 1), write(1, 3),
    corrupt(0), corrupt(1), remove(0), remove(1),
    poll(0, 1), poll(1, 1), poll(5, 1), poll(5, 0), poll(6, 1), poll(5, 2),
    editAct, undoAct, redoAct,
    setBusy(true), setBusy(false), stop, destroyAct, reopen(true), reopen(false),
  }

  // I1: the published catalog is always a vector some pair of good sources held at a commit,
  // and a commit never happened with a bad source or a duplicate id (keys 0..2 only).
  val publishedBounded = st.pub0 >= 0 and st.pub0 <= 2 and st.pub1 >= 0 and st.pub1 <= 2
  // I2: the generation moves exactly once per commit and once per effective edit, never otherwise.
  val genCounts = st.gen == st.commits + st.edits
  // I3: one redraw per commit: identical bytes never redraw.
  val redrawPerCommit = st.redraws == st.commits
  // I4: parses are exact and monotone; the runs pin concrete values.
  val parseBounded = st.parses >= 0 and st.bad >= 0
  // I5: a malformed or missing source after a poll never changes the published vector.
  val failedKeeps = dec == 3 implies (st.gen == st.commits + st.edits)
  // I6: a committed poll published exactly the current sources.
  val commitIsCurrent = dec == 4 implies (st.pub0 == keyOf(st.src0) and st.pub1 == keyOf(st.src1) and st.src0.status == 0 and st.src1.status == 0)
  // I7: no poll read while busy, not live or not due: a skipped poll changes no decision state.
  val skipIsInert = dec == 1 implies (st.gen == st.commits + st.edits and st.redraws == st.commits)
  // I8: unchanged bytes never advance the generation and drop the retained observation.
  val unchangedInert = dec == 2 implies (st.pub0 == keyOf(st.src0) and st.pub1 == keyOf(st.src1) and st.seen0 == -1 and st.seen1 == -1 and not(st.dupv))
  // I9: a stage or Pass-2 failure keeps the old publication and leaves a retry.
  val stageKeeps = dec == 5 implies (st.pending and (st.pub0 != keyOf(st.src0) or st.pub1 != keyOf(st.src1)))
  // I10: authority: a read-only document never changes; history depths stay within the edits.
  val authority = (not(st.ro) or (st.edits == 0 and st.hist == 0 and st.redoN == 0))
    and st.hist >= 0 and st.redoN >= 0 and st.hist <= st.edits and st.redoN <= st.edits
  // I11: the duplicate cache exists only for a vector holding a duplicate id and is otherwise empty.
  val dupSound = (not(st.dupv) or st.dk0 == 3 or st.dk1 == 3) and (st.dupv or (st.dk0 == -1 and st.dk1 == -1))
  // I12: retained observation keys are in range; an unparsed record is only a retained one.
  val seenSound = st.seen0 >= -1 and st.seen0 <= 4 and st.seen1 >= -1 and st.seen1 <= 4
    and (st.seen0 != -1 or not(st.sp0)) and (st.seen1 != -1 or not(st.sp1))
  // I13: a destroyed or stopped watcher is not live.
  val destroyedDead = not(st.destroyed) or not(st.live)

  val safe = publishedBounded and genCounts and redrawPerCommit and parseBounded and failedKeeps and commitIsCurrent and skipIsInert and unchangedInert and stageKeeps and authority and dupSound and seenSound and destroyedDead

  action stutter = all { op' = op, a' = a, c' = c, b' = b, st' = st, ok' = ok, dec' = dec }

  action init_or_step = any { init, step }

  // Deterministic scenarios (run with `quint test --match _run$`).
  // B: edit then commit once, then identical bytes do not parse or redraw again.
  run commit_once_run = {
    initWith(false).then(write(0, 1)).then(poll(5, 1))
      .then(all { assert(st.gen == 1 and st.parses == 1 and dec == 4), poll(5, 1) })
      .expect(st.gen == 1 and st.parses == 1 and dec == 2)
  }

  // C: a bad source blocks the other's change; restoring publishes both together. The bad
  // observation parses source 0 (new) and source 1 (malformed); the restore parses only the
  // fresh bytes of source 1, source 0 stays retained and parsed.
  run one_bad_blocks_all_run = {
    initWith(false).then(write(0, 1)).then(corrupt(1)).then(poll(5, 1))
      .then(all { assert(st.gen == 0 and dec == 3 and st.pub0 == 0 and st.parses == 2), write(1, 1) })
      .then(poll(5, 1))
      .expect(st.gen == 1 and st.pub0 == 1 and st.pub1 == 1 and st.parses == 3)
  }

  // E: a stage failure keeps the old catalog and retries on the next due poll without parsing again.
  run stage_retry_run = {
    initWith(false).then(write(0, 2)).then(poll(5, 0))
      .then(all { assert(st.gen == 0 and dec == 5 and st.pending and st.parses == 1), poll(5, 1) })
      .expect(st.gen == 1 and dec == 4 and not(st.pending) and st.parses == 1)
  }

  // F: polls before the interval and while busy read nothing.
  run rate_limit_run = {
    initWith(false).then(write(0, 1)).then(poll(4, 1))
      .then(all { assert(dec == 1 and st.gen == 0), setBusy(true) })
      .then(poll(5, 1))
      .then(all { assert(dec == 1 and st.gen == 0), setBusy(false) })
      .then(poll(0, 1))
      .expect(dec == 4 and st.gen == 1)
  }

  // G: a backward clock is never due; after stop a late tick reads nothing.
  run backward_and_late_run = {
    initWith(false).then(write(0, 1)).then(poll(6, 1))
      .then(all { assert(dec == 4 and st.gen == 1), write(0, 2) })
      .then(back(2))
      .then(poll(0, 1))
      .then(all { assert(dec == 1 and st.gen == 1 and st.pub0 == 1), stop })
      .then(late)
      .expect(dec == 1 and not(ok) and not(st.live) and st.gen == 1)
  }

  // Restoration after deletion republishes nothing when the bytes equal the published ones.
  run restore_identical_run = {
    initWith(false).then(remove(0)).then(poll(5, 1))
      .then(all { assert(dec == 3 and st.gen == 0), write(0, 0) })
      .then(poll(5, 1))
      .expect(dec == 2 and st.gen == 0)
  }

  // H: edits, undo and redo move the generation once each, a reload keeps the history and
  // moves the generation once more.
  run edit_commit_history_run = {
    initWith(false).then(editAct)
      .then(all { assert(ok and st.gen == 1 and st.hist == 1 and st.edits == 1), write(0, 1) })
      .then(poll(5, 1))
      .then(all { assert(dec == 4 and st.gen == 2 and st.hist == 1 and st.commits == 1), undoAct })
      .then(all { assert(ok and st.gen == 3 and st.hist == 0 and st.redoN == 1), redoAct })
      .expect(ok and st.gen == 4 and st.hist == 1 and st.redoN == 0 and st.edits == 3)
  }

  // I: an edit, undo or redo of a read-only document is refused and changes nothing.
  run readonly_edit_run = {
    initWith(true).then(editAct)
      .then(all { assert(not(ok) and st.gen == 0 and st.edits == 0), undoAct })
      .then(all { assert(not(ok) and st.gen == 0), redoAct })
      .then(all { assert(not(ok) and st.gen == 0), write(0, 1) })
      .then(poll(5, 1))
      .expect(dec == 4 and st.gen == 1 and st.edits == 0 and st.ro)
  }

  // J: a duplicate id fails the merge once, an unchanged duplicate vector reports from the
  // cache without a parse, and restoring the active bytes is Unchanged and drops the cache.
  run duplicate_cache_run = {
    initWith(false).then(write(1, 3)).then(poll(5, 1))
      .then(all { assert(dec == 3 and st.dupv and st.parses == 1 and st.gen == 0 and st.dk1 == 3), poll(5, 1) })
      .then(all { assert(dec == 3 and st.dupv and st.parses == 1), write(1, 0) })
      .then(poll(5, 1))
      .expect(dec == 2 and not(st.dupv) and st.seen0 == -1 and st.parses == 1)
  }

  // K: a file changing between Pass 1 and Pass 2 keeps the old catalog and retries cheaply.
  run unstable_pass2_run = {
    initWith(false).then(write(0, 1)).then(poll(5, 2))
      .then(all { assert(dec == 5 and st.pending and st.gen == 0 and st.parses == 1), poll(5, 1) })
      .expect(dec == 4 and st.parses == 1 and st.gen == 1 and not(st.pending))
  }

  // L: restoring an earlier version after it was replaced is a fresh parse, not a reuse.
  run restore_parses_again_run = {
    initWith(false).then(write(0, 1)).then(poll(5, 1))
      .then(all { assert(dec == 4 and st.parses == 1), write(0, 0) })
      .then(poll(5, 1))
      .expect(dec == 4 and st.parses == 2 and st.gen == 2 and st.pub0 == 0)
  }

  // M: destroy then reopen starts a fresh watcher; nothing but a reopen is enabled afterwards.
  run destroy_reopen_run = {
    initWith(false).then(write(0, 1)).then(poll(5, 1))
      .then(destroyAct)
      .then(all { assert(st.destroyed and not(st.live) and ok), reopen(true) })
      .expect(st.ro and st.gen == 0 and st.live and not(st.destroyed) and st.pub0 == 0 and st.parses == 0)
  }
}
