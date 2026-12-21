// Model of the odin/pdf_source lifecycle: open, close, independent leases, cancellation and
// the render result contract.
//
// Scope. A single live source generation, two lease slots, a retained cancel token and the
// last result. Fixtures are bounded: 0 is a two-page text document, 1 is a one-page document
// with three embedded image placements and no text, 2 stands for bytes that are not a PDF.
// Excluded: pixel and geometry values, thread scheduling and the framework internals. The
// replay runner (odin/pdf_source/replay) drives the real open, table, token, allocator, close
// and release calls and compares every observable below; pixel samples, image bounds and
// text are additionally checked there against known fixture facts, outside this model.
//
// Inputs (fixture, page, w, h, cancel, slot, fail) are recorded in each post-state so that
// replay never needs an expected value to choose what to do. `fail` is "oom" when the
// allocator refuses its first request during that call.
//
// Results: ok, absent, oom, cancelled, page_out_of_range, backend, invalid_document.
module pdf {
  pure val MAX_GEN = 3
  pure val MAX_TOK = 3

  type Slot = {
    held: bool,
    gen: int,
    fx: int,
    pg: int,
    kind: str,
    n: int,
    txt: str
  }

  // The retained outline owner. One slot, independent of the source lifetime.
  type Out = {
    held: bool,
    fx: int,
    path: str,
    n: int,
    unres: int,
    depth: int,
    psum: int,
    first: str,
    len1: int
  }

  type St = {
    fixture: int,
    page: int,
    w: int,
    h: int,
    cancel: bool,
    slot: int,
    fail: str,
    live: bool,
    gen: int,
    openFx: int,
    pages: int,
    tok: int,
    tokCancelled: bool,
    l0: Slot,
    l1: Slot,
    result: str,
    bw: int,
    bh: int,
    plen: int,
    // Outline inputs and observations. They are sticky: only the outline action rewrites
    // them, exactly as in the replay runner. opath is "none", "source" or "bytes"; ofx is the
    // fixture read (for the source path, the fixture of the handle); obud is "zero", "low",
    // "default" or "max"; ofail is 1 when the first allocation of the call is refused.
    opath: str,
    ofx: int,
    obud: str,
    ofail: int,
    orows: int,
    ol: Out
  }

  var op: str
  var s: St
  var p: St

  pure val E: Slot = { held: false, gen: 0, fx: -1, pg: -1, kind: "none", n: 0, txt: "" }

  pure val OE: Out = { held: false, fx: -1, path: "none", n: 0, unres: 0, depth: 0, psum: 0,
    first: "", len1: 0 }

  pure val S0: St = {
    fixture: -1,
    page: -1,
    w: 0,
    h: 0,
    cancel: false,
    slot: -1,
    fail: "none",
    live: false,
    gen: 0,
    openFx: -1,
    pages: 0,
    tok: 0,
    tokCancelled: false,
    l0: E,
    l1: E,
    result: "none",
    bw: 0,
    bh: 0,
    plen: 0,
    opath: "none",
    ofx: -1,
    obud: "none",
    ofail: 0,
    orows: 0,
    ol: OE
  }

  // ---- Fixture facts ---------------------------------------------------------

  // Fixture 3 is a two-page document with a four-row outline: Intro (page 1), its Unicode
  // child at depth 1 (page 2), Second (page 2) and an unresolved sibling. Its pages carry
  // neither text nor images. Fixture 4 stands for locked encrypted bytes (bytes path only).
  pure def pagesOf(fx: int): int = if (fx == 0 or fx == 3) 2 else 1
  pure def outN(fx: int): int = if (fx == 3) 4 else 0
  pure def outUnres(fx: int): int = if (fx == 3) 1 else 0
  pure def outDepth(fx: int): int = if (fx == 3) 1 else 0
  pure def outPsum(fx: int): int = if (fx == 3) 5 else 0
  pure def outFirst(fx: int): str = if (fx == 3) "Intro" else ""
  pure def outLen1(fx: int): int = if (fx == 3) 15 else 0
  pure def blocksOf(fx: int, pg: int): int = if (fx == 0) 1 else 0
  pure def imagesOf(fx: int, pg: int): int = if (fx == 1) 3 else 0
  pure def textOf(fx: int, pg: int): str =
    if (fx == 0) (if (pg == 0) "Lean" else "Second") else ""

