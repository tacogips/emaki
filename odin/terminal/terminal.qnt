// Bounded, implementation-independent model of the terminal shell editor core
// (odin/terminal). It models the public transitions only: focus, typing, raw
// replacement, selection, backspace, mode entry, history recall with a draft,
// explicit submit with a delivery serial, completion, cancellation, retirement,
// close, input ownership (Hop, composition) and jump.
//
// Offsets are RELATIVE to the first prompt start B of a fresh session: the model
// document is D[B:]. The banner is protected scrollback below B and is covered by
// the Odin unit tests; the model starts with an empty tail and P = 0. The replay
// driver adds B to every offset it passes to the implementation.
//
// Fixtures (bytes are written by hand here; the Odin replay owns the strings):
//   FIX  0 ""   1 "a"   2 "é"   3 "あ"   4 "😀"   5 "a\n" (LF: invalid)
//        6 [0xFF] (invalid UTF-8)   7 "  "
//   OUT  0 ""   1 "ok\n"   2 "é"   3 ESC[31m r ESC[0m   (clean text and spans below)
// The prompt for the fixed cwd /work/proj is "emaki:proj$ ".
//
// The post-state records the operation and every input, the outcome (`ok`, and
// `emitted` for a dispatched request or an active stop) and witness copies of the
// pre-state so transition properties are checkable on a single state.
module terminal {
  type St = {
    doc: List[int],
    p: int,
    anchor: int,
    selHead: int,
    focused: bool,
    mode: str,
    owner: str,
    phase: str,
    live: int,
    next_serial: int,
    issued: int,
    accepted: int,
    hist: List[List[int]],
    browse: int,
    draft: List[int],
    spans: List[int],
    last_del: int,
  }

  pure val FIX: List[List[int]] = List(
    List(), List(97), List(195, 169), List(227, 129, 130), List(240, 159, 152, 128),
    List(97, 10), List(255), List(32, 32),
  )
  pure val FIX_OK: List[bool] = List(true, true, true, true, true, false, false, true)
  pure val OUT: List[List[int]] = List(List(), List(111, 107, 10), List(195, 169), List(114))
  pure val OUT_SPAN: List[bool] = List(false, false, false, true)
  pure val PROMPT: List[int] = List(101, 109, 97, 107, 105, 58, 112, 114, 111, 106, 36, 32)
  pure val CANCELLED: List[int] = List(91, 99, 97, 110, 99, 101, 108, 108, 101, 100, 93)
  pure val DOC_LIMIT: int = 44
  pure val OFFS: Set[int] = 0.to(14)

  var op: str
  var input: List[int]
  var ok: bool
  var emitted: bool
  var doc: List[int]
  var p: int
  var anchor: int
  var selHead: int
  var focused: bool
  var mode: str
  var owner: str
  var phase: str
  var live: int
  var next_serial: int
  var issued: int
  var accepted: int
  var hist: List[List[int]]
  var browse: int
  var draft: List[int]
  var spans: List[int]
  var last_del: int
  var pre_doc: List[int]
  var pre_p: int
  var pre_anchor: int
  var pre_head: int
  var pre_phase: str
  var pre_live: int
  var pre_issued: int
  var pre_accepted: int
  var pre_hist: List[List[int]]
  var pre_spans: List[int]

  // ----- pure helpers -----

  pure def imax(a: int, b: int): int = if (a > b) a else b
  pure def imin(a: int, b: int): int = if (a < b) a else b

  // 0 and N are boundaries; an interior byte must not be a continuation (0x80..0xBF).
  pure def is_b(d: List[int], i: int): bool =
    i == 0 or i == length(d) or (i > 0 and i < length(d) and (d.nth(i) < 128 or d.nth(i) >= 192))

  // Clamp to [0, N] then retreat to the nearest boundary.
  pure def floor_b(d: List[int], i: int): int =
    range(0, imin(i, length(d)) + 1).foldl(0, (acc, j) => if (is_b(d, j)) j else acc)

  pure def splice(d: List[int], lo: int, hi: int, ins: List[int]): List[int] =
    d.slice(0, lo).concat(ins).concat(d.slice(hi, length(d)))

  pure def lead_count(xs: List[int]): int =
    xs.foldl({ n: 0, d: false }, (a, b) => if (a.d or b != 32) { n: a.n, d: true } else { n: a.n + 1, d: false }).n

