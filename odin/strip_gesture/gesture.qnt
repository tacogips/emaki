// Bounded, implementation-independent model of the emaki_strip_gesture host
// sequences (down, move, up, cancel, deactivate, tick, wheel) and of the
// placement queries (capture, observe, click).
//
// The model restates design.md and shares no code with the Odin package. It is
// replayed against the real package by odin/strip_gesture/replay.
//
// Units (exactly representable in f32, so every threshold edge is unambiguous):
//   positions, cameras, scale, maxima: whole pixels / whole camera units.
//   times and frame deltas: ticks of 1/1024 s (f32 value = ticks / 1024).
//     0.100 s is 102.4 ticks: a gap of 102 is retained, 103 expires.
//     0.050 s is 51.2 ticks: a pause of 51 is fresh, 52 is stale.
//     1/30 s is 34.13 ticks: a frame delta of 40 is capped, 0 makes no progress.
//   velocity: camera units per second (integer).
//   release velocity is only taken from histories whose quotient is an exact
//   integer (velExact); the up action is disabled otherwise so the f32 result
//   is unambiguous. The drag threshold is 4 pixels.
//   Glide ticks are limited to dt = 0 (no progress) and a capped dt that is
//   guaranteed to overshoot a bound (decay exp(-4/30) = 0.8752, so one capped
//   step moves 0.0312 * vel; the guard keeps a margin of one unit). Fractional
//   decay is covered by native tests.
//
// Encodings (matched by odin/strip_gesture/replay):
//   button: 0 Left, 1 Right, 2 Middle, -1 absent. owned/trig use -1 for none.
//   mods: bit set alt=1, shift=2, control=4, platform=8.
//   phase: 0 Idle, 1 Pending, 2 Panning, 3 Gliding.
//   outcome k: 0 Pass, 1 Claim, 2 SetVisual, 3 ReplayClick, 4 DropClick,
//     5 StartGlide, 6 CommitSnap, 7 Settle, 8 None. v is the payload (position
//     or projected rest) for k in {2, 6, 7} and 0 otherwise.
//   rel: 0 Free, 1 SnapToColumn.
//   pane target/hit: -1 absent, otherwise the u64 pane ID (0 is valid).
//   lay: 0 two 600-wide panes at 0 and 600 (IDs ida, idb), 1 transition
//     panes of width 400 and 800, 2 no panes. Hit tests use y = 50 inside
//     panes whose vertical extent is [10, 110).
//   triggers: bare Right and Alt+Left.
//
// Every post-state records the op (initially "init"), all inputs of that step
// (unused inputs canonical zero/false), a witness copy of the machine and
// placement pre-states and the outputs, so `safe` is a predicate over one state.
module gesture {
  type Samp = { t: int, c: int }
  type Glide = { has: bool, pos: int, vel: int }
  type St = {
    phase: int,
    trig: int,
    owned: int,
    px: int,
    py: int,
    ax: int,
    ac: int,
    cam: int,
    scale: int,
    mx: int,
    hist: List[Samp],
    glide: Glide,
  }
  type In = {
    btn: int,
    mods: int,
    over: bool,
    chrome: bool,
    other: bool,
    nobtn: bool,
    replaying: bool,
    x: int,
    y: int,
    t: int,
    cam: int,
    scale: int,
    mx: int,
    rel: int,
    upout: bool,
    clickok: bool,
    dt: int,
    ox: int,
    epoch: int,
    lay: int,
    ida: int,
    idb: int,
    tgt: int,
    anim: bool,
    trans: bool,
    spring: bool,
    gl: bool,
    px: int,
    rx: int,
  }
  type Out = { k: int, v: int }
  type Obs = { elig: bool, matched: bool, gate: bool, consumed: bool, whas: bool, wval: int }
  type Pl = { cam: int, ox: int, epoch: int, tgt: int, anim: bool, moved: bool }
  type Clk = { valid: bool, h1: int, h2: int }
  type R = { s: St, u: Out }

  var op: str
  var inp: In
  var st: St
  var pre: St
  var res: Out
  var obs: Obs
  var pl: Pl
  var plpre: Pl
  var clk: Clk

  // ----- constants -----

  pure val MAXID: int = 18446744073709551615
  pure val NOG: Glide = { has: false, pos: 0, vel: 0 }
  pure val S0: St = {
    phase: 0, trig: -1, owned: -1, px: 0, py: 0, ax: 0, ac: 0, cam: 0, scale: 1, mx: 0, hist: [], glide: NOG,
  }
  pure val NI: In = {
    btn: 0, mods: 0, over: false, chrome: false, other: false, nobtn: false, replaying: false,
    x: 0, y: 0, t: 0, cam: 0, scale: 0, mx: 0, rel: 0, upout: false, clickok: false, dt: 0,
    ox: 0, epoch: 0, lay: 0, ida: 0, idb: 0, tgt: 0, anim: false, trans: false, spring: false, gl: false,
    px: 0, rx: 0,
  }
  pure val NOB: Obs = { elig: false, matched: false, gate: false, consumed: false, whas: false, wval: 0 }
  pure val NPL: Pl = { cam: 0, ox: 0, epoch: 0, tgt: -1, anim: false, moved: false }
  pure val NCLK: Clk = { valid: false, h1: -1, h2: -1 }

  pure def okOut(k: int): Out = { k: k, v: 0 }
  pure def valOut(k: int, v: int): Out = { k: k, v: v }

  // ----- arithmetic helpers -----

  pure def absI(x: int): int = if (x < 0) -x else x
  pure def maxI(a: int, b: int): int = if (a > b) a else b
  pure def clampI(x: int, lo: int, hi: int): int = if (x < lo) lo else if (x > hi) hi else x

  // ----- machine -----

  pure def crossed(s: St, x: int, y: int): bool =
    (x - s.px) * (x - s.px) + (y - s.py) * (y - s.py) >= 16

  pure def cancelR(s: St): R = {
    val u =
      if (s.phase == 2) valOut(7, s.cam)
      else if (s.phase == 3) valOut(7, s.glide.pos)
      else okOut(8)
    { s: { ...s, phase: 0, trig: -1, glide: NOG, hist: [] }, u: u }
  }

