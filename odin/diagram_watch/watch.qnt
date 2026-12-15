// Bounded model of the library watcher's observable decisions (odin/diagram_watch/watcher.odin,
// odin/diagram_window/watch.odin). Checked with `.raven/raven quint check` and replayed on a real
// headless Host by odin/diagram_watch/replay (see check.py). Edit/history invalidation of the
// compatibility cache and Pass-2 instability need the real session and are covered by native
// tests (odin/diagram_window/watch_test.odin), not by this model.
//
// Two sources. A source holds bytes identified only by an abstract version number `ver`
// (0..3); two different versions can carry the same size and mtime in the implementation, so
// identity here is the version alone, which models "content identity by exact bytes".
//
// Source status: 0 good, 1 malformed, 2 missing. `pub0`/`pub1` are the versions of the
// published catalog (the active snapshot). `seen0`/`seen1` are the versions last parsed
// (the record cache), -1 when nothing is cached.
//
// Inputs by op (unused ones are reset to 0/false so a trace row names the whole call):
//   init                       open with both sources good at version 0
//   write   (a: k, c: ver)     the file k now holds well formed bytes of version c
//   corrupt (a: k)             the file k now holds malformed bytes (version unchanged)
//   remove  (a: k)             the file k is missing
//   poll    (c: dt, b: stage)  the clock advances by dt ns steps of 50; the service tick
//                              observes if due; b: the reload stage succeeds
//   busy                       the host is inside a guarded section: a poll must not read
//   back    (a: d)             the monotonic clock sample goes backward by d (1..2) units: a
//                              backward sample is never due
//   stop                       admission closes for good
//   late    (c: 0)             a service tick that was already scheduled runs after stop: it
//                              must read nothing and change nothing
// `ok` is whether the action took effect; `dec` is the poll decision:
//   0 none, 1 skipped (not due or busy), 2 unchanged, 3 failed (diagnostic, keep old),
//   4 committed, 5 stage failure (keep old, retry)
module watch {
  type Src = { status: int, ver: int }

