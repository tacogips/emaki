// Bounded, implementation-independent model of the interactive transitions of
// odin/pdf_reader (reader.odin, registry.odin, frame.odin ticket lifecycle).
//
// One reader over a document of N = 3 pages (600x800, 800x400, 600x600) shares a registry and a
// cache with the host. Slot heights at zoom z (percent) are 8z+16, 3z+16 and 6z+16, so the slot
// starts are 0, 8z+16, 11z+32 and 17z+48 (1748 at z = 100). Every quantity is a small integer
// that production f32 represents exactly: zoom is restricted to multiples of 25 that are powers
// of two apart, wheel steps are multiples of 40, and a zoom change is only enabled when the
// scaled offset is an integer.
//
// Layout: 0 Continuous, 1 Single. Tool: 0 Browse, 1 Text_Drag, 2 Lasso.
// Ticket state: 0 Prepared, 1 Submitted (GPU pending), 2 Submitted and GPU terminal.
// Bounds k: 0 absent, 1 zero height, 2 height 10000, 3 height 1000, 4 height 200 (width 1000).
//
// Output out: take_dirty the flag; mouse_up 1 for one SelectionExtracted event, 2 for a consumed
// degenerate polygon without an event, 0 when no drag was active; wheel 0 not consumed, 1
// consumed, 2 consumed with PageChanged; key 1 when it navigated; go_to 1 when accepted;
// unsubscribe 1 when it removed a live subscription; retire the number retired; else 0.
//
// A "warm" frame has every demanded page resident in the cache, so the leases a prepared ticket
// holds are fully determined by the reader state: the candidate pages whose rectangle meets the
// reader rectangle. A page rectangle is the slot without its 16 point gap, so a candidate whose
// gap alone is onscreen holds no lease.
//
// Each post-state records the operation ("init" first) with ALL of its inputs, the whole state
// and the operation's output, so every invariant is checkable on one state. The Odin replay
// feeds only the decoded inputs to the real reader, registry and tickets and compares every
// observable. Mouse move k picks one of four fixed non-degenerate positions; a "mouse_same"
// move goes back to the press position (a degenerate polygon).
//
// Drag scope. Pointer capture maps every move against the anchor page rectangle, which is exact
// integer geometry only at the baseline (zoom 100, scroll at the start of the current page, a
// bounds height above 100). A drag therefore starts only there, and while one is active the
// geometry mutators (go_to, key, zoom, wheel, bounds, and a range change that moves the current
// page) are disabled. A range change that excludes the anchor, a tool change and hiding cancel
// the drag as in production.
//
// Scope: transitions and counter conservation of the interactive reader. The model says
// nothing about pixels, f32 rounding beyond the exact cases above, threads, allocation,
// Page_Source behavior or Metal; those are Odin tests (geometry_test.odin, metal_overlay_test.odin)
// and proofs/Reader.lean for the range and geometry facts.
module reader {
  type Tk = { leases: int, st: int }
  type S = {
    released: bool, subscribed: bool, consumer: bool,
    layout: int, tool: int, lo: int, hi: int, cur: int, vis: bool,
    drag: bool, dpage: int, moved: int, same: int, dirty: bool, notif: int, stale: int, warm: bool,
    z: int, sc: int, hb: bool, bh: int, dl: int, dh: int, frz: int, ufrz: bool,
    tks: List[Tk],
    crel: int, tprep: int, tsub: int, tret: int, tabt: int
  }

  pure val N: int = 3
  pure val MAXTK: int = 3
  pure val MAXMOVE: int = 4

  // Zoom 100, scroll 0, bounds height 10000, no demand published. A fresh reader is dirty.
  // dl/dh is the half-open page window of the last published cache demand (two keys per page).
  // frz/ufrz is a ghost: the notification count frozen when the subscription ended.
  pure val INIT: S = {
    released: false, subscribed: true, consumer: true,
    layout: 0, tool: 0, lo: 0, hi: N, cur: 0, vis: true,
    drag: false, dpage: 0, moved: 0, same: 0, dirty: true, notif: 0, stale: 0, warm: false,
    z: 100, sc: 0, hb: true, bh: 10000, dl: 0, dh: 0, frz: 0, ufrz: false,
    tks: [],
    crel: 0, tprep: 0, tsub: 0, tret: 0, tabt: 0
  }

