// Bounded, implementation-independent model of the editor engine (Vim, language,
// decorations and palette are out of scope; see design.md).
//
// Text is a list of scalar IDs: 0 = "a" (1 byte), 1 = LF (1 byte), 2 = "é" (2 bytes).
// Byte offsets, boundaries and rows are derived from the list, never stored.
//
// Bounds: text <= 6 scalars, action offsets 0..13, inserted lists <= 2 scalars,
// done + undone <= 3 entries, 60 steps (set by the runner). A transition that
// would exceed a bound is disabled before sampling (`cap`). Engine-side
// rejection (denied event, bad range) is modeled; allocation failure and history
// eviction are not.
//
// Geometry is exact integers: 20 px rows, viewport 600/20/40 (0 is the invalid
// request), signed scroll deltas. Preferred columns and vertical motion are not
// modeled (Odin unit tests cover them).
//
// Every post-state records the operation and all arguments (unused ones reset
// to 0 / false / empty), the full engine state `st`, the pre-state `pre` and the
// status `ok`. Argument roles by op:
//   replace: ev, rec, f, t, ins, na, nh        insert: ins
//   set_selection: na, nh                      set_composition: rec (present), f, t
//   set_read_only: rec                         set_doc: ins (the loaded text)
//   set_viewport / scroll_to / scroll_by: num
module editor {
  type Entry = {
    bt: List[int], // before text
    at: List[int], // after text
    bsa: int, // before selection anchor / head
    bsh: int,
    asa: int, // after selection anchor / head
    ash: int,
  }

  type S = {
    text: List[int],
    sa: int, // selection anchor (bytes)
    sh: int, // selection head (bytes)
    ch: bool, // composition present
    cf: int,
    ct: int,
    ro: bool,
    base: List[int], // clean baseline
    done: List[Entry], // oldest first, back = next undo
    undone: List[Entry],
    rev: int,
    lines: int, // heightmap line count
    vh: int,
    scroll: int,
    dirty: bool,
    vf: int, // visible_range from / to
    vt: int,
  }

  type R = { st: S, ok: bool, cap: bool }

  pure val LH: int = 20
  pure val MAX_TEXT: int = 6
  pure val MAX_STACK: int = 3

  var op: str
  var ev: int
  var rec: bool
  var f: int
  var t: int
  var ins: List[int]
  var na: int
  var nh: int
  var num: int
  var st: S
  var pre: S
  var ok: bool

  // ----- text and boundaries -----

  pure def wid(x: int): int = if (x == 2) 2 else 1
  pure def bytes(l: List[int]): int = l.foldl(0, (a, x) => a + wid(x))
  pure def nrows(l: List[int]): int = 1 + l.foldl(0, (a, x) => if (x == 1) a + 1 else a)
  pure def lo2(a: int, b: int): int = if (a < b) a else b
  pure def hi2(a: int, b: int): int = if (a > b) a else b

  pure def is_b(l: List[int], p: int): bool =
    0.to(length(l)).exists(k => bytes(l.slice(0, k)) == p)

  // Largest boundary <= p.
  pure def clamp_b(l: List[int], p: int): int =
    0.to(length(l)).fold(0, (acc, k) => {
      val b = bytes(l.slice(0, k))
      if (b <= p) b else acc
    })

  // Scalar index whose prefix has p bytes (p must be a boundary).
  pure def k_at(l: List[int], p: int): int =
    0.to(length(l)).fold(0, (acc, k) => if (bytes(l.slice(0, k)) == p) k else acc)

  // Largest boundary strictly below the clamped position (0 stays 0).
  pure def prev_b(l: List[int], p: int): int = {
    val c = clamp_b(l, p)
    0.to(length(l)).fold(0, (acc, k) => {
      val b = bytes(l.slice(0, k))
      if (b < c) b else acc
    })
  }

  // Smallest boundary strictly above the clamped position (EOF stays EOF).
  pure def next_b(l: List[int], p: int): int = {
    val c = clamp_b(l, p)
    0.to(length(l)).fold(bytes(l), (acc, k) => {
      val b = bytes(l.slice(0, k))
      if (b > c and b < acc) b else acc
    })
  }

