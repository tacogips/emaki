// Bounded, implementation-independent model of the key routing of the opt-in Vim binding in
// the native macOS editor (odin/mac/vim_route, odin/mac/vim_native.odin). Written from the
// reviewed contract in vim_docs/design.md and ../vim/design.md, not from the Odin source.
//
// The document is one ASCII line, so the model tracks only its length `n` (every typed or
// deleted scalar is one byte). `cur` is the caret column and is compared with the
// implementation only while `ck` (cursor known) holds; an undo or redo restores a selection
// the model does not predict and clears `ck`.
//
// Key tokens (a token is a complete NSEvent in the replay):
//   plain keys  "i" "d" "h" "l" "x" "u" "q" ":" "w"   printable text when the controller allows it
//   "enter" "escape" "ctrl-lb" (Ctrl-[) "ctrl-r"
//   "cmd-z" "cmd-s" "cmd-y"                               Command combinations (cmd-y: unknown)
//
// Per step the model derives ONE owner (route 0 ignore, 1 Command shortcut, 2 Gekko keyDown,
// 3 engine) and the exact call counts ec/gc/sc, finish-mark calls fc, denial and damage.
// Gekko typing inserts the token text as one history step; Enter reaches Gekko as a no-op here
// (the real newline selector is covered by the native tests).
//
// Not modeled: counts, visual modes, search, yanks, multi-line text, unicode, IME contents
// (the mark is a Boolean fact), file IO (a save is an intent counter), GPU.
//
// Bounds: n <= 4, history <= 3, prompt <= 2 bytes, 60 steps (set by the runner).
module vim_route {
  type S = {
    vim: bool, // controller live
    ro: bool, // read-only document
    foc: bool, // window active and scene focus on the editor
    marked: bool, // live composition mark
    mode: int, // 0 Normal, 1 Insert, 2 Operator_Pending
    n: int, // document length
    cur: int, // caret column
    ck: bool, // the caret column is predicted
    us: List[int], // undo stack: lengths to restore, newest first
    rs: List[int], // redo stack
    pr: bool, // Ex prompt open
    pl: int, // prompt length
    pk: int, // prompt kind: 0 empty, 1 "w", 2 "q", 3 other
    sav: int, // save intents so far
    err: int, // explicit diagnostics so far
  }

  type R = { s: S, route: int, ec: int, gc: int, sc: int, fc: int, den: bool }

  var op: str
  var k: str
  var nest: bool
  // The fixture chosen by `init`, recorded in every post-state so a replay can build it
  // from inputs alone: Vim enabled, read-only, scene focus and the document length.
  var iv: bool
  var ir: bool
  var ifo: bool
  var iln: int
  var st: S
  var pre: S
  var route: int
  var ec: int
  var gc: int
  var sc: int
  var fc: int
  var den: bool
  var dmg: bool

  pure val KEYS: Set[str] =
    Set("i", "d", "h", "l", "x", "u", "q", ":", "w", "enter", "escape", "ctrl-lb", "ctrl-r", "cmd-z", "cmd-s", "cmd-y")
  pure val CMDS: Set[str] = Set("cmd-z", "cmd-s", "cmd-y")
  pure val ESC: Set[str] = Set("escape", "ctrl-lb")
  pure val PRINT: Set[str] = Set("i", "d", "h", "l", "x", "u", "q", ":", "w")
  pure val NONEDIT: Set[str] = Set("escape", "ctrl-lb", "enter", "ctrl-r", "cmd-z", "cmd-s", "cmd-y")

  // ----- helpers -----

  pure def allows(s: S): bool = not(s.ro) and (not(s.vim) or (s.mode == 1 and not(s.pr)))
  pure def dec0(c: int): int = if (c > 0) c - 1 else 0
  pure def clampn(c: int, n: int): int = if (n == 0) 0 else if (c < n - 1) c else n - 1
  pure def shape_of(s: S): int = if (not(s.vim)) 0 else if (s.mode == 1) 0 else if (s.mode == 2) 2 else 1

