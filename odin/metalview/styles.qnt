// Bounded, implementation-independent model of the Metal view's engine-backed styles
// scheduling (odin/metalview/style_docs/design.md): language binding and path-load
// revision headroom, atomic rejection, the one-advance-per-pass bound, committed color
// freshness against revision, language, window and decoration store, two decoration
// owners with overlapping marks and canonical precedence, window changes, a prepare that
// fails after its advance and rolls back, hold preservation and consumption, presentation
// damage, encoded frame tokens, out-of-order retirement and late completion.
//
// The model revision r lives in 0..MAX (MAX = 5 stands for max(u64); the replay places the
// real engine at max(u64) - MAX + r). Languages: 0 = PlainText, 1 = Rust. The document is
// 12 rows of "aaa" plus a final empty row (48 bytes); `tl` is its byte length (init and load
// = 48, an edit appends one byte at the end). Two owners "a" and "b" (canonical order a then
// b) each color the same range covering rows 1..4. A color is 0 (no owner), 1 (red) or
// 2 (green). The probe row is row 1, which both windows contain. Window 0 shows rows 0..4,
// window 1 shows rows 1..5 (a one-row scroll). `ink` is the color the committed frame paints
// on the probe row: the last owner in canonical order wins, so b over a.
//
// Domain limits (documented, not hidden): the default advance budget (2000 rows) exceeds
// this domain, so every request is exact and `catch_up` is never scheduled; the native
// far-row tests (styles_test.odin, syntax_test.odin) exercise approximate, catching-up and
// requery phases and the hold that suppresses their advance. Here a hold is exercised in
// the exact domain: it is consumed by a committed pass (reuse or fresh), ignored by changed
// demand, and kept by a pass that fails before commit. Allocation failure is replaced by the
// deterministic failure the production Test_Hooks provide (a measure callback fails after
// the syntax advance and row staging); real allocator sweeps are native tests. Presentation
// retirement is modeled with at most three pending tokens held in fixed slots.
//
// Every post-state records the operation and all arguments (unused ones reset to 0 or
// false), the state `st`, the pre-state `pre` and the status `ok`. Argument roles:
//   init: lg, r0     bind: lg     load: lg     set_a, set_b: cl (1 or 2)
//   scroll: sl (window 0 or 1)    complete: sl (slot 0..2), gd (the buffer completed well)
//   edit, clear_a, clear_b, prepare, hold_prepare, prepare_fail, hold_fail, suspend,
//   encode: none
module styles {
  type S = {
    rev: int, // engine revision (model scale)
    lang: int,
    tl: int, // document byte length
    gen: int, // language binding generation
    store: int, // decoration store revision
    oa: int, // owner "a" color (0 = absent)
    ob: int, // owner "b" color (0 = absent)
    win: int, // requested window
    cwin: int, // window of the committed frame
    phase: int, // 0 exact (always, in this domain)
    refine: bool,
    hold: bool,
    committed: bool, // a frame was committed at least once
    susp: bool,
    cvalid: bool, // reusable committed colors exist
    crev: int,
    clang: int,
    cstore: int,
    dw: int, // window the viewport decoration copies were built for (2 = none)
    ds: int, // ... their store revision
    dr: int, // ... their engine revision
    ink: int, // probe-row color of the committed frame
    reqs: int, // token requests (tokens_for_lines)
    cups: int, // catch-up calls
    reused: int, // prepares served from stored colors
    dgen: int, // presentation damage generation
    clean: bool, // the presented frame is clean
    fser: int, // serial of the latest encoded frame
    pend: int, // encoded frames not yet retired
    tk0: int, // pending token serials (0 = empty slot)
    tk1: int,
    tk2: int,
    td0: int, // damage generation each pending token was encoded at
    td1: int,
    td2: int,
  }

  type R = { st: S, ok: bool }

  pure val MAX: int = 5
  pure val TL0: int = 48
  pure val NOWIN: int = 2

