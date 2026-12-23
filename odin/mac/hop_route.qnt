// Bounded, implementation-independent model of Hop in the native macOS editor
// (odin/mac/hop_route, odin/mac/hop_host.odin). Written from the reviewed contract in
// hop_docs/design.md and ../hop/design.md, not from the Odin source.
//
// Fixture document (bounded): row 0 is `n` words "x x ... x" (bytes 0, 2, ..., 2n-2, newline
// at 2n-1); with `m == 1` a second row "x" starts at byte 2n. Word targets and Char targets
// for the query "x" are the x bytes; Line targets are the row starts; the query "y" matches
// nothing. Targets are ranked by row distance, column distance, forward before backward and
// byte, from the collapsed selection. Labels are one digit (at most four targets), the
// default alphabet begins "a s d g": tokens k0..k3 are those keys, kz is a key without label.
//
// One directed witness (rustNarrowTest) uses n = 28, where the Rust label policy differs from
// the bounded one: literal one key labels for the 25 nearest targets, then "ja" and "js".
// `kj` is a plain j. The random domain stays n in 1..3, where `used` and `suffix` are
// constant (0 and empty).
//
// Key tokens (a token is a complete NSEvent in the replay):
//   chords    cmd-j (Word)  cmd-sj (Line)  cmd-cj (Char)  cmd-csj (Char, cursor row only)
//   scalars   x y (query text) k0 k1 k2 k3 (label keys) kz (no label)
//   others    esc  multi (two scalars)  dead (no characters)
//   commands  cmd-s (mapped: runs once)  cmd-y (unknown)  cmd-oj (Option makes it no chord)
// Every token reaches Hop through one delivery; `rep` marks an auto-repeat and `nest` a nested
// or busy delivery. Facts: foc (window active and scene focus), mark (live composition) and
// vimok (the Vim state allows a start).
//
// Per key step the model derives the owner counts oh (Hop start, feed or cancellation owner),
// oe (the ordinary editor, Gekko, Vim or the superclass) and oc (a mapped command), whether
// the delivery was consumed, whether the presentation changed (vis) and whether a jump moved
// the selection (jmp). Frames are tokens: draw pushes the damage generation it was encoded
// at, completion pops the oldest and may clear the dirty flag only for the latest frame at
// the newest generation.
//
// Command keys are modeled as the performKeyEquivalent: delivery: an unknown Command combination
// (cmd-y, cmd-oj) ends Hop and then stays with the superclass (oe = 1, not consumed). A direct
// keyDown: of the same unknown combination (a delivery that bypassed the equivalent) is
// swallowed by the host instead (oe = 0, consumed) so it can never become a label or text;
// hop_native_test.odin covers that difference, the replay drives the equivalent model.
//
// Not modeled: label depth above one except the directed 28-word witness (pixel tests at 1x
// and 2x cover narrowed suffixes), GPU
// contents (separate pixel tests), scroll geometry, event conversion failures (host tests).
module hop_route {
  type S = {
    foc: bool, // window active and scene focus on the editor
    mark: bool, // live composition mark
    vimok: bool, // Vim state allows a start
    ph: int, // 0 Idle, 1 Await_Query, 2 Choosing
    kd: int, // 0 Word, 1 Line, 2 Char (0 while Idle)
    ro: bool, // cursor-row-only Char
    live: int, // remaining labels while Choosing
    fresh: bool, // the session still matches revision, selection and layout
    rk: List[int], // ranked target bytes while Choosing
    pr: bool, // the Char prompt is shown
    n: int, // x words on row 0
    m: int, // 1 when row 1 ("x") exists
    sel: int, // collapsed selection byte
    rev: int, // document revision
    hist: int, // history entries
    fr: List[int], // damage generation of every outstanding frame, oldest first
    gen: int, // presentation damage generation
    dirty: bool, // presentation stale
    own: str, // key token whose first press Hop consumed
    cmds: int, // mapped commands run
    geo: bool, // the committed geometry is stale (the revision changed): a start prepares first
    used: int, // label scalars consumed (only the 28-word witness)
    suffix: List[int], // per live label in rank order: scalar count, then scalars (28 words)
  }

  type R = { s: S, oh: int, oe: int, oc: int, cons: bool, vis: bool, jmp: bool, prp: bool }

  var op: str
  var k: str
  var rep: bool
  var nest: bool
  // The fixture chosen by `init`, recorded in every post-state.
  var in_n: int
  var in_m: int
  var in_s: int
  var in_f: bool
  var st: S
  var pre: S
  var oh: int
  var oe: int
  var oc: int
  var cons: bool
  var vis: bool
  var jmp: bool
  var prp: bool

  pure val CHORDS: Set[str] = Set("cmd-j", "cmd-sj", "cmd-cj", "cmd-csj")
  pure val SCALARS: Set[str] = Set("x", "y", "k0", "k1", "k2", "k3", "kz")
  pure val BADS: Set[str] = Set("multi", "dead")
  pure val CMDK: Set[str] = Set("cmd-s", "cmd-y", "cmd-oj")
  pure val KEYS: Set[str] =
    Set("cmd-j", "cmd-sj", "cmd-cj", "cmd-csj", "x", "y", "k0", "k1", "k2", "k3", "kz", "multi", "dead", "cmd-s", "cmd-y", "cmd-oj", "esc")
  pure val CANCEL_OPS: Set[str] = Set("blur", "resize", "pointer", "wheel")