  var op: str
  var in_a: int
  var in_b: int
  var out: int
  var s: S

  pure def min2(a: int, b: int): int = if (a < b) a else b
  pure def max2(a: int, b: int): int = if (a > b) a else b

  // ---- Pure geometry (exact integer mirror of geometry.odin) --------------------------------

  // normalize_range(start, end, N)
  pure def nhi(e: int): int = min2(e, N)
  pure def nlo(b: int, e: int): int = min2(b, nhi(e))

  // Slot start including S(N).
  pure def slot(z: int, i: int): int =
    if (i <= 0) 0
    else if (i == 1) 8 * z + 16
    else if (i == 2) 11 * z + 32
    else 17 * z + 48

  // heightmap line_at_height: the last line at or before y, the last page past the end.
  pure def line_at(z: int, y: int): int =
    if (y < 0) 0
    else if (y >= slot(z, N)) N - 1
    else if (y >= slot(z, 2)) 2
    else if (y >= slot(z, 1)) 1
    else 0

  // visible_pages for a positive height h: [f, e).
  pure def vis_win(z: int, y0: int, h: int): { f: int, e: int } = {
    val y = max2(y0, 0)
    val tot = slot(z, N)
    val t = min2(y + h, tot)
    val f = line_at(z, y)
    val j = line_at(z, t)
    val e0 = if (t >= tot) N else if (slot(z, j) >= t) j else j + 1
    { f: f, e: min2(max2(e0, f), N) }
  }

  pure def clampz(p: int): int = min2(max2(p, 25), 400)

  pure def in_rng(p: int, x: S): bool = x.lo <= p and p < x.hi

  // Viewport height seen by scrolling: zero before layout.
  pure def vh(x: S): int = if (x.hb) x.bh else 0

  // Candidate pages [a, b): hidden, absent or zero-area views have none; Single only the valid
  // current page, Continuous the visible window intersected with the range.
  pure def cands(x: S): { a: int, b: int } =
    if (x.released or not(x.vis) or not(x.hb) or x.bh <= 0) { a: 0, b: 0 }
    else if (x.layout == 1) (if (in_rng(x.cur, x)) { a: x.cur, b: x.cur + 1 } else { a: 0, b: 0 })
    else {
      val w = vis_win(x.z, x.sc, x.bh)
      { a: max2(w.f, x.lo), b: min2(w.e, x.hi) }
    }

  // A candidate holds a lease when its page rectangle (slot without the gap) meets the reader
  // rectangle vertically (the horizontal extent always does).
  pure def lease_ok(x: S, p: int): bool =
    slot(x.z, p) - x.sc < x.bh and slot(x.z, p + 1) - 16 - x.sc > 0

  pure def nl(x: S): int = {
    val c = cands(x)
    Set(0, 1, 2).filter(p => c.a <= p and p < c.b and lease_ok(x, p)).size()
  }

  // The cache demand of a preparation: the candidates plus their immediate neighbors (the keep
  // window of pdf_viewport), clipped to the range. Empty without candidates.
  pure def pub_dem(x: S): { dl: int, dh: int } = {
    val c = cands(x)
    if (c.b <= c.a) { dl: 0, dh: 0 }
    else {
      val fw = if (c.a > 0) c.a - 1 else 0
      val lw = if (c.b - 1 >= N - 1) N - 1 else c.b
      val f2 = max2(fw, x.lo)
      val l2 = min2(lw, x.hi - 1)
      if (f2 > l2) { dl: 0, dh: 0 } else { dl: f2, dh: l2 + 1 }
    }
  }

  // scroll_range: [cur, cur + 1) in Single, the range otherwise; empty ranges cannot scroll.
  pure def scroll_rng(x: S): { st: int, en: int, ok: bool } =
    if (x.layout == 1) (if (in_rng(x.cur, x)) { st: x.cur, en: x.cur + 1, ok: true } else { st: 0, en: 0, ok: false })
    else if (x.lo < x.hi) { st: x.lo, en: x.hi, ok: true }
    else { st: 0, en: 0, ok: false }