  // Retain samples with t - sample.t <= 102 ticks, evict the oldest when full, append.
  pure def pushH(h: List[Samp], t: int, c: int): List[Samp] = {
    val kept = h.select(e => t - e.t <= 102)
    val room = if (length(kept) == 16) kept.slice(1, 16) else kept
    room.append({ t: t, c: c })
  }

  // Release velocity: zero below two samples, a nonpositive span or a stale
  // pause; capped at +-8000, zero below 50, else the exact integer quotient.
  pure def velOf(h: List[Samp], tr: int): int =
    if (length(h) < 2) 0
    else {
      val f = h.nth(0)
      val l = h.nth(length(h) - 1)
      val dt = l.t - f.t
      if (dt <= 0 or tr - l.t >= 52) 0
      else {
        val num = (l.c - f.c) * 1024
        if (absI(num) > 8000 * dt) (if (num > 0) 8000 else -8000)
        else if (absI(num) < 50 * dt) 0
        else num / dt
      }
    }

  // True when velOf is the exact rational quotient (so f32 division is exact).
  pure def velExact(h: List[Samp], tr: int): bool =
    if (length(h) < 2) true
    else {
      val f = h.nth(0)
      val l = h.nth(length(h) - 1)
      val dt = l.t - f.t
      if (dt <= 0 or tr - l.t >= 52) true
      else {
        val num = (l.c - f.c) * 1024
        absI(num) >= 8000 * dt or absI(num) < 50 * dt or num % dt == 0
      }
    }

  // Camera for pointer x; on overshoot both anchors move to x and the camera.
  pure def posOf(s: St, x: int): St = {
    val raw = s.ac + (s.ax - x) * s.scale
    val c = clampI(raw, 0, s.mx)
    if (raw != c) { ...s, cam: c, ax: x, ac: c } else { ...s, cam: c }
  }

  pure def latch(s: St, i: In): St =
    { ...s, ax: s.px, ac: i.cam, scale: i.scale, mx: maxI(i.mx, 0), phase: 2 }

  pure def moveR(s: St, i: In): R =
    if (s.phase != 1 and s.phase != 2) { s: s, u: okOut(0) }
    else if (s.phase == 1 and not(crossed(s, i.x, i.y))) { s: s, u: okOut(8) }
    else {
      val s1 = if (s.phase == 1) latch(s, i) else s
      val s2 = posOf(s1, i.x)
      { s: { ...s2, hist: pushH(s2.hist, i.t, s2.cam) }, u: valOut(2, s2.cam) }
    }

  pure def releaseR(s: St, i: In): R =
    if (s.phase == 0) { s: s, u: okOut(8) }
    else if (i.btn != s.trig) { s: s, u: okOut(0) }
    else if (i.upout) cancelR(s)
    else if (s.phase == 3) { s: s, u: okOut(8) }
    else if (s.phase == 1 and not(crossed(s, i.x, i.y)))
      { s: { ...s, phase: 0, trig: -1 }, u: okOut(if (i.clickok) 3 else 4) }
    else {
      val s1 = if (s.phase == 1) latch(s, i) else s
      val v = velOf(s1.hist, i.t)
      val s2 = posOf(s1, i.x)
      val s3 = { ...s2, trig: -1 }
      if (i.rel == 1)
        { s: { ...s3, phase: 0 }, u: valOut(6, clampI(s2.cam + v / 4, 0, s2.mx)) }
      else if (v != 0)
        { s: { ...s3, phase: 3, glide: { has: true, pos: s2.cam, vel: v } }, u: okOut(5) }
      else
        { s: { ...s3, phase: 0 }, u: valOut(7, s2.cam) }
    }

  pure def obsDownR(s: St, btn: int, over: bool): R =
    if (((s.phase == 1 or s.phase == 2) and btn != s.trig) or (s.phase == 3 and over)) cancelR(s)
    else { s: s, u: okOut(0) }

  // A capped frame is only allowed when it overshoots a bound (see header).
  pure def tickOk(s: St, dt: int): bool =
    if (not(s.glide.has)) dt == 0 or dt == 40
    else if (dt == 0) true
    else if (dt == 40)
      (if (s.glide.vel > 0) s.glide.pos * 100 + s.glide.vel * 3 >= s.mx * 100 + 100
       else s.glide.pos * 100 + s.glide.vel * 3 <= -100)
    else false

  pure def tickR(s: St, dt: int): R =
    if (not(s.glide.has)) { s: s, u: okOut(8) }
    else if (dt == 0) { s: s, u: valOut(2, s.glide.pos) }
    else {
      val rest = if (s.glide.vel > 0) s.mx else 0
      { s: { ...s, phase: 0, glide: NOG }, u: valOut(7, rest) }
    }

  // ----- placement -----

  pure def hitOf(lay: int, a: int, b: int, x: int): int =
    if (lay == 0) (if (x >= 0 and x < 600) a else if (x >= 600 and x < 1200) b else -1)
    else if (lay == 1) (if (x >= 0 and x < 400) a else if (x >= 400 and x < 1200) b else -1)
    else -1

  // ----- actions -----

  action publishStep(o: str, i: In, s: St, u: Out, b: Obs, p: Pl, c: Clk): bool = all {
    op' = o,
    inp' = i,
    pre' = st,
    st' = s,
    res' = u,
    obs' = b,
    plpre' = pl,
    pl' = p,
    clk' = c,
  }

  action init: bool = all {
    op' = "init",
    inp' = NI,
    st' = S0,
    pre' = S0,
    res' = okOut(8),
    obs' = NOB,
    pl' = NPL,
    plpre' = NPL,
    clk' = NCLK,
  }

