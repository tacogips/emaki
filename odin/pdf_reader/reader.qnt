// Bounded, implementation-independent model of the interactive transitions of
// odin/pdf_reader (reader.odin, registry.odin, frame.odin ticket lifecycle).
//
// One reader over a document of N = 3 pages shares a registry and a cache with the host. The
// host view is tall enough that every page from the current one to the end of the range is
// visible in Continuous, and exactly the current page in Single. A frame is "warm" when every
// visible page is resident in the cache; only warm frames are prepared, so the number of
// leases a ticket holds is fully determined by the reader state.
//
// Layout: 0 Continuous, 1 Single. Tool: 0 Browse, 1 Text_Drag, 2 Lasso.
// Ticket state: 0 Prepared, 1 Submitted (GPU pending), 2 Submitted and GPU terminal.
// Output out: for take_dirty the flag, for mouse_up 1 when one SelectionExtracted event was
// emitted, for key 1 when it navigated, for go_to 1 when accepted, otherwise 0.
//
// Each post-state records the operation ("init" first) with ALL of its inputs, the whole state
// and the operation's output, so every invariant is checkable on one state. The Odin replay
// feeds only the decoded inputs to the real reader, registry and tickets and compares every
// observable. Mouse move k picks one of four fixed non-degenerate positions.
//
// Scope: transitions and counter conservation of the interactive reader. The model says
// nothing about pixels, f32 geometry (see geometry_test.odin and proofs/Reader.lean for the
// range and geometry facts), threads, allocation, Page_Source behavior or Metal; those are
// Odin tests.
module reader {
  type Tk = { leases: int, st: int }
  type S = {
    released: bool, subscribed: bool, consumer: bool,
    layout: int, tool: int, lo: int, hi: int, cur: int, vis: bool,
    drag: bool, dpage: int, moved: int, dirty: bool, notif: int, stale: int, warm: bool,
    tks: List[Tk],
    crel: int, tprep: int, tsub: int, tret: int, tabt: int
  }

  pure val N: int = 3
  pure val MAXTK: int = 3
  pure val MAXMOVE: int = 4