  pure def slotOf(x: St, i: int): Slot = if (i == 0) x.l0 else x.l1
  pure def withSlot(x: St, i: int, v: Slot): St =
    if (i == 0) { ...x, l0: v } else { ...x, l1: v }

  pure def cleared(x: St, pg: int, sl: int, fl: str): St =
    { ...x, fixture: x.openFx, page: pg, w: 0, h: 0, cancel: false, slot: sl, fail: fl,
      bw: 0, bh: 0, plen: 0 }

  pure def hasText(x: St, pg: int): bool =
    pg >= 0 and pg < x.pages and blocksOf(x.openFx, pg) > 0

  pure def hasImages(x: St, pg: int): bool =
    pg >= 0 and pg < x.pages and imagesOf(x.openFx, pg) > 0

  pure def afterText(x: St, sl: int, pg: int, fl: str): St = {
    val base = cleared(x, pg, sl, fl)
    if (not(hasText(x, pg))) { ...base, result: "absent" }
    else if (fl == "oom") { ...base, result: "oom" }
    else withSlot({ ...base, result: "ok" }, sl,
      { held: true, gen: x.gen, fx: x.openFx, pg: pg, kind: "text",
        n: blocksOf(x.openFx, pg), txt: textOf(x.openFx, pg) })
  }

  // An out-of-range page has an empty, still releasable, successful lease.
  pure def afterImages(x: St, sl: int, pg: int, fl: str): St = {
    val base = cleared(x, pg, sl, fl)
    if (fl == "oom") { ...base, result: "oom" }
    else withSlot({ ...base, result: "ok" }, sl,
      { held: true, gen: x.gen, fx: x.openFx, pg: pg, kind: "images",
        n: if (hasImages(x, pg)) imagesOf(x.openFx, pg) else 0, txt: "" })
  }

  // Cancellation precedes a bad index, which precedes bad dimensions.
  pure def renderOutcome(x: St, pg: int, w: int, h: int, ut: bool, fl: str): str =
    if (ut and x.tokCancelled) "cancelled"
    else if (pg >= x.pages) "page_out_of_range"
    else if (w == 0 or h == 0) "backend"
    else if (fl == "oom") "oom"
    else "ok"

  action act(o: str, n: St): bool = all {
    op' = o,
    p' = s,
    s' = n,
  }

  action init: bool = all {
    op' = "init",
    s' = S0,
    p' = S0,
  }

  // ---- Open and close ----------------------------------------------------------

  action openOk(fx: int): bool = all {
    not(s.live),
    s.gen < MAX_GEN,
    fx == 0 or fx == 1 or fx == 3,
    act("open",{ ...s, fixture: fx, page: -1, w: 0, h: 0, cancel: false, slot: -1, fail: "none",
      live: true, gen: s.gen + 1, openFx: fx, pages: pagesOf(fx), result: "ok",
      bw: 0, bh: 0, plen: 0 }),
  }

  // Bytes that are not a PDF: no generation is published, held leases survive.
  action openFail: bool = all {
    not(s.live),
    act("open_fail", { ...s, fixture: 2, page: -1, w: 0, h: 0, cancel: false, slot: -1,
      fail: "none", result: "invalid_document", bw: 0, bh: 0, plen: 0 }),
  }

  action close: bool = all {
    s.live,
    act("close", { ...s, live: false, pages: 0, fixture: s.openFx, page: -1, w: 0, h: 0,
      cancel: false, slot: -1, fail: "none", result: "ok", bw: 0, bh: 0, plen: 0 }),
  }

  // ---- Leases ----------------------------------------------------------------------

  action acquireText(sl: int, pg: int, fl: str): bool = all {
    s.live,
    sl == 0 or sl == 1,
    not(slotOf(s, sl).held),
    pg >= 0 and pg <= s.pages,
    fl == "none" or hasText(s, pg),
    act("acquire_text", afterText(s, sl, pg, fl)),
  }

  action acquireImages(sl: int, pg: int, fl: str): bool = all {
    s.live,
    sl == 0 or sl == 1,
    not(slotOf(s, sl).held),
    pg >= 0 and pg <= s.pages,
    fl == "none" or hasImages(s, pg),
    act("acquire_images", afterImages(s, sl, pg, fl)),
  }