  pure val ZERO: S = {
    foc: false, mark: false, vimok: true, ph: 0, kd: 0, ro: false, live: 0, fresh: true, rk: List(), pr: false,
    n: 1, m: 0, sel: 0, rev: 0, hist: 0, fr: List(), gen: 0, dirty: false, own: "", cmds: 0, geo: false,
    used: 0, suffix: List(),
  }
  pure val NO_R: R = { s: ZERO, oh: 0, oe: 0, oc: 0, cons: false, vis: false, jmp: false, prp: false }

  // ----- fixture geometry -----

  pure def pts(n: int, m: int): List[int] = {
    val a = range(0, n).foldl(List(), (acc, i) => acc.append(2 * i))
    if (m == 1) a.append(2 * n) else a
  }
  pure def row_of(n: int, b: int): int = if (b < 2 * n) 0 else 1
  pure def col_of(n: int, b: int): int = if (b < 2 * n) b else 0
  pure def iabs(x: int): int = if (x < 0) -x else x
  pure def rkey(n: int, sel: int, b: int): int =
    ((iabs(row_of(n, b) - row_of(n, sel)) * 100 + iabs(col_of(n, b) - col_of(n, sel))) * 2 + (if (b < sel) 1 else 0)) * 100 + b
  pure def at_rank(l: List[int], n: int, sel: int, r: int): int =
    l.foldl(-1, (acc, b) => if (l.foldl(0, (c, x) => if (rkey(n, sel, x) < rkey(n, sel, b)) c + 1 else c) == r) b else acc)
  pure def ranked(l: List[int], n: int, sel: int): List[int] =
    range(0, length(l)).foldl(List(), (acc, r) => acc.append(at_rank(l, n, sel, r)))

  pure def cand(n: int, m: int, kind: int, q: str): List[int] =
    if (kind == 1) (if (m == 1) List(0, 2 * n) else List(0))
    else if (kind == 0) pts(n, m)
    else if (q == "x") pts(n, m)
    else List()

  pure def tgt(s: S, kind: int, rowonly: bool, q: str): List[int] = {
    // A target under the caret is never a destination (hop.scan.candidate).
    val c = cand(s.n, s.m, kind, q).select(b => b != s.sel)
    val f = if (rowonly) c.select(b => row_of(s.n, b) == row_of(s.n, s.sel)) else c
    ranked(f, s.n, s.sel)
  }

  // ----- the 28-word Rust-policy witness -----

  // Labels "asdghklqwertyuiopzxcvbnmf", "ja" and "js", each as its length then its Unicode
  // scalars. Literal values from the reviewed policy table, never derived.
  pure val RUST_SUFFIX: List[int] = List(
    1, 97, 1, 115, 1, 100, 1, 103, 1, 104, 1, 107, 1, 108, 1, 113, 1, 119, 1, 101, 1, 114, 1, 116,
    1, 121, 1, 117, 1, 105, 1, 111, 1, 112, 1, 122, 1, 120, 1, 99, 1, 118, 1, 98, 1, 110, 1, 109,
    1, 102, 2, 106, 97, 2, 106, 115,
  )
  // After a plain j: "a" and "s" on the two farthest targets.
  pure val RUST_NARROWED: List[int] = List(1, 97, 1, 115)

  // ----- session transitions -----

  pure def idle_s(s: S): S =
    { ...s, ph: 0, kd: 0, ro: false, live: 0, fresh: true, rk: List(), pr: false, used: 0, suffix: List() }

  pure def vis_of(a: S, b: S): bool = a.ph != b.ph or a.kd != b.kd or a.ro != b.ro or a.live != b.live

  pure def enter(s: S, kind: int, ro: bool, t: List[int]): { s: S, jmp: bool } =
    if (length(t) == 0) { s: idle_s(s), jmp: false }
    else if (length(t) == 1) { s: { ...idle_s(s), sel: nth(t, 0) }, jmp: true }
    else { s: { ...s, ph: 2, kd: kind, ro: ro, live: length(t), fresh: true, rk: t, pr: false, used: 0,
      suffix: if (s.n == 28) RUST_SUFFIX else List() }, jmp: false }

  pure def begin(s: S, key: str): { s: S, jmp: bool } = {
    val b = idle_s(s)
    val kind = if (key == "cmd-j") 0 else if (key == "cmd-sj") 1 else 2
    val ro = key == "cmd-csj"
    if (kind == 2) { s: { ...b, ph: 1, kd: 2, ro: ro, pr: true }, jmp: false }
    else enter(b, kind, false, tgt(b, kind, false, ""))
  }

  pure def label_ix(key: str): int =
    if (key == "k0") 0 else if (key == "k1") 1 else if (key == "k2") 2 else if (key == "k3") 3 else -1

  pure def jump_to(s: S, b: int): { s: S, jmp: bool } = { s: { ...idle_s(s), sel: b }, jmp: true }

  // The 28-word labels. At depth zero "a" jumps to byte 2 and "j" is the pending prefix (the
  // other first keys are not driven); behind "j", "a" is byte 52 and "s" is byte 54.
  pure def rust_feed(s: S, key: str): { s: S, jmp: bool } =
    if (s.used == 0) {
      if (key == "kj") { s: { ...s, used: 1, live: 2, rk: List(52, 54), suffix: RUST_NARROWED }, jmp: false }
      else if (key == "k0") jump_to(s, 2)
      else { s: idle_s(s), jmp: false }
    }
    else if (key == "k0") jump_to(s, 52)
    else if (key == "k1") jump_to(s, 54)
    else { s: idle_s(s), jmp: false }