  var op: str
  var lg: int
  var r0: int
  var cl: int
  var sl: int
  var gd: bool
  var st: S
  var pre: S
  var ok: bool

  pure def empty_state(l: int, r: int): S = {
    rev: r,
    lang: l,
    tl: TL0,
    gen: 0,
    store: 0,
    oa: 0,
    ob: 0,
    win: 0,
    cwin: 0,
    phase: 0,
    refine: false,
    hold: false,
    committed: false,
    susp: false,
    cvalid: false,
    crev: 0,
    clang: 0,
    cstore: 0,
    dw: NOWIN,
    ds: 0,
    dr: 0,
    ink: 0,
    reqs: 0,
    cups: 0,
    reused: 0,
    dgen: 0,
    clean: false,
    fser: 0,
    pend: 0,
    tk0: 0,
    tk1: 0,
    tk2: 0,
    td0: 0,
    td1: 0,
    td2: 0,
  }

  pure def owners_on(s: S): bool = s.oa != 0 or s.ob != 0

  // Canonical order applies owner "a" first and "b" last: the later color replaces.
  pure def resolved(s: S): int = if (s.ob != 0) s.ob else s.oa

  // The viewport decoration copies describe exactly the current window, store and revision.
  pure def decor_ok(s: S): bool = not(owners_on(s)) or (s.dw == s.win and s.ds == s.store and s.dr == s.rev)

  // The committed colors can be served for the current inputs.
  pure def stored_ok(s: S): bool =
    s.committed and s.cvalid and s.crev == s.rev and s.clang == s.lang and s.cstore == s.store and s.cwin == s.win and decor_ok(s)

  pure def slot_tk(s: S, i: int): int = if (i == 0) s.tk0 else if (i == 1) s.tk1 else s.tk2
  pure def slot_td(s: S, i: int): int = if (i == 0) s.td0 else if (i == 1) s.td1 else s.td2

  pure def set_slot(s: S, i: int, tk: int, td: int): S =
    if (i == 0) { ...s, tk0: tk, td0: td } else if (i == 1) { ...s, tk1: tk, td1: td } else { ...s, tk2: tk, td2: td }

  pure def first_empty(s: S): int = if (s.tk0 == 0) 0 else if (s.tk1 == 0) 1 else 2

  // A binding or load drops every reusable result and schedules nothing.
  pure def rebound(s: S, newrev: int, l: int, newtl: int): S = {
    ...s,
    rev: newrev,
    lang: l,
    tl: newtl,
    gen: s.gen + 1,
    phase: 0,
    refine: false,
    hold: false,
    cvalid: false,
    crev: 0,
    clang: 0,
    cstore: 0,
    cwin: 0,
    dgen: s.dgen + 1,
    clean: false,
  }

  // The work of one scheduled pass before commit (exact domain): at most one request, none
  // when stored colors serve; a fresh pass rebuilds the decoration copies for the window,
  // a reuse pass leaves them alone.
  pure def advance(s: S): S = {
    val reuse = stored_ok(s)
    val fetch = (not(reuse)) and s.lang == 1
    {
      ...s,
      reqs: s.reqs + (if (fetch) 1 else 0),
      reused: s.reused + (if (reuse) 1 else 0),
      dw: if (reuse) s.dw else if (owners_on(s)) s.win else NOWIN,
      ds: if (reuse) s.ds else if (owners_on(s)) s.store else 0,
      dr: if (reuse) s.dr else if (owners_on(s)) s.rev else 0,
    }
  }

  // A pass that commits. The hold is consumed; the probe ink is the precedence result for a
  // fresh pass and the stored ink for a reuse pass.
  pure def do_prepare(s: S): S = {
    val a = advance(s)
    val reuse = stored_ok(s)
    {
      ...a,
      committed: true,
      susp: false,
      cvalid: true,
      crev: s.rev,
      clang: s.lang,
      cstore: s.store,
      cwin: s.win,
      phase: 0,
      refine: false,
      hold: false,
      ink: if (reuse) s.ink else resolved(s),
      dgen: s.dgen + 1,
      clean: false,
    }
  }