  pure def bnd_has(k: int): bool = k != 0
  pure def bnd_h(k: int): int = if (k == 2) 10000 else if (k == 3) 1000 else if (k == 4) 200 else 0

  pure def wpix(k: int): int = if (k == 0) -5000 else if (k == 1) -400 else if (k == 2) 400 else 5000
  pure def wlin(k: int): int = if (k == 0) -125 else if (k == 1) -10 else if (k == 2) 10 else 125

  pure def live_leases(x: S): int = x.tks.foldl(0, (a, t) => a + t.leases)
  pure def count_st(x: S, st: int): int = x.tks.select(t => t.st == st).length()

  // A drag may produce an event only when the polygon is valid: a TextDrag needs one proper
  // move, a Lasso two. Other ends are consumed degenerate polygons.
  pure def valid_up(x: S): bool = (x.tool == 1 and x.moved >= 1) or (x.tool == 2 and x.moved >= 2)

  // The baseline geometry in which a pointer press hits the current page at the fixed position.
  pure def base_geo(x: S): bool = x.z == 100 and x.sc == slot(100, x.cur)

  action record(o: str, a: int, b: int, ou: int, n: S): bool = all {
    op' = o, in_a' = a, in_b' = b, out' = ou, s' = n
  }

  action init: bool = all {
    op' = "init", in_a' = 0, in_b' = 0, out' = 0, s' = INIT
  }

  // ---- Parameterized transitions (used by the random actions and the fixed runs) -----------

  action set_layout_to(l: int): bool = all {
    not(s.released),
    record("set_layout", l, 0, 0, { ...s, layout: l, dirty: true, warm: false })
  }

  // Every tool assignment cancels the drag.
  action set_tool_to(t: int): bool = all {
    not(s.released),
    record("set_tool", t, 0, 0, { ...s, tool: t, drag: false, dpage: 0, moved: 0, same: 0, dirty: true })
  }

  action set_range_to(b: int, e: int): bool = {
    val lo = nlo(b, e)
    val hi = nhi(e)
    val keep = lo <= s.cur and s.cur < hi
    val cancel = s.drag and not(lo <= s.dpage and s.dpage < hi)
    all {
      not(s.released),
      not(s.drag) or cancel or keep,
      record("set_range", b, e, 0,
        { ...s, lo: lo, hi: hi,
          cur: if (keep) s.cur else lo,
          sc: if (keep) s.sc else slot(s.z, lo),
          warm: false, dirty: true,
          drag: if (cancel) false else s.drag,
          dpage: if (cancel) 0 else s.dpage,
          moved: if (cancel) 0 else s.moved,
          same: if (cancel) 0 else s.same })
    }
  }

  // Valid go-to sets the page and its line start; an invalid target is ignored.
  action go_to_to(p: int): bool = all {
    not(s.released),
    not(s.drag),
    if (in_rng(p, s))
      record("go_to", p, 0, 1, { ...s, cur: p, sc: slot(s.z, p), warm: false, dirty: true })
    else
      record("go_to", p, 0, 0, s)
  }

  action go_to_page(p: int): bool = all { in_rng(p, s), go_to_to(p) }

  // A focused Single reader handles pagedown/pageup (k = 1 / 0) inside [lo, hi).
  action key_to(k: int, focused: bool): bool = {
    val target = if (k == 1) s.cur + 1 else s.cur - 1
    val ok = focused and s.layout == 1 and in_rng(s.cur, s)
      and ((k == 1 and s.cur + 1 < s.hi) or (k == 0 and s.cur > 0))
      and target >= s.lo
    all {
      not(s.released),
      not(s.drag),
      if (ok)
        record("key", k, if (focused) 1 else 0, 1,
          { ...s, cur: target, sc: slot(s.z, target), warm: false, dirty: true })
      else
        record("key", k, if (focused) 1 else 0, 0, s)
    }
  }