  pure def route_of(s: S, key: str, nested: bool): int =
    if (not(s.vim)) 2
    else if (nested or not(s.foc)) 0
    else if (CMDS.contains(key)) 1
    else if (s.marked and allows(s)) 2
    else if (ESC.contains(key)) 3
    else if (allows(s)) 2
    else 3

  // an edit through the history: push the previous length, clear redo
  pure def edit(s: S, n2: int, c2: int, ck2: bool): S =
    { ...s, n: n2, cur: c2, ck: ck2, us: List(s.n).concat(s.us), rs: List() }

  pure def undo(s: S): S =
    if (length(s.us) == 0) s
    else {
      ...s,
      n: head(s.us),
      cur: if (s.cur > head(s.us)) head(s.us) else s.cur,
      us: tail(s.us),
      rs: List(s.n).concat(s.rs),
      ck: false,
    }

  pure def redo(s: S): S =
    if (length(s.rs) == 0) s
    else {
      ...s,
      n: head(s.rs),
      cur: if (s.cur > head(s.rs)) head(s.rs) else s.cur,
      rs: tail(s.rs),
      us: List(s.n).concat(s.us),
      ck: false,
    }

  pure def close_prompt(s: S): S = { ...s, pr: false, pl: 0, pk: 0 }

  // ----- the engine owner (read-only allowlist, then the reducer) -----

  pure def ro_ok(s: S, key: str): bool =
    ESC.contains(key) or s.pr or (key != "ctrl-r" and s.mode == 0 and (key == "h" or key == "l" or key == ":"))

  pure def prompt_key(s: S, key: str): S =
    if (ESC.contains(key)) close_prompt(s)
    else if (key == "enter")
      (if (s.pl == 0) close_prompt(s)
       else if (s.pk == 1 and s.pl == 1) { ...close_prompt(s), sav: s.sav + (if (s.ro) 0 else 1), err: s.err + (if (s.ro) 1 else 0) }
       else { ...close_prompt(s), err: s.err + 1 })
    else if (key == "ctrl-r") s
    else if (PRINT.contains(key))
      (if (s.pl == 0) { ...s, pl: 1, pk: (if (key == "w") 1 else if (key == "q") 2 else 3) }
       else if (s.pl == 1) { ...s, pl: 2, pk: 3 }
       else s)
    else s

  pure def insert_key(s: S, key: str): S =
    if (ESC.contains(key)) { ...s, mode: 0, cur: clampn(dec0(s.cur), s.n) } else s

  pure def operator_key(s: S, key: str): S =
    if (ESC.contains(key)) { ...s, mode: 0 }
    else if (key == "ctrl-r") s
    else if (key == "d" and s.n > 0) { ...edit(s, 0, 0, true), mode: 0 }
    else { ...s, mode: 0 }

  pure def normal_key(s: S, key: str): S =
    if (ESC.contains(key)) s
    else if (key == "h") { ...s, cur: dec0(s.cur) }
    else if (key == "l") { ...s, cur: clampn(s.cur + 1, s.n) }
    else if (key == "i") { ...s, mode: 1 }
    else if (key == "d") { ...s, mode: 2 }
    else if (key == "x") (if (s.cur < s.n) edit(s, s.n - 1, s.cur, s.ck) else s)
    else if (key == "u") undo(s)
    else if (key == "ctrl-r") redo(s)
    else if (key == ":") { ...s, pr: true, pl: 0, pk: 0 }
    else s

  pure def engine_key(s: S, key: str): S =
    if (s.pr) prompt_key(s, key)
    else if (s.mode == 1) insert_key(s, key)
    else if (s.mode == 2) operator_key(s, key)
    else normal_key(s, key)

  // ----- the other owners -----