  pure def feed(s: S, key: str): { s: S, jmp: bool } =
    if (not(s.fresh)) { s: idle_s(s), jmp: false }
    else if (s.ph == 1) {
      val b = idle_s(s)
      enter(b, 2, s.ro, tgt(b, 2, s.ro, if (key == "x") "x" else "?"))
    }
    else if (s.n == 28) rust_feed(s, key)
    else {
      val i = label_ix(key)
      if (i >= 0 and i < s.live) { s: { ...idle_s(s), sel: nth(s.rk, i) }, jmp: true }
      else { s: idle_s(s), jmp: false }
    }

  // Drops a session that no longer matches the live facts (edit, selection, permission).
  pure def sync_s(s: S): S =
    if (s.ph != 0 and (not(s.fresh) or s.mark or not(s.vimok))) idle_s(s) else s

  // ----- one key delivery: one owner -----

  pure def result(s0: S, ns: S, oh: int, oe: int, oc: int, cons: bool, jmp: bool): R = {
    val v = vis_of(s0, ns) or (jmp and ns.sel != s0.sel)
    {
      s: { ...ns, gen: ns.gen + (if (v) 1 else 0), dirty: ns.dirty or v, cmds: ns.cmds + oc },
      oh: oh, oe: oe, oc: oc, cons: cons, vis: v, jmp: jmp, prp: false,
    }
  }

  pure def go(s: S, key: str, rp: bool, ne: bool): R = {
    val avail = s.foc and not(ne)
    val orep = rp and s.own != "" and s.own == key
    // The consumed-key guard is released by a fresh press only when the delivery is available:
    // a blurred, nested or busy delivery mutates nothing of Hop's, the guard included.
    val s0 = if (rp or not(avail)) s else { ...s, own: "" }
    val act = s.ph != 0
    val cs = if (rp) 0 else 1
    if (not(avail)) result(s0, s0, 0, 1, 0, false, false) // nothing of Hop's runs; the editor path continues
    else if (orep) result(s0, s0, 0, 0, 0, true, false)
    else if (CHORDS.contains(key)) {
      if (rp) result(s0, s0, 0, 0, 0, true, false)
      else if (s.mark or not(s.vimok)) {
        if (act) result(s0, { ...idle_s(s0), own: key }, 1, 0, 0, true, false)
        else result(s0, { ...s0, own: key }, 0, 0, 0, true, false) // refused, consumed
      } else {
        // The host makes the committed geometry current first: a stale revision prepares,
        // which advances the damage generation and leaves the presentation dirty.
        val sp = if (s0.geo) { ...s0, geo: false, gen: s0.gen + 1, dirty: true } else s0
        val r = begin(sp, key)
        val rr = result(sp, { ...r.s, own: key }, 1, 0, 0, true, r.jmp)
        { ...rr, prp: s0.geo }
      }
    }
    else if (not(act)) {
      // A held S never saves twice: the repeat is consumed without running the command.
      if (key == "cmd-s") result(s0, s0, 0, 0, cs, true, false)
      else result(s0, s0, 0, 1, 0, false, false)
    }
    else if (CMDK.contains(key)) {
      // Another Command cancels Hop first, then the ordinary mapping runs once. An unknown
      // combination stays with the superclass (an ordinary, unconsumed delivery).
      if (key == "cmd-s") result(s0, idle_s(s0), 0, 0, cs, true, false)
      else result(s0, idle_s(s0), 0, 1, 0, false, false)
    }
    else if (key == "esc" or BADS.contains(key)) result(s0, { ...idle_s(s0), own: key }, 1, 0, 0, true, false)
    else if (not(s.mark) and s.vimok) {
      val r = feed(s0, key)
      result(s0, { ...r.s, own: key }, 1, 0, 0, true, r.jmp)
    }
    else result(s0, { ...idle_s(s0), own: key }, 1, 0, 0, true, false) // permission lost: cancel, never feed
  }

  action emit(o: str, key: str, rp: bool, ne: bool, ns: S, r: R): bool = all {
    op' = o,
    k' = key,
    rep' = rp,
    nest' = ne,
    in_n' = in_n,
    in_m' = in_m,
    in_s' = in_s,
    in_f' = in_f,
    st' = ns,
    pre' = st,
    oh' = r.oh,
    oe' = r.oe,
    oc' = r.oc,
    cons' = r.cons,
    vis' = r.vis,
    jmp' = r.jmp,
    prp' = r.prp,
  }

  action initWith(n: int, m: int, s0: int, f: bool): bool = {
    val s = { ...ZERO, n: n, m: m, sel: s0, foc: f }
    all {
      op' = "init",
      k' = "",
      rep' = false,
      nest' = false,
      in_n' = n,
      in_m' = m,
      in_s' = s0,
      in_f' = f,
      st' = s,
      pre' = s,
      oh' = 0,
      oe' = 0,
      oc' = 0,
      cons' = false,
      vis' = false,
      jmp' = false,
      prp' = false,
    }
  }

