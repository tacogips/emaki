// Bounded, implementation-independent model of the Vim binding of the editor engine
// (engine_handle_vim_key, engine_set_vim_enabled, engine_on_blur, engine_set_doc and the
// direct editing APIs interleaved with them). See vim_design.md.
//
// The model is written from the reviewed contract and ../vim/design.md, not from the
// Odin source. Text is a list of scalar IDs: 0 = "a" (1 byte), 1 = LF (1 byte),
// 2 = "é" (2 bytes). Offsets, boundaries, rows and columns are derived from the list.
//
// Real keys modeled (string -> engine_handle_vim_key(key, ctrl)):
//   "h" "l" (count aware), "i", "escape", "x", "p" (characterwise register),
//   "u", "ctrl-r" (ctrl + "r"), "2" (count digit), "d" (operator prefix),
//   "z" (an ordinary key: no-op in Normal, cancel in Operator_Pending, a prompt
//   character in a prompt), ":" (open the Ex prompt) and "enter" (submit it).
// Not modeled (Odin tests and the differential suite cover them): visual modes,
// search, yank, linewise register, j/k/w/b/e/$/G/gg, numeric Ex, noh, allocation.
//
// Observables recorded in every post-state:
//   engine: text, selection, read-only, baseline, both stacks, revision, row count,
//           viewport, scroll, dirty, visible range, last transition (kind, old, new)
//   vim:    present, mode, pending bytes, count, prompt (on, bytes), register scalars,
//           allows_text_input, cursor shape code (0 bar, 1 block, 2 underline)
//   result: consumed, Ex present, Ex name and args bytes, ok
// The state also records `op`, every action input and the pre-state `pre`.
//
// Bounds: text <= 6 scalars, history <= 3 entries, pending <= 2 bytes, prompt <= 2
// bytes, register <= 1 scalar, 20 px rows, a 2 row viewport (40 px), 60 steps (set by
// the runner). A transition that would exceed a bound is disabled before sampling.
module vim_binding {
  type Entry = {
    bt: List[int],
    at: List[int],
    bsa: int,
    bsh: int,
    asa: int,
    ash: int,
  }

  type S = {
    text: List[int],
    sa: int,
    sh: int,
    ro: bool,
    base: List[int],
    done: List[Entry],
    undone: List[Entry],
    rev: int,
    lines: int,
    vh: int,
    scroll: int,
    dirty: bool,
    vf: int,
    vt: int,
    tk: int, // last transition kind: 0 initial, 1 edit, 2 reset
    told: int,
    tnew: int,
    en: bool, // a live controller is present
    mode: int, // 0 Normal, 1 Insert, 2 Operator_Pending
    pend: List[int], // pending bytes: '2' = 50, 'd' = 100
    cnt: int,
    pr_on: bool,
    pr: List[int], // prompt bytes: 'z' = 122
    reg: List[int], // register scalars
    allow: bool, // engine_allows_text_input
    shape: int, // engine_cursor_shape
  }

  type R = { st: S, ok: bool, cap: bool }
  type K = { s: S, con: bool, exo: bool, exn: List[int], exa: List[int], ok: bool, cap: bool }

  pure val LH: int = 20
  pure val MAX_TEXT: int = 6
  pure val MAX_STACK: int = 3

  var op: str
  var k: str
  var b: bool
  var ins: List[int]
  var na: int
  var nh: int
  var num: int
  var st: S
  var pre: S
  var con: bool
  var exo: bool
  var exn: List[int]
  var exa: List[int]
  var ok: bool

  // ----- text and boundaries (same definitions as editor.qnt) -----

  pure def wid(x: int): int = if (x == 2) 2 else 1
  pure def bytes(l: List[int]): int = l.foldl(0, (a, x) => a + wid(x))
  pure def nrows(l: List[int]): int = 1 + l.foldl(0, (a, x) => if (x == 1) a + 1 else a)
  pure def lo2(a: int, c: int): int = if (a < c) a else c
  pure def hi2(a: int, c: int): int = if (a > c) a else c