  // Host sequence for a physical down (view/pan.rs): clear stale ownership for
  // that button, interrupt only an over-strip glide, evaluate eligibility with
  // the active phase (Pending, Panning or Gliding), then claim when the gate
  // opens. A refused down observes (a different button cancels a held drag)
  // without reclaiming that event.
  action doDown(i: In): bool = {
    val owned0 = if (st.owned >= 0 and st.owned == i.btn) -1 else st.owned
    val s0: St = { ...st, owned: owned0 }
    val interrupted = s0.phase == 3 and i.over
    val r1: R = if (interrupted) cancelR(s0) else { s: s0, u: okOut(0) }
    val active = r1.s.phase != 0
    val elig = not(i.other) and not(i.chrome) and not(active)
    val matched = (i.btn == 1 and i.mods == 0) or (i.btn == 0 and i.mods == 1)
    val gate = i.over and not(i.chrome) and elig and matched
    val r2 = obsDownR(r1.s, i.btn, i.over)
    val claimed: St = {
      ...r1.s, phase: 1, trig: i.btn, px: i.x, py: i.y, ax: 0, ac: 0, cam: 0, scale: 1, mx: 0,
      hist: [], glide: NOG, owned: i.btn,
    }
    val outU = if (gate) okOut(1) else if (interrupted) r1.u else r2.u
    publishStep("down", i, if (gate) claimed else r2.s, outU,
      { ...NOB, elig: elig, matched: matched, gate: gate }, pl, clk)
  }

  // A move with no button down clears ownership and cancels a held drag.
  action doMove(i: In): bool = {
    val held = st.phase == 1 or st.phase == 2
    val rc: R = if (held) cancelR(st) else { s: st, u: okOut(8) }
    val rm: R = moveR(st, i)
    if (i.nobtn) publishStep("move", i, { ...rc.s, owned: -1 }, rc.u, NOB, pl, clk)
    else publishStep("move", i, rm.s, rm.u, NOB, pl, clk)
  }

  // A physical up: consume ownership once (never during replay), then release.
  action doUp(i: In): bool = {
    val consumed = st.owned >= 0 and st.owned == i.btn
    val r: R = releaseR(st, i)
    if (i.replaying) publishStep("up", i, st, okOut(0), NOB, pl, clk)
    else all {
      velExact(st.hist, i.t),
      publishStep("up", i, { ...r.s, owned: if (consumed) -1 else st.owned }, r.u, { ...NOB, consumed: consumed }, pl, clk),
    }
  }

  action doCancel(name: str, i: In): bool = {
    val r: R = cancelR(st)
    publishStep(name, i, r.s, r.u, NOB, pl, clk)
  }

  action doTick(i: In): bool = {
    val r: R = tickR(st, i.dt)
    all {
      tickOk(st, i.dt),
      publishStep("tick", i, r.s, r.u, NOB, pl, clk),
    }
  }

  action doWheel(i: In): bool = {
    val s1 = if (st.glide.has) { ...st, phase: 0, glide: NOG } else st
    publishStep("wheel", i, s1, okOut(8), { ...NOB, whas: st.glide.has, wval: if (st.glide.has) st.glide.pos else 0 }, pl, clk)
  }

  action doCapture(i: In): bool =
    publishStep("capture", i, st, okOut(8), NOB,
      { cam: i.cam, ox: i.ox, epoch: i.epoch, tgt: i.tgt, anim: i.anim, moved: false }, clk)

  action doObserve(i: In): bool =
    publishStep("observe", i, st, okOut(8), NOB,
      { ...pl, moved: pl.moved or i.trans or i.spring or i.gl or i.epoch != pl.epoch or i.ox != pl.ox }, clk)

  action doClick(i: In): bool = {
    val h1 = hitOf(i.lay, i.ida, i.idb, i.px)
    val h2 = hitOf(i.lay, i.ida, i.idb, i.rx)
    val valid = and {
      i.epoch == pl.epoch,
      i.cam == pl.cam,
      i.ox == pl.ox,
      not(pl.anim),
      not(pl.moved),
      pl.tgt >= 0,
      h1 == pl.tgt,
      h2 == pl.tgt,
    }
    // i.trans is the release-side animation bit: it is not an independent test.
    publishStep("click", i, st, okOut(8), NOB, pl, { valid: valid, h1: h1, h2: h2 })
  }

  action step = {
    nondet btn = Set(-1, 0, 1, 2).oneOf()
    nondet mods = Set(0, 1, 2).oneOf()
    nondet fa = Set(true, false).oneOf()
    nondet fb = Set(true, false).oneOf()
    nondet fc = Set(true, false).oneOf()
    nondet x = Set(-600, -90, -30, -10, -4, -3, 0, 3, 4, 10, 100).oneOf()
    nondet y = Set(0, 3, 4, 100).oneOf()
    nondet t = Set(0, 8, 16, 64, 112, 200).oneOf()
    nondet cam = Set(0, 100, 200, 225, 1200).oneOf()
    nondet sc = Set(1, 2).oneOf()
    nondet mx = Set(0, 230, 1200).oneOf()
    nondet rel = Set(0, 1).oneOf()
    nondet dt = Set(0, 40).oneOf()
    nondet ox = Set(0, 20).oneOf()
    nondet ep = Set(1, 2).oneOf()
    nondet lay = Set(0, 1, 2).oneOf()
    nondet ida = Set(0, 1, MAXID).oneOf()
    nondet idb = Set(0, 2, MAXID).oneOf()
    nondet tg = Set(-1, 0, 1, MAXID).oneOf()
    nondet pxx = Set(100, 500, 700, 1300).oneOf()
    any {
      doDown({ ...NI, btn: btn, mods: mods, over: fa, chrome: fb, other: fc, x: x, y: y }),
      doMove({ ...NI, nobtn: fc, x: x, y: y, t: t, cam: cam, scale: sc, mx: mx }),
      doUp({ ...NI, btn: btn, replaying: fc, x: x, y: y, t: t, cam: cam, scale: sc, mx: mx, rel: rel,
             upout: fa, clickok: fb }),
      doCancel("cancel", NI),
      doCancel("deactivate", NI),
      doTick({ ...NI, dt: dt }),
      doWheel(NI),
      doCapture({ ...NI, cam: cam, ox: ox, epoch: ep, tgt: tg, anim: fa }),
      doObserve({ ...NI, ox: ox, epoch: ep, trans: fa, spring: fb, gl: fc }),
      doClick({ ...NI, cam: cam, ox: ox, epoch: ep, trans: fa, lay: lay, ida: ida, idb: idb, px: pxx, rx: pxx + 100 }),
    }
  }