  action init = {
    nondet n = 1.to(3).oneOf()
    nondet m = 0.to(1).oneOf()
    nondet ix = 0.to(3).oneOf()
    nondet f = Set(true, false).oneOf()
    val p = pts(n, m)
    initWith(n, m, nth(p, ix % length(p)), f)
  }

  action keyA(key: str, rp: bool, ne: bool): bool = {
    val r = go(st, key, rp, ne)
    emit("key", key, rp, ne, r.s, r)
  }

  action act_key = {
    nondet key = KEYS.oneOf()
    nondet rp = Set(false, true).oneOf()
    nondet ne = Set(false, true).oneOf()
    keyA(key, rp, ne)
  }

  // Facts supplied by the platform.
  action setMark(on: bool): bool = {
    // A composition change cancels Hop first: a stable session never coexists with a mark.
    val ns = { ...idle_s(st), mark: on }
    val v = vis_of(st, ns)
    emit("mark", if (on) "on" else "off", false, false, { ...ns, gen: ns.gen + (if (v) 1 else 0), dirty: ns.dirty or v },
      { ...NO_R, vis: v })
  }
  action act_mark = {
    nondet on = Set(true, false).oneOf()
    setMark(on)
  }

  action setVim(on: bool): bool = {
    emit("vimok", if (on) "on" else "off", false, false, { ...st, vimok: on }, NO_R)
  }
  action act_vim = {
    nondet on = Set(true, false).oneOf()
    setVim(on)
  }

  // Window or scene blur, resize, accepted pointer and wheel cancel before anything else.
  action cancelOp(o: str, foc: bool): bool = {
    val ns = { ...idle_s(st), foc: foc, own: if (o == "blur") "" else st.own }
    val v = vis_of(st, ns)
    emit(o, "", false, false, { ...ns, gen: ns.gen + (if (v) 1 else 0), dirty: ns.dirty or v }, { ...NO_R, vis: v })
  }
  action act_cancel = {
    nondet o = CANCEL_OPS.oneOf()
    cancelOp(o, if (o == "blur") false else st.foc)
  }
  action act_focus = emit("focus", "", false, false, { ...st, foc: true }, NO_R)

  // External document and selection changes: an active session becomes stale until the next
  // feed or draw notices. An equal-text replacement still advances the revision.
  action act_edit = all {
    st.hist < 2,
    emit("edit", "", false, false, { ...st, rev: st.rev + 1, hist: st.hist + 1, fresh: st.ph == 0, geo: true }, NO_R),
  }
  action act_undo = all {
    st.hist > 0,
    emit("undo", "", false, false, { ...st, rev: st.rev + 1, hist: st.hist - 1, fresh: st.ph == 0, geo: true }, NO_R),
  }
  action selectTo(ix: int): bool = {
    val p = pts(st.n, st.m)
    val b = nth(p, ix % length(p))
    // the target byte is part of the action row ("b0".."b6") so a replay can reproduce it
    val tag = if (b == 0) "b0" else if (b == 2) "b2" else if (b == 4) "b4" else "b6"
    emit("select", tag, false, false, { ...st, sel: b, fresh: st.fresh and (st.ph == 0 or b == st.sel) }, NO_R)
  }
  action act_select = {
    nondet ix = 0.to(3).oneOf()
    selectTo(ix)
  }

  // Frames. A draw defers at capacity without a token. Otherwise the controller first drops a
  // stale session (this frame already shows the latest state), then the frame records the
  // generation it was encoded at. An abandoned frame is completed as failed at once.
  action drawA(abandon: bool): bool = {
    val cap = length(st.fr) >= 3
    // A stale committed geometry is prepared first (generation and dirty advance); a
    // deferred draw does neither.
    val sp = if (st.geo) { ...st, geo: false, gen: st.gen + 1, dirty: true } else st
    val s1 = if (cap) st else sync_s(sp)
    if (cap) emit("draw", "", false, false, st, NO_R)
    else if (abandon) emit("draw_abandon", "", false, false, { ...s1, gen: s1.gen + 1, dirty: true }, NO_R)
    else emit("draw", "", false, false, { ...s1, fr: s1.fr.append(s1.gen) }, NO_R)
  }
  action act_draw = {
    nondet ab = Set(false, true).oneOf()
    drawA(ab)
  }
  action completeA(good: bool): bool = {
    val has = length(st.fr) > 0
    val f = if (has) head(st.fr) else -1
    val rest = if (has) tail(st.fr) else List()
    // only the latest frame at the newest damage generation may clear the stale flag
    val clean = good and length(rest) == 0 and f == st.gen
    val ns = if (good) { ...st, fr: rest, dirty: if (clean) false else st.dirty } else { ...st, fr: rest, gen: st.gen + 1, dirty: true }
    all {
      has,
      emit(if (good) "complete" else "complete_fail", "", false, false, ns, NO_R),
    }
  }
  action act_complete = {
    nondet good = Set(true, false).oneOf()
    completeA(good)
  }

  action step = any {
    act_key,
    act_mark,
    act_vim,
    act_cancel,
    act_focus,
    act_edit,
    act_undo,
    act_select,
    act_draw,
    act_complete,
  }

  // ----- independent invariants (review contract) -----
  //
  // Written against `pre`, the recorded inputs and the observed deltas, not by re-running
  // the transition functions above.

