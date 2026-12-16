// Bounded model of the terminal row-ink cache (odin/terminal/view/rowcache.odin).
//
// Two row keys 0 and 1 (document rows far apart: only the key at `pos` is inside the
// retained interval), one image per entry, a shared retire list of capacity CAP = 1, two
// requested styles (`pen`), two scales and monotonically numbered image generations (0 means absent).
//
// Per key:  geom 0 none | 1 valid geometry | 2 invalid owner retained until its image
//           can be pinned; ink = sprite_ok; live = the entry holds an image; style = the
//           style the geometry was built for; isc = scale of the ink (0 = no key).
//
// Every transition records `op` and all its inputs in the post-state, including refusals.
// State variables are FLAT so ITF rows are exactly the list the Odin replay decodes.
// Properties: disjoint ownership and conservation of created images, no repeated
// retirement, no hit on invalid or mismatched ink, no churn on a warm request, no
// publication after failure.
module cache {
  val CAP = 1

  type K = { gid: int, geom: int, ink: bool, live: bool, style: int, isc: int }

  type St = {
    op: str, ok: bool, in_k: int, in_n: int, in_fault: bool,
    k0: K, k1: K, pin: int, freed: Set[int], pinned: Set[int],
    pen: int, scale: int, pos: int,
    retired: int, created: int, moved: int, destroyed: int,
    shaped: int, raster: int, upload: int, faults: int, closed: bool
  }

  var op: str
  var ok: bool
  var in_k: int
  var in_n: int
  var in_fault: bool
  var gid0: int
  var gid1: int
  var pin: int
  var freed: Set[int]
  var pinned: Set[int]
  var geom0: int
  var ink0: bool
  var live0: bool
  var style0: int
  var isc0: int
  var geom1: int
  var ink1: bool
  var live1: bool
  var style1: int
  var isc1: int
  var pen: int
  var scale: int
  var pos: int
  var retired: int      // images pinned on the retire list
  var created: int      // images ever uploaded
  var moved: int        // images moved to the retire list (one retirement each)
  var destroyed: int    // images destroyed (collected or released at close)
  var shaped: int
  var raster: int
  var upload: int
  var faults: int       // injected run-storage failures consumed
  var closed: bool

  val EMPTY: K = { gid: 0, geom: 0, ink: false, live: false, style: 0, isc: 0 }

  val cur: St = {
    op: op, ok: ok, in_k: in_k, in_n: in_n, in_fault: in_fault,
    pin: pin, freed: freed, pinned: pinned,
    k0: { gid: gid0, geom: geom0, ink: ink0, live: live0, style: style0, isc: isc0 },
    k1: { gid: gid1, geom: geom1, ink: ink1, live: live1, style: style1, isc: isc1 },
    pen: pen, scale: scale, pos: pos,
    retired: retired, created: created, moved: moved, destroyed: destroyed,
    shaped: shaped, raster: raster, upload: upload, faults: faults, closed: closed
  }

  action commit(n: St): bool = all {
    op' = n.op, ok' = n.ok, in_k' = n.in_k, in_n' = n.in_n, in_fault' = n.in_fault,
    gid0' = n.k0.gid, gid1' = n.k1.gid, pin' = n.pin,
    freed' = n.freed, pinned' = n.pinned,
    geom0' = n.k0.geom, ink0' = n.k0.ink, live0' = n.k0.live, style0' = n.k0.style, isc0' = n.k0.isc,
    geom1' = n.k1.geom, ink1' = n.k1.ink, live1' = n.k1.live, style1' = n.k1.style, isc1' = n.k1.isc,
    pen' = n.pen, scale' = n.scale, pos' = n.pos,
    retired' = n.retired, created' = n.created, moved' = n.moved, destroyed' = n.destroyed,
    shaped' = n.shaped, raster' = n.raster, upload' = n.upload, faults' = n.faults,
    closed' = n.closed,
  }

  action init = commit({
    op: "init", ok: true, in_k: 0, in_n: 0, in_fault: false,
    k0: EMPTY, k1: EMPTY, pin: 0, freed: Set(), pinned: Set(),
    pen: 0, scale: 1, pos: 0,
    retired: 0, created: 0, moved: 0, destroyed: 0,
    shaped: 0, raster: 0, upload: 0, faults: 0, closed: false
  })