  // A pass that fails after its advance and staging: the advance and the rebuilt copies
  // stay, nothing commits, the hold and the damage are untouched.
  pure def do_fail(s: S): S = advance(s)

  pure def do_suspend(s: S): S = {
    ...s,
    susp: true,
    cvalid: false,
    crev: 0,
    clang: 0,
    cstore: 0,
    cwin: 0,
    refine: false,
    phase: 0,
    hold: false,
    dgen: s.dgen + 1,
    clean: false,
  }

  // Encode refuses at the pending limit (and invalidates), and before a committed frame or
  // while suspended (without touching the damage).
  pure def do_encode(s: S): R = {
    val can = s.committed and not(s.susp)
    val slot = first_empty(s)
    val added = set_slot({ ...s, fser: s.fser + 1, pend: s.pend + 1 }, slot, s.fser + 1, s.dgen)
    if (can and s.pend < 3) { st: added, ok: true }
    else if (can) { st: { ...s, dgen: s.dgen + 1, clean: false }, ok: false }
    else { st: s, ok: false }
  }

  // Retires the token in slot `i`. A failure invalidates; a success cleans the presentation
  // only for the latest frame encoded at the current damage generation.
  pure def do_complete(s: S, i: int, good: bool): S = {
    val tk = slot_tk(s, i)
    val td = slot_td(s, i)
    val cleared = set_slot({ ...s, pend: s.pend - 1 }, i, 0, 0)
    if (not(good)) { ...cleared, dgen: s.dgen + 1, clean: false }
    else if (tk == s.fser and td == s.dgen) { ...cleared, clean: true }
    else cleared
  }

  action emit(o: str, l: int, r: int, c: int, s: int, g: bool, res: R): bool = all {
    op' = o,
    lg' = l,
    r0' = r,
    cl' = c,
    sl' = s,
    gd' = g,
    st' = res.st,
    pre' = st,
    ok' = res.ok,
  }

  action startAt(l: int, r: int): bool = all {
    op' = "init",
    lg' = l,
    r0' = r,
    cl' = 0,
    sl' = 0,
    gd' = false,
    st' = empty_state(l, r),
    pre' = empty_state(l, r),
    ok' = true,
  }

  action init = {
    nondet l = Set(0, 1).oneOf()
    nondet r = 0.to(MAX).oneOf()
    startAt(l, r)
  }

  action bind_do(l: int): bool =
    emit("bind", l, 0, 0, 0, false, if (st.rev + 1 <= MAX) { st: rebound(st, st.rev + 1, l, st.tl), ok: true } else { st: st, ok: false })

  action bind_any = {
    nondet l = Set(0, 1).oneOf()
    bind_do(l)
  }

  action load_do(l: int): bool =
    emit("load", l, 0, 0, 0, false, if (st.rev + 2 <= MAX) { st: rebound({ ...st, win: 0 }, st.rev + 2, l, TL0), ok: true } else { st: st, ok: false })

  action load_any = {
    nondet l = Set(0, 1).oneOf()
    load_do(l)
  }

  action edit_a = emit("edit", 0, 0, 0, 0, false,
    if (st.rev + 1 <= MAX) { st: { ...st, rev: st.rev + 1, tl: st.tl + 1, store: st.store + (if (owners_on(st)) 1 else 0) }, ok: true } else { st: st, ok: false })

  // set always bumps the store; an identical color is still a new store revision
  action set_a_do(c: int): bool = emit("set_a", 0, 0, c, 0, false, { st: { ...st, store: st.store + 1, oa: c }, ok: true })
  action set_b_do(c: int): bool = emit("set_b", 0, 0, c, 0, false, { st: { ...st, store: st.store + 1, ob: c }, ok: true })

  action set_a_any = {
    nondet c = Set(1, 2).oneOf()
    set_a_do(c)
  }

  action set_b_any = {
    nondet c = Set(1, 2).oneOf()
    set_b_do(c)
  }