  val avail: bool = pre.foc and not(nest)
  val is_key: bool = op == "key"
  val owned_rep: bool = rep and pre.own != "" and pre.own == k
  val calls: int = oh + oe + oc

  // I1: one owner per delivery; Hop-owned input has no edit, Vim or command fallback.
  val inv_owner: bool = and {
    calls <= 1,
    (oh == 1) implies (oe == 0 and oc == 0 and cons),
    (not(is_key)) implies (calls == 0),
  }

  // An unavailable host (blurred, nested or busy) never runs Hop and changes nothing of Hop's.
  val inv_unavailable: bool =
    (is_key and not(avail)) implies
      (oh == 0 and not(vis) and st.ph == pre.ph and st.sel == pre.sel and st.rk == pre.rk and st.live == pre.live and st.own == pre.own)

  // Auto-repeats of the consumed physical key are swallowed without any effect.
  val inv_repeat: bool =
    (is_key and avail and owned_rep) implies (cons and calls == 0 and st.ph == pre.ph and st.sel == pre.sel and st.rk == pre.rk)

  // Chord starts: refused starts are consumed, held starts ignored, accepted starts one owner.
  val inv_start: bool = and {
    (is_key and avail and CHORDS.contains(k) and not(owned_rep) and rep) implies (cons and oh == 0 and st.ph == pre.ph),
    (is_key and avail and CHORDS.contains(k) and not(owned_rep) and not(rep) and (pre.mark or not(pre.vimok))) implies
      (cons and st.ph == 0 and st.sel == pre.sel and not(jmp)),
    (is_key and avail and CHORDS.contains(k) and not(owned_rep) and not(rep) and not(pre.mark) and pre.vimok) implies and {
      oh == 1,
      cons,
      // Char always waits for its query, with the row restriction of its chord
      (k == "cmd-cj" or k == "cmd-csj") implies (st.ph == 1 and st.ro == (k == "cmd-csj") and not(jmp)),
      // Word and Line never wait; labels carry the started kind
      (k == "cmd-j" or k == "cmd-sj") implies (st.ph != 1 and (st.ph == 2 implies st.kd == (if (k == "cmd-j") 0 else 1))),
    },
  }

  // The prompt is shown iff awaiting a character; labels exist iff choosing.
  val inv_phase: bool = and {
    st.ph >= 0 and st.ph <= 2,
    (st.ph == 0) implies (st.live == 0 and length(st.rk) == 0 and not(st.pr) and not(st.ro) and st.kd == 0),
    (st.ph == 1) implies (st.pr and st.live == 0 and length(st.rk) == 0 and st.kd == 2),
    (st.ph == 2) implies (not(st.pr) and st.live >= 2 and st.live == length(st.rk) and st.live <= st.n + st.m),
    st.pr == (st.ph == 1),
  }

  // Hop never edits: bytes and history change only through external edit and undo.
  val inv_no_edit: bool = and {
    st.n == pre.n and st.m == pre.m,
    (op != "edit" and op != "undo") implies (st.rev == pre.rev and st.hist == pre.hist),
  }

  // The selection moves only on a fresh Jump or an external selection.
  val inv_selection: bool = and {
    (st.sel != pre.sel) implies (op == "select" or (is_key and jmp)),
    jmp implies (is_key and oh == 1 and st.ph == 0 and avail and not(pre.mark) and pre.vimok),
    // a jump from a session requires that the session was fresh
    (jmp and pre.ph != 0 and not(CHORDS.contains(k))) implies pre.fresh,
    // a jump lands on a fixture target
    jmp implies pts(st.n, st.m).foldl(false, (a, b) => a or b == st.sel),
  }

  // A stale or permission-lost feed is consumed as a cancellation: no stale movement.
  val inv_stale: bool =
    (is_key and avail and pre.ph != 0 and not(CMDK.contains(k)) and not(CHORDS.contains(k)) and not(owned_rep) and
      (not(pre.fresh) or pre.mark or not(pre.vimok))) implies
      (not(jmp) and st.sel == pre.sel and st.ph == 0 and cons)

  // Cancellation always lands in Idle with labels removed and the selection untouched.
  val inv_cancel: bool = and {
    (op == "blur" or op == "resize" or op == "pointer" or op == "wheel") implies (st.ph == 0 and st.sel == pre.sel and st.rk == List()),
    (is_key and avail and pre.ph != 0 and k == "esc" and not(owned_rep)) implies (st.ph == 0 and st.sel == pre.sel and cons and not(jmp)),
    (is_key and avail and pre.ph != 0 and (k == "multi" or k == "dead") and not(owned_rep)) implies (st.ph == 0 and st.sel == pre.sel and cons),
    // an idle Escape or invalid key belongs to the editor again
    (is_key and avail and pre.ph == 0 and (k == "esc" or k == "multi" or k == "dead") and not(owned_rep)) implies (oe == 1 and oh == 0 and not(cons)),
  }

  // Marks end Hop and refuse starts; the mark fact itself is never altered by a Hop delivery.
  val inv_mark: bool = and {
    (is_key) implies (st.mark == pre.mark),
    // a stable session never coexists with a live mark
    st.mark implies (st.ph == 0),
  }