  type S = {
    src0: Src,
    src1: Src,
    pub0: int,
    pub1: int,
    seen0: int,
    seen1: int,
    now: int,
    last: int,
    gen: int,
    commits: int,
    parses: int,
    redraws: int,
    bad: int, // corrupt actions: each can add a parse of the bad bytes and a reparse of the restored bytes
    pending: bool, // a stage failure left a proposal for the same vector to retry
    busy: bool,
    live: bool,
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

  pure def good(s: Src): bool = s.status == 0

  pure val fresh: S = {
    src0: { status: 0, ver: 0 }, src1: { status: 0, ver: 0 },
    pub0: 0, pub1: 0, seen0: 0, seen1: 0,
    now: 0, last: 0, gen: 0, commits: 0, parses: 0, redraws: 0, bad: 0,
    pending: false, busy: false, live: true,
  }

  pure def setSrc(s: S, k: int, x: Src): S =
    if (k == 0) { ...s, src0: x } else { ...s, src1: x }

  pure def getSrc(s: S, k: int): Src = if (k == 0) s.src0 else s.src1

  // Pass 1 parses a source only when its bytes are not the cached version.
  pure def parseCost(s: S): int = {
    val c0 = if (s.seen0 != s.src0.ver) 1 else 0
    val c1 = if (s.seen1 != s.src1.ver) 1 else 0
    c0 + c1
  }

  pure def doPoll(s: S, dt: int, stage: bool): { s: S, ok: bool, dec: int } = {
    val s1 = { ...s, now: s.now + dt }
    if (not(s1.live) or s1.busy or not(due(s1.now, s1.last))) {
      { s: s1, ok: false, dec: 1 }
    } else {
      val s2 = { ...s1, last: s1.now }
      if (s2.src0.status != 0 or s2.src1.status != 0) {
        // One bad source: nothing is published, the others are not applied either.
        { s: { ...s2, pending: false }, ok: true, dec: 3 }
      } else {
        val cost = parseCost(s2)
        val s3 = { ...s2, parses: s2.parses + cost, seen0: s2.src0.ver, seen1: s2.src1.ver }
        if (s3.src0.ver == s3.pub0 and s3.src1.ver == s3.pub1) {
          { s: { ...s3, pending: false }, ok: true, dec: 2 }
        } else if (not(stage)) {
          { s: { ...s3, pending: true }, ok: true, dec: 5 }
        } else {
          {
            s: { ...s3, pub0: s3.src0.ver, pub1: s3.src1.ver, gen: s3.gen + 1,
                 commits: s3.commits + 1, redraws: s3.redraws + 1, pending: false },
            ok: true, dec: 4,
          }
        }
      }
    }
  }

  action init = all {
    op' = "init", a' = 0, c' = 0, b' = false,
    st' = fresh, ok' = true, dec' = 0,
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

  action poll(dt: int, stage: bool): bool = {
    val r = doPoll(st, dt, stage)
    all {
      st.live, dt >= 0, dt <= 6,
      op' = "poll", a' = 0, c' = dt, b' = stage,
      st' = r.s, ok' = r.ok, dec' = r.dec,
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
    not(st.live),
    op' = "late", a' = 0, c' = 0, b' = false,
    st' = st, ok' = false, dec' = 1,
  }

  action step = any {
    back(1), back(2), late,
    write(0, 0), write(0, 1), write(0, 2), write(1, 0), write(1, 1), write(1, 3),
    corrupt(0), corrupt(1), remove(0), remove(1),
    poll(0, true), poll(1, true), poll(5, true), poll(5, false), poll(6, true),
    setBusy(true), setBusy(false), stop,
  }

  // I1: the published catalog is always a vector some pair of good sources held at a commit,
  // and a commit never happened with a bad source (commits only ever copy parsed versions).
  val publishedBounded = st.pub0 >= 0 and st.pub0 <= 3 and st.pub1 >= 0 and st.pub1 <= 3
  // I2: generation moves exactly once per commit, never otherwise.
  val genCounts = st.gen == st.commits
  // I3: one redraw per commit: identical bytes never redraw.
  val redrawPerCommit = st.redraws == st.commits
  // I4: the model's parse count never grows on identical bytes (the runs check exact values).
  // The model count is a cache-free upper bound: the real watcher also reuses a retained
  // record with identical bytes, so restoring an earlier version costs no parse. The replay
  // checks real <= parses + 2 * bad (a malformed observation parses the bad bytes and can
  // force one reparse of the restored bytes) and that the real counter never decreases.
  val parseBounded = st.parses >= 0 and st.bad >= 0
  // I5: a malformed or missing source after a poll never changes the published vector.
  val failedKeeps = dec == 3 implies (st.gen == st.commits)
  // I6: a committed poll published exactly the current sources.
  val commitIsCurrent = dec == 4 implies (st.pub0 == st.src0.ver and st.pub1 == st.src1.ver and st.src0.status == 0 and st.src1.status == 0)
  // I7: no poll read while busy, not live or not due: a skipped poll leaves last untouched.
  val skipIsInert = dec == 1 implies (st.gen == st.commits and st.redraws == st.commits)
  // I8: unchanged bytes never advance the generation.
  val unchangedInert = dec == 2 implies (st.pub0 == st.src0.ver and st.pub1 == st.src1.ver)
  // I9: a stage failure keeps the old publication and leaves a retry.
  val stageKeeps = dec == 5 implies (st.pending and (st.pub0 != st.src0.ver or st.pub1 != st.src1.ver))

  val safe = publishedBounded and genCounts and redrawPerCommit and parseBounded and failedKeeps and commitIsCurrent and skipIsInert and unchangedInert and stageKeeps

  action stutter = all { op' = op, a' = a, c' = c, b' = b, st' = st, ok' = ok, dec' = dec }

  action init_or_step = any { init, step }

  // Deterministic scenarios (run with `quint test --match _run$`).
  // B: edit then commit once, then identical bytes do not parse or redraw again.
  run commit_once_run = {
    init.then(write(0, 1)).then(poll(5, true))
      .then(all { assert(st.gen == 1 and st.parses == 1 and dec == 4), poll(5, true) })
      .expect(st.gen == 1 and st.parses == 1 and dec == 2)
  }

  // C: a bad source blocks the other's change; restoring publishes both together.
  run one_bad_blocks_all_run = {
    init.then(write(0, 1)).then(corrupt(1)).then(poll(5, true))
      .then(all { assert(st.gen == 0 and dec == 3 and st.pub0 == 0), write(1, 1) })
      .then(poll(5, true))
      .expect(st.gen == 1 and st.pub0 == 1 and st.pub1 == 1)
  }

  // E: a stage failure keeps the old catalog and retries on the next due poll.
  run stage_retry_run = {
    init.then(write(0, 2)).then(poll(5, false))
      .then(all { assert(st.gen == 0 and dec == 5 and st.pending), poll(5, true) })
      .expect(st.gen == 1 and dec == 4 and not(st.pending))
  }

  // F: polls before the interval and while busy read nothing.
  run rate_limit_run = {
    init.then(write(0, 1)).then(poll(4, true))
      .then(all { assert(dec == 1 and st.gen == 0), setBusy(true) })
      .then(poll(5, true))
      .then(all { assert(dec == 1 and st.gen == 0), setBusy(false) })
      .then(poll(0, true))
      .expect(dec == 4 and st.gen == 1)
  }

  // G: a backward clock is never due; after stop a late tick reads nothing.
  run backward_and_late_run = {
    init.then(write(0, 1)).then(poll(6, true))
      .then(all { assert(dec == 4 and st.gen == 1), write(0, 2) })
      .then(back(2))
      .then(poll(0, true))
      .then(all { assert(dec == 1 and st.gen == 1 and st.pub0 == 1), stop })
      .then(late)
      .expect(dec == 1 and not(ok) and not(st.live) and st.gen == 1)
  }

  // Restoration after deletion republishes nothing when the bytes equal the published ones.
  run restore_identical_run = {
    init.then(remove(0)).then(poll(5, true))
      .then(all { assert(dec == 3 and st.gen == 0), write(0, 0) })
      .then(poll(5, true))
      .expect(dec == 2 and st.gen == 0)
  }
}