  pure def is_b(l: List[int], p: int): bool =
    0.to(length(l)).exists(i => bytes(l.slice(0, i)) == p)

  pure def clamp_b(l: List[int], p: int): int =
    0.to(length(l)).fold(0, (acc, i) => {
      val x = bytes(l.slice(0, i))
      if (x <= p) x else acc
    })

  pure def k_at(l: List[int], p: int): int =
    0.to(length(l)).fold(0, (acc, i) => if (bytes(l.slice(0, i)) == p) i else acc)

  pure def pos_of(l: List[int], i: int): int = bytes(l.slice(0, i))

  pure def prev_b(l: List[int], p: int): int = {
    val c = clamp_b(l, p)
    0.to(length(l)).fold(0, (acc, i) => {
      val x = bytes(l.slice(0, i))
      if (x < c) x else acc
    })
  }

  pure def next_b(l: List[int], p: int): int = {
    val c = clamp_b(l, p)
    0.to(length(l)).fold(bytes(l), (acc, i) => {
      val x = bytes(l.slice(0, i))
      if (x > c and x < acc) x else acc
    })
  }

  pure def line_at(l: List[int], p: int): int = {
    val pc = lo2(p, bytes(l))
    l.indices().fold(0, (acc, i) =>
      if (l.nth(i) == 1 and bytes(l.slice(0, i + 1)) <= pc) acc + 1 else acc
    )
  }

  // Start of the row containing boundary p: the largest boundary <= p that is 0 or follows an LF.
  pure def row_from(l: List[int], p: int): int =
    0.to(length(l)).fold(0, (acc, i) => {
      val x = bytes(l.slice(0, i))
      val starts = if (i == 0) true else l.nth(i - 1) == 1
      if (x <= p and starts) x else acc
    })

  // End of the row (before its LF): the smallest boundary >= p that is the end of text or precedes an LF.
  pure def row_to(l: List[int], p: int): int =
    0.to(length(l)).fold(bytes(l), (acc, i) => {
      val x = bytes(l.slice(0, i))
      val ends = if (i == length(l)) true else l.nth(i) == 1
      if (x >= p and ends and x < acc) x else acc
    })

  pure def col_of(l: List[int], p: int): int = k_at(l, p) - k_at(l, row_from(l, p))
  pure def row_len(l: List[int], p: int): int = k_at(l, row_to(l, p)) - k_at(l, row_from(l, p))

  // clamp_normal_col
  pure def cnc(c: int, len: int): int = if (len == 0) 0 else lo2(c, len - 1)

  // motion targets
  pure def h_target(l: List[int], p: int, n: int): int =
    pos_of(l, k_at(l, row_from(l, p)) + hi2(col_of(l, p) - n, 0))
  pure def l_target(l: List[int], p: int, n: int): int =
    pos_of(l, k_at(l, row_from(l, p)) + cnc(col_of(l, p) + n, row_len(l, p)))

  // ----- geometry (uniform 20 px rows) -----

  pure def total_h(s: S): int = s.lines * LH
  pure def max_scroll(s: S, v: int): int = hi2(total_h(s) - hi2(v, 0), 0)

  pure def clamp_scroll(s: S, y: int): int = {
    val x0 = if (y < 0) 0 else y
    val hi = max_scroll(s, s.vh)
    if (x0 > hi) hi else x0
  }

  pure def row_at(s: S, y: int): int =
    if (y >= total_h(s)) s.lines - 1 else y / LH

  // Recompute derived fields.
  pure def norm(s: S): S = {
    val from = row_at(s, hi2(s.scroll, 0))
    val last = row_at(s, hi2(s.scroll + hi2(s.vh, 0), 0))
    {
      ...s,
      dirty: s.text != s.base,
      vf: from,
      vt: lo2(s.lines, hi2(from, last + 1)),
      allow: not(s.ro) and (not(s.en) or (not(s.pr_on) and s.mode == 1)),
      shape: if (not(s.en)) 0 else if (s.mode == 1) 0 else if (s.mode == 2) 2 else 1,
    }
  }