  action clear_a_do = emit("clear_a", 0, 0, 0, 0, false,
    if (st.oa != 0) { st: { ...st, store: st.store + 1, oa: 0 }, ok: true } else { st: st, ok: true })

  action clear_b_do = emit("clear_b", 0, 0, 0, 0, false,
    if (st.ob != 0) { st: { ...st, store: st.store + 1, ob: 0 }, ok: true } else { st: st, ok: true })

  // A one-row scroll changes the requested window only.
  action scroll_do(w: int): bool = emit("scroll", 0, 0, 0, w, false, { st: { ...st, win: w }, ok: true })

  action scroll_any = {
    nondet w = Set(0, 1).oneOf()
    scroll_do(w)
  }

  action prepare_a = emit("prepare", 0, 0, 0, 0, false, { st: do_prepare(st), ok: true })

  // A focus-only retry: the hold is consumed by the pass that follows.
  action hold_prepare_a = emit("hold_prepare", 0, 0, 0, 0, false, { st: do_prepare({ ...st, hold: true }), ok: true })

  action prepare_fail_a = emit("prepare_fail", 0, 0, 0, 0, false, { st: do_fail(st), ok: false })

  // A held pass that fails keeps the hold for the retry.
  action hold_fail_a = emit("hold_fail", 0, 0, 0, 0, false, { st: do_fail({ ...st, hold: true }), ok: false })

  action suspend_a = emit("suspend", 0, 0, 0, 0, false, { st: do_suspend(st), ok: true })

  action encode_a = emit("encode", 0, 0, 0, 0, false, do_encode(st))

  action complete_do(i: int, good: bool): bool = all {
    slot_tk(st, i) != 0,
    emit("complete", 0, 0, 0, i, good, { st: do_complete(st, i, good), ok: true }),
  }

  action complete_any = {
    nondet i = 0.to(2).oneOf()
    nondet good = Set(true, false).oneOf()
    complete_do(i, good)
  }

  action step = any {
    bind_any,
    load_any,
    edit_a,
    set_a_any,
    set_b_any,
    clear_a_do,
    clear_b_do,
    scroll_any,
    prepare_a,
    hold_prepare_a,
    prepare_fail_a,
    hold_fail_a,
    suspend_a,
    encode_a,
    complete_any,
  }

  // ----- independent invariants -----

  val is_pass: bool = op == "prepare" or op == "hold_prepare"
  val is_fail: bool = op == "prepare_fail" or op == "hold_fail"

  val inv_bound: bool = st.rev <= MAX and st.rev >= 0 and st.pend >= 0 and st.pend <= 3

  // Atomic rejection: a refused bind, load or edit is the identity.
  val inv_rejection: bool =
    ((op == "bind" or op == "load" or op == "edit") and not(ok)) implies st == pre

  // Headroom: bind needs one increment, load needs two, an edit one.
  val inv_headroom: bool = and {
    (op == "bind") implies (ok == (pre.rev + 1 <= MAX)),
    (op == "load") implies (ok == (pre.rev + 2 <= MAX)),
    (op == "edit") implies (ok == (pre.rev + 1 <= MAX)),
  }

  val inv_bind: bool =
    (op == "bind" and ok) implies {
      st.rev == pre.rev + 1 and st.lang == lg and st.gen == pre.gen + 1 and not(st.cvalid) and not(st.refine) and
      not(st.hold) and st.dgen == pre.dgen + 1 and st.tl == pre.tl and st.store == pre.store and not(st.clean) and
      st.oa == pre.oa and st.ob == pre.ob
    }

  val inv_load: bool =
    (op == "load" and ok) implies {
      st.rev == pre.rev + 2 and st.lang == lg and st.gen == pre.gen + 1 and st.tl == TL0 and st.win == 0 and not(st.cvalid) and
      st.dgen == pre.dgen + 1 and st.store == pre.store
    }