  // Release is independent of the source: valid after close and in any order.
  action release(sl: int): bool = all {
    sl == 0 or sl == 1,
    slotOf(s, sl).held,
    act("release", withSlot({ ...s, page: -1, w: 0, h: 0, cancel: false, slot: sl, fail: "none",
      result: "ok", bw: 0, bh: 0, plen: 0 }, sl, E)),
  }

  // One past the end: metadata, text and locations are absent, leases untouched.
  action badPage: bool = all {
    s.live,
    act("bad_page", { ...cleared(s, s.pages, -1, "none"), result: "absent" }),
  }

  // ---- Tokens and rendering -----------------------------------------------------

  action newToken: bool = all {
    s.tok < MAX_TOK,
    act("new_token", { ...s, tok: s.tok + 1, tokCancelled: false, page: -1, w: 0, h: 0,
      cancel: false, slot: -1, fail: "none", result: "ok", bw: 0, bh: 0, plen: 0 }),
  }

  action cancelToken: bool = all {
    act("cancel", { ...s, tokCancelled: true, page: -1, w: 0, h: 0, cancel: false, slot: -1,
      fail: "none", result: "ok", bw: 0, bh: 0, plen: 0 }),
  }

  action render(pg: int, w: int, h: int, ut: bool, fl: str): bool = all {
    s.live,
    pg >= 0 and pg <= s.pages,
    fl == "none" or renderOutcome(s, pg, w, h, ut, "none") == "ok",
    act("render", {
      ...s, fixture: s.openFx, page: pg, w: w, h: h, cancel: ut, slot: -1, fail: fl,
      result: renderOutcome(s, pg, w, h, ut, fl),
      bw: if (renderOutcome(s, pg, w, h, ut, fl) == "ok") w else 0,
      bh: if (renderOutcome(s, pg, w, h, ut, fl) == "ok") h else 0,
      plen: if (renderOutcome(s, pg, w, h, ut, fl) == "ok") w * h * 4 else 0 }),
  }

  // ---- Outlines ------------------------------------------------------------------------

  // The stage before the walk: a cleared or zero Source, bytes that are not a PDF and locked
  // bytes are rejected before any budget or allocation matters.
  pure def admitted(x: St, path: str, fx: int): bool =
    not((path == "source" and not(x.live)) or (path == "bytes" and (fx == 2 or fx == 4)))

  pure def outlineOutcome(x: St, path: str, fx: int, bud: str, fl: int): str =
    if (path == "source" and not(x.live)) "invalid_document"
    else if (path == "bytes" and fx == 2) "invalid_document"
    else if (path == "bytes" and fx == 4) "locked"
    else if (bud == "zero" or bud == "low") "work_limit"
    else if (fl == 1) "oom"
    else "ok"

  // The source path reads the fixture of the handle (its last open, also after close); the
  // bytes path reads any fixture: 0, 1 and 3 are PDFs, 2 is not a PDF and 4 is locked.
  // Zero and low budgets are exercised on the populated fixture, whose walk certainly needs
  // more than the low budget, and on every rejected input, where they must not matter.
  // A refused first allocation is exercised on the populated fixture, where the walk allocates.
  action outlineCall(path: str, fx0: int, bud: str, fl: int): bool = {
    val fx = if (path == "source") s.openFx else fx0
    val out = outlineOutcome(s, path, fx, bud, fl)
    all {
      not(s.ol.held),
      path == "source" or path == "bytes",
      path == "bytes" implies (fx >= 0 and fx <= 4),
      Set("zero", "low", "default", "max").contains(bud),
      (bud == "zero" or bud == "low") implies (not(admitted(s, path, fx)) or fx == 3),
      fl == 0 or fl == 1,
      (fl == 1) implies (admitted(s, path, fx) and fx == 3 and (bud == "default" or bud == "max")),
      act("outline", {
        ...s, fixture: s.openFx, page: -1, w: 0, h: 0, cancel: false, slot: -1, fail: "none",
        bw: 0, bh: 0, plen: 0,
        opath: path, ofx: fx, obud: bud, ofail: fl, result: out,
        orows: if (out == "ok") outN(fx) else 0,
        ol: if (out == "ok" and outN(fx) > 0)
          { held: true, fx: fx, path: path, n: outN(fx), unres: outUnres(fx),
            depth: outDepth(fx), psum: outPsum(fx), first: outFirst(fx), len1: outLen1(fx) }
        else s.ol }),
    }
  }