  // ----- safe invariant (independent restatements over one state) -----

  val phaseOk: bool = and {
    st.phase >= 0,
    st.phase <= 3,
    st.trig >= -1,
    st.trig <= 2,
    (st.trig >= 0) == (st.phase == 1 or st.phase == 2),
    st.glide.has == (st.phase == 3),
    st.owned >= -1,
    st.owned <= 2,
  }

  val boundsOk: bool = and {
    length(st.hist) <= 16,
    st.hist.foldl(true, (ok, e) => ok and e.c >= 0 and e.c <= st.mx),
    st.phase != 2 or (st.cam >= 0 and st.cam <= st.mx),
    not(st.glide.has) or and {
      st.glide.pos >= 0,
      st.glide.pos <= st.mx,
      st.glide.vel != 0,
      absI(st.glide.vel) <= 8000,
    },
    st.scale >= 1,
    st.mx >= 0,
  }

  val outOk: bool = and {
    res.k >= 0,
    res.k <= 8,
    (res.k == 2 or res.k == 6 or res.k == 7) or res.v == 0,
    res.k != 7 or (st.phase == 0 and not(st.glide.has)),
    res.k != 2 or (res.v >= 0 and res.v <= st.mx),
    res.k != 6 or (st.phase == 0 and inp.rel == 1 and res.v >= 0 and res.v <= st.mx),
    res.k != 5 or and {
      op == "up",
      st.phase == 3,
      st.glide.pos == st.cam,
      inp.rel == 0,
      pre.phase == 1 or pre.phase == 2,
      absI(st.glide.vel) >= 50,
    },
  }

  val claimOk: bool =
    res.k != 1 or and {
      op == "down",
      pre.phase == 0 or (pre.phase == 3 and inp.over),
      obs.gate,
      st.phase == 1,
      st.owned == inp.btn,
      st.trig == inp.btn,
      st.px == inp.x,
      st.hist == [],
    }

  val gateOk: bool =
    op != "down" or and {
      obs.matched == ((inp.btn == 1 and inp.mods == 0) or (inp.btn == 0 and inp.mods == 1)),
      obs.elig == (not(inp.other) and not(inp.chrome) and
        (pre.phase == 0 or (pre.phase == 3 and inp.over))),
      obs.gate == (inp.over and not(inp.chrome) and obs.elig and obs.matched),
      // A different down during Pending or Panning cancels anywhere and never
      // reclaims that event, even when no other button is held.
      not((pre.phase == 1 or pre.phase == 2) and inp.btn != pre.trig) or and {
        st.phase == 0,
        not(obs.elig),
        not(obs.gate),
        st.owned == (if (pre.owned == inp.btn) -1 else pre.owned),
        res == (if (pre.phase == 2) valOut(7, pre.cam) else okOut(8)),
      },
      // An off-strip down never touches a running glide.
      not(pre.phase == 3 and not(inp.over)) or (st.phase == 3 and st.glide == pre.glide),
      // An over-strip down always interrupts it.
      not(pre.phase == 3 and inp.over) or not(pre.glide.has and st.glide.has and st.phase == 3),
    }

  val clickOutOk: bool =
    (res.k != 3 and res.k != 4) or and {
      op == "up",
      pre.phase == 1,
      not(inp.upout),
      inp.btn == pre.trig,
      not(crossed(pre, inp.x, inp.y)),
      st.phase == 0,
      (res.k == 3) == inp.clickok,
    }

  val ownerOk: bool = and {
    // Ownership is consumed only by a matching non-replay physical up, once.
    not(obs.consumed) or and {
      op == "up",
      not(inp.replaying),
      pre.owned >= 0,
      pre.owned == inp.btn,
      st.owned == -1,
    },
    op != "up" or inp.replaying or obs.consumed or st.owned == pre.owned,
    op != "up" or not(inp.replaying) or (st == pre and not(obs.consumed)),
    // Cancellation and deactivation, ticks and wheel interruption never touch ownership.
    (op != "cancel" and op != "deactivate" and op != "tick" and op != "wheel") or st.owned == pre.owned,
    op != "move" or not(inp.nobtn) or st.owned == -1,
    op != "move" or inp.nobtn or st.owned == pre.owned,
    // A claim records the claiming button.
    res.k != 1 or st.owned == inp.btn,
  }

  val glideOk: bool = and {
    // Only a live glide ticks; otherwise the tick is None and nothing changes.
    op != "tick" or pre.glide.has or (res.k == 8 and st == pre),
    op != "tick" or not(pre.glide.has) or (res.k == 2 and st == pre) or (res.k == 7 and not(st.glide.has) and st.phase == 0),
    // Zero dt makes no progress; a capped dt settles exactly at a bound.
    op != "tick" or inp.dt != 0 or not(pre.glide.has) or (res.k == 2 and res.v == pre.glide.pos),
    op != "tick" or inp.dt == 0 or not(pre.glide.has) or res.v == (if (pre.glide.vel > 0) pre.mx else 0),
    // A wheel interruption takes the glide exactly once and never settles.
    op != "wheel" or and {
      obs.whas == pre.glide.has,
      res.k == 8,
      not(obs.whas) or (obs.wval == pre.glide.pos and st.phase == 0 and not(st.glide.has)),
      obs.whas or st == pre,
    },
  }

  val placeOk: bool = and {
    (op == "capture" or op == "observe") or pl == plpre,
    op != "capture" or and {
      not(pl.moved),
      pl.cam == inp.cam,
      pl.ox == inp.ox,
      pl.epoch == inp.epoch,
      pl.tgt == inp.tgt,
      pl.anim == inp.anim,
    },
    // Movement is sticky: nothing but a fresh capture clears it.
    op == "capture" or not(plpre.moved) or pl.moved,
    op != "observe" or (pl.moved == (plpre.moved or inp.trans or inp.spring or inp.gl or inp.epoch != plpre.epoch or inp.ox != plpre.ox)),
    // A valid replay implies both hits resolve to the same present ID.
    op != "click" or not(clk.valid) or and {
      clk.h1 == clk.h2,
      clk.h1 >= 0,
      clk.h1 == pl.tgt,
      not(pl.anim),
      not(pl.moved),
      inp.epoch == pl.epoch,
      inp.cam == pl.cam,
      inp.ox == pl.ox,
    },
    op != "click" or clk.valid or pl.tgt < 0 or pl.anim or pl.moved or inp.epoch != pl.epoch or inp.cam != pl.cam or inp.ox != pl.ox or clk.h1 != pl.tgt or clk.h2 != pl.tgt,
  }