  pure def getK(s: St, k: int): K = if (k == 0) s.k0 else s.k1
  pure def putK(s: St, k: int, e: K): St = if (k == 0) { ...s, k0: e } else { ...s, k1: e }
  pure def rec(s: St, o: str, k: int, n: int, f: bool): St =
    { ...s, op: o, ok: true, in_k: k, in_n: n, in_fault: f }
  pure def refuse(s: St, o: str, k: int, n: int, f: bool): St =
    { ...s, op: o, ok: false, in_k: k, in_n: n, in_fault: f }
  pure def liveN(s: St): int = (if (s.k0.live) 1 else 0) + (if (s.k1.live) 1 else 0)
  pure def b2i(b: bool): int = if (b) 1 else 0

  pure def ids(g: int): Set[int] = if (g == 0) Set() else Set(g)
  pure def pinImage(s: St, e: K): St =
    if (e.gid == 0) s else { ...s, pin: e.gid, pinned: s.pinned.union(Set(e.gid)) }

  // view_row_entry: a hit needs a valid entry of the requested style. A stale or invalid
  // owner is invalidated first; its image must be pinned before the entry is replaced, and
  // a refused pin keeps the exact owner (geom 2) and returns nil.
  pure def t_lookup(s: St, k: int): St = {
    val e = getK(s, k)
    if (s.closed) refuse(s, "lookup", k, 0, false)
    else if (e.geom == 1 and e.style == s.pen) rec(s, "lookup", k, 0, false)
    else if (e.geom == 0)
      putK({ ...rec(s, "lookup", k, 0, false), shaped: s.shaped + 1 }, k,
           { ...EMPTY, geom: 1, style: s.pen })
    else if (e.live and s.retired >= CAP)
      putK(refuse(s, "lookup", k, 0, false), k, { ...e, geom: 2 })
    else {
      val mv = b2i(e.live)
      putK({ ...pinImage(rec(s, "lookup", k, 0, false), e), retired: s.retired + mv, moved: s.moved + mv,
             shaped: s.shaped + 1 }, k, { ...EMPTY, geom: 1, style: s.pen })
    }
  }

  // lookup followed by entry_ensure_sprites. `f` arms a failure of the checked run
  // reservation; it is consumed only by an eligible miss that reaches that allocation.
  pure def t_build(s: St, k: int, f: bool): St = {
    val l = t_lookup(s, k)
    val e = getK(l, k)
    val r = { ...l, op: "build", in_k: k, in_n: 0, in_fault: f }
    if (not(l.ok)) r
    else if (e.ink and e.isc == l.scale) r
    else if (e.live and l.retired >= CAP) putK({ ...r, ok: false }, k, { ...e, ink: false, isc: 0 })
    else {
      val mv = b2i(e.live)
      val r2 = { ...pinImage(r, e), retired: l.retired + mv, moved: l.moved + mv }
      if (f) putK({ ...r2, ok: false, faults: l.faults + 1 }, k, { ...e, ink: false, isc: 0, live: false, gid: 0 })
      else putK({ ...r2, raster: l.raster + 1, upload: l.upload + 1, created: l.created + 1 }, k,
                { ...e, ink: true, isc: l.scale, live: true, gid: l.created + 1 })
    }
  }

  pure def t_restyle(s: St, p: int): St =
    if (s.closed) refuse(s, "restyle", 0, p, false)
    else { ...rec(s, "restyle", 0, p, false), pen: p }

  // view_resize at another scale retires every image; a refused pin keeps the image with
  // the ink flag and scale key cleared. Map order decides competing pins, so the model
  // enables a scale change only when at most one image can compete.
  pure def rescK(s: St, k: int): St = {
    val e = getK(s, k)
    if (e.geom == 0) s
    else if (e.live and s.retired < CAP)
      putK({ ...pinImage(s, e), retired: s.retired + 1, moved: s.moved + 1 }, k, { ...e, live: false, gid: 0, ink: false, isc: 0 })
    else putK(s, k, { ...e, ink: false, isc: 0 })
  }
  pure def t_rescale(s: St, n: int): St =
    if (s.closed or liveN(s) > 1) refuse(s, "rescale", 0, n, false)
    else if (n == s.scale) rec(s, "rescale", 0, n, false)
    else rescK(rescK({ ...rec(s, "rescale", 0, n, false), scale: n }, 0), 1)