  // engine_scroll_to_caret
  pure def reveal(s: S): S = {
    val top = line_at(s.text, s.sh) * LH
    val bot = top + LH
    val sc =
      if (top < s.scroll) clamp_scroll(s, top)
      else if (bot > s.scroll + s.vh) clamp_scroll(s, bot - s.vh)
      else s.scroll
    norm({ ...s, scroll: sc })
  }

  // ----- editor primitives (no composition in this model) -----

  pure def reject(s: S): R = { st: s, ok: false, cap: true }

  // engine_apply_edit with a user event: ev <= 3 are denied when read-only and changing.
  pure def repl(s: S, e: int, r: bool, ef: int, et: int, i: List[int], a: int, h: int): R = {
    val changed = ef != et or length(i) > 0
    if (s.ro and changed and e <= 3) reject(s)
    else if (not(ef <= et and et <= bytes(s.text) and is_b(s.text, ef) and is_b(s.text, et))) reject(s)
    else {
      val nt = s.text.slice(0, k_at(s.text, ef)).concat(i).concat(s.text.slice(k_at(s.text, et), length(s.text)))
      val sa2 = clamp_b(nt, a)
      val sh2 = clamp_b(nt, h)
      val recorded = r and changed
      val entry = { bt: s.text, at: nt, bsa: s.sa, bsh: s.sh, asa: sa2, ash: sh2 }
      val done2 = if (recorded) s.done.append(entry) else s.done
      val undone2 = if (recorded) List() else s.undone
      val s2 = norm({
        ...s,
        text: nt,
        sa: sa2,
        sh: sh2,
        done: done2,
        undone: undone2,
        rev: s.rev + 1,
        lines: nrows(nt),
        tk: 1,
        told: s.rev,
        tnew: s.rev + 1,
      })
      { st: s2, ok: true, cap: length(nt) <= MAX_TEXT and length(done2) + length(undone2) <= MAX_STACK }
    }
  }

  pure def reveal_on_ok(r: R): R = if (r.ok) { ...r, st: reveal(r.st) } else r

  pure def do_insert(s: S, i: List[int]): R = {
    val ef = lo2(s.sa, s.sh)
    val et = hi2(s.sa, s.sh)
    val nx = ef + bytes(i)
    reveal_on_ok(repl(s, 0, true, ef, et, i, nx, nx))
  }

  pure def do_undo(s: S): R =
    if (length(s.done) == 0) reject(s)
    else {
      val n = length(s.done)
      val en = s.done.nth(n - 1)
      val s2 = {
        ...s,
        text: en.bt,
        sa: lo2(en.bsa, bytes(en.bt)),
        sh: lo2(en.bsh, bytes(en.bt)),
        done: s.done.slice(0, n - 1),
        undone: s.undone.append(en),
        rev: s.rev + 1,
        lines: nrows(en.bt),
        tk: 2,
        told: s.rev,
        tnew: s.rev + 1,
      }
      { st: reveal(norm(s2)), ok: true, cap: true }
    }

  pure def do_redo(s: S): R =
    if (length(s.undone) == 0) reject(s)
    else {
      val n = length(s.undone)
      val en = s.undone.nth(n - 1)
      val s2 = {
        ...s,
        text: en.at,
        sa: lo2(en.asa, bytes(en.at)),
        sh: lo2(en.ash, bytes(en.at)),
        undone: s.undone.slice(0, n - 1),
        done: s.done.append(en),
        rev: s.rev + 1,
        lines: nrows(en.at),
        tk: 2,
        told: s.rev,
        tnew: s.rev + 1,
      }
      { st: reveal(norm(s2)), ok: true, cap: true }
    }

  // Fresh controller fields.
  pure def vfresh(s: S, en: bool): S =
    { ...s, en: en, mode: 0, pend: List(), cnt: 0, pr_on: false, pr: List(), reg: List() }