  // Hiding cancels the drag and replaces the demand with the empty set; showing only marks
  // dirty (visibility alone starts no jobs and publishes no demand).
  action set_visible_to(v: bool): bool = all {
    not(s.released),
    record("set_visible", if (v) 1 else 0, 0, 0,
      if (v) { ...s, vis: true, dirty: true, warm: false }
      else { ...s, vis: false, dirty: true, warm: false,
             drag: false, dpage: 0, moved: 0, same: 0, dl: 0, dh: 0 })
  }

  // The host rectangle: absent, zero height, or one of three positive heights.
  action set_bounds_to(k: int): bool = all {
    not(s.released),
    not(s.drag),
    record("set_bounds", k, 0, 0, { ...s, hb: bnd_has(k), bh: bnd_h(k), warm: false, dirty: true })
  }

  // Zoom clamps to [25, 400]. The top slot keeps its scaled offset: new scroll is
  // S'(top) + off * nz / oz. Only enabled when that is an integer (exact in f32).
  action set_zoom_to(pct: int): bool = {
    val nz = clampz(pct)
    val top = line_at(s.z, s.sc)
    val off = s.sc - slot(s.z, top)
    all {
      not(s.released),
      not(s.drag),
      (off * nz) % s.z == 0,
      record("set_zoom", pct, 0, 0,
        { ...s, z: nz, sc: slot(nz, top) + (off * nz) / s.z, warm: false, dirty: true })
    }
  }

  // Wheel input: unit 0 pixels, 1 lines (40 points per line); a positive delta scrolls up.
  // Blocked input is not consumed. The top page is clamped into the scroll range, so the
  // current page never leaves it (a zero or absent viewport height included).
  action wheel_by(a: int, unit: int): bool = {
    val delta = if (unit == 1) a * 40 else a
    val rng = scroll_rng(s)
    val h = vh(s)
    val can = rng.ok and (if (delta > 0) s.sc > slot(s.z, rng.st) else s.sc + h < slot(s.z, rng.en))
    val low = slot(s.z, rng.st)
    val high = max2(slot(s.z, rng.en) - h, low)
    val tgt = s.sc - delta
    val ns = if (tgt < low) low else if (tgt > high) high else tgt
    val top = min2(line_at(s.z, ns), rng.en - 1)
    all {
      not(s.released),
      not(s.drag),
      if (can)
        record("wheel", a, unit, if (top != s.cur) 2 else 1,
          { ...s, sc: ns, cur: top, warm: false, dirty: true })
      else
        record("wheel", a, unit, 0, s)
    }
  }

  // ---- Random actions ---------------------------------------------------------------------

  action set_layout: bool = {
    nondet l = Set(0, 1).oneOf()
    set_layout_to(l)
  }

  action set_tool: bool = {
    nondet t = Set(0, 1, 2).oneOf()
    set_tool_to(t)
  }

  action set_range: bool = {
    nondet b = Set(0, 1, 2, 3, 5).oneOf()
    nondet e = Set(0, 1, 2, 3, 5).oneOf()
    set_range_to(b, e)
  }

  action go_to: bool = {
    nondet p = Set(0, 1, 2, 3).oneOf()
    go_to_to(p)
  }

  action key: bool = {
    nondet k = Set(0, 1).oneOf()
    nondet focused = Set(true, false).oneOf()
    key_to(k, focused)
  }

  action set_visible: bool = {
    nondet v = Set(true, false).oneOf()
    set_visible_to(v)
  }

  action set_bounds: bool = {
    nondet k = Set(0, 1, 2, 3, 4).oneOf()
    set_bounds_to(k)
  }

  action set_zoom: bool = {
    nondet pct = Set(10, 25, 50, 100, 200, 400, 999).oneOf()
    set_zoom_to(pct)
  }

  action wheel: bool = {
    nondet unit = Set(0, 1).oneOf()
    nondet k = Set(0, 1, 2, 3).oneOf()
    wheel_by(if (unit == 1) wlin(k) else wpix(k), unit)
  }