  pure def t_scroll(s: St, p: int): St =
    if (s.closed) refuse(s, "scroll", 0, p, false)
    else { ...rec(s, "scroll", 0, p, false), pos: p }

  // view_evict: invalid owners and entries outside the interval, ascending key order.
  pure def evK(s: St, k: int): St = {
    val e = getK(s, k)
    val cand = e.geom != 0 and (e.geom == 2 or k != s.pos)
    if (not(cand)) s
    else if (not(e.live)) putK(s, k, EMPTY)
    else if (s.retired < CAP) putK({ ...pinImage(s, e), retired: s.retired + 1, moved: s.moved + 1 }, k, EMPTY)
    else s
  }
  pure def t_evict(s: St): St =
    if (s.closed) refuse(s, "evict", 0, 0, false)
    else evK(evK(rec(s, "evict", 0, 0, false), 0), 1)

  // view_release_rows: invalidate all, then pin and drop in ascending order.
  pure def invK(s: St, k: int): St = {
    val e = getK(s, k)
    if (e.geom == 0) s else putK(s, k, { ...e, geom: 2 })
  }
  pure def clK(s: St, k: int): St = {
    val e = getK(s, k)
    if (e.geom == 0) s
    else if (not(e.live)) putK(s, k, EMPTY)
    else if (s.retired < CAP) putK({ ...pinImage(s, e), retired: s.retired + 1, moved: s.moved + 1 }, k, EMPTY)
    else s
  }
  pure def t_clear(s: St): St =
    if (s.closed) refuse(s, "clear", 0, 0, false)
    else clK(clK(invK(invK(rec(s, "clear", 0, 0, false), 0), 1), 0), 1)

  // view_collect: only a settled snapshot without failures destroys, once per image.
  pure def t_collect(s: St, failed: bool): St =
    if (s.closed) refuse(s, "collect", 0, 0, failed)
    else if (failed) rec(s, "collect", 0, 0, failed)
    else { ...rec(s, "collect", 0, 0, failed), pin: 0, freed: s.freed.union(ids(s.pin)), retired: 0, destroyed: s.destroyed + s.retired }

  // view_destroy after a host drain: every remaining owner is destroyed exactly once.
  pure def t_close(s: St): St =
    if (s.closed) rec(s, "close", 0, 0, false)
    else { ...rec(s, "close", 0, 0, false), k0: EMPTY, k1: EMPTY, retired: 0, closed: true, pin: 0,
           freed: s.freed.union(ids(s.pin)).union(ids(s.k0.gid)).union(ids(s.k1.gid)),
           destroyed: s.destroyed + s.retired + liveN(s) }

  action lookup(k: int): bool = commit(t_lookup(cur, k))
  action build(k: int, f: bool): bool = commit(t_build(cur, k, f))
  action restyle(p: int): bool = commit(t_restyle(cur, p))
  action rescale(n: int): bool = commit(t_rescale(cur, n))
  action scroll(p: int): bool = commit(t_scroll(cur, p))
  action evict: bool = commit(t_evict(cur))
  action clear: bool = commit(t_clear(cur))
  action collect(failed: bool): bool = commit(t_collect(cur, failed))
  action close: bool = commit(t_close(cur))

  action step = any {
    nondet k = Set(0, 1).oneOf()
    lookup(k),
    nondet k = Set(0, 1).oneOf()
    nondet f = Set(false, true).oneOf()
    build(k, f),
    nondet p = Set(0, 1).oneOf()
    restyle(p),
    nondet n = Set(1, 2).oneOf()
    rescale(n),
    nondet p = Set(0, 1).oneOf()
    scroll(p),
    evict,
    clear,
    nondet f = Set(false, true).oneOf()
    collect(f),
    close,
  }