  // Line containing byte p: one plus the LFs that end at or before p.
  pure def line_at(l: List[int], p: int): int = {
    val pc = lo2(p, bytes(l))
    l.indices().fold(0, (acc, k) =>
      if (l.nth(k) == 1 and bytes(l.slice(0, k + 1)) <= pc) acc + 1 else acc
    )
  }

  // Emaki.Doc mapPos: Before for the range start, After for the end.
  pure def map_pos(ef: int, et: int, k: int, aft: bool, pos: int): int =
    if (pos < ef) pos
    else if (pos > et) pos - (et - ef) + k
    else if (ef < et and pos == ef) ef
    else if (ef < et and pos == et) ef + k
    else if (aft) ef + k
    else ef

  // ----- geometry (uniform 20 px rows; blocks are covered by Odin tests) -----

  pure def total_h(s: S): int = s.lines * LH
  pure def max_scroll(s: S, v: int): int = hi2(total_h(s) - hi2(v, 0), 0)

  pure def clamp_scroll(s: S, y: int): int = {
    val x0 = if (y < 0) 0 else y
    val hi = max_scroll(s, s.vh)
    if (x0 > hi) hi else x0
  }

  // heightmap line_at_height for y >= 0.
  pure def row_at(s: S, y: int): int =
    if (y >= total_h(s)) s.lines - 1 else y / LH

  // Recompute derived fields: dirty and the visible range.
  pure def norm(s: S): S = {
    val from = row_at(s, hi2(s.scroll, 0))
    val last = row_at(s, hi2(s.scroll + hi2(s.vh, 0), 0))
    { ...s, dirty: s.text != s.base, vf: from, vt: lo2(s.lines, hi2(from, last + 1)) }
  }

  // scroll_to_caret
  pure def reveal(s: S): S = {
    val top = line_at(s.text, s.sh) * LH
    val bot = top + LH
    val sc =
      if (top < s.scroll) clamp_scroll(s, top)
      else if (bot > s.scroll + s.vh) clamp_scroll(s, bot - s.vh)
      else s.scroll
    norm({ ...s, scroll: sc })
  }

  // ----- transitions as pure functions -----

  pure def reject(s: S): R = { st: s, ok: false, cap: true }