  // Every retained sample was within 102 ticks of its successor when that one arrived.
  val histOk: bool =
    if (length(st.hist) < 2) true
    else range(1, length(st.hist)).foldl(true, (ok, i) => ok and (st.hist.nth(i).t - st.hist.nth(i - 1).t <= 102))

  val safe: bool = and {
    phaseOk,
    boundsOk,
    outOk,
    claimOk,
    gateOk,
    clickOutOk,
    ownerOk,
    glideOk,
    placeOk,
    histOk,
  }

  // ----- named runs -----

  pure def dnI(btn: int, mods: int, over: bool, chrome: bool, other: bool, x: int, y: int): In =
    { ...NI, btn: btn, mods: mods, over: over, chrome: chrome, other: other, x: x, y: y }
  pure def mvI(x: int, y: int, t: int, cam: int, sc: int, mx: int): In =
    { ...NI, x: x, y: y, t: t, cam: cam, scale: sc, mx: mx }
  pure def upI(btn: int, x: int, y: int, t: int, cam: int, mx: int, rel: int, upout: bool, clickok: bool): In =
    { ...NI, btn: btn, x: x, y: y, t: t, cam: cam, scale: 1, mx: mx, rel: rel, upout: upout, clickok: clickok }
  pure def pasI(c: int, o: int, e: int, tg: int, an: bool): In =
    { ...NI, cam: c, ox: o, epoch: e, tgt: tg, anim: an }
  pure def clkI(c: int, o: int, e: int, lay: int, a: int, b: int, p: int, r: int, trans: bool): In =
    { ...NI, cam: c, ox: o, epoch: e, lay: lay, ida: a, idb: b, px: p, rx: r, trans: trans }

  // Ownership survives phase changes; only a matching physical up consumes it once.
  run ownershipTest = init
    .then(doDown(dnI(1, 0, true, false, false, 0, 0)))
    .expect(res == okOut(1) and st.phase == 1 and st.owned == 1 and obs.gate and safe)
    .then(doMove(mvI(-10, 0, 0, 200, 1, 1200)))
    .expect(res == valOut(2, 210) and st.phase == 2 and safe)
    .then(doDown(dnI(0, 0, true, false, false, 5, 5)))
    .expect(res == valOut(7, 210) and st.phase == 0 and st.owned == 1 and not(obs.gate) and safe)
    .then(doUp(upI(0, 5, 5, 0, 200, 1200, 0, false, true)))
    .expect(res == okOut(8) and not(obs.consumed) and st.owned == 1 and safe)
    .then(doUp(upI(1, 5, 5, 0, 200, 1200, 0, false, true)))
    .expect(obs.consumed and st.owned == -1 and safe)
    .then(doUp(upI(1, 5, 5, 0, 200, 1200, 0, false, true)))
    .expect(not(obs.consumed) and st.owned == -1 and safe)
    .then(doDown(dnI(1, 0, true, false, false, 0, 0)))
    .then(doUp({ ...upI(1, 0, 0, 0, 200, 1200, 0, false, true), replaying: true }))
    .expect(not(obs.consumed) and st.owned == 1 and st.phase == 1 and res == okOut(0) and safe)
    .then(doMove({ ...mvI(0, 0, 0, 0, 1, 0), nobtn: true }))
    .expect(st.owned == -1 and st.phase == 0 and res == okOut(8) and safe)

  // Gates: busy, chrome, other buttons, wrong modifiers, Alt+Left, a different button.
  run eligibilityTest = init
    .then(doDown(dnI(1, 0, true, false, true, 0, 0)))
    .expect(st.phase == 0 and obs.matched and not(obs.elig) and not(obs.gate) and res == okOut(0) and safe)
    .then(doDown(dnI(1, 0, true, true, false, 0, 0)))
    .expect(st.phase == 0 and not(obs.elig) and not(obs.gate) and safe)
    .then(doDown(dnI(1, 0, false, false, false, 0, 0)))
    .expect(st.phase == 0 and obs.elig and not(obs.gate) and safe)
    .then(doDown(dnI(0, 0, true, false, false, 0, 0)))
    .expect(st.phase == 0 and not(obs.matched) and not(obs.gate) and safe)
    .then(doDown(dnI(1, 2, true, false, false, 0, 0)))
    .expect(st.phase == 0 and not(obs.matched) and safe)
    .then(doDown(dnI(2, 0, true, false, false, 0, 0)))
    .expect(st.phase == 0 and not(obs.matched) and safe)
    .then(doDown(dnI(0, 1, true, false, false, 7, 9)))
    .expect(res == okOut(1) and st.phase == 1 and st.trig == 0 and st.px == 7 and st.py == 9 and safe)
    // A busy begin passes: the same trigger is observed without effect, but a
    // repeated down of the same button clears its stale up ownership.
    .then(doDown(dnI(0, 1, true, false, false, 1, 1)))
    .expect(res == okOut(0) and st.phase == 1 and st.px == 7 and st.owned == -1 and not(obs.elig) and safe)
    .then(doCancel("cancel", NI))
    .expect(st.phase == 0 and st.trig == -1 and safe)