  // --- invariants ---------------------------------------------------------------------
  // Disjoint ownership and conservation: every created image is held by one entry, pinned
  // on the retire list or destroyed, never two of them and never none.
  val conserved = created == liveN(cur) + retired + destroyed
  // One retirement per move: no image is moved twice, so moves never exceed creations.
  val moves_bounded = moved <= created and retired <= CAP and retired >= 0
  val ink_needs_image = (ink0 implies live0) and (ink1 implies live1)
  val geom_ok = geom0 >= 0 and geom0 <= 2 and geom1 >= 0 and geom1 <= 2
  val empty_ok = (geom0 == 0 implies (not(live0) and not(ink0))) and (geom1 == 0 implies (not(live1) and not(ink1)))
  val closed_ok = closed implies (geom0 == 0 and geom1 == 0 and retired == 0 and not(live0) and not(live1))
  val work_ok = raster == created and upload == created and faults >= 0
  // A successful lookup is a hit only on a valid entry of the requested style.
  val lookup_fresh = (op == "lookup" and ok) implies (
    if (in_k == 0) (geom0 == 1 and style0 == pen) else (geom1 == 1 and style1 == pen)
  )
  // A successful build leaves complete current ink; a failed one never leaves ink on a
  // valid entry (no stale success, no partial publication).
  val build_current = (op == "build" and ok) implies (
    if (in_k == 0) (geom0 == 1 and ink0 and live0 and isc0 == scale and style0 == pen)
    else (geom1 == 1 and ink1 and live1 and isc1 == scale and style1 == pen)
  )
  val build_failed_clean = (op == "build" and not(ok)) implies (
    if (in_k == 0) (geom0 != 1 or not(ink0) or isc0 != scale)
    else (geom1 != 1 or not(ink1) or isc1 != scale)
  )
  // A refused or failed operation never creates an image.
  val refused_no_image = (not(ok)) implies (op != "init")

  // Equality with the issued range plus the cardinalities below rules out
  // aliases, gaps and duplicate releases even if aggregate counts agree.
  val owners = ids(gid0).union(ids(gid1)).union(ids(pin))
  val generations = and {
    live0 == (gid0 != 0), live1 == (gid1 != 0), retired == b2i(pin != 0),
    owners.size() == liveN(cur) + retired,
    owners.intersect(freed) == Set(),
    owners.union(freed) == 1.to(created),
    freed.size() == destroyed, pinned.size() == moved,
    pinned.subseteq(freed.union(ids(pin))), ids(pin).subseteq(pinned),
  }
  // On a valid warm key the entire data state is unchanged even if the
  // next allocation would fail. Only action metadata may differ.
  pure def warmStable(s: St, k: int): bool = {
    val e = getK(s, k)
    (not(s.closed) and e.geom == 1 and e.style == s.pen and e.ink and e.isc == s.scale)
      implies (t_build(s, k, true) == rec(s, "build", k, 0, true)
           and t_build(s, k, false) == rec(s, "build", k, 0, false))
  }

  val safe = and {
    generations, warmStable(cur, 0), warmStable(cur, 1),
    conserved, moves_bounded, ink_needs_image, geom_ok, empty_ok, closed_ok, work_ok,
    lookup_fresh, build_current, build_failed_clean, refused_no_image,
  }

  // --- named interleavings (deterministic tests) -------------------------------------
  // `.expect(p)` checks p on the current state without adding a transition row.

  // Cold then warm: one shape, one raster, one upload; the warm request does no work.
  run cold_warm_Test = {
    init.then(build(0, false))
      .expect(ok and created == 1 and raster == 1 and upload == 1 and shaped == 1 and live0 and ink0)
      .then(build(0, false))
      .expect(ok and created == 1 and raster == 1 and upload == 1 and shaped == 1 and moved == 0 and retired == 0)
  }

  // Same bytes, changed style: the entry is rebuilt, the old image pinned once, no reuse.
  run style_change_Test = {
    init.then(build(0, false)).then(restyle(1)).then(lookup(0))
      .expect(ok and shaped == 2 and retired == 1 and moved == 1 and not(ink0) and not(live0) and style0 == 1)
      .then(build(0, false))
      .expect(ok and created == 2 and ink0 and style0 == 1)
  }

  // Refusal collides with invalidation: the held owner stays, never reused, retried later.
  run refused_invalidation_Test = {
    init.then(build(0, false)).then(build(1, false)).then(restyle(1))
      .then(lookup(0))
      .expect(ok and retired == 1 and moved == 1)
      .then(lookup(1))
      .expect(not(ok) and geom1 == 2 and live1 and ink1 and retired == 1 and moved == 1 and shaped == 3)
      .then(build(1, false))
      .expect(not(ok) and created == 2 and moved == 1)
      .then(collect(false))
      .expect(retired == 0 and destroyed == 1)
      .then(build(1, false))
      .expect(ok and geom1 == 1 and style1 == 1 and ink1 and created == 3 and moved == 2 and conserved)
  }