  pure def rev(xs: List[int]): List[int] = xs.foldl(List(), (acc, b) => List(b).concat(acc))

  pure def trim_ws(xs: List[int]): List[int] = {
    val t1 = xs.slice(lead_count(xs), length(xs))
    t1.slice(0, length(t1) - lead_count(rev(t1)))
  }

  pure def tail_of(d: List[int], pp: int): List[int] = d.slice(pp, length(d))

  pure def sel_lo(s: St): int = imin(s.anchor, s.selHead)
  pure def sel_hi(s: St): int = imax(s.anchor, s.selHead)

  val cur: St = {
    doc: doc, p: p, anchor: anchor, selHead: selHead, focused: focused, mode: mode, owner: owner,
    phase: phase, live: live, next_serial: next_serial, issued: issued, accepted: accepted,
    hist: hist, browse: browse, draft: draft, spans: spans, last_del: last_del,
  }

  pure def with_doc(s: St, nd: List[int], caret: int): St =
    { ...s, doc: nd, anchor: caret, selHead: caret }

  // Edit guard shared by every raw replacement: Ready, focused, not under Hop.
  val edit_ok: bool = phase == "ready" and focused and owner != "hop"

  // ----- emission -----

  action emit(o: str, inp: List[int], ok_: bool, em: bool, n: St): bool = all {
    op' = o,
    input' = inp,
    ok' = ok_,
    emitted' = em,
    doc' = n.doc,
    p' = n.p,
    anchor' = n.anchor,
    selHead' = n.selHead,
    focused' = n.focused,
    mode' = n.mode,
    owner' = n.owner,
    phase' = n.phase,
    live' = n.live,
    next_serial' = n.next_serial,
    issued' = n.issued,
    accepted' = n.accepted,
    hist' = n.hist,
    browse' = n.browse,
    draft' = n.draft,
    spans' = n.spans,
    last_del' = n.last_del,
    pre_doc' = doc,
    pre_p' = p,
    pre_anchor' = anchor,
    pre_head' = selHead,
    pre_phase' = phase,
    pre_live' = live,
    pre_issued' = issued,
    pre_accepted' = accepted,
    pre_hist' = hist,
    pre_spans' = spans,
  }

  action init: bool = all {
    op' = "init",
    input' = List(),
    ok' = true,
    emitted' = false,
    doc' = List(),
    p' = 0,
    anchor' = 0,
    selHead' = 0,
    focused' = true,
    mode' = "insert",
    owner' = "ordinary",
    phase' = "ready",
    live' = 0,
    next_serial' = 1,
    issued' = 0,
    accepted' = 0,
    hist' = List(),
    browse' = -1,
    draft' = List(),
    spans' = List(),
    last_del' = 0,
    pre_doc' = List(),
    pre_p' = 0,
    pre_anchor' = 0,
    pre_head' = 0,
    pre_phase' = "ready",
    pre_live' = 0,
    pre_issued' = 0,
    pre_accepted' = 0,
    pre_hist' = List(),
    pre_spans' = List(),
  }

  // ----- actions -----

  action focus_a(b: bool): bool = {
    val changed = phase != "closed" and b != focused
    val n0: St = { ...cur, focused: b }
    val n: St = if (not(changed)) cur else if (b) n0 else { ...n0, owner: "ordinary" }
    emit("focus", List(if (b) 1 else 0), changed, false, n)
  }

  action type_a(f: int): bool = {
    val ins = FIX.nth(f)
    val lo = imax(sel_lo(cur), p)
    val hi = imax(sel_hi(cur), p)
    val good = edit_ok and mode == "insert" and length(ins) > 0 and FIX_OK.nth(f)
    val n: St =
      if (good) { ...with_doc(cur, splice(doc, lo, hi, ins), lo + length(ins)), browse: -1, draft: List() }
      else cur
    all {
      length(doc) <= DOC_LIMIT,
      emit("type", List(f), good, false, n),
    }
  }

  action replace_a(f: int, t: int, fx: int): bool = {
    val ins = FIX.nth(fx)
    val good = edit_ok and p <= f and f <= t and t <= length(doc) and is_b(doc, f) and is_b(doc, t) and FIX_OK.nth(fx)
    val n: St =
      if (good) { ...with_doc(cur, splice(doc, f, t, ins), f + length(ins)), browse: -1, draft: List() }
      else cur
    all {
      length(doc) <= DOC_LIMIT,
      emit("replace", List(f, t, fx), good, false, n),
    }
  }