  // Both points hit the press pane; a transition boundary or any change fails.
  run replayClipTest = init
    .then(doCapture(pasI(104, 0, 1, 1, false)))
    .then(doClick(clkI(104, 0, 1, 0, 1, 2, 500, 500, false)))
    .expect(clk.valid and clk.h1 == 1 and clk.h2 == 1 and safe)
    .then(doClick(clkI(104, 0, 1, 1, 1, 2, 500, 500, false)))
    .expect(not(clk.valid) and clk.h1 == 2 and safe)
    .then(doClick(clkI(104, 0, 1, 0, 1, 2, 500, 700, false)))
    .expect(not(clk.valid) and clk.h2 == 2 and safe)
    .then(doClick(clkI(104, 0, 1, 2, 1, 2, 500, 500, false)))
    .expect(not(clk.valid) and clk.h1 == -1 and safe)
    .then(doClick(clkI(105, 0, 1, 0, 1, 2, 500, 500, false)))
    .expect(not(clk.valid) and safe)
    .then(doClick(clkI(104, 20, 1, 0, 1, 2, 500, 500, false)))
    .expect(not(clk.valid) and safe)
    .then(doClick(clkI(104, 0, 2, 0, 1, 2, 500, 500, false)))
    .expect(not(clk.valid) and safe)
    .then(doCapture(pasI(104, 0, 1, 0, false)))
    .then(doClick(clkI(104, 0, 1, 0, 0, 2, 500, 500, false)))
    .expect(clk.valid and clk.h1 == 0 and safe)
    .then(doCapture(pasI(104, 0, 1, MAXID, false)))
    .then(doClick(clkI(104, 0, 1, 0, MAXID, 2, 500, 500, false)))
    .expect(clk.valid and clk.h1 == MAXID and safe)
    .then(doCapture(pasI(104, 0, 1, -1, false)))
    .then(doClick(clkI(104, 0, 1, 0, 1, 2, 500, 500, false)))
    .expect(not(clk.valid) and safe)
    .then(doCapture(pasI(104, 0, 1, 1, true)))
    .then(doClick(clkI(104, 0, 1, 0, 1, 2, 500, 500, false)))
    .expect(not(clk.valid) and safe)

  // Movement is sticky: moving away and back never clears it.
  run stickyTest = init
    .then(doCapture(pasI(104, 0, 1, 1, false)))
    .then(doObserve({ ...NI, epoch: 1, ox: 0 }))
    .expect(not(pl.moved) and safe)
    .then(doObserve({ ...NI, epoch: 1, ox: 20 }))
    .expect(pl.moved and safe)
    .then(doObserve({ ...NI, epoch: 1, ox: 0 }))
    .expect(pl.moved and safe)
    .then(doClick(clkI(104, 0, 1, 0, 1, 2, 500, 500, false)))
    .expect(not(clk.valid) and safe)
    .then(doCapture(pasI(104, 0, 1, 1, false)))
    .expect(not(pl.moved))
    .then(doObserve({ ...NI, epoch: 1, ox: 0, spring: true }))
    .expect(pl.moved and safe)
    .then(doCapture(pasI(104, 0, 1, 1, false)))
    .then(doObserve({ ...NI, epoch: 2, ox: 0 }))
    .expect(pl.moved and safe)
    .then(doCapture(pasI(104, 0, 1, 1, false)))
    .then(doObserve({ ...NI, epoch: 1, ox: 0, gl: true }))
    .expect(pl.moved and safe)
    .then(doCapture(pasI(104, 0, 1, 1, false)))
    .then(doObserve({ ...NI, epoch: 1, ox: 0, trans: true }))
    .expect(pl.moved and safe)

  // Threshold 4: at-least crossing, vertical displacement, release without a move.
  run thresholdTest = init
    .then(doDown(dnI(1, 0, true, false, false, 0, 0)))
    .then(doMove(mvI(3, 0, 0, 200, 1, 1200)))
    .expect(res == okOut(8) and st.phase == 1 and safe)
    .then(doUp(upI(1, 3, 0, 100, 200, 1200, 0, false, true)))
    .expect(res == okOut(3) and st.phase == 0 and safe)
    .then(doDown(dnI(1, 0, true, false, false, 0, 0)))
    .then(doUp(upI(1, 3, 0, 100, 200, 1200, 0, false, false)))
    .expect(res == okOut(4) and st.phase == 0 and safe)
    .then(doDown(dnI(1, 0, true, false, false, 0, 0)))
    .then(doMove(mvI(-4, 0, 0, 200, 1, 1200)))
    .expect(res == valOut(2, 204) and st.phase == 2 and safe)
    .then(doUp(upI(1, -4, 0, 0, 200, 1200, 0, false, true)))
    .expect(res == valOut(7, 204) and st.phase == 0 and safe)
    .then(doDown(dnI(1, 0, true, false, false, 0, 0)))
    .then(doMove(mvI(0, 4, 0, 200, 1, 1200)))
    .expect(res == valOut(2, 200) and st.phase == 2 and safe)
    .then(doCancel("cancel", NI))
    .then(doDown(dnI(1, 0, true, false, false, 0, 0)))
    .then(doUp(upI(1, 4, 0, 100, 200, 1200, 0, false, true)))
    .expect(res == valOut(7, 196) and safe)
    .then(doDown(dnI(1, 0, true, false, false, 0, 0)))
    .then(doUp(upI(1, 6, 0, 100, 200, 1200, 1, false, true)))
    .expect(res == valOut(6, 194) and safe)
    // Crossing then returning to the press never replays.
    .then(doDown(dnI(1, 0, true, false, false, 0, 0)))
    .then(doMove(mvI(-10, 0, 0, 50, 1, 1200)))
    .then(doMove(mvI(0, 0, 8, 50, 1, 1200)))
    .then(doUp(upI(1, 0, 0, 300, 50, 1200, 0, false, true)))
    .expect(res == valOut(7, 50) and safe)