  // A mapped command runs exactly once and always ends Hop first.
  val inv_command: bool = and {
    (is_key and avail and k == "cmd-s" and not(rep)) implies (oc == 1 and st.ph == 0 and st.cmds == pre.cmds + 1 and cons),
    // a held S is consumed and never runs the command again
    (is_key and avail and k == "cmd-s" and rep) implies (oc == 0 and st.cmds == pre.cmds and cons),
    (st.cmds != pre.cmds) implies (is_key and k == "cmd-s" and oc == 1 and st.cmds == pre.cmds + 1),
    // an unknown Command ends Hop and stays with the superclass: nothing runs, nothing is consumed
    (is_key and avail and (k == "cmd-y" or k == "cmd-oj") and pre.ph != 0) implies (oc == 0 and oe == 1 and st.ph == 0 and not(cons)),
  }

  // Frames and damage: bounded, one generation per visible change, and an older completion
  // never consumes newer damage.
  val inv_frames: bool = and {
    length(st.fr) <= 3,
    (op == "draw" and length(pre.fr) < 3) implies (length(st.fr) == length(pre.fr) + 1 and nth(st.fr, length(st.fr) - 1) == st.gen),
    (op == "draw" and length(pre.fr) >= 3) implies (st == pre),
    (op == "complete" or op == "complete_fail") implies (length(st.fr) == length(pre.fr) - 1 and st.fr == tail(pre.fr)),
    (op != "draw" and op != "complete" and op != "complete_fail" and op != "draw_abandon") implies (st.fr == pre.fr),
  }
  val inv_damage: bool = and {
    // one generation per visible change, one more when the start had to prepare first
    (is_key or op == "mark" or CANCEL_OPS.contains(op)) implies
      (st.gen == pre.gen + (if (vis) 1 else 0) + (if (prp) 1 else 0)),
    (vis or prp) implies st.dirty,
    prp implies (is_key and CHORDS.contains(k) and pre.geo and not(st.geo) and oh == 1),
    (st.geo and not(pre.geo)) implies (op == "edit" or op == "undo"),
    (pre.geo and not(st.geo)) implies (prp or (op == "draw" and length(pre.fr) < 3) or op == "draw_abandon"),
    // a draw prepares a stale geometry first, a deferred one does not
    (op == "draw" and length(pre.fr) < 3) implies (st.gen == pre.gen + (if (pre.geo) 1 else 0) and not(st.geo)),
    (op == "draw" and length(pre.fr) >= 3) implies (st.geo == pre.geo and st.gen == pre.gen),
    (pre.dirty and not(st.dirty)) implies
      (op == "complete" and length(pre.fr) == 1 and head(pre.fr) == pre.gen and st.gen == pre.gen),
    (op == "complete_fail") implies (st.dirty and st.gen == pre.gen + 1),
    (op == "draw_abandon") implies (st.dirty and st.gen == pre.gen + (if (pre.geo) 1 else 0) + 1 and st.fr == pre.fr),
    // an older frame completing after newer damage leaves the presentation dirty
    (op == "complete" and length(pre.fr) > 0 and head(pre.fr) != pre.gen) implies (st.dirty == pre.dirty),
    st.gen >= pre.gen,
  }

  // Consumed depth and suffixes exist only while Choosing on the 28-word witness, with one
  // suffix per live label.
  val inv_suffix: bool = and {
    (st.n != 28 or st.ph != 2) implies (st.used == 0 and st.suffix == List()),
    (st.n == 28 and st.ph == 2) implies or {
      and { st.used == 0, st.live == 27, st.suffix == RUST_SUFFIX },
      and { st.used == 1, st.live == 2, st.suffix == RUST_NARROWED },
    },
  }

  val safe: bool = and {
    inv_suffix,
    inv_owner,
    inv_unavailable,
    inv_repeat,
    inv_start,
    inv_phase,
    inv_no_edit,
    inv_selection,
    inv_stale,
    inv_cancel,
    inv_mark,
    inv_command,
    inv_frames,
    inv_damage,
  }

  // ----- reachability witnesses -----
  //
  // Each `never_*` is expected to be VIOLATED: a counterexample is a trace reaching the case.

  val never_choosing: bool = st.ph != 2
  val never_await: bool = st.ph != 1
  val never_jump: bool = not(jmp)
  val never_row_empty: bool = not(is_key and k == "x" and pre.ph == 1 and pre.ro and st.ph == 0 and not(jmp))
  val never_stale_feed: bool = not(is_key and pre.ph != 0 and not(pre.fresh) and oh == 1)
  val never_refused_start: bool = not(is_key and CHORDS.contains(k) and (pre.mark or not(pre.vimok)) and cons)
  val never_command: bool = st.cmds == 0
  val never_complete_old: bool = not(op == "complete" and length(pre.fr) > 1)
  val never_abandon: bool = op != "draw_abandon"
  val never_defer: bool = not(op == "draw" and length(pre.fr) >= 3)

  // ----- named cases -----

  // Command-J shows labels; the second ranked label jumps to its byte.
  run wordJumpTest =
    initWith(2, 1, 0, true)
      .then(keyA("cmd-j", false, false))
      .expect(safe and st.ph == 2 and st.live == 2 and st.rk == List(2, 4) and oh == 1 and calls == 1)
      .then(keyA("k1", false, false))
      .expect(safe and st.ph == 0 and jmp and st.sel == 4 and st.rev == 0 and st.hist == 0)