  action select_a(a: int, h: int): bool = {
    val na = floor_b(doc, a)
    val nh = floor_b(doc, h)
    val changed = phase != "closed" and (na != anchor or nh != selHead)
    val new_owner = if (owner == "hop") "ordinary" else owner
    val n: St = if (changed) { ...cur, anchor: na, selHead: nh, owner: new_owner } else cur
    emit("select", List(a, h), changed, false, n)
  }

  action backspace_a: bool = {
    val is_empty = anchor == selHead
    val prev = if (selHead > 0) floor_b(doc, selHead - 1) else 0
    val lo = if (is_empty) imax(prev, p) else imax(sel_lo(cur), p)
    val hi = if (is_empty) selHead else imax(sel_hi(cur), p)
    val good = edit_ok and mode == "insert" and not(is_empty and selHead <= p) and lo < hi
    val n: St =
      if (good) { ...with_doc(cur, splice(doc, lo, hi, List()), lo), browse: -1, draft: List() }
      else cur
    emit("backspace", List(), good, false, n)
  }

  // k: 0 normal (selection unchanged), 1 insert (i), 2 append (A, caret to EOF)
  action mode_a(k: int): bool = {
    val allowed = phase != "closed" and owner == "ordinary" and (k == 0 or focused)
    val good = if (k == 0) (allowed and mode == "insert") else allowed
    val target = if (k == 2) length(doc) else imin(imax(selHead, p), length(doc))
    val n: St =
      if (not(good)) cur
      else if (k == 0) { ...cur, mode: "normal" }
      else { ...cur, mode: "insert", anchor: target, selHead: target }
    emit("mode", List(k), good, false, n)
  }

  // dir: 0 Up (older), 1 Down (newer)
  action hist_a(dir: int): bool = {
    val n_h = length(hist)
    val first = browse == -1
    val up_idx = if (first) n_h - 1 else imax(browse - 1, 0)
    val dn_restore = browse >= 0 and browse + 1 >= n_h
    val dn_idx = browse + 1
    val good = edit_ok and mode == "insert" and n_h > 0 and (dir == 0 or browse >= 0)
    val idx = if (dir == 0) up_idx else dn_idx
    val recalled = if (dir == 1 and dn_restore) draft else hist.nth(imax(imin(idx, n_h - 1), 0))
    val nd = splice(doc, p, length(doc), recalled)
    val base: St = with_doc(cur, nd, p + length(recalled))
    val saved = if (first) tail_of(doc, p) else draft
    val n: St =
      if (not(good)) cur
      else if (dir == 0) { ...base, browse: up_idx, draft: saved }
      else if (dn_restore) { ...base, browse: -1, draft: List() }
      else { ...base, browse: dn_idx }
    emit("history", List(dir), good, false, n)
  }

  action submit_a(d: int): bool = {
    val fresh = d > last_del
    val elig = fresh and phase == "ready" and focused and owner == "ordinary" and mode == "insert"
    val cmd = trim_ws(tail_of(doc, p))
    val lastd = if (fresh) d else last_del
    val blank_doc = doc.append(10).concat(PROMPT)
    val run_doc = doc.append(10)
    val n: St =
      if (not(elig)) { ...cur, last_del: lastd }
      else if (length(cmd) == 0)
        { ...with_doc(cur, blank_doc, length(blank_doc)), p: length(blank_doc), browse: -1, draft: List(), last_del: lastd }
      else
        { ...with_doc(cur, run_doc, length(run_doc)), p: length(run_doc), phase: "running", live: next_serial,
          next_serial: next_serial + 1, issued: issued + 1, hist: hist.append(cmd), browse: -1, draft: List(),
          last_del: lastd }
    all {
      length(doc) <= DOC_LIMIT,
      length(hist) <= 3,
      emit("submit", List(d), elig, elig and length(cmd) > 0, n),
    }
  }