  // Down always requests focus. With a tool, a visible reader, a positive range and a hit on
  // the baseline current page (the press is inside the bounds) it starts a drag. Without a hit
  // (Browse, hidden, no or zero-height bounds, empty range) nothing changes.
  action mouse_down: bool = all {
    not(s.released),
    if (s.tool != 0 and s.vis and s.hb and s.bh > 100 and s.lo < s.hi)
      all {
        base_geo(s),
        record("mouse_down", 0, 0, 0,
          { ...s, drag: true, dpage: s.cur, moved: 0, same: 0, dirty: true })
      }
    else
      record("mouse_down", 0, 0, 0, s)
  }

  action mouse_move: bool = all {
    not(s.released),
    s.drag,
    s.moved < MAXMOVE,
    record("mouse_move", s.moved, 0, 0, { ...s, moved: s.moved + 1, dirty: true })
  }

  // A move back to the press position adds a sample but never a proper one.
  action mouse_move_same: bool = all {
    not(s.released),
    s.drag,
    s.moved == 0,
    s.same < 2,
    record("mouse_same", 0, 0, 0, { ...s, same: s.same + 1, dirty: true })
  }

  // Up and up-out are one transition. An active drag always ends and is consumed; one event
  // for a valid polygon, none for a degenerate one. Without a drag nothing is consumed.
  action mouse_up: bool = all {
    not(s.released),
    if (s.drag)
      record("mouse_up", 0, 0, if (valid_up(s)) 1 else 2,
        { ...s, drag: false, dpage: 0, moved: 0, same: 0, dirty: true })
    else
      record("mouse_up", 0, 0, 0, s)
  }

  // Delivery of a notification (also a delayed one to the original token).
  action deliver: bool = all {
    if (s.subscribed)
      record("deliver", 0, 0, 0, { ...s, notif: s.notif + 1, dirty: true })
    else
      record("deliver", 0, 0, 0, { ...s, stale: s.stale + 1 })
  }

  action take_dirty: bool = all {
    not(s.released),
    record("take_dirty", 0, 0, if (s.dirty) 1 else 0, { ...s, dirty: false })
  }

  // Prepare, abort and let the worker finish: every demanded page is resident. The demand is
  // published (also the empty one).
  action warm: bool = all {
    not(s.released),
    s.tks.length() < MAXTK,
    record("warm", 0, 0, 0,
      { ...s, warm: true, dirty: false, tprep: s.tprep + 1, tabt: s.tabt + 1,
        dl: pub_dem(s).dl, dh: pub_dem(s).dh })
  }

  // A frame is prepared only when warm or when it holds no lease; a released reader errors.
  action prepare: bool = all {
    s.tks.length() < MAXTK,
    if (s.released)
      record("prepare", 0, 0, 0, s)
    else all {
      s.warm or nl(s) == 0,
      record("prepare", nl(s), 0, 0,
        { ...s, dirty: false, tprep: s.tprep + 1, dl: pub_dem(s).dl, dh: pub_dem(s).dh,
          tks: s.tks.append({ leases: nl(s), st: 0 }) })
    }
  }

  action abort_at(i: int): bool = all {
    i >= 0,
    i < s.tks.length(),
    s.tks[i].st == 0,
    record("abort", i, 0, 0,
      { ...s, tabt: s.tabt + 1,
        tks: s.tks.slice(0, i).concat(s.tks.slice(i + 1, s.tks.length())) })
  }

  action abort: bool = {
    nondet i = 0.to(MAXTK - 1).oneOf()
    abort_at(i)
  }

  action submit: bool = {
    nondet i = 0.to(MAXTK - 1).oneOf()
    all {
      i < s.tks.length(),
      s.tks[i].st == 0,
      record("submit", i, 0, 0,
        { ...s, tsub: s.tsub + 1, tks: s.tks.replaceAt(i, { ...s.tks[i], st: 1 }) })
    }
  }

  // The GPU completion handler (success or error) of a submitted ticket.
  action complete: bool = {
    nondet i = 0.to(MAXTK - 1).oneOf()
    nondet ok = Set(true, false).oneOf()
    all {
      i < s.tks.length(),
      s.tks[i].st == 1,
      record("complete", i, if (ok) 1 else 0, 0,
        { ...s, tks: s.tks.replaceAt(i, { ...s.tks[i], st: 2 }) })
    }
  }