  // engine_set_doc: stacks survive, document boundary on a present controller.
  pure def do_set_doc(s: S, i: List[int]): R = {
    val s1 = if (s.en) { ...s, mode: 0, pend: List(), cnt: 0, pr_on: false, pr: List() } else s
    val s2 = norm({
      ...s1,
      text: i,
      base: i,
      sa: 0,
      sh: 0,
      scroll: 0,
      rev: s.rev + 1,
      lines: nrows(i),
      tk: 2,
      told: s.rev,
      tnew: s.rev + 1,
    })
    { st: s2, ok: true, cap: true }
  }

  // engine_set_vim_enabled: every call bumps the revision once; the transition is kept.
  pure def do_enable(s: S, e: bool): S =
    if (e and s.en) norm({ ...s, rev: s.rev + 1 })
    else norm({ ...vfresh(s, e), rev: s.rev + 1 })

  // ----- the key reducer, from the reviewed Vim design -----

  pure def clr(s: S): S = { ...s, pend: List(), cnt: 0 }

  pure def kr(s: S, c: bool): K = { s: s, con: c, exo: false, exn: List(), exa: List(), ok: true, cap: true }

  // Move effect: set_selection (floors both endpoints) then reveal.
  pure def kmove(s: S, t: int): K =
    kr(reveal({ ...s, sa: clamp_b(s.text, t), sh: clamp_b(s.text, t) }), true)

  // Replace effect: recorded Input_Type edit, reveal after either non-error result.
  pure def krepl(sc: S, ef: int, et: int, i: List[int], a: int, h: int): K = {
    val res = repl(sc, 0, true, ef, et, i, a, h)
    { s: reveal(res.st), con: true, exo: false, exn: List(), exa: List(), ok: true, cap: res.cap }
  }

  // Undo / Redo: only a performed restore reveals (do_undo / do_redo include it).
  pure def kback(r: R): K = { s: r.st, con: true, exo: false, exn: List(), exa: List(), ok: true, cap: r.cap }

  pure def last_pend(s: S): int = if (length(s.pend) == 0) 100 else s.pend.nth(length(s.pend) - 1)

  pure def do_key(s: S, key: str): K =
    if (not(s.en)) kr(s, false)
    else if (key == "escape") {
      val was_ins = s.mode == 1
      val s1 = { ...s, mode: 0, pend: List(), cnt: 0, pr_on: false, pr: List() }
      val tgt = if (was_ins) pos_of(s.text, k_at(s.text, row_from(s.text, s.sh)) + cnc(hi2(col_of(s.text, s.sh) - 1, 0), row_len(s.text, s.sh))) else s.sh
      kmove(s1, tgt)
    }
    else if (s.pr_on) {
      if (key == "z") kr({ ...s, pr: s.pr.append(122) }, true)
      else if (key == "enter") {
        val s1 = { ...s, pr_on: false, pr: List() }
        if (length(s.pr) == 0) kr(s1, true)
        else { ...kr(s1, true), exo: true, exn: s.pr, exa: List() }
      }
      else kr(s, true)
    }
    else if (s.mode == 1) kr(s, false)
    else if (key == "ctrl-r") {
      if (s.mode == 0) kback(do_redo(clr(s))) else kr(s, false)
    }
    else if (key == "2") kr({ ...s, pend: s.pend.append(50), cnt: lo2(10000, s.cnt * 10 + 2) }, true)
    else if (s.mode == 2) kr({ ...clr(s), mode: 0 }, true)
    else if (key == "h") kmove(clr(s), h_target(s.text, s.sh, if (s.cnt == 0) 1 else s.cnt))
    else if (key == "l") kmove(clr(s), l_target(s.text, s.sh, if (s.cnt == 0) 1 else s.cnt))
    else if (key == "i") kmove({ ...clr(s), mode: 1 }, s.sh)
    else if (key == "d") kr({ ...s, cnt: 0, mode: 2, pend: s.pend.append(100) }, true)
    else if (key == "x") {
      if (s.sh < row_to(s.text, s.sh)) {
        val nx = next_b(s.text, s.sh)
        val sc = { ...clr(s), reg: List(s.text.nth(k_at(s.text, s.sh))) }
        krepl(sc, s.sh, nx, List(), s.sh, s.sh)
      } else kr(clr(s), true)
    }
    else if (key == "p") {
      if (length(s.reg) == 0) kr(clr(s), true)
      else {
        val at = if (s.sh < row_to(s.text, s.sh)) next_b(s.text, s.sh) else s.sh
        val cur = hi2(at + bytes(s.reg) - 1, at)
        krepl(clr(s), at, at, s.reg, cur, cur)
      }
    }
    else if (key == "u") kback(do_undo(clr(s)))
    else if (key == ":") kr({ ...clr(s), pr_on: true, pr: List() }, true)
    else kr(clr(s), true)