  // kind: 1 Run (the live kind), 2 Change_Dir (a wrong kind)
  action complete_a(serial: int, kind: int, out: int): bool = {
    val good = phase == "running" and serial == live and kind == 1
    val o = OUT.nth(out)
    val clean = if (length(o) > 0 and o.nth(length(o) - 1) != 10) o.append(10) else o
    val nd = doc.concat(clean).concat(PROMPT)
    val sp = if (OUT_SPAN.nth(out)) spans.append(length(doc)).append(length(doc) + 1).append(1) else spans
    val n: St =
      if (good)
        { ...with_doc(cur, nd, length(nd)), p: length(nd), phase: "ready", live: 0, accepted: accepted + 1,
          mode: "insert", owner: "ordinary", browse: -1, draft: List(), spans: sp }
      else cur
    all {
      length(doc) <= DOC_LIMIT,
      emit("complete", List(serial, kind, out), good, false, n),
    }
  }

  action cancel_a: bool = {
    val good = phase == "running"
    val n: St = if (good) { ...cur, phase: "cancelling" } else cur
    emit("cancel", List(), good, good, n)
  }

  action retire_a(serial: int): bool = {
    val good = phase == "cancelling" and serial == live
    val nd = doc.concat(CANCELLED).append(10).concat(PROMPT)
    val sp = spans.append(length(doc)).append(length(doc) + length(CANCELLED)).append(1)
    val n: St =
      if (good)
        { ...with_doc(cur, nd, length(nd)), p: length(nd), phase: "ready", live: 0, accepted: accepted + 1,
          mode: "insert", owner: "ordinary", browse: -1, draft: List(), spans: sp }
      else cur
    all {
      length(doc) <= DOC_LIMIT,
      emit("retire", List(serial), good, false, n),
    }
  }

  action close_a: bool = {
    val good = phase != "closed"
    val stop = phase == "running" or phase == "cancelling"
    val n: St = if (good) { ...cur, phase: "closed", live: 0, owner: "ordinary", focused: false } else cur
    emit("close", List(), good, stop, n)
  }

  // o: 1 Hop, 2 Composing
  action begin_a(o: int): bool = {
    val base_ok = phase != "closed" and focused and owner == "ordinary"
    val good = base_ok and (if (o == 1) mode == "normal" else (phase == "ready" and mode == "insert"))
    val new_owner = if (o == 1) "hop" else "composing"
    val n: St = if (good) { ...cur, owner: new_owner } else cur
    emit("begin", List(o), good, false, n)
  }

  action end_a: bool = {
    val good = owner != "ordinary"
    val n: St = if (good) { ...cur, owner: "ordinary" } else cur
    emit("end", List(), good, false, n)
  }

  // stale = 1 delivers the jump against an older document revision
  action jump_a(b: int, stale: int): bool = {
    val is_hop = owner == "hop"
    val good = is_hop and phase != "closed" and focused and stale == 0 and b <= length(doc) and is_b(doc, b)
    val n: St =
      if (good) { ...cur, anchor: b, selHead: b, owner: "ordinary" }
      else if (is_hop) { ...cur, owner: "ordinary" }
      else cur
    emit("jump", List(b, stale), good, false, n)
  }

  // ----- nondeterministic wrappers -----

  action focus_any: bool = {
    nondet b = Set(true, false).oneOf()
    focus_a(b)
  }

  action type_any: bool = {
    nondet f = 1.to(7).oneOf()
    type_a(f)
  }

  action replace_any: bool = {
    nondet a = OFFS.oneOf()
    nondet b = OFFS.oneOf()
    nondet fx = 0.to(7).oneOf()
    replace_a(a, b, fx)
  }

  action select_any: bool = {
    nondet a = OFFS.oneOf()
    nondet h = OFFS.oneOf()
    select_a(a, h)
  }

  action mode_any: bool = {
    nondet k = 0.to(2).oneOf()
    mode_a(k)
  }

  action hist_any: bool = {
    nondet d = 0.to(1).oneOf()
    hist_a(d)
  }

  action submit_any: bool = {
    nondet d = 0.to(4).oneOf()
    submit_a(d)
  }

  action complete_any: bool = {
    nondet sr = 0.to(4).oneOf()
    nondet kd = 1.to(2).oneOf()
    nondet o = 0.to(3).oneOf()
    complete_a(sr, kd, o)
  }

  action retire_any: bool = {
    nondet sr = 0.to(4).oneOf()
    retire_a(sr)
  }

  action begin_any: bool = {
    nondet o = 1.to(2).oneOf()
    begin_a(o)
  }