  // registry_retire_done: every terminal submitted ticket retires exactly once.
  action retire: bool = all {
    count_st(s, 2) > 0,
    record("retire", 0, 0, count_st(s, 2),
      { ...s, tret: s.tret + count_st(s, 2), tks: s.tks.select(t => t.st != 2) })
  }

  // Idempotent. Freezes the notification count: nothing may be delivered afterwards.
  action unsubscribe: bool = all {
    not(s.released),
    record("unsubscribe", 0, 0, if (s.subscribed) 1 else 0,
      { ...s, subscribed: false, ufrz: s.ufrz or s.subscribed,
        frz: if (s.subscribed) s.notif else s.frz })
  }

  // Release: unsubscribe first, cancel the drag, drop the demand, release the consumer once.
  // Tickets survive.
  action release: bool = all {
    if (s.released)
      record("release", 0, 0, 0, s)
    else
      record("release", 0, 0, 1,
        { ...s, released: true, subscribed: false, consumer: false, drag: false,
          dpage: 0, moved: 0, same: 0, crel: s.crel + 1, warm: false, dl: 0, dh: 0,
          ufrz: s.ufrz or s.subscribed, frz: if (s.subscribed) s.notif else s.frz })
  }

  action step: bool = any {
    set_layout, set_tool, set_range, go_to, key, set_visible, set_bounds, set_zoom, wheel,
    mouse_down, mouse_move, mouse_move_same, mouse_up, deliver, take_dirty,
    warm, prepare, abort, submit, complete, retire,
    unsubscribe, release
  }

  action init_or_step: bool = any { init, step }

  // ---- Invariants -------------------------------------------------------------------------

  val range_ok: bool = s.lo <= s.hi and s.hi <= N and s.lo >= 0
  // The current page is inside a nonempty range; an empty range keeps lo as the sentinel.
  val cur_ok: bool = s.released or s.hi <= s.lo or (s.lo <= s.cur and s.cur < s.hi)
  val sentinel_ok: bool = s.released or s.hi > s.lo or s.cur == s.lo
  val geo_ok: bool =
    (s.z == 25 or s.z == 50 or s.z == 100 or s.z == 200 or s.z == 400)
    and s.sc >= 0
    and (s.bh == 0 or s.bh == 200 or s.bh == 1000 or s.bh == 10000)
    and (s.hb or s.bh == 0)
  val drag_ok: bool =
    (not(s.drag) or (not(s.released) and s.tool != 0 and s.vis and in_rng(s.dpage, s)))
    and (s.drag or (s.moved == 0 and s.same == 0))
    and s.moved <= MAXMOVE and s.same <= 2
  val release_ok: bool =
    s.crel <= 1
    and (s.released == (s.crel == 1))
    and (s.released implies (not(s.subscribed) and not(s.consumer) and not(s.drag)))
    and (s.consumer == not(s.released))
    and (s.subscribed implies not(s.released))
  val ticket_ok: bool =
    // every prepared ticket is aborted, live, or counted as submitted
    s.tprep == s.tabt + s.tks.length() + s.tret
    and s.tsub == s.tret + s.tks.select(t => t.st != 0).length()
    and s.tks.length() <= MAXTK
    and s.tks.indices().forall(i => s.tks[i].leases >= 0 and s.tks[i].leases <= N)
    and live_leases(s) >= 0
  // The published demand is a window of the document, never active while hidden or released.
  val demand_ok: bool =
    0 <= s.dl and s.dl <= s.dh and s.dh <= N
    and (not(s.vis) implies s.dl == s.dh)
    and (s.released implies s.dl == s.dh)
  // No notification after unsubscribe or release: the count is frozen from that moment on and
  // a subscription exists only before it.
  val notify_ok: bool =
    s.notif >= 0 and s.stale >= 0
    and (s.ufrz implies s.notif == s.frz)
    and (s.subscribed implies not(s.ufrz))
    and (s.released implies s.ufrz)

  val safe: bool =
    range_ok and cur_ok and sentinel_ok and geo_ok and drag_ok and release_ok
    and ticket_ok and demand_ok and notify_ok