  // vim.blur: pending and count cleared, operator-pending left; prompt and register kept.
  pure def do_blur(s: S): S =
    if (not(s.en)) s
    else norm({ ...s, mode: if (s.mode == 2) 0 else s.mode, pend: List(), cnt: 0 })

  // Guards: reachable keys only (the model omits what it does not implement).
  pure def key_allowed(s: S, key: str): bool =
    if (not(s.en)) true
    else if (s.pr_on) (key == "z" and length(s.pr) < 2) or key == "enter" or key == "escape"
    else if (s.mode == 1) true
    else if (key == "2") length(s.pend) < 2
    else if (s.mode == 2) not(key == "d" and last_pend(s) == 100)
    else if (key == "d") length(s.pend) <= 1
    else true

  // ----- recording a step -----

  pure val EMPTY: S = {
    text: List(),
    sa: 0,
    sh: 0,
    ro: false,
    base: List(),
    done: List(),
    undone: List(),
    rev: 0,
    lines: 1,
    vh: 40,
    scroll: 0,
    dirty: false,
    vf: 0,
    vt: 1,
    tk: 0,
    told: 0,
    tnew: 0,
    en: true,
    mode: 0,
    pend: List(),
    cnt: 0,
    pr_on: false,
    pr: List(),
    reg: List(),
    allow: false,
    shape: 1,
  }

  action emit(o: str, key: str, f: bool, i: List[int], a: int, h: int, n: int, res: S, c: bool, e: bool, en_: List[int], ea: List[int], good: bool): bool = all {
    op' = o,
    k' = key,
    b' = f,
    ins' = i,
    na' = a,
    nh' = h,
    num' = n,
    st' = norm(res),
    pre' = st,
    con' = c,
    exo' = e,
    exn' = en_,
    exa' = ea,
    ok' = good,
  }

  action init = all {
    op' = "init",
    k' = "",
    b' = false,
    ins' = List(),
    na' = 0,
    nh' = 0,
    num' = 0,
    st' = norm(EMPTY),
    pre' = norm(EMPTY),
    con' = false,
    exo' = false,
    exn' = List(),
    exa' = List(),
    ok' = true,
  }

  pure val KEYS: Set[str] = Set("h", "l", "i", "escape", "x", "p", "u", "ctrl-r", "2", "d", "z", ":", "enter")

  pure val INS: Set[List[int]] =
    Set(List()).union(0.to(2).map(x => List(x))).union(0.to(2).map(x => 0.to(2).map(y => List(x, y))).flatten())

  action keyStep(key: str): bool = {
    val r = do_key(st, key)
    all {
      key_allowed(st, key),
      r.cap,
      emit("key", key, false, List(), 0, 0, 0, r.s, r.con, r.exo, r.exn, r.exa, r.ok),
    }
  }

  action act_key = {
    nondet key = KEYS.oneOf()
    keyStep(key)
  }

  action act_blur = emit("blur", "", false, List(), 0, 0, 0, do_blur(st), false, false, List(), List(), true)

  action act_enable = {
    nondet e = Set(true, false).oneOf()
    emit("enable", "", e, List(), 0, 0, 0, do_enable(st, e), false, false, List(), List(), true)
  }

  action act_read_only = {
    nondet r = Set(true, false).oneOf()
    emit("set_read_only", "", r, List(), 0, 0, 0, { ...st, ro: r }, false, false, List(), List(), true)
  }

  // Explicit typing through the engine API (no controller involvement).
  action act_type = {
    nondet i = INS.oneOf()
    val res = do_insert(st, i)
    all { res.cap, emit("insert", "", false, i, 0, 0, 0, res.st, false, false, List(), List(), res.ok) }
  }