  val inv_edit: bool =
    (op == "edit" and ok) implies (st.rev == pre.rev + 1 and st.tl == pre.tl + 1 and st.lang == pre.lang and st.gen == pre.gen)

  // One bounded advance per scheduled pass, successful or failed, never a catch-up here.
  val inv_one_advance: bool =
    ((is_pass or is_fail) implies ((st.reqs - pre.reqs) + (st.cups - pre.cups) <= 1)) and st.cups == 0

  // After a committed pass the colors describe exactly the current inputs, including the
  // window and the viewport decoration copies.
  val inv_fresh: bool =
    is_pass implies
      (st.cvalid and st.crev == st.rev and st.clang == st.lang and st.cstore == st.store and st.cwin == st.win and
       st.committed and not(st.susp) and decor_ok(st))

  // Stored colors are served only for unchanged inputs; any change forces a new request
  // (PlainText has nothing to request); the hold is consumed either way, and changed demand
  // ignores it.
  val inv_reuse: bool =
    is_pass implies {
      val reusable = stored_ok(pre)
      val want_req = if (reusable or pre.lang == 0) 0 else 1
      st.reqs - pre.reqs == want_req and st.reused - pre.reused == (if (reusable) 1 else 0) and not(st.hold) and
      st.ink == (if (reusable) pre.ink else resolved(pre))
    }

  // Canonical precedence: while the committed colors match the store, the painted probe ink
  // is the later owner's color (b over a), else a's, else none.
  val inv_precedence: bool = (st.cvalid and st.cstore == st.store) implies st.ink == resolved(st)

  val inv_store: bool = and {
    (op == "edit" and ok) implies (st.oa == pre.oa and st.ob == pre.ob and
      st.store == (if (owners_on(pre)) pre.store + 1 else pre.store)),
    (op == "set_a") implies (st.store == pre.store + 1 and st.rev == pre.rev and st.oa == cl and st.ob == pre.ob),
    (op == "set_b") implies (st.store == pre.store + 1 and st.rev == pre.rev and st.ob == cl and st.oa == pre.oa),
    (op == "clear_a") implies (st.oa == 0 and st.ob == pre.ob and st.rev == pre.rev and
      st.store == pre.store + (if (pre.oa != 0) 1 else 0)),
    (op == "clear_b") implies (st.ob == 0 and st.oa == pre.oa and st.rev == pre.rev and
      st.store == pre.store + (if (pre.ob != 0) 1 else 0)),
  }

  // A scroll changes the requested window only and schedules nothing.
  val inv_window: bool =
    (op == "scroll") implies (st.win == sl and st.rev == pre.rev and st.store == pre.store and st.dgen == pre.dgen and
      st.cvalid == pre.cvalid and st.reqs == pre.reqs)

  // A failed pass keeps every committed field, the hold and the damage; only the advance and
  // the rebuilt decoration copies remain.
  val inv_fail: bool =
    is_fail implies {
      not(ok) and st.committed == pre.committed and st.cvalid == pre.cvalid and st.crev == pre.crev and st.clang == pre.clang and
      st.cstore == pre.cstore and st.cwin == pre.cwin and st.phase == pre.phase and st.susp == pre.susp and
      st.ink == pre.ink and st.dgen == pre.dgen and st.clean == pre.clean and st.rev == pre.rev and st.store == pre.store and
      st.reqs - pre.reqs == (if (stored_ok(pre) or pre.lang == 0) 0 else 1) and
      st.reused - pre.reused == (if (stored_ok(pre)) 1 else 0) and
      st.hold == (if (op == "hold_fail") true else pre.hold)
    }

  // Encoded frames: refusal rules, one serial per success, damage and cleanliness untouched.
  val inv_encode: bool = and {
    (op == "encode") implies (ok == (pre.committed and not(pre.susp) and pre.pend < 3)),
    (op == "encode" and ok) implies (st.pend == pre.pend + 1 and st.fser == pre.fser + 1 and st.dgen == pre.dgen and
      st.clean == pre.clean),
    (op == "encode" and not(ok) and pre.committed and not(pre.susp)) implies
      (st.dgen == pre.dgen + 1 and not(st.clean) and st.pend == pre.pend and st.fser == pre.fser),
    (op == "encode" and not(ok) and not(pre.committed and not(pre.susp))) implies st == pre,
  }