  // One line target jumps at once, with no labels shown; the selection moves and nothing else.
  run lineImmediateTest =
    initWith(2, 0, 2, true)
      .then(keyA("cmd-sj", false, false))
      .expect(safe and st.ph == 0 and jmp and st.sel == 0 and st.live == 0 and vis)

  // Char waits for a character, shows the prompt, then the query reveals labels.
  run charQueryTest =
    initWith(3, 0, 0, true)
      .then(keyA("cmd-cj", false, false))
      .expect(safe and st.ph == 1 and st.pr and st.live == 0 and st.rk == List())
      .then(keyA("x", false, false))
      .expect(safe and st.ph == 2 and not(st.pr) and st.live == 2 and st.rk == List(2, 4))
      .then(keyA("k0", false, false))
      .expect(safe and st.ph == 0 and jmp and st.sel == 2)

  // Row-only excludes other rows: from row 1 the only candidate is the caret, so there is no jump;
  // from row 0 the other row is excluded; an unmatched query cancels with the selection kept.
  run rowOnlyTest =
    initWith(3, 1, 6, true)
      .then(keyA("cmd-csj", false, false))
      .expect(safe and st.ph == 1 and st.ro)
      .then(keyA("x", false, false))
      .expect(safe and st.ph == 0 and not(jmp) and st.sel == 6)
      .then(selectTo(0))
      .then(keyA("cmd-csj", false, false))
      .then(keyA("x", false, false))
      .expect(safe and st.ph == 2 and st.live == 2 and st.rk == List(2, 4))
      .then(keyA("kz", false, false))
      .expect(safe and st.ph == 0 and not(jmp) and st.sel == 0)

  // A restart replaces the session; a miss cancels without moving the selection.
  run restartMissTest =
    initWith(3, 1, 2, true)
      .then(keyA("cmd-j", false, false))
      .then(keyA("cmd-sj", false, false))
      .expect(safe and st.ph == 2 and st.kd == 1 and st.rk == List(0, 6))
      .then(keyA("kz", false, false))
      .expect(safe and st.ph == 0 and not(jmp) and st.sel == 2 and cons)

  // Escape cancels only Hop; the repeat of the consumed Escape and of a consumed chord are swallowed.
  run escapeRepeatTest =
    initWith(3, 0, 0, true)
      .then(keyA("cmd-j", false, false))
      .then(keyA("cmd-j", true, false))
      .expect(safe and st.ph == 2 and oh == 0 and cons)
      .then(keyA("esc", false, false))
      .expect(safe and st.ph == 0 and st.sel == 0 and oh == 1 and oe == 0)
      .then(keyA("esc", true, false))
      .expect(safe and calls == 0 and cons and st.ph == 0)
      .then(keyA("x", false, false))
      .expect(safe and oe == 1 and oh == 0 and not(cons))

  // A live mark or an incompatible Vim state refuses a start but the chord is still consumed;
  // permission lost mid-session cancels instead of feeding.
  run markedVimTest =
    initWith(2, 1, 0, true)
      .then(setMark(true))
      .then(keyA("cmd-j", false, false))
      .expect(safe and st.ph == 0 and cons and oe == 0 and oc == 0 and st.mark)
      .then(setMark(false))
      .then(setVim(false))
      .then(keyA("cmd-sj", false, false))
      .expect(safe and st.ph == 0 and cons)
      .then(setVim(true))
      .then(keyA("cmd-j", false, false))
      .expect(safe and st.ph == 2)
      .then(setVim(false))
      .then(keyA("k0", false, false))
      .expect(safe and st.ph == 0 and not(jmp) and st.sel == 0 and cons)

  // Another Command cancels first and runs the mapped command exactly once; unknown ones run nothing.
  run shortcutOnceTest =
    initWith(2, 1, 0, true)
      .then(keyA("cmd-j", false, false))
      .then(keyA("cmd-s", false, false))
      .expect(safe and st.ph == 0 and oc == 1 and st.cmds == 1 and oh == 0 and oe == 0)
      .then(keyA("cmd-j", false, false))
      .then(keyA("cmd-y", false, false))
      .expect(safe and st.ph == 0 and oc == 0 and oe == 1 and st.cmds == 1 and not(cons))
      .then(keyA("cmd-s", true, false))
      .expect(safe and oc == 0 and st.cmds == 1 and cons)
      .then(keyA("cmd-oj", false, false))
      .expect(safe and st.ph == 0 and oe == 1 and oh == 0)

  // A nested (or unfocused) fresh delivery mutates nothing of Hop's, the consumed-key guard
  // included: the repeat of the consumed Escape is still swallowed afterwards.
  run unavailableOwnTest =
    initWith(2, 1, 0, true)
      .then(keyA("cmd-j", false, false))
      .then(keyA("esc", false, false))
      .expect(safe and st.ph == 0 and st.own == "esc" and oh == 1)
      .then(keyA("x", false, true))
      .expect(safe and st.own == "esc" and oh == 0 and oe == 1 and not(cons))
      .then(keyA("esc", true, false))
      .expect(safe and calls == 0 and cons and st.own == "esc")
      .then(keyA("x", false, false))
      .expect(safe and st.own == "" and oe == 1)

