// Startup recovery and the native action consumer (native-consumer.md).
//
// Library file kinds: 0 one shape, 1 two shapes, 2 missing, 3 malformed. `st` is what the
// production host shows and is compared by consumer_replay. `m` is model memory only.
module consumer {
  type St = {
    opened: bool,
    stopped: bool,
    degraded: bool,
    warned: bool,
    shapes: int,
    commits: int,
    reloaded: int,
    errors: int,
    count: int,
    outcome: str,
    picked: str,
  }

  type Mem = {
    recover: bool,
    file: int,
    active: int,
    reported: int,
    held: bool,
    heldFresh: bool,
    fresh: bool,
  }

  var op: str
  var a: int
  var b: bool
  var st: St
  var m: Mem

  val FILES = Set(0, 1, 2, 3)

  pure def healthy(f: int): bool = f < 2

  action openWindow(f: int, recover: bool): bool = {
    val ok = healthy(f) or recover
    val loaded = ok and healthy(f)
    val baseline = ok and not(healthy(f))
    all {
      op' = "init",
      a' = f,
      b' = recover,
      st' = {
        opened: ok, stopped: false, degraded: baseline, warned: baseline,
        shapes: if (loaded) f + 1 else 0, commits: 0, reloaded: 0, errors: 0, count: 0,
        outcome: "none", picked: "none",
      },
      m' = {
        recover: recover, file: f, active: if (loaded) f else -1,
        reported: if (baseline) f else -1, held: false, heldFresh: false, fresh: ok,
      },
    }
  }

  action init = {
    nondet f = FILES.oneOf()
    nondet recover = Set(true, false).oneOf()
    openWindow(f, recover)
  }

  action writeLibrary(f: int): bool = all {
    st.opened,
    op' = "write",
    a' = f,
    b' = false,
    st' = { ...st, outcome: "none", picked: "none" },
    m' = { ...m, file: f },
  }

  action poll(name: str, forced: bool): bool = {
    val f = m.file
    val quiet = { ...st, picked: "none" }
    val commit = not(st.stopped) and healthy(f) and (forced or m.active != f)
    val failure = not(st.stopped) and not(healthy(f))
    val fresh = failure and m.reported != f
    all {
      st.opened,
      op' = name,
      a' = 0,
      b' = false,
      st' =
        if (st.stopped) { ...quiet, outcome: "skipped" }
        else if (failure) {
          ...quiet, outcome: "failed", warned: st.warned or fresh,
          errors: st.errors + (if (fresh) 1 else 0),
        }
        else if (commit) {
          ...quiet, outcome: "committed", degraded: false, warned: false, shapes: f + 1,
          count: f + 1, commits: st.commits + 1, reloaded: st.reloaded + 1,
        }
        else { ...quiet, outcome: "unchanged" },
      m' =
        if (st.stopped) m
        else if (failure) { ...m, reported: f }
        else if (commit) { ...m, active: f, reported: -1, fresh: false, heldFresh: false }
        else { ...m, reported: -1 },
    }
  }

  action pollLibraries = poll("tick", false)

  action forceReload = poll("force", true)

  action openActions = all {
    st.opened,
    not(st.stopped),
    op' = "open_menu",
    a' = 0,
    b' = false,
    st' = { ...st, outcome: "none", picked: "none" },
    m' = { ...m, fresh: true, heldFresh: false },
  }

  action holdItem = all {
    st.opened,
    not(st.stopped),
    op' = "hold",
    a' = 0,
    b' = false,
    st' = { ...st, outcome: "none", picked: "none" },
    m' = { ...m, held: true, heldFresh: m.fresh },
  }

  action selectHeld = all {
    st.opened,
    m.held,
    op' = "select",
    a' = 0,
    b' = false,
    st' = {
      ...st, outcome: "none",
      picked: if (st.stopped) "dropped" else if (m.heldFresh) "done" else "stale",
    },
    m' = m,
  }

  action stopWindow = all {
    st.opened,
    not(st.stopped),
    op' = "stop",
    a' = 0,
    b' = false,
    st' = { ...st, stopped: true, outcome: "none", picked: "none" },
    m' = { ...m, fresh: false, heldFresh: false },
  }

  action stayClosed = all {
    not(st.opened),
    op' = "idle",
    a' = 0,
    b' = false,
    st' = st,
    m' = m,
  }

  action step = any {
    stayClosed,
    {
      nondet f = FILES.oneOf()
      writeLibrary(f)
    },
    pollLibraries,
    forceReload,
    openActions,
    holdItem,
    selectHeld,
    {
      nondet k = 1.to(6).oneOf()
      all { k == 1, stopWindow }
    },
  }

  val safe = and {
    st.degraded implies and { st.warned, m.recover, m.active == -1, st.shapes == 0 },
    st.opened implies (st.degraded iff m.active == -1),
    m.active >= 0 implies st.shapes == m.active + 1,
    st.reloaded == st.commits,
    st.commits > 0 implies st.count == st.shapes,
    st.picked == "done" implies not(st.stopped),
  }

  run strict_refusal_run =
    openWindow(2, false).expect(not(st.opened))
      .then(stayClosed)
      .then(openWindow(3, false)).expect(not(st.opened))

  run missing_baseline_repair_run =
    openWindow(2, true).expect(st.degraded and st.warned and st.shapes == 0)
      .then(pollLibraries).expect(st.outcome == "failed" and st.errors == 0)
      .then(writeLibrary(0))
      .then(pollLibraries).expect(not(st.degraded) and not(st.warned) and st.count == 1)

  run malformed_baseline_change_run =
    openWindow(3, true)
      .then(forceReload).expect(st.errors == 0)
      .then(writeLibrary(2))
      .then(pollLibraries).expect(st.errors == 1 and st.degraded)
      .then(writeLibrary(1))
      .then(forceReload).expect(st.count == 2 and st.reloaded == 1)

  run forced_unchanged_run =
    openWindow(0, false)
      .then(pollLibraries).expect(st.outcome == "unchanged" and st.commits == 0)
      .then(forceReload).expect(st.outcome == "committed" and st.commits == 1)

  run warning_survives_until_commit_run =
    openWindow(1, false)
      .then(writeLibrary(3))
      .then(pollLibraries).expect(st.warned and st.errors == 1)
      .then(writeLibrary(1))
      .then(pollLibraries).expect(st.outcome == "unchanged" and st.warned)
      .then(writeLibrary(3))
      .then(pollLibraries).expect(st.errors == 2)
      .then(writeLibrary(0))
      .then(pollLibraries).expect(not(st.warned) and st.shapes == 1)

  run stale_selection_run =
    openWindow(0, false)
      .then(holdItem)
      .then(selectHeld).expect(st.picked == "done")
      .then(openActions)
      .then(selectHeld).expect(st.picked == "stale")
      .then(holdItem)
      .then(forceReload)
      .then(selectHeld).expect(st.picked == "stale")
      .then(holdItem)
      .then(selectHeld).expect(st.picked == "stale")
      .then(openActions)
      .then(holdItem)
      .then(selectHeld).expect(st.picked == "done")

  run stopped_window_run =
    openWindow(0, true)
      .then(holdItem)
      .then(stopWindow)
      .then(selectHeld).expect(st.picked == "dropped")
      .then(writeLibrary(1))
      .then(pollLibraries).expect(st.outcome == "skipped" and st.commits == 0)
      .then(forceReload).expect(st.outcome == "skipped" and st.shapes == 1)
}