  // Retirement: exactly one token retires; a failure invalidates; a late or older
  // completion never cleans or erases newer work; the latest frame at the current damage
  // generation does clean.
  val inv_retire: bool = and {
    (op == "complete") implies (ok and st.pend == pre.pend - 1 and st.fser == pre.fser),
    (op == "complete" and not(gd)) implies (not(st.clean) and st.dgen == pre.dgen + 1),
    (op == "complete" and gd and not(slot_tk(pre, sl) == pre.fser and slot_td(pre, sl) == pre.dgen)) implies
      (st.clean == pre.clean and st.dgen == pre.dgen),
    (op == "complete" and gd and slot_tk(pre, sl) == pre.fser and slot_td(pre, sl) == pre.dgen) implies st.clean,
  }

  val inv_slots: bool =
    st.pend == (if (st.tk0 != 0) 1 else 0) + (if (st.tk1 != 0) 1 else 0) + (if (st.tk2 != 0) 1 else 0)

  // Presentation damage changes exactly with the operations that invalidate it.
  val inv_damage: bool = {
    val bumps = is_pass or op == "suspend" or ((op == "bind" or op == "load") and ok) or (op == "complete" and not(gd)) or
      (op == "encode" and not(ok) and pre.committed and not(pre.susp))
    (op != "init") implies (st.dgen == pre.dgen + (if (bumps) 1 else 0) and (bumps implies not(st.clean)))
  }

  val inv_suspend: bool =
    (op == "suspend") implies (st.susp and not(st.cvalid) and not(st.refine) and st.phase == 0 and st.rev == pre.rev)

  val inv_scheduling: bool = st.refine == false and st.phase == 0

  val safe: bool = and {
    inv_bound,
    inv_rejection,
    inv_headroom,
    inv_bind,
    inv_load,
    inv_edit,
    inv_one_advance,
    inv_fresh,
    inv_reuse,
    inv_precedence,
    inv_store,
    inv_window,
    inv_fail,
    inv_encode,
    inv_retire,
    inv_slots,
    inv_damage,
    inv_suspend,
    inv_scheduling,
  }

  // ----- reachability witnesses (each `never_*` is expected to be violated) -----

  val never_bind_refused: bool = not(op == "bind" and not(ok))
  val never_load_refused: bool = not(op == "load" and not(ok))
  val never_reuse: bool = not(is_pass and st.reused > pre.reused)
  val never_request: bool = not(is_pass and st.reqs > pre.reqs)
  val never_store_refresh: bool = not(op == "prepare" and pre.cstore != pre.store and pre.cvalid)
  val never_two_owner_precedence: bool = not(is_pass and st.oa != 0 and st.ob != 0 and st.oa != st.ob and st.ink == st.ob)
  val never_window_miss: bool = not(is_pass and pre.cvalid and pre.crev == pre.rev and pre.cstore == pre.store and pre.cwin != pre.win)
  val never_failed_pass: bool = not(is_fail and st.reqs > pre.reqs)
  val never_hold_kept: bool = not(op == "hold_fail" and st.hold)
  val never_hold_ignored_by_demand: bool = not(op == "hold_prepare" and not(stored_ok(pre)) and st.reqs > pre.reqs)
  val never_failed_completion: bool = not(op == "complete" and not(gd))

  // At M - 2 a path load succeeds; at M - 1 it fails while a bind succeeds.
  run headroomTest =
    startAt(0, 3)
      .then(load_any)
      .expect(safe and ok == (pre.rev + 2 <= MAX))

  run boundaryBindTest =
    startAt(0, 4)
      .then(bind_any)
      .expect(safe and ok and st.rev == MAX)