  action act_selection = {
    nondet a = 0.to(13).oneOf()
    nondet h = 0.to(13).oneOf()
    emit("set_selection", "", false, List(), a, h, 0,
      { ...st, sa: clamp_b(st.text, a), sh: clamp_b(st.text, h) }, false, false, List(), List(), true)
  }

  action act_scroll = {
    nondet y = Set(-20, 0, 20, 40, 100).oneOf()
    emit("scroll_to", "", false, List(), 0, 0, y, { ...st, scroll: clamp_scroll(st, y) }, false, false, List(), List(), true)
  }

  action act_load = {
    nondet i = INS.union(Set(List(0, 1, 2), List(2, 1, 0, 1), List(0, 1, 1, 0, 2, 1))).oneOf()
    val res = do_set_doc(st, i)
    emit("load", "", false, i, 0, 0, 0, res.st, false, false, List(), List(), true)
  }

  action step = any {
    act_key,
    act_blur,
    act_enable,
    act_read_only,
    act_type,
    act_selection,
    act_scroll,
    act_load,
  }

  // ----- independent invariants (review contract) -----
  //
  // These are written against `pre` and the recorded inputs, not by re-running the
  // transition functions above.

  pure def sel_valid(s: S): bool = is_b(s.text, s.sa) and is_b(s.text, s.sh)

  pure def entry_valid(en: Entry): bool =
    is_b(en.bt, en.bsa) and is_b(en.bt, en.bsh) and is_b(en.at, en.asa) and is_b(en.at, en.ash)

  pure def vim_same(a: S, c: S): bool =
    a.en == c.en and a.mode == c.mode and a.pend == c.pend and a.cnt == c.cnt and
    a.pr_on == c.pr_on and a.pr == c.pr and a.reg == c.reg

  pure def vim_fresh(a: S): bool =
    a.mode == 0 and a.pend == List() and a.cnt == 0 and not(a.pr_on) and a.pr == List() and a.reg == List()

  pure def is_replace_key(o: str, key: str): bool = o == "key" and (key == "x" or key == "p")

  val inv_selection: bool = sel_valid(st)
  val inv_snapshots: bool = st.done.concat(st.undone).foldl(true, (acc, en) => acc and entry_valid(en))
  val inv_lines: bool = st.lines == nrows(st.text)
  val inv_dirty: bool = st.dirty == (st.text != st.base)
  val inv_bounds: bool =
    length(st.done) + length(st.undone) <= MAX_STACK and length(st.text) <= MAX_TEXT and
    length(st.pend) <= 2 and length(st.pr) <= 2 and length(st.reg) <= 1
  val inv_visible: bool = st.vf >= 0 and st.vf < st.vt and st.vt <= st.lines and st.scroll >= 0

  // Disabled: keys and blur are identity with no consumption and no command.
  val inv_disabled: bool =
    ((op == "key" or op == "blur") and not(pre.en)) implies (st == pre and not(con) and not(exo) and ok)

  // Commands only come from a submitted prompt of an enabled controller, verbatim.
  val inv_ex: bool =
    exo implies (op == "key" and k == "enter" and pre.en and pre.pr_on and length(pre.pr) > 0 and
      exn == pre.pr and exa == List() and con and not(st.pr_on) and st.pr == List())

  // Consumption: Insert pass-through never consumes and never changes anything.
  val inv_passthrough: bool =
    (op == "key" and pre.en and pre.mode == 1 and not(pre.pr_on) and k != "escape") implies
      (not(con) and st == pre)

  // Text authority for keys: only an accepted replace or a history restore changes text,
  // and a read-only engine never accepts a changing replace.
  val inv_text_authority: bool =
    (op == "key" and st.text != pre.text) implies
      (pre.en and (k == "u" or k == "ctrl-r" or ((k == "x" or k == "p") and not(pre.ro))))