  // Releasing the owner is independent of the source and of any input bytes.
  action releaseOutline: bool = all {
    s.ol.held,
    act("release_outline", { ...s, fixture: s.openFx, page: -1, w: 0, h: 0, cancel: false,
      slot: -1, fail: "none", bw: 0, bh: 0, plen: 0, result: "ok", ol: OE }),
  }

  action step: bool = any {
    nondet fx = Set(0, 1, 3).oneOf()
    openOk(fx),
    nondet path = Set("source", "bytes").oneOf()
    nondet fx = 0.to(4).oneOf()
    nondet bud = Set("zero", "low", "default", "max").oneOf()
    nondet fl = 0.to(1).oneOf()
    outlineCall(path, fx, bud, fl),
    releaseOutline,
    openFail,
    close,
    nondet sl = 0.to(1).oneOf()
    nondet pg = 0.to(2).oneOf()
    nondet fl = Set("none", "oom").oneOf()
    acquireText(sl, pg, fl),
    nondet sl = 0.to(1).oneOf()
    nondet pg = 0.to(2).oneOf()
    nondet fl = Set("none", "oom").oneOf()
    acquireImages(sl, pg, fl),
    nondet sl = 0.to(1).oneOf()
    release(sl),
    badPage,
    nondet pg = 0.to(2).oneOf()
    nondet w = Set(0, 40).oneOf()
    nondet h = Set(0, 30).oneOf()
    nondet ut = Set(true, false).oneOf()
    nondet fl = Set("none", "oom").oneOf()
    render(pg, w, h, ut, fl),
    newToken,
    cancelToken,
  }

  // ---- State invariant -----------------------------------------------------------

  def slotSafe(x: St, sl: Slot): bool = and {
    sl.held implies and {
      sl.gen >= 1,
      sl.gen <= x.gen,
      sl.fx == 0 or sl.fx == 1 or sl.fx == 3,
      sl.pg >= 0,
      sl.pg <= pagesOf(sl.fx),
      sl.kind == "text" or sl.kind == "images",
      (sl.kind == "text") implies and {
        sl.pg < pagesOf(sl.fx),
        sl.n == blocksOf(sl.fx, sl.pg),
        sl.n >= 1,
        sl.txt == textOf(sl.fx, sl.pg),
      },
      (sl.kind == "images") implies
        (sl.n == (if (sl.pg < pagesOf(sl.fx)) imagesOf(sl.fx, sl.pg) else 0)),
    },
    (not(sl.held)) implies (sl.gen == 0 and sl.n == 0 and sl.kind == "none" and sl.txt == ""),
  }

  def stateSafe: bool = and {
    // Only a successful open publishes a live generation; close clears it.
    s.live implies and {
      s.gen >= 1,
      s.gen <= MAX_GEN,
      s.openFx == 0 or s.openFx == 1 or s.openFx == 3,
      s.pages == pagesOf(s.openFx),
    },
    (not(s.live)) implies (s.pages == 0),
    s.gen >= 0 and s.gen <= MAX_GEN,
    s.tok >= 0 and s.tok <= MAX_TOK,
    slotSafe(s, s.l0),
    slotSafe(s, s.l1),
    // Render success has exactly the requested dimensions and packed length; every other
    // outcome publishes no bitmap.
    (op == "render" and s.result == "ok") implies and {
      s.bw == s.w, s.bh == s.h, s.bw >= 1, s.bh >= 1, s.plen == s.bw * s.bh * 4,
    },
    (op != "render" or s.result != "ok") implies (s.bw == 0 and s.bh == 0 and s.plen == 0),
    // Resource errors publish no owned result: oom never installs a lease or a bitmap.
    (s.result == "oom") implies (s.bw == 0 and s.plen == 0),
  }