  // Cancellation and deactivation settle without projecting and leave the up claimable.
  run cancelTest = init
    .then(doDown(dnI(1, 0, true, false, false, 0, 0)))
    .then(doCancel("deactivate", NI))
    .expect(res == okOut(8) and st.phase == 0 and st.owned == 1 and safe)
    .then(doUp(upI(1, 0, 0, 0, 200, 1200, 0, false, true)))
    .expect(res == okOut(8) and obs.consumed and st.owned == -1 and safe)
    .then(doDown(dnI(1, 0, true, false, false, 0, 0)))
    .then(doMove(mvI(-50, 0, 0, 200, 1, 1200)))
    .then(doCancel("deactivate", NI))
    .expect(res == valOut(7, 250) and st.phase == 0 and st.hist == [] and safe)
    .then(doCancel("cancel", NI))
    .expect(res == okOut(8) and safe)
    .then(doDown(dnI(1, 0, true, false, false, 0, 0)))
    .then(doMove(mvI(-50, 0, 0, 200, 1, 1200)))
    .then(doUp(upI(1, -60, 0, 0, 200, 1200, 1, true, true)))
    .expect(res == valOut(7, 250) and st.phase == 0 and safe)
    .then(doDown(dnI(1, 0, true, false, false, 0, 0)))
    .then(doMove(mvI(-50, 0, 0, 200, 1, 1200)))
    .then(doDown(dnI(0, 0, false, false, false, 9, 9)))
    .expect(res == valOut(7, 250) and st.phase == 0 and not(obs.gate) and safe)
    // Alt+Left over the strip with no other button held cancels a Panning
    // Right drag without reclaiming that event.
    .then(doDown(dnI(1, 0, true, false, false, 0, 0)))
    .then(doMove(mvI(-50, 0, 0, 200, 1, 1200)))
    .then(doDown(dnI(0, 1, true, false, false, 9, 9)))
    .expect(res == valOut(7, 250) and st.phase == 0 and not(obs.elig) and not(obs.gate) and obs.matched and st.owned == 1 and safe)
    .then(doDown(dnI(1, 0, true, false, false, 0, 0)))
    .then(doDown(dnI(0, 1, true, false, false, 9, 9)))
    .expect(res == okOut(8) and st.phase == 0 and not(obs.elig) and not(obs.gate) and st.owned == 1 and safe)
    .then(doDown(dnI(1, 0, true, false, false, 0, 0)))
    .then(doUp(upI(0, 0, 0, 0, 200, 1200, 0, true, true)))
    .expect(res == okOut(0) and st.phase == 1 and safe)

  // Scale, clamping and immediate reversal.
  run scaleTest = init
    .then(doDown(dnI(1, 0, true, false, false, 0, 0)))
    .then(doMove(mvI(-45, 0, 0, 100, 2, 500)))
    .expect(res == valOut(2, 190) and safe)
    .then(doMove(mvI(-90, 0, 8, 100, 2, 500)))
    .expect(res == valOut(2, 280) and safe)
    .then(doCancel("cancel", NI))
    .then(doDown(dnI(1, 0, true, false, false, 0, 0)))
    .then(doMove(mvI(-600, 0, 0, 500, 1, 500)))
    .expect(res == valOut(2, 500) and safe)
    .then(doMove(mvI(-599, 0, 8, 500, 1, 500)))
    .expect(res == valOut(2, 499) and safe)
    .then(doMove(mvI(-1000, 0, 16, 500, 1, 500)))
    .expect(res == valOut(2, 500) and safe)
    .then(doMove(mvI(-1001, 0, 24, 500, 1, 500)))
    .expect(res == valOut(2, 500) and safe)
    .then(doMove(mvI(-1000, 0, 32, 500, 1, 500)))
    .expect(res == valOut(2, 499) and safe)
    .then(doCancel("cancel", NI))
    .then(doDown(dnI(1, 0, true, false, false, 0, 0)))
    .then(doMove(mvI(600, 0, 0, 500, 1, 500)))
    .expect(res == valOut(2, 0) and safe)
    .then(doMove(mvI(601, 0, 8, 500, 1, 500)))
    .expect(res == valOut(2, 0) and safe)
    .then(doMove(mvI(600, 0, 16, 500, 1, 500)))
    .expect(res == valOut(2, 1) and safe)
    .then(doCancel("cancel", NI))
    // Later axis changes are ignored once latched; a negative maximum is floored.
    .then(doDown(dnI(1, 0, true, false, false, 0, 0)))
    .then(doMove(mvI(-2, 0, 0, 0, 1, 0)))
    .expect(res == okOut(8) and safe)
    .then(doMove(mvI(-10, 0, 8, 300, 1, 1200)))
    .expect(res == valOut(2, 310) and safe)
    .then(doMove(mvI(-20, 0, 16, 9, 2, 5)))
    .expect(res == valOut(2, 320) and safe)

  // Velocity: pause edge, speed floor and cap, histories at the window edge.
  run velocityTest = init
    .then(doDown(dnI(1, 0, true, false, false, 0, 0)))
    .then(doMove(mvI(-10, 0, 0, 190, 1, 1200)))
    .then(doMove(mvI(-30, 0, 16, 190, 1, 1200)))
    .expect(res == valOut(2, 220) and length(st.hist) == 2 and safe)
    // Release 51 ticks after the last sample keeps the speed ...
    .then(doUp(upI(1, -35, 0, 67, 190, 1200, 0, false, true)))
    .expect(res == okOut(5) and st.glide == { has: true, pos: 225, vel: 1280 } and st.phase == 3 and safe)
    .then(doCancel("cancel", NI))
    .then(doDown(dnI(1, 0, true, false, false, 0, 0)))
    .then(doMove(mvI(-10, 0, 0, 190, 1, 1200)))
    .then(doMove(mvI(-30, 0, 16, 190, 1, 1200)))
    // ... 52 ticks is a stale pause: the speed is zero and the drag settles.
    .then(doUp(upI(1, -35, 0, 68, 190, 1200, 0, false, true)))
    .expect(res == valOut(7, 225) and st.phase == 0 and safe)
    // Below 50 units/s is zero: 3 units over 64 ticks is 48; 4 units is 64.
    .then(doDown(dnI(1, 0, true, false, false, 0, 0)))
    .then(doMove(mvI(-10, 0, 0, 190, 1, 1200)))
    .then(doMove(mvI(-13, 0, 64, 190, 1, 1200)))
    .then(doUp(upI(1, -13, 0, 64, 190, 1200, 0, false, true)))
    .expect(res == valOut(7, 203) and safe)
    .then(doDown(dnI(1, 0, true, false, false, 0, 0)))
    .then(doMove(mvI(-10, 0, 0, 190, 1, 1200)))
    .then(doMove(mvI(-14, 0, 64, 190, 1, 1200)))
    .then(doUp(upI(1, -14, 0, 64, 190, 1200, 0, false, true)))
    .expect(res == okOut(5) and st.glide.vel == 64 and safe)
    .then(doCancel("cancel", NI))
    // Cap: 1000 units in 8 ticks is clamped to 8000.
    .then(doDown(dnI(1, 0, true, false, false, 0, 0)))
    .then(doMove(mvI(0, 4, 0, 0, 1, 1200)))
    .then(doMove(mvI(-1000, 4, 8, 0, 1, 1200)))
    .then(doUp(upI(1, -1000, 4, 8, 0, 1200, 0, false, true)))
    .expect(res == okOut(5) and st.glide.vel == 8000 and safe)
    .then(doCancel("cancel", NI))
    // A sample exactly 102 ticks old is retained; 103 expires.
    .then(doDown(dnI(1, 0, true, false, false, 0, 0)))
    .then(doMove(mvI(-10, 0, 0, 0, 1, 1200)))
    .then(doMove(mvI(-20, 0, 102, 0, 1, 1200)))
    .expect(length(st.hist) == 2 and safe)
    .then(doMove(mvI(-30, 0, 204, 0, 1, 1200)))
    .expect(length(st.hist) == 2 and safe)
    .then(doMove(mvI(-40, 0, 307, 0, 1, 1200)))
    .expect(length(st.hist) == 1 and safe)

