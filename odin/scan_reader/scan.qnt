// Bounded, implementation-independent model of the scans reader session.
//
// A session is closed, failed or live. Opening chooses one of four generated directory
// scenarios: a missing directory, an empty directory, one image without text, and three
// images where page 0 and page 2 have valid layers and page 1 has a malformed sidecar
// that yields exactly one warning. A live session has a current page, visibility and a
// number of outstanding frames. Close is refused while a frame is outstanding.
//
// Every post-state records the operation ("init" first) with all of its inputs, the whole
// state and the status. The Odin replay creates the fixtures from the scenario name alone,
// calls the production open, source, page-step and close decisions, and compares every
// field after init and after every step.
//
// Scope: a model of the session protocol. It says nothing about decoding, pixels, sorting
// internals, allocation or threads. Those are Odin and Lean checks.
module scan {
  pure val SCNS: Set[str] = Set("missing", "empty", "one", "multi")
  pure val KEYS: Set[str] = Set("up", "down")
  pure val OMAX: int = 2

  pure def scnOk(s: str): bool = s == "one" or s == "multi"
  pure def scnCount(s: str): int = if (s == "one") 1 else if (s == "multi") 3 else 0
  pure def scnWarn(s: str): int = if (s == "multi") 1 else 0
  pure def scnLayers(s: str): int -> bool =
    if (s == "multi") Map(0 -> true, 1 -> false, 2 -> true)
    else if (s == "one") Map(0 -> false)
    else Map()

  pure def pageStep(c: int, n: int, forward: bool): int =
    if (n == 0) 0
    else if (forward)(if (c + 1 < n) c + 1 else n - 1)
    else (if (c > 0) c - 1 else 0)

  var op: str
  var in_scn: str
  var in_key: str
  var phase: str
  var count: int
  var layers: int -> bool
  var warnings: int
  var cur: int
  var visible: bool
  var outstanding: int
  var status: str

  action trans(nop: str, nscn: str, nkey: str, nphase: str, ncount: int, nlayers: int -> bool,
               nwarn: int, ncur: int, nvis: bool, nout: int, nstatus: str): bool = all {
    op' = nop,
    in_scn' = nscn,
    in_key' = nkey,
    phase' = nphase,
    count' = ncount,
    layers' = nlayers,
    warnings' = nwarn,
    cur' = ncur,
    visible' = nvis,
    outstanding' = nout,
    status' = nstatus,
  }

  action init: bool = trans("init", "", "", "closed", 0, Map(), 0, 0, false, 0, "ok")

  // Open from closed or failed. A failed open publishes no source and no warning.
  action doOpen(s: str): bool = all {
    phase != "live",
    SCNS.contains(s),
    if (scnOk(s))
      trans("open", s, "", "live", scnCount(s), scnLayers(s), scnWarn(s), 0, true, 0, "ok")
    else
      trans("open", s, "", "failed", 0, Map(), 0, 0, false, 0, s),
  }

  action doKey(k: str): bool = all {
    phase == "live",
    KEYS.contains(k),
    trans("key", "", k, phase, count, layers, warnings, pageStep(cur, count, k == "down"), visible, outstanding, "ok"),
  }

  action doHide: bool = all {
    phase == "live",
    trans("hide", "", "", phase, count, layers, warnings, cur, false, outstanding, "ok"),
  }

  action doShow: bool = all {
    phase == "live",
    trans("show", "", "", phase, count, layers, warnings, cur, true, outstanding, "ok"),
  }

  action doSubmit: bool = all {
    phase == "live",
    visible,
    outstanding < OMAX,
    trans("submit", "", "", phase, count, layers, warnings, cur, visible, outstanding + 1, "ok"),
  }

  action doSettle: bool = all {
    phase == "live",
    outstanding > 0,
    trans("settle", "", "", phase, count, layers, warnings, cur, visible, outstanding - 1, "ok"),
  }

  // Close is refused while any frame is outstanding and then changes nothing but the status.
  action doClose: bool = all {
    phase == "live",
    if (outstanding > 0)
      trans("close", "", "", phase, count, layers, warnings, cur, visible, outstanding, "busy")
    else
      trans("close", "", "", "closed", 0, Map(), 0, 0, false, 0, "ok"),
  }

  action stepOpen = {
    nondet s = SCNS.oneOf()
    doOpen(s)
  }

  action stepKey = {
    nondet k = KEYS.oneOf()
    doKey(k)
  }

  action step = any {
    stepOpen,
    stepKey,
    doHide,
    doShow,
    doSubmit,
    doSettle,
    doClose,
  }

  // ---- invariants, written independently of the implementation ----

  val liveBounds = phase == "live" implies (count > 0 and cur >= 0 and cur < count)
  val notLiveEmpty = phase != "live" implies (count == 0 and cur == 0 and outstanding == 0 and not(visible) and warnings == 0)
  val layersMatchCount = layers.keys() == 0.to(count - 1)
  val outstandingBounded = outstanding >= 0 and outstanding <= OMAX
  val busyKeepsSession = (op == "close" and status == "busy") implies (phase == "live" and outstanding > 0)
  val hiddenNoSubmit = (op == "submit") implies visible
  val warnBounded = warnings <= count

  val safe = and {
    liveBounds,
    notLiveEmpty,
    layersMatchCount,
    outstandingBounded,
    busyKeepsSession,
    hiddenNoSubmit,
    warnBounded,
  }

  // ---- directed runs ----

  // Failed opens (missing, empty), a reopen with partial layers, both endpoints twice,
  // hide and show, a submitted frame that blocks close, settle, close, then open one page.
  run partialSessionTest = init
    .then(doOpen("missing"))
    .then(doOpen("empty"))
    .then(doOpen("multi"))
    .then(doKey("up"))
    .then(doKey("down"))
    .then(doKey("down"))
    .then(doKey("down"))
    .then(doKey("up"))
    .then(doHide)
    .then(doShow)
    .then(doSubmit)
    .then(doClose)
    .then(doSettle)
    .then(doClose)
    .then(doOpen("one"))
    .then(doKey("down"))
    .then(doKey("up"))
    .then(doClose)

  // Two frames outstanding, hidden, settle both, close.
  run busyRetirementTest = init
    .then(doOpen("multi"))
    .then(doKey("down"))
    .then(doSubmit)
    .then(doSubmit)
    .then(doHide)
    .then(doClose)
    .then(doSettle)
    .then(doClose)
    .then(doSettle)
    .then(doClose)

  // A single page stays put at both endpoints.
  run singlePageTest = init
    .then(doOpen("one"))
    .then(doKey("down"))
    .then(doKey("up"))
    .then(doShow)
    .then(doClose)

  // A failed open then a reopen failure and a successful open after a clean close.
  run reopenAfterCloseTest = init
    .then(doOpen("empty"))
    .then(doOpen("missing"))
    .then(doOpen("multi"))
    .then(doClose)
    .then(doOpen("multi"))
    .then(doKey("down"))
    .then(doKey("down"))
    .then(doClose)
}