  // The retained outline is exactly the populated fixture's facts or nothing; it is never
  // tied to a live source or to input bytes.
  def outSafe: bool = and {
    s.ol.held implies and {
      s.ol.fx == 3,
      s.ol.path == "source" or s.ol.path == "bytes",
      s.ol.n == outN(3),
      s.ol.unres == outUnres(3),
      s.ol.depth == outDepth(3),
      s.ol.psum == outPsum(3),
      s.ol.first == outFirst(3),
      s.ol.len1 == outLen1(3),
    },
    (not(s.ol.held)) implies (s.ol == OE),
    s.orows == 0 or s.orows == outN(3),
    Set("none", "source", "bytes").contains(s.opath),
    Set("none", "zero", "low", "default", "max").contains(s.obud),
    s.ofail == 0 or s.ofail == 1,
    s.ofx >= -1 and s.ofx <= 4,
    // Only a successful outline reports rows, exactly those of its fixture.
    (op == "outline" and s.result == "ok") implies (s.orows == outN(s.ofx)),
    (op == "outline" and s.result != "ok") implies (s.orows == 0),
    // Rejections keep their class whatever the budget, before any allocation matters.
    (op == "outline" and not(admitted(p, s.opath, s.ofx))) implies
      (s.result == "invalid_document" or s.result == "locked"),
    (op == "outline" and s.result == "locked") implies (s.opath == "bytes" and s.ofx == 4),
    // Budget failures are work limits, never empty successes.
    (op == "outline" and admitted(p, s.opath, s.ofx) and (s.obud == "zero" or s.obud == "low")) implies
      (s.result == "work_limit" and s.orows == 0),
    (op == "outline" and s.result == "oom") implies (s.ofail == 1 and s.orows == 0),
    (op == "outline" and s.result == "ok") implies (s.ofail == 0),
  }

  // ---- Transition checks against the prior state --------------------------------------

  def dispatches: bool =
    Set("acquire_text", "acquire_images", "bad_page", "render").contains(op)

  def othersUnchanged: bool = and {
    s.slot != 0 implies (s.l0 == p.l0),
    s.slot != 1 implies (s.l1 == p.l1),
  }

  def transSafe: bool = and {
    // Dispatch requires a live view.
    dispatches implies (p.live and s.live and s.gen == p.gen and s.openFx == p.openFx),
    // Only a successful open publishes a generation; a failed open and close do not.
    (op == "open") implies (not(p.live) and s.live and s.gen == p.gen + 1 and s.result == "ok"),
    (op == "open_fail") implies
      (not(p.live) and not(s.live) and s.gen == p.gen and s.result == "invalid_document"),
    (op == "close") implies (p.live and not(s.live) and s.gen == p.gen and s.result == "ok"),
    (op != "open" and op != "close" and op != "open_fail") implies
      (s.live == p.live and s.gen == p.gen),
    // A held lease is an immutable snapshot: nothing but its own release changes it, so a
    // reopen, a failure, a cancellation or a close cannot retarget it.
    (p.l0.held and not(op == "release" and s.slot == 0)) implies (s.l0 == p.l0),
    (p.l1.held and not(op == "release" and s.slot == 1)) implies (s.l1 == p.l1),
    // Successful acquire fills a free slot with its origin; failures change no slot.
    Set("acquire_text", "acquire_images").contains(op) implies and {
      not(slotOf(p, s.slot).held),
      othersUnchanged,
      (s.result == "ok") implies and {
        slotOf(s, s.slot).held,
        slotOf(s, s.slot).gen == p.gen,
        slotOf(s, s.slot).fx == p.openFx,
        slotOf(s, s.slot).pg == s.page,
      },
      (s.result != "ok") implies (s.l0 == p.l0 and s.l1 == p.l1),
    },
    // Only release clears a slot, and only that slot.
    (op == "release") implies and {
      slotOf(p, s.slot).held,
      not(slotOf(s, s.slot).held),
      othersUnchanged,
    },
    // Operations other than acquire and release leave both slots alone.
    (op != "release" and op != "acquire_text" and op != "acquire_images") implies
      (s.l0 == p.l0 and s.l1 == p.l1),
    // The outline owner changes only by a successful outline into an empty slot and by its
    // own release; the source lifecycle, the leases and the token are untouched by both, and
    // a failure installs nothing.
    (op != "outline" and op != "release_outline") implies (s.ol == p.ol),
    (op == "outline") implies and {
      not(p.ol.held),
      (s.orows == 0) implies (s.ol == p.ol),
      (s.orows > 0) implies (s.ol.held and s.result == "ok"),
      s.live == p.live and s.gen == p.gen and s.openFx == p.openFx and s.pages == p.pages,
      s.tok == p.tok and s.tokCancelled == p.tokCancelled,
      s.l0 == p.l0 and s.l1 == p.l1,
    },
    (op == "release_outline") implies and {
      p.ol.held,
      s.ol == OE,
      s.live == p.live and s.gen == p.gen and s.openFx == p.openFx,
    },
    // Cancellation is monotone per token and precedes every other render outcome.
    (s.tok == p.tok and p.tokCancelled) implies s.tokCancelled,
    (op == "cancel") implies (s.tokCancelled and s.tok == p.tok),
    (op == "new_token") implies (s.tok == p.tok + 1 and not(s.tokCancelled)),
    (op != "new_token") implies (s.tok == p.tok),
    (op == "render") implies and {
      (s.cancel and p.tokCancelled) implies (s.result == "cancelled"),
      (s.result == "cancelled") implies (s.cancel and p.tokCancelled),
      (not(s.cancel and p.tokCancelled) and s.page >= p.pages) implies
        (s.result == "page_out_of_range"),
      (s.result == "backend") implies (s.w == 0 or s.h == 0),
    },
  }