  // Blur, resize, pointer and wheel remove the labels and keep the selection.
  run blurResizeTest =
    initWith(2, 1, 0, true)
      .then(keyA("cmd-j", false, false))
      .then(cancelOp("resize", true))
      .expect(safe and st.ph == 0 and st.sel == 0 and vis)
      .then(keyA("cmd-cj", false, false))
      .then(cancelOp("blur", false))
      .expect(safe and st.ph == 0 and not(st.foc) and vis)
      .then(keyA("cmd-j", false, false))
      .expect(safe and st.ph == 0 and oh == 0 and oe == 1 and not(cons))
      .then(act_focus)
      .then(keyA("cmd-j", false, false))
      .then(cancelOp("wheel", true))
      .expect(safe and st.ph == 0)
      .then(keyA("cmd-j", false, false))
      .then(cancelOp("pointer", true))
      .expect(safe and st.ph == 0)

  // External edit (an equal replacement) and a selection change make labels stale: the next
  // feed is consumed as a cancellation and never moves the selection.
  run staleFeedTest =
    initWith(2, 1, 0, true)
      .then(keyA("cmd-j", false, false))
      .then(act_edit)
      .then(keyA("k1", false, false))
      .expect(safe and st.ph == 0 and not(jmp) and st.sel == 0 and st.rev == 1 and cons)
      .then(keyA("cmd-j", false, false))
      .then(selectTo(1))
      .expect(safe and st.sel == 2 and not(st.fresh))
      .then(keyA("k0", false, false))
      .expect(safe and st.ph == 0 and not(jmp) and st.sel == 2)

  // Draws defer at capacity; cancel and restart at an equal revision; older frames complete
  // without clearing newer damage; the stale session is dropped at the next draw.
  run deferredCancelTest =
    initWith(2, 1, 0, true)
      .then(drawA(false))
      .then(drawA(false))
      .then(drawA(false))
      .expect(safe and length(st.fr) == 3)
      .then(keyA("cmd-j", false, false))
      .then(drawA(false))
      .expect(safe and length(st.fr) == 3 and st.ph == 2)
      .then(keyA("esc", false, false))
      .then(keyA("cmd-j", false, false))
      .expect(safe and st.ph == 2 and st.gen == 3)
      .then(completeA(true))
      .expect(safe and st.dirty and length(st.fr) == 2)
      .then(completeA(true))
      .then(completeA(true))
      .expect(safe and st.dirty and length(st.fr) == 0)
      .then(act_edit)
      .then(drawA(false))
      .expect(safe and st.ph == 0 and length(st.fr) == 1)
      .then(completeA(true))
      .expect(safe and not(st.dirty))

  // An unsubmitted frame is abandoned as failed: the damage stays, the retry sees the latest state.
  run abandonTest =
    initWith(2, 1, 0, true)
      .then(keyA("cmd-j", false, false))
      .then(drawA(true))
      .expect(safe and st.dirty and length(st.fr) == 0 and st.ph == 2)
      .then(drawA(false))
      .then(completeA(true))
      .expect(safe and not(st.dirty))

  // 28 words, caret at byte 0: the Rust policy labels 27 targets where the bounded policy would
  // give every label two keys. Each branch starts from a fresh Word chord.
  pure val RUST_RANKS: List[int] = List(
    2, 4, 6, 8, 10, 12, 14, 16, 18, 20, 22, 24, 26, 28, 30, 32, 34, 36, 38, 40, 42, 44, 46, 48, 50, 52, 54,
  )
  val rustStart: bool = and {
    safe, st.ph == 2, st.live == 27, st.used == 0, st.rk == RUST_RANKS, st.suffix == RUST_SUFFIX,
    st.sel == 0, not(jmp), oh == 1, calls == 1,
  }
  val rustPending: bool = and {
    safe, st.ph == 2, st.live == 2, st.used == 1, st.rk == List(52, 54), st.suffix == List(1, 97, 1, 115),
    st.sel == 0, not(jmp), vis, cons, oh == 1, calls == 1,
  }
  pure def rustEnded(s: S, b: int): bool =
    s.ph == 0 and s.sel == b and s.live == 0 and s.used == 0 and s.rk == List() and s.suffix == List()

  run rustNarrowTest =
    initWith(28, 0, 0, true)
      .then(keyA("cmd-j", false, false))
      .expect(rustStart)
      .then(keyA("kj", false, false))
      .expect(rustPending)
      .then(drawA(false))
      .then(completeA(true))
      .expect(safe and not(st.dirty) and length(st.fr) == 0)
      .then(keyA("k1", false, false))
      .expect(safe and rustEnded(st, 54) and jmp and cons and calls == 1)
      .then(drawA(false))
      .then(completeA(true))
      .expect(safe and not(st.dirty) and length(st.fr) == 0)
      .then(selectTo(0))
      .then(keyA("cmd-j", false, false))
      .expect(rustStart)
      .then(keyA("kj", false, false))
      .expect(rustPending)
      .then(keyA("k0", false, false))
      .expect(safe and rustEnded(st, 52) and jmp and calls == 1)
      .then(selectTo(0))
      .then(keyA("cmd-j", false, false))
      .expect(rustStart)
      .then(keyA("k0", false, false))
      .expect(safe and rustEnded(st, 2) and jmp and calls == 1)
      .then(selectTo(0))
      .then(keyA("cmd-j", false, false))
      .expect(rustStart)
      .then(keyA("kj", false, false))
      .expect(rustPending)
      .then(keyA("k2", false, false))
      .expect(safe and rustEnded(st, 0) and not(jmp) and cons and calls == 1)
}