  // Read-only denial: revision, text and both stacks and the transition survive.
  val inv_read_only_denied: bool =
    (is_replace_key(op, k) and pre.en and pre.ro) implies
      (st.text == pre.text and st.rev == pre.rev and st.done == pre.done and
       st.undone == pre.undone and st.tk == pre.tk and st.told == pre.told and st.tnew == pre.tnew)

  // Key revision law: at most one bump, a text change always bumps, and only the
  // text-authority keys of an enabled controller may bump (a restore of an entry whose
  // before and after texts are equal bumps without changing the text).
  val inv_key_revision: bool =
    (op == "key" or op == "blur") implies
      ((st.rev == pre.rev or st.rev == pre.rev + 1) and
       (st.text != pre.text implies st.rev == pre.rev + 1) and
       (st.rev == pre.rev + 1 implies
         (op == "key" and pre.en and (k == "x" or k == "p" or k == "u" or k == "ctrl-r"))))

  // A restore key flips the stacks by exactly one entry and publishes a Reset.
  val inv_restore_keys: bool =
    ((op == "key" and pre.en and (k == "u" or k == "ctrl-r") and st.rev == pre.rev + 1)) implies
      (st.tk == 2 and st.told == pre.rev and st.tnew == pre.rev + 1 and
       length(st.done) + length(st.undone) == length(pre.done) + length(pre.undone) and
       (if (k == "u") length(st.done) + 1 == length(pre.done)
        else length(st.done) == length(pre.done) + 1))

  // A recorded replace key publishes an Edit, pushes one entry and clears redo.
  val inv_replace_keys: bool =
    (is_replace_key(op, k) and pre.en and st.text != pre.text) implies
      (st.tk == 1 and st.told == pre.rev and st.tnew == pre.rev + 1 and
       length(st.done) == length(pre.done) + 1 and length(st.undone) == 0 and
       st.done.nth(length(st.done) - 1).bt == pre.text and st.done.nth(length(st.done) - 1).at == st.text)

  // Reveal: after a Move key (and Escape) the head row lies inside the viewport.
  pure def head_visible(s: S): bool = {
    val top = line_at(s.text, s.sh) * LH
    top >= s.scroll and top + LH <= s.scroll + s.vh
  }
  pure def moved_key(p: S, key: str): bool =
    key == "escape" or (not(p.pr_on) and p.mode == 0 and (key == "h" or key == "l" or key == "i"))
  // An empty register and an x at line end produce no replacement effect.
  // A read-only refusal still reveals the head when a replacement was requested.
  val inv_reveal: bool = {
    val replaces = pre.mode == 0 and not(pre.pr_on) and
      ((k == "x" and pre.sh < row_to(pre.text, pre.sh)) or (k == "p" and length(pre.reg) > 0))
    val restores = (k == "u" or k == "ctrl-r") and st.rev == pre.rev + 1
    (op == "key" and pre.en and (moved_key(pre, k) or replaces or restores)) implies head_visible(st)
  }

  // Toggle laws: exactly one revision bump, the document and transition untouched,
  // on -> on keeps the session, any other transition starts fresh or drops it.
  val inv_toggle: bool =
    (op == "enable") implies
      (st.rev == pre.rev + 1 and st.text == pre.text and st.sa == pre.sa and st.sh == pre.sh and
       st.done == pre.done and st.undone == pre.undone and st.tk == pre.tk and st.told == pre.told and
       st.tnew == pre.tnew and st.en == b and
       (if (pre.en and b) vim_same(st, pre) else vim_fresh(st)))

  // Load: one Reset bump, stacks kept, register kept, modal state back to Normal.
  val inv_load: bool =
    (op == "load") implies
      (st.rev == pre.rev + 1 and st.tk == 2 and st.told == pre.rev and st.tnew == pre.rev + 1 and
       st.text == ins and st.base == ins and st.sa == 0 and st.sh == 0 and st.scroll == 0 and
       st.done == pre.done and st.undone == pre.undone and st.en == pre.en and st.reg == pre.reg and
       st.mode == 0 and st.pend == List() and st.cnt == 0 and not(st.pr_on) and st.pr == List())