  action jump_any: bool = {
    nondet b = OFFS.oneOf()
    nondet st = 0.to(1).oneOf()
    jump_a(b, st)
  }

  action step = any {
    focus_any,
    type_any,
    replace_any,
    select_any,
    backspace_a,
    mode_any,
    hist_any,
    submit_any,
    complete_any,
    cancel_a,
    retire_any,
    close_a,
    begin_any,
    end_a,
    jump_any,
  }

  // ----- independent invariants -----

  val n_doc: int = length(doc)

  val inv_bounds: bool = and {
    0 <= p,
    p <= n_doc,
    anchor >= 0,
    anchor <= n_doc,
    selHead >= 0,
    selHead <= n_doc,
    is_b(doc, p),
    is_b(doc, anchor),
    is_b(doc, selHead),
  }

  // At most one live identity, always below next_serial; conservation of requests.
  val inv_identity: bool = and {
    phase == "ready" implies live == 0,
    phase == "closed" implies live == 0,
    (phase == "running" or phase == "cancelling") implies (live > 0 and live < next_serial),
    next_serial == issued + 1,
    issued >= accepted,
    (issued <= accepted + 1) or phase == "closed",
    (phase == "running" or phase == "cancelling") implies p == n_doc,
  }

  val inv_focus: bool = and {
    not(focused) implies owner == "ordinary",
    owner == "hop" implies mode == "normal",
    owner == "composing" implies (mode == "insert" and phase == "ready"),
  }

  // Every edit operation keeps D[0:P] and P; a rejected one changes nothing.
  val is_edit: bool = op == "type" or op == "replace" or op == "backspace"

  val inv_containment: bool = and {
    (is_edit and ok) implies (p == pre_p and doc.slice(0, pre_p) == pre_doc.slice(0, pre_p)),
    (is_edit and not(ok)) implies (doc == pre_doc and anchor == pre_anchor and selHead == pre_head),
    (is_edit and ok) implies phase == "ready",
  }

  // Only a fresh explicit submit emits work; history grows once per accepted
  // nonempty command and never otherwise.
  val inv_authority: bool = and {
    (op == "submit" and emitted) implies (pre_phase == "ready" and phase == "running" and issued == pre_issued + 1),
    (emitted and op != "submit") implies (op == "cancel" or op == "close"),
    (op != "submit") implies issued == pre_issued,
    (op == "submit" and emitted) implies length(hist) == length(pre_hist) + 1,
    (op != "submit") implies hist == pre_hist,
    (op == "submit" and not(emitted)) implies hist == pre_hist,
  }

  val inv_history: bool = and {
    browse == -1 or (browse >= 0 and browse < length(hist)),
    browse == -1 implies draft == List(),
    (op == "history" and ok) implies p == pre_p,
    (op == "history" and ok) implies doc.slice(0, pre_p) == pre_doc.slice(0, pre_p),
  }

  // Stale, duplicate, wrong-kind, wrong-phase and post-close results change nothing.
  val inv_stale: bool =
    ((op == "complete" or op == "retire") and not(ok)) implies and {
      doc == pre_doc,
      p == pre_p,
      phase == pre_phase,
      live == pre_live,
      issued == pre_issued,
      accepted == pre_accepted,
      hist == pre_hist,
      spans == pre_spans,
    }

  val inv_closed: bool =
    pre_phase == "closed" implies and {
      phase == "closed",
      doc == pre_doc,
      issued == pre_issued,
      live == 0,
      not(emitted),
    }

  // Flattened triples [start, end, pen]. Both SGR 31 and the cancellation
  // diagnostic require indexed red, default background and no attributes.
  val inv_spans: bool = and {
    length(spans) % 3 == 0,
    range(0, length(spans) / 3).foldl(true, (acc, i) =>
      acc and spans.nth(3 * i) < spans.nth(3 * i + 1) and spans.nth(3 * i + 1) <= n_doc and
      spans.nth(3 * i + 2) == 1 and
      (i == 0 or spans.nth(3 * i - 2) <= spans.nth(3 * i))),
  }

  val safe: bool = and {
    inv_bounds,
    inv_identity,
    inv_focus,
    inv_containment,
    inv_authority,
    inv_history,
    inv_stale,
    inv_closed,
    inv_spans,
  }

  // ----- named runs (each starts at init and is exported as <name>.itf.json) -----