  val safe = stateSafe and outSafe and transSafe

  // ---- Fixed runs with explicit expected states ----------------------------------------

  // Leases survive close and are released out of order.
  run lease_close_run = init
    .then(openOk(0))
    .expect(safe and s.live and s.gen == 1 and s.pages == 2 and op == "open")
    .then(acquireText(0, 0, "none"))
    .expect(safe and s.result == "ok" and s.l0.held and s.l0.n == 1 and s.l0.txt == "Lean")
    .then(acquireImages(1, 1, "none"))
    .expect(safe and s.result == "ok" and s.l1.held and s.l1.kind == "images" and s.l1.n == 0)
    .then(close)
    .expect(safe and not(s.live) and s.pages == 0 and s.l0.held and s.l1.held)
    .then(release(1))
    .expect(safe and not(s.l1.held) and s.l0.held and s.l0.txt == "Lean")
    .then(release(0))
    .expect(safe and not(s.l0.held) and not(s.l1.held) and not(s.live))

  // A reopened source never retargets an older lease.
  run reopen_run = init
    .then(openOk(0))
    .then(acquireText(0, 1, "none"))
    .expect(safe and s.l0.held and s.l0.gen == 1 and s.l0.txt == "Second")
    .then(close)
    .then(openOk(1))
    .expect(safe and s.live and s.gen == 2 and s.pages == 1 and s.l0.fx == 0 and s.l0.txt == "Second")
    .then(acquireImages(1, 0, "none"))
    .expect(safe and s.l1.held and s.l1.gen == 2 and s.l1.fx == 1 and s.l1.n == 3)
    .then(release(0))
    .expect(safe and not(s.l0.held) and s.l1.held and s.l1.n == 3)
    .then(close)
    .then(release(1))
    .expect(safe and not(s.l1.held) and not(s.live))

  // Cancellation precedes a bad index, which precedes bad dimensions; tokens are monotone.
  run cancel_bounds_run = init
    .then(openOk(0))
    .then(render(0, 40, 30, false, "none"))
    .expect(safe and s.result == "ok" and s.bw == 40 and s.bh == 30 and s.plen == 4800)
    .then(cancelToken)
    .then(render(2, 0, 0, true, "none"))
    .expect(safe and s.result == "cancelled" and s.plen == 0)
    .then(render(2, 0, 0, false, "none"))
    .expect(safe and s.result == "page_out_of_range")
    .then(render(0, 0, 30, false, "none"))
    .expect(safe and s.result == "backend" and s.bw == 0)
    .then(render(0, 40, 30, true, "none"))
    .expect(safe and s.result == "cancelled" and s.tokCancelled)
    .then(newToken)
    .then(render(0, 40, 30, true, "none"))
    .expect(safe and s.result == "ok" and s.plen == 4800 and not(s.tokCancelled))