  pure def shortcut(s: S, key: str): { s: S, den: bool } =
    if (key == "cmd-y") { s: s, den: false }
    else if (s.ro) { s: s, den: true }
    else if (key == "cmd-s") { s: { ...s, sav: s.sav + 1 }, den: false }
    else { s: undo(s), den: false }

  pure def gekko(s: S, key: str): S =
    if (PRINT.contains(key) and not(s.ro) and not(s.marked)) edit(s, s.n + 1, s.cur + 1, s.ck) else s

  pure def go(s: S, key: str, nested: bool): R = {
    val r = route_of(s, key, nested)
    if (r == 0) { s: s, route: 0, ec: 0, gc: 0, sc: 0, fc: 0, den: false }
    else if (r == 1) {
      val sh = shortcut(s, key)
      { s: sh.s, route: 1, ec: 0, gc: 0, sc: 1, fc: 0, den: sh.den }
    }
    else if (r == 2) { s: gekko(s, key), route: 2, ec: 0, gc: 1, sc: 0, fc: 0, den: false }
    else {
      val fin = if (s.marked) 1 else 0
      val s1 = { ...s, marked: false }
      if (s1.ro and not(ro_ok(s1, key))) { s: s1, route: 3, ec: 0, gc: 0, sc: 0, fc: fin, den: true }
      else { s: engine_key(s1, key), route: 3, ec: 1, gc: 0, sc: 0, fc: fin, den: false }
    }
  }

  // Guards keep the sample space inside the bounds and away from unmodeled semantics.
  pure def key_allowed(s: S, key: str): bool = and {
    // word motion is not modeled
    not(key == "w" and s.vim and not(s.pr) and s.mode != 1),
    // x needs a predicted caret
    not(key == "x" and s.vim and s.mode == 0 and not(s.pr) and not(s.ck) and not(s.ro)),
    // dd of an empty line is an empty edit
    not(key == "d" and s.vim and s.mode == 2 and not(s.pr) and s.n == 0),
    // history and text bounds
    (length(s.us) <= 2 or NONEDIT.contains(key)),
    (s.n <= 3 or NONEDIT.contains(key)),
    // prompt bound
    not(s.pr and s.pl >= 2 and PRINT.contains(key)),
  }

  action emit(o: str, key: str, ne: bool, ns: S, r: R, dm: bool): bool = all {
    op' = o,
    k' = key,
    nest' = ne,
    iv' = iv,
    ir' = ir,
    ifo' = ifo,
    iln' = iln,
    st' = ns,
    pre' = st,
    route' = r.route,
    ec' = r.ec,
    gc' = r.gc,
    sc' = r.sc,
    fc' = r.fc,
    den' = r.den,
    dmg' = dm,
  }

  pure val NO_CALLS: R = { s: { vim: false, ro: false, foc: false, marked: false, mode: 0, n: 0, cur: 0, ck: true, us: List(), rs: List(), pr: false, pl: 0, pk: 0, sav: 0, err: 0 }, route: 0, ec: 0, gc: 0, sc: 0, fc: 0, den: false }

  action init = {
    nondet v = Set(true, false).oneOf()
    nondet r = Set(true, false).oneOf()
    nondet f = Set(true, false).oneOf()
    nondet ln = 0.to(3).oneOf()
    val s0 = { vim: v, ro: r, foc: f, marked: false, mode: 0, n: ln, cur: 0, ck: true, us: List(), rs: List(), pr: false, pl: 0, pk: 0, sav: 0, err: 0 }
    all {
      op' = "init",
      k' = "",
      nest' = false,
      iv' = v,
      ir' = r,
      ifo' = f,
      iln' = ln,
      st' = s0,
      pre' = s0,
      route' = 0,
      ec' = 0,
      gc' = 0,
      sc' = 0,
      fc' = 0,
      den' = false,
      dmg' = false,
    }
  }