  // Rescale retires the image; a refused pin keeps it live and unusable.
  run rescale_Test = {
    init.then(build(0, false)).then(rescale(2))
      .expect(ok and scale == 2 and retired == 1 and not(ink0) and not(live0) and isc0 == 0)
      .then(build(0, false))
      .expect(ok and created == 2 and isc0 == 2 and ink0)
      .then(rescale(1))
      .expect(ok and not(ink0) and live0 and retired == 1 and moved == 1 and isc0 == 0)
      .then(build(0, false))
      .expect(not(ok) and live0 and not(ink0) and created == 2)
      .then(collect(false)).then(build(0, false))
      .expect(ok and created == 3 and ink0 and isc0 == 1 and moved == 2)
  }

  // Failed rebuild publishes nothing; the retry succeeds and counts once.
  run failed_rebuild_retry_Test = {
    init.then(build(0, true))
      .expect(not(ok) and faults == 1 and created == 0 and not(ink0) and geom0 == 1 and raster == 0)
      .then(build(0, false))
      .expect(ok and created == 1 and raster == 1 and faults == 1)
  }

  // upload -> style change -> fault -> retry -> settled collect -> rescale -> fault -> retry
  run fault_retry_chain_Test = {
    init.then(build(0, false)).then(restyle(1)).then(build(0, true))
      .expect(not(ok) and faults == 1 and retired == 1 and created == 1 and not(ink0) and not(live0))
      .then(build(0, false))
      .expect(ok and created == 2 and live0 and ink0)
      .then(collect(false))
      .expect(retired == 0 and destroyed == 1)
      .then(rescale(2))
      .expect(ok and retired == 1 and moved == 2 and not(live0))
      .then(build(0, true))
      .expect(not(ok) and faults == 2 and created == 2 and not(ink0))
      .then(build(0, false))
      .expect(ok and created == 3 and isc0 == 2 and conserved)
  }

  // Eviction outside the margin pins first; a refused pin keeps a still-current owner.
  run evict_Test = {
    init.then(build(0, false)).then(build(1, false)).then(scroll(1)).then(evict)
      .expect(ok and geom0 == 0 and not(live0) and retired == 1 and geom1 == 1 and live1)
      .then(scroll(0)).then(evict)
      .expect(geom1 == 1 and live1 and retired == 1 and moved == 1)
      .then(collect(false)).then(evict)
      .expect(geom1 == 0 and retired == 1 and moved == 2 and destroyed == 1)
  }

  // Clear invalidates everything first; a refused pin leaves an unusable owner for later.
  run clear_refusal_Test = {
    init.then(build(0, false)).then(build(1, false)).then(clear)
      .expect(geom0 == 0 and geom1 == 2 and live1 and ink1 and retired == 1)
      .then(lookup(1))
      .expect(not(ok) and geom1 == 2 and live1)
      .then(collect(true))
      .expect(retired == 1 and destroyed == 0)
      .then(collect(false)).then(clear)
      .expect(geom1 == 0 and retired == 1 and destroyed == 1)
  }

  // A failed GPU snapshot frees nothing; a drained close destroys every owner once.
  run close_Test = {
    init.then(build(0, false)).then(build(1, false)).then(close)
      .expect(ok and closed and destroyed == 2 and created == 2 and retired == 0 and conserved)
      .then(lookup(0))
      .expect(not(ok) and created == 2)
      .then(close)
      .expect(ok and destroyed == 2)
  }

  // Warm requests across rows churn nothing: no shape, raster, upload or retirement.
  run unchanged_rows_Test = {
    init.then(build(0, false)).then(build(1, false)).then(build(0, false)).then(build(1, false))
      .expect(shaped == 2 and raster == 2 and upload == 2 and created == 2 and moved == 0)
  }

  run generation_Test = {
    init.then(build(0, false)).then(build(1, false)).then(clear)
      .expect(safe and pin == 1 and gid0 == 0 and gid1 == 2)
      .then(collect(true)).expect(safe and pin == 1 and freed == Set())
      .then(collect(false)).expect(safe and freed == Set(1))
      .then(build(1, false)).expect(safe and pin == 2 and gid1 == 3)
      .then(build(0, false)).expect(safe and gid0 == 4 and gid1 == 3)
      .then(close).expect(safe and freed == Set(1,2,3,4) and pinned == Set(1,2))
      .then(close).expect(safe and destroyed == 4)
  }
}