  // A failed open publishes nothing; a refused allocation installs nothing and keeps
  // every held snapshot.
  run failed_open_run = init
    .then(openFail)
    .expect(safe and not(s.live) and s.gen == 0 and s.result == "invalid_document")
    .then(openOk(0))
    .then(acquireText(0, 0, "none"))
    .expect(safe and s.l0.held)
    .then(acquireText(1, 1, "oom"))
    .expect(safe and s.result == "oom" and not(s.l1.held) and s.l0.held and s.l0.txt == "Lean")
    .then(render(0, 40, 30, false, "oom"))
    .expect(safe and s.result == "oom" and s.plen == 0)
    .then(acquireText(1, 1, "none"))
    .expect(safe and s.l1.held and s.l1.txt == "Second")
    .then(close)
    .then(openFail)
    .expect(safe and not(s.live) and s.gen == 1 and s.l0.held and s.l1.held and s.result == "invalid_document")

  // A refused allocation and a low budget publish nothing and are followed by a success on the
  // same source; the retained owner then survives close and a later cleared-source rejection.
  run outline_retry_run = init
    .then(openOk(3))
    .then(outlineCall("source", 3, "low", 0))
    .expect(safe and s.result == "work_limit" and s.orows == 0 and not(s.ol.held) and s.live)
    .then(outlineCall("source", 3, "zero", 0))
    .expect(safe and s.result == "work_limit" and s.orows == 0 and not(s.ol.held))
    .then(outlineCall("source", 3, "default", 1))
    .expect(safe and s.result == "oom" and s.orows == 0 and not(s.ol.held) and s.ofail == 1)
    .then(outlineCall("source", 3, "max", 0))
    .expect(safe and s.result == "ok" and s.orows == 4 and s.ol.held and s.ol.unres == 1
      and s.ol.depth == 1 and s.ol.psum == 5 and s.ol.first == "Intro" and s.ol.len1 == 15
      and s.ol.path == "source" and s.live and s.gen == 1 and s.pages == 2)
    .then(close)
    .expect(safe and not(s.live) and s.ol.held and s.ol.n == 4)
    .then(releaseOutline)
    .expect(safe and not(s.ol.held) and s.ol == OE and s.result == "ok")
    .then(outlineCall("source", 3, "zero", 0))
    .expect(safe and s.result == "invalid_document" and s.orows == 0 and not(s.ol.held))

  // Bytes need no source: rejections keep their class at every budget, no outline is an
  // empty success, and the owner is independent of any source generation.
  run outline_bytes_run = init
    .then(outlineCall("bytes", 2, "zero", 0))
    .expect(safe and s.result == "invalid_document" and s.orows == 0 and s.gen == 0 and not(s.live))
    .then(outlineCall("bytes", 4, "zero", 0))
    .expect(safe and s.result == "locked" and s.orows == 0)
    .then(outlineCall("bytes", 4, "max", 0))
    .expect(safe and s.result == "locked")
    .then(outlineCall("bytes", 0, "default", 0))
    .expect(safe and s.result == "ok" and s.orows == 0 and not(s.ol.held))
    .then(outlineCall("bytes", 3, "low", 0))
    .expect(safe and s.result == "work_limit" and not(s.ol.held))
    .then(outlineCall("bytes", 3, "max", 1))
    .expect(safe and s.result == "oom" and not(s.ol.held))
    .then(outlineCall("bytes", 3, "default", 0))
    .expect(safe and s.result == "ok" and s.orows == 4 and s.ol.held and s.ol.path == "bytes"
      and s.gen == 0 and not(s.live))
    .then(openOk(0))
    .expect(safe and s.live and s.ol.held and s.ol.n == 4)
    .then(releaseOutline)
    .expect(safe and not(s.ol.held) and s.live and s.pages == 2)
    .then(outlineCall("source", 0, "default", 0))
    .expect(safe and s.result == "ok" and s.orows == 0 and not(s.ol.held) and s.ofx == 0)

  // Outlines coexist with leases and rendering without disturbing them.
  run outline_coexists_run = init
    .then(openOk(3))
    .then(acquireImages(0, 0, "none"))
    .then(outlineCall("source", 3, "default", 0))
    .expect(safe and s.result == "ok" and s.ol.held and s.l0.held and s.l0.kind == "images")
    .then(render(1, 40, 30, false, "none"))
    .expect(safe and s.result == "ok" and s.plen == 4800 and s.ol.held)
    .then(releaseOutline)
    .then(close)
    .then(outlineCall("bytes", 3, "max", 0))
    .expect(safe and s.result == "ok" and s.ol.held and s.l0.held and not(s.live))
}