  // After one completed command P = 17: "a\n" + "ok\n" + the 12-byte prompt.
  run guardTest =
    init
      .then(type_a(1))
      .then(submit_a(1))
      .then(complete_a(1, 1, 1))
      .then(replace_a(0, 1, 1))
      .expect(safe and not(ok) and p == 17 and doc == pre_doc)
      .then(type_a(2))
      .then(replace_a(17, 19, 1))
      .expect(safe and ok and tail_of(doc, p) == List(97))
      .then(replace_a(18, 18, 6))
      .expect(safe and not(ok) and tail_of(doc, p) == List(97))

  run draftTest =
    init
      .then(type_a(1))
      .then(submit_a(1))
      .then(complete_a(1, 1, 1))
      .then(type_a(4))
      .then(hist_a(0))
      .expect(safe and ok and tail_of(doc, p) == List(97) and draft == List(240, 159, 152, 128) and browse == 0)
      .then(hist_a(0))
      .expect(safe and browse == 0 and tail_of(doc, p) == List(97))
      .then(hist_a(1))
      .expect(safe and browse == -1 and tail_of(doc, p) == List(240, 159, 152, 128) and draft == List())

  run submitOnceTest =
    init
      .then(type_a(1))
      .then(submit_a(1))
      .expect(safe and ok and emitted and issued == 1 and phase == "running")
      .then(submit_a(2))
      .expect(safe and not(ok) and not(emitted) and issued == 1)
      .then(complete_a(1, 1, 0))
      .then(type_a(2))
      .then(submit_a(2))
      .expect(safe and not(ok) and issued == 1)
      .then(submit_a(3))
      .expect(safe and ok and emitted and issued == 2 and length(hist) == 2)

  run focusTest =
    init
      .then(type_a(1))
      .then(focus_a(false))
      .then(type_a(2))
      .expect(safe and not(ok) and tail_of(doc, p) == List(97))
      .then(submit_a(1))
      .expect(safe and not(ok) and issued == 0)
      .then(focus_a(true))
      .then(mode_a(0))
      .then(begin_a(1))
      .expect(safe and ok and owner == "hop")
      .then(focus_a(false))
      .expect(safe and owner == "ordinary")
      .then(focus_a(true))
      .then(submit_a(2))
      .expect(safe and not(ok) and mode == "normal" and issued == 0)

  run cancelTest =
    init
      .then(type_a(1))
      .then(submit_a(1))
      .then(cancel_a)
      .expect(safe and ok and emitted and phase == "cancelling")
      .then(complete_a(1, 1, 1))
      .expect(safe and not(ok) and phase == "cancelling")
      .then(submit_a(2))
      .expect(safe and not(ok) and issued == 1)
      .then(retire_a(1))
      .expect(safe and ok and phase == "ready" and accepted == 1 and length(spans) == 3 and mode == "insert")
      .then(retire_a(1))
      .expect(safe and not(ok))

  run staleTest =
    init
      .then(type_a(1))
      .then(submit_a(1))
      .then(complete_a(2, 1, 1))
      .expect(safe and not(ok) and phase == "running")
      .then(complete_a(1, 2, 1))
      .expect(safe and not(ok) and phase == "running")
      .then(complete_a(1, 1, 3))
      .expect(safe and ok and phase == "ready" and length(spans) == 3)
      .then(complete_a(1, 1, 3))
      .expect(safe and not(ok))
      .then(type_a(2))
      .then(submit_a(2))
      .expect(safe and ok and emitted and live == 2)
      .then(complete_a(1, 1, 1))
      .expect(safe and not(ok) and phase == "running" and live == 2)

  run completeFirstTest =
    init
      .then(type_a(3))
      .then(submit_a(1))
      .then(complete_a(1, 1, 2))
      .expect(safe and ok and phase == "ready")
      .then(cancel_a)
      .expect(safe and not(ok) and not(emitted) and phase == "ready")
      .then(retire_a(1))
      .expect(safe and not(ok) and accepted == 1)

  run closeTest =
    init
      .then(type_a(1))
      .then(submit_a(1))
      .then(close_a)
      .expect(safe and ok and emitted and phase == "closed" and live == 0)
      .then(complete_a(1, 1, 1))
      .expect(safe and not(ok))
      .then(type_a(2))
      .expect(safe and not(ok))
      .then(close_a)
      .expect(safe and not(ok) and not(emitted))
}