  action act_key = {
    nondet key = KEYS.oneOf()
    nondet nested = Set(false, true).oneOf()
    val r = go(st, key, nested)
    all {
      key_allowed(st, key),
      emit("key", key, nested, r.s, r, r.route == 3),
    }
  }

  // Whether a composition mark is live is a fact supplied by the input method.
  action setMark(m: bool): bool = {
    emit("mark", if (m) "on" else "off", false, { ...st, marked: m }, { ...NO_CALLS, s: st }, false)
  }

  action act_mark = {
    nondet m = Set(true, false).oneOf()
    setMark(m)
  }

  // Window deactivation or scene focus loss: finish the mark once, clear operator-pending.
  action act_blur = {
    val fin = if (st.marked) 1 else 0
    val s1 = { ...st, marked: false, mode: if (st.vim and st.mode == 2) 0 else st.mode }
    emit("blur", "", false, s1, { ...NO_CALLS, s: s1, fc: fin }, true)
  }

  action step = any {
    act_key,
    act_mark,
    act_blur,
  }

  // ----- independent invariants (review contract) -----
  //
  // Written against `pre`, the recorded inputs and the observed deltas, not by re-running
  // the transition functions above.

  pure def is_key(o: str): bool = o == "key"
  val calls: int = ec + gc + sc

  val inv_exclusive: bool = and {
    calls <= 1,
    (route == 0) implies (calls == 0 and not(den) and fc == (if (op == "blur" and pre.marked) 1 else 0)),
    (route == 1) implies (sc == 1 and ec == 0 and gc == 0),
    (route == 2) implies (gc == 1 and ec == 0 and sc == 0),
    (route == 3) implies (gc == 0 and sc == 0 and (ec == 1 or den) and not(ec == 1 and den)),
  }

  // Disabled Vim leaves ordinary input to Gekko: never Shortcut, never the engine.
  val inv_disabled: bool =
    (is_key(op) and not(pre.vim)) implies (route == 2 and ec == 0 and sc == 0 and gc == 1)

  // Command never reaches Vim or Gekko when Vim is on; it is the shortcut owner when live.
  val inv_command: bool =
    (is_key(op) and pre.vim and (k == "cmd-z" or k == "cmd-s" or k == "cmd-y")) implies
      ((route == 0 or route == 1) and ec == 0 and gc == 0 and ((pre.foc and not(nest)) implies route == 1))

  // Nested delivery or no focus: nothing executes, nothing changes.
  val inv_inert: bool =
    (is_key(op) and pre.vim and (nest or not(pre.foc))) implies (route == 0 and st == pre)

  // A live mark with permission keeps Escape (and everything else) with the input method.
  val inv_marked_defer: bool =
    (is_key(op) and pre.vim and pre.foc and not(nest) and pre.marked and allows(pre) and not(CMDS.contains(k))) implies
      (route == 2 and st.mode == pre.mode and st.marked == pre.marked)

  // An idle Escape or Ctrl-[ of a live editor reaches the engine once and returns to Normal.
  val inv_idle_escape: bool =
    (is_key(op) and pre.vim and pre.foc and not(nest) and (k == "escape" or k == "ctrl-lb") and not(pre.marked and allows(pre))) implies
      (route == 3 and not(st.pr) and st.mode == 0 and not(st.marked))

  // Forbidden text: the input method is never asked, document typing cannot reach it.
  val inv_text_authority: bool =
    (is_key(op) and pre.vim and pre.foc and not(nest) and not(allows(pre)) and not(CMDS.contains(k))) implies
      (gc == 0 and route == 3)

  // Read-only: bytes, caret history and both stacks are untouched by every operation.
  val inv_read_only: bool =
    pre.ro implies (st.n == pre.n and st.us == pre.us and st.rs == pre.rs and st.sav == pre.sav)