  // Snap always commits the clamped projected rest in Idle.
  run snapTest = init
    .then(doDown(dnI(1, 0, true, false, false, 0, 0)))
    .then(doMove(mvI(-10, 0, 0, 190, 1, 1200)))
    .then(doMove(mvI(-30, 0, 16, 190, 1, 1200)))
    .then(doUp(upI(1, -35, 0, 18, 190, 1200, 1, false, true)))
    .expect(res == valOut(6, 545) and st.phase == 0 and not(st.glide.has) and st.trig == -1 and safe)
    .then(doDown(dnI(1, 0, true, false, false, 0, 0)))
    .then(doMove(mvI(-10, 0, 0, 190, 1, 400)))
    .then(doMove(mvI(-30, 0, 16, 190, 1, 400)))
    .then(doUp(upI(1, -35, 0, 18, 190, 400, 1, false, true)))
    .expect(res == valOut(6, 400) and safe)
    .then(doDown(dnI(1, 0, true, false, false, 0, 0)))
    .then(doMove(mvI(10, 0, 0, 400, 1, 1200)))
    .then(doMove(mvI(30, 0, 16, 400, 1, 1200)))
    .then(doUp(upI(1, 35, 0, 18, 400, 1200, 1, false, true)))
    .expect(res == valOut(6, 45) and safe)
    .then(doDown(dnI(1, 0, true, false, false, 0, 0)))
    .then(doMove(mvI(10, 0, 0, 350, 1, 1200)))
    .then(doMove(mvI(30, 0, 16, 350, 1, 1200)))
    .then(doUp(upI(1, 35, 0, 18, 350, 1200, 1, false, true)))
    .expect(res == valOut(6, 0) and safe)

  // A wheel interruption takes a live glide once and returns its position.
  run wheelTest = init
    .then(doWheel(NI))
    .expect(not(obs.whas) and res == okOut(8) and st == pre and safe)
    .then(doDown(dnI(1, 0, true, false, false, 0, 0)))
    .then(doMove(mvI(-10, 0, 0, 190, 1, 1200)))
    .then(doMove(mvI(-30, 0, 16, 190, 1, 1200)))
    .then(doUp(upI(1, -35, 0, 17, 190, 1200, 0, false, true)))
    .expect(res == okOut(5) and st.phase == 3 and safe)
    .then(doWheel(NI))
    .expect(obs.whas and obs.wval == 225 and st.phase == 0 and not(st.glide.has) and res == okOut(8) and safe)
    .then(doWheel(NI))
    .expect(not(obs.whas) and st == pre and safe)
    .then(doTick({ ...NI, dt: 0 }))
    .expect(res == okOut(8) and safe)
    // An over-strip down interrupts a glide even on chrome; an off-strip one does not.
    .then(doDown(dnI(1, 0, true, false, false, 0, 0)))
    .then(doMove(mvI(-10, 0, 0, 190, 1, 1200)))
    .then(doMove(mvI(-30, 0, 16, 190, 1, 1200)))
    .then(doUp(upI(1, -35, 0, 17, 190, 1200, 0, false, true)))
    .then(doDown(dnI(0, 0, false, false, false, 0, 0)))
    .expect(st.phase == 3 and res == okOut(0) and safe)
    .then(doDown(dnI(0, 0, true, true, false, 0, 0)))
    .expect(st.phase == 0 and res == valOut(7, 225) and not(st.glide.has) and safe)

  // Glide ticks: zero dt makes no progress, a capped step settles exactly at a bound.
  run glideTest = init
    .then(doDown(dnI(1, 0, true, false, false, 0, 0)))
    .then(doMove(mvI(-10, 0, 0, 190, 1, 230)))
    .then(doMove(mvI(-30, 0, 16, 190, 1, 230)))
    .then(doUp(upI(1, -35, 0, 17, 190, 230, 0, false, true)))
    .expect(res == okOut(5) and st.glide == { has: true, pos: 225, vel: 1280 } and safe)
    .then(doTick({ ...NI, dt: 0 }))
    .expect(res == valOut(2, 225) and st.phase == 3 and st.glide.pos == 225 and safe)
    .then(doTick({ ...NI, dt: 40 }))
    .expect(res == valOut(7, 230) and st.phase == 0 and not(st.glide.has) and safe)
    .then(doTick({ ...NI, dt: 40 }))
    .expect(res == okOut(8) and safe)
    // Mirror: negative motion toward the lower bound.
    .then(doDown(dnI(1, 0, true, false, false, 0, 0)))
    .then(doMove(mvI(10, 0, 0, 30, 1, 230)))
    .then(doMove(mvI(30, 0, 16, 30, 1, 230)))
    .then(doUp(upI(1, 35, 0, 17, 30, 230, 0, false, true)))
    .expect(res == okOut(5) and st.glide.vel == -1280 and safe)
    .then(doTick({ ...NI, dt: 40 }))
    .expect(res == valOut(7, 0) and st.phase == 0 and safe)
}