  // Two prepares at unchanged inputs: one request, one reuse.
  run reuseTest =
    startAt(1, 0)
      .then(prepare_a)
      .then(prepare_a)
      .expect(safe and st.reqs == 1 and st.reused == 1)

  // A store-only change defeats reuse at an unchanged revision.
  run storeOnlyTest =
    startAt(1, 0)
      .then(prepare_a)
      .then(set_a_do(1))
      .then(prepare_a)
      .expect(safe and st.reqs == 2 and st.reused == 0 and st.rev == 0)

  run ownedEditTest =
    startAt(1, 0)
      .then(set_a_do(1))
      .then(edit_a)
      .expect(safe and st.store == 2 and st.rev == 1)

  // Two overlapping owners: the later owner's color wins and clearing it reveals the earlier.
  run precedenceTest =
    startAt(1, 0)
      .then(set_a_do(1))
      .then(set_b_do(2))
      .then(prepare_a)
      .expect(safe and st.ink == 2 and st.oa == 1 and st.ob == 2)

  run precedenceClearTest =
    startAt(1, 0)
      .then(set_a_do(1))
      .then(set_b_do(2))
      .then(prepare_a)
      .then(clear_b_do)
      .then(prepare_a)
      .expect(safe and st.ink == 1 and st.reqs == 2)

  // A window change defeats reuse; staying in the committed window reuses.
  run loadScrollTest = startAt(1, 0).then(scroll_do(1)).then(load_do(0)).expect(safe and st.win == 0)

  run windowTest =
    startAt(1, 0)
      .then(set_a_do(1))
      .then(prepare_a)
      .then(scroll_do(1))
      .then(prepare_a)
      .then(scroll_do(1))
      .then(prepare_a)
      .expect(safe and st.reqs == 2 and st.reused == 1 and st.cwin == 1)

  // A pass that fails after rebuilding the copies for another window must not let a later
  // return to the committed window trust them: a new request is made.
  run failedWindowTest =
    startAt(1, 0)
      .then(set_a_do(1))
      .then(prepare_a)
      .then(scroll_do(1))
      .then(prepare_fail_a)
      .then(scroll_do(0))
      .then(prepare_a)
      .expect(safe and st.reqs == 3 and st.reused == 0 and st.cwin == 0)

  // A held pass that fails keeps the hold; the retry consumes it and, with changed demand,
  // still makes its request.
  run holdFailTest =
    startAt(1, 0)
      .then(prepare_a)
      .then(edit_a)
      .then(hold_fail_a)
      .expect(safe and st.hold and st.reqs == 2)

  run holdRetryTest =
    startAt(1, 0)
      .then(prepare_a)
      .then(edit_a)
      .then(hold_fail_a)
      .then(prepare_a)
      .expect(safe and not(st.hold) and st.reqs == 3)

  // Out-of-order retirement: the older good completion never cleans the newer frame.
  run lateCompletionTest =
    startAt(0, 0)
      .then(prepare_a)
      .then(encode_a)
      .then(encode_a)
      .then(complete_do(0, true))
      .expect(safe and not(st.clean) and st.pend == 1)

  // The newer frame at the current damage generation cleans the presentation.
  run latestCompletionTest =
    startAt(0, 0)
      .then(prepare_a)
      .then(encode_a)
      .then(encode_a)
      .then(complete_do(0, true))
      .then(complete_do(1, true))
      .expect(safe and st.clean and st.pend == 0)

  // A failed buffer invalidates again.
  run failedCompletionTest =
    startAt(0, 0)
      .then(prepare_a)
      .then(encode_a)
      .then(complete_do(0, true))
      .then(encode_a)
      .then(complete_do(0, false))
      .expect(safe and not(st.clean) and st.pend == 0)

  // The pending limit refuses and invalidates.
  run pendingLimitTest =
    startAt(0, 0)
      .then(prepare_a)
      .then(encode_a)
      .then(encode_a)
      .then(encode_a)
      .then(encode_a)
      .expect(safe and not(ok) and st.pend == 3 and not(st.clean))
}