  pure val INIT: S = {
    released: false, subscribed: true, consumer: true,
    layout: 0, tool: 0, lo: 0, hi: N, cur: 0, vis: true,
    drag: false, dpage: 0, moved: 0, dirty: false, notif: 0, stale: 0, warm: false,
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

  // normalize_range(start, end, N)
  pure def nhi(e: int): int = min2(e, N)
  pure def nlo(b: int, e: int): int = min2(b, nhi(e))

  pure def leases(x: S): int =
    if (x.released or not(x.vis) or x.hi <= x.lo) 0
    else if (x.layout == 1) 1
    else x.hi - x.cur

  pure def live_leases(x: S): int = x.tks.foldl(0, (a, t) => a + t.leases)
  pure def count_st(x: S, st: int): int = x.tks.select(t => t.st == st).length()
  pure def in_rng(p: int, x: S): bool = x.lo <= p and p < x.hi

  // A drag may be ended by up only when the polygon is valid: a TextDrag needs one move, a
  // Lasso two. Other ends are cancellations.
  pure def can_up(x: S): bool =
    x.drag and ((x.tool == 1 and x.moved >= 1) or (x.tool == 2 and x.moved >= 2))

  action record(o: str, a: int, b: int, ou: int, n: S): bool = all {
    op' = o, in_a' = a, in_b' = b, out' = ou, s' = n
  }

  action init: bool = all {
    op' = "init", in_a' = 0, in_b' = 0, out' = 0, s' = INIT
  }

  action set_layout: bool = {
    nondet l = Set(0, 1).oneOf()
    all {
      not(s.released),
      record("set_layout", l, 0, 0, { ...s, layout: l, dirty: true, warm: false })
    }
  }

  // Every tool assignment cancels the drag.
  action set_tool: bool = {
    nondet t = Set(0, 1, 2).oneOf()
    all {
      not(s.released),
      record("set_tool", t, 0, 0,
        { ...s, tool: t, drag: false, dpage: 0, moved: 0, dirty: true })
    }
  }

  action set_range: bool = {
    nondet b = Set(0, 1, 2, 3).oneOf()
    nondet e = Set(0, 1, 2, 3).oneOf()
    val lo = nlo(b, e)
    val hi = nhi(e)
    val keep = lo <= s.cur and s.cur < hi
    val cur = if (keep) s.cur else lo
    val cancel = s.drag and not(lo <= s.dpage and s.dpage < hi)
    all {
      not(s.released),
      record("set_range", b, e, 0,
        { ...s, lo: lo, hi: hi, cur: cur, warm: false, dirty: true,
          drag: if (cancel) false else s.drag,
          dpage: if (cancel) 0 else s.dpage,
          moved: if (cancel) 0 else s.moved })
    }
  }

  action go_to: bool = {
    nondet p = Set(0, 1, 2, 3).oneOf()
    all {
      not(s.released),
      if (in_rng(p, s))
        record("go_to", p, 0, 1, { ...s, cur: p, warm: false, dirty: true })
      else
        record("go_to", p, 0, 0, s)
    }
  }

  // A focused Single reader handles pagedown/pageup (k = 1 / 0) inside [lo, hi).
  action key: bool = {
    nondet k = Set(0, 1).oneOf()
    nondet focused = Set(true, false).oneOf()
    val target = if (k == 1) s.cur + 1 else s.cur - 1
    val ok = focused and s.layout == 1 and in_rng(s.cur, s)
      and ((k == 1 and s.cur + 1 < s.hi) or (k == 0 and s.cur > 0))
      and target >= s.lo
    all {
      not(s.released),
      if (ok)
        record("key", k, if (focused) 1 else 0, 1,
          { ...s, cur: target, warm: false, dirty: true })
      else
        record("key", k, if (focused) 1 else 0, 0, s)
    }
  }

  // Hiding cancels the drag and the demand; showing only marks dirty.
  action set_visible: bool = {
    nondet v = Set(true, false).oneOf()
    all {
      not(s.released),
      record("set_visible", if (v) 1 else 0, 0, 0,
        if (v) { ...s, vis: true, dirty: true, warm: false }
        else { ...s, vis: false, dirty: true, warm: false,
               drag: false, dpage: 0, moved: 0 })
    }
  }

  // Down always requests focus; with a tool and a hit on the current page it starts a drag.
  action mouse_down: bool = all {
    not(s.released),
    if (s.tool != 0 and s.vis and s.lo < s.hi)
      record("mouse_down", 0, 0, 0,
        { ...s, drag: true, dpage: s.cur, moved: 0, dirty: true })
    else
      record("mouse_down", 0, 0, 0, s)
  }

  action mouse_move: bool = all {
    not(s.released),
    s.drag,
    s.moved < MAXMOVE,
    record("mouse_move", s.moved, 0, 0, { ...s, moved: s.moved + 1, dirty: true })
  }

  // Up and up-out are one transition; one event per valid polygon.
  action mouse_up: bool = all {
    not(s.released),
    can_up(s),
    record("mouse_up", 0, 0, 1, { ...s, drag: false, dpage: 0, moved: 0, dirty: true })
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

  // Prepare, abort and let the worker finish: every visible page is resident.
  action warm: bool = all {
    not(s.released),
    s.tks.length() < MAXTK,
    record("warm", 0, 0, 0,
      { ...s, warm: true, dirty: false, tprep: s.tprep + 1, tabt: s.tabt + 1 })
  }

  // A frame is prepared only when warm or when nothing is drawn; a released reader errors.
  action prepare: bool = all {
    s.tks.length() < MAXTK,
    if (s.released)
      record("prepare", 0, 0, 0, s)
    else all {
      s.warm or leases(s) == 0,
      record("prepare", leases(s), 0, 0,
        { ...s, dirty: false, tprep: s.tprep + 1,
          tks: s.tks.append({ leases: leases(s), st: 0 }) })
    }
  }

  action abort: bool = {
    nondet i = 0.to(MAXTK - 1).oneOf()
    all {
      i < s.tks.length(),
      s.tks[i].st == 0,
      record("abort", i, 0, 0,
        { ...s, tabt: s.tabt + 1,
          tks: s.tks.slice(0, i).concat(s.tks.slice(i + 1, s.tks.length())) })
    }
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

  action unsubscribe: bool = all {
    not(s.released),
    record("unsubscribe", 0, 0, if (s.subscribed) 1 else 0, { ...s, subscribed: false })
  }

  // Release: unsubscribe first, cancel the drag, release the consumer once. Tickets survive.
  action release: bool = all {
    if (s.released)
      record("release", 0, 0, 0, s)
    else
      record("release", 0, 0, 1,
        { ...s, released: true, subscribed: false, consumer: false, drag: false,
          dpage: 0, moved: 0, crel: s.crel + 1, warm: false })
  }

  action step: bool = any {
    set_layout, set_tool, set_range, go_to, key, set_visible,
    mouse_down, mouse_move, mouse_up, deliver, take_dirty,
    warm, prepare, abort, submit, complete, retire,
    unsubscribe, release
  }

  action init_or_step: bool = any { init, step }

  // ---- Invariants -------------------------------------------------------------------------

  val range_ok: bool = s.lo <= s.hi and s.hi <= N and s.lo >= 0
  val cur_ok: bool = s.released or s.hi <= s.lo or (s.lo <= s.cur and s.cur < s.hi)
  val drag_ok: bool =
    (not(s.drag) or (not(s.released) and s.tool != 0 and s.vis and in_rng(s.dpage, s)))
    and (s.drag or s.moved == 0)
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
    and s.tks.indices().forall(i => s.tks[i].leases >= 0)
    and live_leases(s) >= 0
  val notify_ok: bool = s.notif >= 0 and s.stale >= 0 and (s.released implies s.notif >= 0)

  val safe: bool = range_ok and cur_ok and drag_ok and release_ok and ticket_ok and notify_ok

  // ---- Fixed runs (replayed against the real reader) -------------------------------------

  // Sequence helper: apply the actions in order, each from the previous state.
  run init_run: bool = init.then(all { assert(s == INIT), step_nothing })
  // Assertions add a trace row. Never replay the preceding input twice.
  action step_nothing: bool = all { op' = "observe", in_a' = 0, in_b' = 0, out' = 0, s' = s }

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

  action set_tool_to(t: int): bool = all {
    not(s.released),
    record("set_tool", t, 0, 0, { ...s, tool: t, drag: false, dpage: 0, moved: 0, dirty: true })
  }
  action go_to_page(p: int): bool = all {
    not(s.released),
    in_rng(p, s),
    record("go_to", p, 0, 1, { ...s, cur: p, warm: false, dirty: true })
  }
  action set_range_to(b: int, e: int): bool = {
    val lo = nlo(b, e)
    val hi = nhi(e)
    val keep = lo <= s.cur and s.cur < hi
    val cur = if (keep) s.cur else lo
    val cancel = s.drag and not(lo <= s.dpage and s.dpage < hi)
    all {
      not(s.released),
      record("set_range", b, e, 0,
        { ...s, lo: lo, hi: hi, cur: cur, warm: false, dirty: true,
          drag: if (cancel) false else s.drag,
          dpage: if (cancel) 0 else s.dpage,
          moved: if (cancel) 0 else s.moved })
    }
  }
  action set_visible_to(v: bool): bool = all {
    not(s.released),
    record("set_visible", if (v) 1 else 0, 0, 0,
      if (v) { ...s, vis: true, dirty: true, warm: false }
      else { ...s, vis: false, dirty: true, warm: false, drag: false, dpage: 0, moved: 0 })
  }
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