  // ---- Fixed runs (replayed against the real reader) -------------------------------------

  // Assertions add a trace row. Never replay the preceding input twice.
  action step_nothing: bool = all { op' = "observe", in_a' = 0, in_b' = 0, out' = 0, s' = s }

  run init_run: bool = init.then(all { assert(s == INIT), step_nothing })

  // TextDrag: down, move, up emits one event; the drag is gone.
  run drag_run: bool =
    init
    .then(set_tool_to(1))
    .then(mouse_down)
    .then(mouse_move)
    .then(mouse_up)
    .then(all { assert(not(s.drag) and out == 1), step_nothing })

  // Lasso needs two moves; a tool change cancels the drag.
  run lasso_run: bool =
    init
    .then(set_tool_to(2))
    .then(mouse_down)
    .then(mouse_move)
    .then(mouse_move)
    .then(mouse_up)
    .then(set_tool_to(1))
    .then(mouse_down)
    .then(set_tool_to(0))
    .then(all { assert(not(s.drag)), step_nothing })

  // TextDrag: a move back to the press position is a degenerate polygon, consumed without an
  // event; a proper move then emits exactly one.
  run text_run: bool =
    init
    .then(set_tool_to(1))
    .then(mouse_down)
    .then(mouse_move_same)
    .then(mouse_up)
    .then(all { assert(out == 2 and not(s.drag)), step_nothing })
    .then(mouse_down)
    .then(mouse_move)
    .then(mouse_up)
    .then(all { assert(out == 1 and not(s.drag)), step_nothing })

  // Frames: warm, prepare, submit, complete, retire; leases conserved.
  run frame_run: bool =
    init
    .then(warm)
    .then(prepare)
    .then(submit_first)
    .then(complete_first)
    .then(retire)
    .then(all { assert(s.tks.length() == 0 and s.tret == 1), step_nothing })

  // Release with a submitted ticket in flight: the ticket outlives the reader.
  run release_run: bool =
    init
    .then(warm)
    .then(prepare)
    .then(submit_first)
    .then(release)
    .then(release)
    .then(all { assert(s.released and s.crel == 1 and live_leases(s) == N), step_nothing })
    .then(complete_first)
    .then(retire)
    .then(all { assert(live_leases(s) == 0 and s.crel == 1), step_nothing })

  // Release with one submitted and one prepared ticket: the prepared one is aborted after the
  // release, the submitted one retires when the GPU completes.
  run release_inflight_run: bool =
    init
    .then(warm)
    .then(prepare)
    .then(prepare)
    .then(submit_first)
    .then(release)
    .then(release)
    .then(all {
      assert(s.released and s.crel == 1 and s.tks.length() == 2 and live_leases(s) == 2 * N
        and s.dl == s.dh),
      step_nothing
    })
    .then(abort_at(1))
    .then(complete_first)
    .then(retire)
    .then(all {
      assert(s.tks.length() == 0 and live_leases(s) == 0 and s.crel == 1
        and s.tprep == s.tabt + s.tret),
      step_nothing
    })

  // Unsubscribe is idempotent and later deliveries are stale.
  run unsubscribe_run: bool =
    init
    .then(deliver)
    .then(unsubscribe)
    .then(unsubscribe)
    .then(deliver)
    .then(all { assert(s.notif == 1 and s.stale == 1 and not(s.released)), step_nothing })

  // Hiding cancels a drag; a range that drops the anchor page does too.
  run hide_run: bool =
    init
    .then(set_tool_to(1))
    .then(go_to_page(2))
    .then(mouse_down)
    .then(set_range_to(0, 2))
    .then(all { assert(not(s.drag) and s.cur == 0), step_nothing })
    .then(mouse_down)
    .then(set_visible_to(false))
    .then(all { assert(not(s.drag) and not(s.vis)), step_nothing })

  // Hide drops the demand and cancels the drag; show alone publishes nothing; the next
  // preparation publishes the window again.
  run hide_show_run: bool =
    init
    .then(set_tool_to(1))
    .then(warm)
    .then(all { assert(s.dl == 0 and s.dh == N), step_nothing })
    .then(mouse_down)
    .then(set_visible_to(false))
    .then(all { assert(not(s.drag) and not(s.vis) and s.dl == s.dh), step_nothing })
    .then(prepare)
    .then(set_visible_to(true))
    .then(all { assert(s.vis and s.dl == s.dh and s.dirty), step_nothing })
    .then(warm)
    .then(prepare)
    .then(all { assert(s.dl == 0 and s.dh == N and s.tks.length() == 2), step_nothing })

  // Ranges: oversized, the last-page sentinel (lo = N), reversed; every no-op on an empty range.
  run boundary_run: bool =
    init
    .then(set_range_to(2, 9))
    .then(all { assert(s.lo == 2 and s.hi == N and s.cur == 2 and s.sc == 1132), step_nothing })
    .then(set_range_to(3, 3))
    .then(all { assert(s.lo == 3 and s.hi == 3 and s.cur == 3 and s.sc == 1748), step_nothing })
    .then(go_to_to(3))
    .then(all { assert(out == 0 and s.cur == 3), step_nothing })
    .then(key_to(1, true))
    .then(wheel_by(-400, 0))
    .then(all { assert(out == 0 and s.cur == 3 and s.sc == 1748), step_nothing })
    .then(prepare)
    .then(all { assert(s.dl == s.dh and s.tks[0].leases == 0), step_nothing })
    .then(set_range_to(2, 1))
    .then(all { assert(s.lo == 1 and s.hi == 1 and s.cur == 1 and s.sc == 816), step_nothing })
    .then(set_range_to(0, 3))
    .then(all { assert(s.lo == 0 and s.hi == N and s.cur == 1), step_nothing })

  // Single layout: one lease, keys inside the range, wheel clamped to the current slot.
  run single_run: bool =
    init
    .then(set_layout_to(1))
    .then(warm)
    .then(prepare)
    .then(all { assert(s.tks[0].leases == 1 and s.dl == 0 and s.dh == 2), step_nothing })
    .then(key_to(1, true))
    .then(all { assert(out == 1 and s.cur == 1 and s.sc == 816), step_nothing })
    .then(set_bounds_to(4))
    .then(wheel_by(-400, 0))
    .then(all { assert(out == 1 and s.cur == 1 and s.sc == 932), step_nothing })
    .then(wheel_by(400, 0))
    .then(all { assert(out == 1 and s.cur == 1 and s.sc == 816), step_nothing })
    .then(wheel_by(400, 0))
    .then(all { assert(out == 0 and s.cur == 1), step_nothing })
    .then(key_to(1, true))
    .then(key_to(1, true))
    .then(all { assert(out == 0 and s.cur == 2), step_nothing })

  // Zoom clamps to [25, 400] and keeps the scaled offset inside the top slot; the current page
  // is not recomputed by a setter.
  run zoom_run: bool =
    init
    .then(set_bounds_to(3))
    .then(wheel_by(-400, 0))
    .then(all { assert(s.sc == 400 and s.cur == 0 and out == 1), step_nothing })
    .then(set_zoom_to(200))
    .then(all { assert(s.z == 200 and s.sc == 800), step_nothing })
    .then(set_zoom_to(10))
    .then(all { assert(s.z == 25 and s.sc == 100), step_nothing })
    .then(set_zoom_to(999))
    .then(all { assert(s.z == 400 and s.sc == 1600 and s.cur == 0), step_nothing })
    .then(go_to_to(1))
    .then(all { assert(s.cur == 1 and s.sc == 3216), step_nothing })

  action submit_first: bool = all {
    s.tks.length() > 0, s.tks[0].st == 0,
    record("submit", 0, 0, 0,
      { ...s, tsub: s.tsub + 1, tks: s.tks.replaceAt(0, { ...s.tks[0], st: 1 }) })
  }
  action complete_first: bool = all {
    s.tks.length() > 0, s.tks[0].st == 1,
    record("complete", 0, 1, 0, { ...s, tks: s.tks.replaceAt(0, { ...s.tks[0], st: 2 }) })
  }
}