  // apply_edit
  pure def repl(s: S, e: int, r: bool, ef: int, et: int, i: List[int], a: int, h: int): R = {
    val changed = ef != et or length(i) > 0
    if (s.ro and changed and e <= 3) reject(s)
    else if (not(ef <= et and et <= bytes(s.text) and is_b(s.text, ef) and is_b(s.text, et))) reject(s)
    else {
      val nt = s.text.slice(0, k_at(s.text, ef)).concat(i).concat(s.text.slice(k_at(s.text, et), length(s.text)))
      val sa2 = clamp_b(nt, a)
      val sh2 = clamp_b(nt, h)
      val k = bytes(i)
      val cf2 = if (s.ch) map_pos(ef, et, k, false, s.cf) else s.cf
      val ct2 = if (s.ch) map_pos(ef, et, k, true, s.ct) else s.ct
      val recorded = r and changed
      val entry = { bt: s.text, at: nt, bsa: s.sa, bsh: s.sh, asa: sa2, ash: sh2 }
      val done2 = if (recorded) s.done.append(entry) else s.done
      val undone2 = if (recorded) List() else s.undone
      val s2 = norm({
        ...s,
        text: nt,
        sa: sa2,
        sh: sh2,
        cf: cf2,
        ct: ct2,
        done: done2,
        undone: undone2,
        rev: s.rev + 1,
        lines: nrows(nt),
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

  pure def do_delete_back(s: S): R = {
    val ef = if (s.sa != s.sh) lo2(s.sa, s.sh) else prev_b(s.text, s.sh)
    val et = if (s.sa != s.sh) hi2(s.sa, s.sh) else s.sh
    if (ef == et) reject(s) else reveal_on_ok(repl(s, 2, true, ef, et, List(), ef, ef))
  }

  pure def do_delete_fwd(s: S): R = {
    val ef = if (s.sa != s.sh) lo2(s.sa, s.sh) else s.sh
    val et = if (s.sa != s.sh) hi2(s.sa, s.sh) else next_b(s.text, s.sh)
    if (ef == et) reject(s) else reveal_on_ok(repl(s, 3, true, ef, et, List(), ef, ef))
  }

  // undo/redo: install the snapshot, length-clamp the saved selection, reveal.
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
      }
      { st: reveal(norm(s2)), ok: true, cap: true }
    }

  pure def do_set_doc(s: S, i: List[int]): R = {
    val s2 = norm({
      ...s,
      text: i,
      base: i,
      sa: 0,
      sh: 0,
      ch: false,
      cf: 0,
      ct: 0,
      scroll: 0,
      rev: s.rev + 1,
      lines: nrows(i),
    })
    { st: s2, ok: true, cap: true }
  }

  // ----- recording a step -----

  action emit(o: str, e: int, r: bool, ef: int, et: int, i: List[int], a: int, h: int, n: int, res: R): bool = all {
    op' = o,
    ev' = e,
    rec' = r,
    f' = ef,
    t' = et,
    ins' = i,
    na' = a,
    nh' = h,
    num' = n,
    st' = res.st,
    pre' = st,
    ok' = res.ok,
  }

  // ----- actions -----

  pure val INS: Set[List[int]] =
    Set(List()).union(0.to(2).map(x => List(x))).union(0.to(2).map(x => 0.to(2).map(y => List(x, y))).flatten())

  pure val EMPTY: S = {
    text: List(),
    sa: 0,
    sh: 0,
    ch: false,
    cf: 0,
    ct: 0,
    ro: false,
    base: List(),
    done: List(),
    undone: List(),
    rev: 0,
    lines: 1,
    vh: 600,
    scroll: 0,
    dirty: false,
    vf: 0,
    vt: 1,
  }

  action init = all {
    op' = "init",
    ev' = 0,
    rec' = false,
    f' = 0,
    t' = 0,
    ins' = List(),
    na' = 0,
    nh' = 0,
    num' = 0,
    st' = norm(EMPTY),
    pre' = norm(EMPTY),
    ok' = true,
  }

  action replace_any = {
    nondet e = 0.to(5).oneOf()
    nondet r = Set(true, false).oneOf()
    nondet ef = 0.to(13).oneOf()
    nondet et = 0.to(13).oneOf()
    nondet i = INS.oneOf()
    nondet a = 0.to(13).oneOf()
    nondet h = 0.to(13).oneOf()
    val res = repl(st, e, r, ef, et, i, a, h)
    all { res.cap, emit("replace", e, r, ef, et, i, a, h, 0, res) }
  }

  action insert_any = {
    nondet i = INS.oneOf()
    val res = do_insert(st, i)
    all { res.cap, emit("insert", 0, false, 0, 0, i, 0, 0, 0, res) }
  }

  action delete_back_a = {
    val res = do_delete_back(st)
    all { res.cap, emit("delete_backward", 0, false, 0, 0, List(), 0, 0, 0, res) }
  }

  action delete_fwd_a = {
    val res = do_delete_fwd(st)
    all { res.cap, emit("delete_forward", 0, false, 0, 0, List(), 0, 0, 0, res) }
  }

  action undo_a = emit("undo", 0, false, 0, 0, List(), 0, 0, 0, do_undo(st))
  action redo_a = emit("redo", 0, false, 0, 0, List(), 0, 0, 0, do_redo(st))

  action set_doc_any = {
    nondet i = INS.union(Set(List(0, 1, 2), List(2, 1, 0, 1), List(0, 1, 1, 0, 2, 1))).oneOf()
    emit("set_doc", 0, false, 0, 0, i, 0, 0, 0, do_set_doc(st, i))
  }

  action mark_clean_a = emit("mark_clean", 0, false, 0, 0, List(), 0, 0, 0,
    { st: norm({ ...st, base: st.text }), ok: true, cap: true })

  action set_selection_any = {
    nondet a = 0.to(13).oneOf()
    nondet h = 0.to(13).oneOf()
    emit("set_selection", 0, false, 0, 0, List(), a, h, 0,
      { st: norm({ ...st, sa: clamp_b(st.text, a), sh: clamp_b(st.text, h) }), ok: true, cap: true })
  }

  action select_all_a = emit("select_all", 0, false, 0, 0, List(), 0, 0, 0,
    { st: norm({ ...st, sa: 0, sh: bytes(st.text) }), ok: true, cap: true })

  action set_composition_any = {
    nondet r = Set(true, false).oneOf()
    nondet ef = 0.to(13).oneOf()
    nondet et = 0.to(13).oneOf()
    // Arbitrary caller offsets are stored unchecked (absent resets the range).
    val s2 = if (r) { ...st, ch: true, cf: ef, ct: et } else { ...st, ch: false, cf: 0, ct: 0 }
    emit("set_composition", 0, r, if (r) ef else 0, if (r) et else 0, List(), 0, 0, 0,
      { st: norm(s2), ok: true, cap: true })
  }

  action set_read_only_any = {
    nondet r = Set(true, false).oneOf()
    emit("set_read_only", 0, r, 0, 0, List(), 0, 0, 0, { st: norm({ ...st, ro: r }), ok: true, cap: true })
  }

  action set_viewport_any = {
    nondet v = Set(600, 20, 40, 0).oneOf()
    val s2 = if (v > 0) { ...st, vh: v, scroll: clamp_scroll({ ...st, vh: v }, st.scroll) } else st
    emit("set_viewport", 0, false, 0, 0, List(), 0, 0, v, { st: norm(s2), ok: v > 0, cap: true })
  }

  action scroll_to_any = {
    nondet y = Set(-20, 0, 1, 20, 40, 100).oneOf()
    emit("scroll_to", 0, false, 0, 0, List(), 0, 0, y,
      { st: norm({ ...st, scroll: clamp_scroll(st, y) }), ok: true, cap: true })
  }

  action scroll_by_any = {
    nondet d = Set(-40, -20, -1, 0, 1, 20, 40).oneOf()
    emit("scroll_by", 0, false, 0, 0, List(), 0, 0, d,
      { st: norm({ ...st, scroll: clamp_scroll(st, st.scroll + d) }), ok: true, cap: true })
  }

  action scroll_to_caret_a = emit("scroll_to_caret", 0, false, 0, 0, List(), 0, 0, 0,
    { st: reveal(st), ok: true, cap: true })

  action step = any {
    replace_any,
    insert_any,
    delete_back_a,
    delete_fwd_a,
    undo_a,
    redo_a,
    set_doc_any,
    mark_clean_a,
    set_selection_any,
    select_all_a,
    set_composition_any,
    set_read_only_any,
    set_viewport_any,
    scroll_to_any,
    scroll_by_any,
    scroll_to_caret_a,
  }

  // ----- independent invariants (review contract) -----

  pure def sel_valid(s: S): bool = is_b(s.text, s.sa) and is_b(s.text, s.sh)

  pure def entry_valid(en: Entry): bool =
    is_b(en.bt, en.bsa) and is_b(en.bt, en.bsh) and is_b(en.at, en.asa) and is_b(en.at, en.ash)

  // Live selection endpoints are scalar boundaries; saved ones are valid in their own snapshot.
  val inv_selection: bool = sel_valid(st)
  val inv_snapshots: bool = st.done.concat(st.undone).foldl(true, (acc, en) => acc and entry_valid(en))

  // The heightmap count tracks the document after every synchronizing step.
  val inv_lines: bool = st.lines == nrows(st.text)

  // Dirty is byte inequality with the last clean snapshot.
  val inv_dirty: bool = st.dirty == (st.text != st.base)

  // Stacks stay within the model bound.
  val inv_bounds: bool = length(st.done) + length(st.undone) <= MAX_STACK and length(st.text) <= MAX_TEXT

  // Ordered visible range inside the row count; scroll never negative.
  val inv_visible: bool = st.vf >= 0 and st.vf < st.vt and st.vt <= st.lines and st.scroll >= 0

  // Explicit clamp paths leave scroll within [0, max_scroll].
  val inv_scroll_bound: bool =
    (op == "scroll_to" or op == "scroll_by" or (op == "set_viewport" and ok)) implies
      (st.scroll >= 0 and st.scroll <= max_scroll(st, st.vh))

  pure def edit_op(o: str): bool =
    o == "replace" or o == "insert" or o == "delete_backward" or o == "delete_forward" or o == "undo" or o == "redo"

  // A rejection or recoverable failure preserves every observable (identity), revision included.
  val inv_rejection: bool = (not(ok) and (edit_op(op) or op == "set_viewport")) implies st == pre

  // A successful replacement, load or restore bumps once; everything else leaves it alone.
  val inv_revision: bool = {
    val bumps = ok and (edit_op(op) or op == "set_doc")
    st.rev == pre.rev + (if (bumps) 1 else 0)
  }

  // Recorded changing edits push one entry and clear redo; unrecorded edits leave both stacks.
  val inv_history_push: bool =
    (op == "replace" and ok) implies {
      val changed = f != t or length(ins) > 0
      if (rec and changed)
        (length(st.done) == length(pre.done) + 1 and length(st.undone) == 0 and
          st.done.nth(length(st.done) - 1).bt == pre.text and st.done.nth(length(st.done) - 1).at == st.text)
      else
        (st.done == pre.done and st.undone == pre.undone)
    }

  val inv_restore: bool = {
    val undo_ok = (op == "undo" and ok) implies
      (length(st.done) + 1 == length(pre.done) and length(st.undone) == length(pre.undone) + 1 and
        st.text == pre.done.nth(length(pre.done) - 1).bt and
        st.undone.nth(length(st.undone) - 1) == pre.done.nth(length(pre.done) - 1))
    val redo_ok = (op == "redo" and ok) implies
      (length(st.undone) + 1 == length(pre.undone) and length(st.done) == length(pre.done) + 1 and
        st.text == pre.undone.nth(length(pre.undone) - 1).at and
        st.done.nth(length(st.done) - 1) == pre.undone.nth(length(pre.undone) - 1))
    undo_ok and redo_ok
  }

  // Load keeps both stacks, resets the cursor, scroll and composition, and is clean.
  val inv_load: bool =
    (op == "set_doc") implies
      (st.text == ins and st.base == ins and st.sa == 0 and st.sh == 0 and not(st.ch) and st.scroll == 0 and
        st.done == pre.done and st.undone == pre.undone and not(st.dirty))

  val inv_mark_clean: bool = (op == "mark_clean") implies (not(st.dirty) and st.text == pre.text and st.rev == pre.rev)

  // Read-only: no denied user edit ever changes the text.
  val inv_read_only: bool =
    and {
      (op == "insert" or op == "delete_backward" or op == "delete_forward") implies (pre.ro implies st.text == pre.text),
      (op == "replace" and pre.ro and ev <= 3 and (f != t or length(ins) > 0)) implies (not(ok) and st.text == pre.text)
    }

  val safe: bool = and {
    inv_selection,
    inv_snapshots,
    inv_lines,
    inv_dirty,
    inv_bounds,
    inv_visible,
    inv_scroll_bound,
    inv_rejection,
    inv_revision,
    inv_history_push,
    inv_restore,
    inv_load,
    inv_mark_clean,
    inv_read_only,
  }

  // ----- reachability witnesses -----
  //
  // Each `never_*` is expected to be VIOLATED: a counterexample is a trace that
  // reaches the case. Run `quint run --invariant never_X editor.qnt` to obtain it.
  // Reached cases are reported separately from the randomized sample count.

  val never_ro_reject: bool = not(op == "replace" and not(ok) and pre.ro and (f != t or length(ins) > 0) and ev <= 3)
  val never_empty_edit: bool = not(op == "replace" and ok and f == t and length(ins) == 0)
  val never_multiline_replace: bool = not(op == "replace" and ok and length(ins) > 0 and ins.foldl(false, (a, x) => a or x == 1) and f != t)
  val never_undo_then_branch: bool = not(op == "replace" and ok and rec and length(pre.undone) > 0)
  // A restore that makes a clean document dirty (after a load or mark_clean).
  val never_undo_makes_dirty: bool = not(op == "undo" and ok and st.dirty and not(pre.dirty))
  val never_load_with_history: bool = not(op == "set_doc" and length(pre.done) + length(pre.undone) > 0)
}