  // A denial changes nothing but the (finished) mark and calls no reducer.
  val inv_denial: bool =
    den implies (ec == 0 and st.n == pre.n and st.us == pre.us and st.rs == pre.rs and st.sav == pre.sav and st.mode == pre.mode and st.pr == pre.pr)

  // Save intent: only a plain :w (or Command-S) of a writable document, once.
  val inv_save: bool =
    (st.sav != pre.sav) implies and {
      st.sav == pre.sav + 1,
      not(pre.ro),
      (k == "cmd-s" and route == 1) or (k == "enter" and route == 3 and pre.pr and pre.pl == 1 and pre.pk == 1),
    }

  // An unsupported or refused submission is an explicit diagnostic, never a save.
  val inv_ex_errors: bool =
    (is_key(op) and route == 3 and ec == 1 and k == "enter" and pre.pr and pre.pl >= 1 and not(pre.pk == 1 and pre.pl == 1)) implies
      (st.err == pre.err + 1 and st.sav == pre.sav and not(st.pr))

  // Bounds and coherence of the controller-visible state.
  val inv_coherence: bool = and {
    st.cur >= 0 and st.cur <= st.n,
    st.pr implies (st.mode == 0),
    (not(st.pr)) implies (st.pl == 0 and st.pk == 0),
    (not(st.vim)) implies (st.mode == 0 and not(st.pr)),
    length(st.us) + length(st.rs) <= 4,
    st.n >= 0 and st.n <= 4,
    shape_of(st) >= 0 and shape_of(st) <= 2,
  }

  // The caret shape is the mode's, and a modal change repaints even at an equal text revision.
  val inv_damage: bool = and {
    (route == 3) implies dmg,
    (op == "blur") implies dmg,
    (shape_of(st) != shape_of(pre)) implies dmg,
  }

  // A mark is finished once before an engine dispatch and never survives it.
  val inv_mark_finish: bool =
    (is_key(op) and route == 3) implies (not(st.marked) and fc == (if (pre.marked) 1 else 0))

  val inv_blur: bool =
    (op == "blur") implies (not(st.marked) and (pre.pr == st.pr) and (pre.mode == 1 implies st.mode == 1) and (pre.vim and pre.mode == 2 implies st.mode == 0))

  val safe: bool = and {
    inv_exclusive,
    inv_disabled,
    inv_command,
    inv_inert,
    inv_marked_defer,
    inv_idle_escape,
    inv_text_authority,
    inv_read_only,
    inv_denial,
    inv_save,
    inv_ex_errors,
    inv_coherence,
    inv_damage,
    inv_mark_finish,
    inv_blur,
  }

  // ----- reachability witnesses -----
  //
  // Each `never_*` is expected to be VIOLATED: a counterexample is a trace reaching the case.
  // Reached cases are reported separately from the randomized sample count.

  val never_insert_i: bool = not(is_key(op) and k == "i" and route == 3 and st.mode == 1)
  val never_typed: bool = not(is_key(op) and route == 2 and st.n == pre.n + 1)
  val never_marked_escape: bool = not(is_key(op) and k == "escape" and route == 2 and pre.marked and pre.vim)
  val never_denied: bool = not(den)
  val never_undo: bool = not(is_key(op) and route == 3 and k == "u" and st.n != pre.n)
  val never_cmd_undo: bool = not(is_key(op) and k == "cmd-z" and route == 1 and st.n != pre.n)
  val never_save: bool = st.sav == 0
  val never_unsupported: bool = st.err == 0
  val never_operator: bool = not(is_key(op) and st.mode == 2 and route == 3)
  val never_blur_operator: bool = not(op == "blur" and pre.mode == 2 and pre.vim)

  // Focus loss finishes a live mark exactly once, without sending a key.
  run finishMarkOnceTest =
    init.then(setMark(true)).then(act_blur)
      .expect(safe and fc == 1 and calls == 0 and not(st.marked))
      .then(act_blur).expect(safe and fc == 0 and calls == 0)
}