  // Blur: no host effect, prompt and register survive, never leaves Operator_Pending set.
  val inv_blur: bool =
    (op == "blur") implies
      (st.text == pre.text and st.rev == pre.rev and st.pr_on == pre.pr_on and st.pr == pre.pr and
       st.reg == pre.reg and st.pend == List() and st.cnt == 0 and st.mode != 2 and
       st.sa == pre.sa and st.sh == pre.sh and st.scroll == pre.scroll)

  // Direct host operations never disturb the controller.
  val inv_direct_ops: bool =
    (op == "insert" or op == "set_selection" or op == "scroll_to" or op == "set_read_only") implies
      (vim_same(st, pre) and (op == "insert" implies (st.rev == pre.rev + (if (ok) 1 else 0))))

  // Permission and shape are pure functions of the visible state.
  val inv_permission: bool =
    st.allow == (not(st.ro) and (if (st.en) (not(st.pr_on) and st.mode == 1) else true)) and
    st.shape == (if (not(st.en)) 0 else if (st.mode == 1) 0 else if (st.mode == 2) 2 else 1)

  // Controller bookkeeping stays in range.
  val inv_modal_state: bool =
    (not(st.en) implies vim_fresh(st)) and
    (st.pr_on implies (st.mode == 0 and length(st.pend) == 0)) and
    (st.mode == 2 implies (length(st.pend) >= 1 and length(st.pend) <= 2)) and
    (length(st.pend) == 0 implies st.cnt == 0)

  val safe: bool = and {
    inv_selection,
    inv_snapshots,
    inv_lines,
    inv_dirty,
    inv_bounds,
    inv_visible,
    inv_disabled,
    inv_ex,
    inv_passthrough,
    inv_text_authority,
    inv_read_only_denied,
    inv_key_revision,
    inv_restore_keys,
    inv_replace_keys,
    inv_reveal,
    inv_toggle,
    inv_load,
    inv_blur,
    inv_direct_ops,
    inv_permission,
    inv_modal_state,
  }

  // ----- reachability witnesses -----
  //
  // Each `never_*` is expected to be VIOLATED: a counterexample is a trace that reaches
  // the case. Reached cases are reported separately from the randomized sample count.
  // Run e.g. `quint run --invariant never_ro_denied vim_binding.qnt`.

  val never_ro_denied: bool = not(is_replace_key(op, k) and pre.en and pre.ro and pre.mode == 0 and pre.text != List())
  val never_unicode_paste: bool = not(op == "key" and k == "p" and st.text != pre.text and List(2) == pre.reg)
  val never_insert_escape: bool = not(op == "key" and k == "escape" and pre.mode == 1)
  val never_ex: bool = not(exo)
  val never_prompt_blur: bool = not(op == "blur" and pre.pr_on)
  val never_restore_ro: bool = not(op == "key" and (k == "u" or k == "ctrl-r") and pre.ro and st.text != pre.text)
  val never_toggle_keep: bool = not(op == "enable" and pre.en and b and pre.mode == 1)
  val never_load_boundary: bool = not(op == "load" and pre.en and (pre.pr_on or pre.mode != 0))
  val never_counted_move: bool = not(op == "key" and k == "l" and length(pre.pend) > 0)
  val never_op_cancel: bool = not(op == "key" and pre.mode == 2 and k == "z")

  action loadPair = {
    val pair = List(2, 0)
    emit("load", "", false, pair, 0, 0, 0, do_set_doc(st, pair).st, false, false, List(), List(), true)
  }

  run unicodePasteTest =
    init.then(loadPair).then(keyStep("x")).then(keyStep("p"))
      .expect(safe and not(never_unicode_paste) and st.text == List(0, 2))

  run countedMoveTest =
    init.then(loadPair).then(keyStep("2")).then(keyStep("l"))
      .expect(safe and not(never_counted_move) and st.sh == 2 and st.cnt == 0)

  run equalTextRestoreTest =
    init.then(loadPair).then(keyStep("x")).then(loadPair).then(keyStep("u"))
      .expect(safe and st.text == pre.text and st.rev == pre.rev + 1 and length(st.undone) == 1)
}
