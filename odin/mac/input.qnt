// Bounded, implementation-independent model of the input synchronization between the
// editor engine and one single-line text-client session (odin/mac/sync).
//
// Scalars are IDs: 0 = "a" (UTF-8 1, UTF-16 1), 1 = LF (1, 1), 2 = "猫" (3, 1),
// 3 = "😀" (4, 2). Every byte and UTF-16 offset is derived from the scalar lists by prefix
// sums; the model never stores a table. All stored offsets are UTF-8 bytes of the document
// except the session's own fields (`su_*`, `mu_*`), which are UTF-16 units of the projection.
//
// Bounds: document <= 8 scalars, rollback <= 8 (it is a span of the document), payloads
// <= 2 scalars, done + undone <= 4 entries, native range arguments 0..17 plus a distinct
// missing tag. A transition that would exceed a bound is disabled (`cap`) before it is
// generated. Native range arguments that fall inside a surrogate pair or past the end are
// real rejected actions that leave the state unchanged.
//
// Argument roles by op (unused ones are reset to false / 0 / empty in the post-state):
//   mark:   pay, sm/sl/sn (relative selection inside the payload), rm/rl/rn (replacement)
//   commit: pay, rm/rl/rn
//   paste:  pay           select: xa, xh (scalar indices)      move_*: ext
//   unmark, cancel, return, delete_*, select_all, undo, redo, blur, focus: none
//
// Projection contract mirrored from the design: idle projection is the head row (LF
// excluded), local selection ordered, collapsed to the head when the anchor leaves the row;
// while composing the projection is fixed; a missing replacement over a cross-row selection
// uses the joined prefix + suffix projection.
module input {
  type Entry = {
    bt: List[int], // before text
    at: List[int], // after text
    bsa: int, // before selection anchor / head (bytes, valid in bt)
    bsh: int,
    asa: int, // after selection anchor / head (bytes, valid in at)
    ash: int,
  }

  type S = {
    text: List[int],
    sa: int, // engine selection anchor / head (bytes)
    sh: int,
    mk: bool, // engine composition present
    mf: int, // composition bytes in the document
    mt: int,
    rbk: bool, // rollback active
    rbb: int, // rollback span start / end (document bytes)
    rbe: int,
    rbo: List[int], // original span
    rba: int, // original directed selection
    rbh: int,
    pb: int, // session projection base (document bytes) and length (bytes)
    pl: int,
    ls_lo: int, // session selection, local ordered bytes
    ls_hi: int,
    su_lo: int, // session selected range, UTF-16 units [lo, hi)
    su_hi: int,
    mu_lo: int, // session marked range, UTF-16 units, -1 when idle
    mu_hi: int,
    done: List[Entry],
    undone: List[Entry],
    rev: int,
    foc: bool,
    cmds: int, // actions executed (rejected ones included)
    status: str, // "init" | "ok" | "rejected"
    lst: str, // op of this step
  }

  type R = { st: S, ok: bool, cap: bool }
  type EP = { pt: List[int], pb: int, pe: int, lo: int, hi: int, joined: bool }

  pure val MAX_TEXT: int = 8
  pure val MAX_HIST: int = 4

  var op: str
  var rm: bool
  var rl: int
  var rn: int
  var pay: List[int]
  var sm: bool
  var sl: int
  var sn: int
  var xa: int
  var xh: int
  var ext: bool
  var st: S
  var pre: S
  var ok: bool

  // ----- scalar arithmetic -----

  pure def wid8(x: int): int = if (x == 2) 3 else if (x == 3) 4 else 1
  pure def wid16(x: int): int = if (x == 3) 2 else 1
  pure def b8(l: List[int]): int = l.foldl(0, (a, x) => a + wid8(x))
  pure def u16(l: List[int]): int = l.foldl(0, (a, x) => a + wid16(x))
  pure def pre8(l: List[int], k: int): int = b8(l.slice(0, k))
  pure def pre16(l: List[int], k: int): int = u16(l.slice(0, k))
  pure def lo2(a: int, b: int): int = if (a < b) a else b
  pure def hi2(a: int, b: int): int = if (a > b) a else b

  // Scalar index at a byte / UTF-16 offset; -1 when the offset is not on a boundary.
  // The match is unique because every scalar has positive width.
  pure def kb(l: List[int], b: int): int =
    0.to(length(l)).filter(k => pre8(l, k) == b).fold(-1, (a, k) => k)
  pure def ku(l: List[int], u: int): int =
    0.to(length(l)).filter(k => pre16(l, k) == u).fold(-1, (a, k) => k)

  pure def is_b(l: List[int], b: int): bool = kb(l, b) >= 0

  // Row of scalar index h: [rstart, rend) with the LF at rend belonging to the row.
  pure def rstart(l: List[int], h: int): int =
    0.to(h).filter(k => if (k == 0) true else l.nth(k - 1) == 1).fold(0, (a, k) => hi2(a, k))
  pure def rend(l: List[int], h: int): int =
    h.to(length(l)).filter(k => if (k == length(l)) true else l.nth(k) == 1).fold(length(l), (a, k) => lo2(a, k))

  pure def has_lf(l: List[int]): bool = l.foldl(false, (a, x) => a or x == 1)

  pure def splice(l: List[int], ef: int, et: int, ins: List[int]): List[int] =
    l.slice(0, kb(l, ef)).concat(ins).concat(l.slice(kb(l, et), length(l)))

  pure def prev8(l: List[int], b: int): int = {
    val k = kb(l, b)
    if (k <= 0) 0 else pre8(l, k - 1)
  }

  pure def next8(l: List[int], b: int): int = {
    val k = kb(l, b)
    if (k >= length(l)) b8(l) else pre8(l, k + 1)
  }

  // ----- projection -----

  // The idle projection of the engine: head row, ordered local selection, collapsed at the
  // head when the anchor is outside [row start, row end].
  pure def proj_idle(l: List[int], a: int, h: int): { pb: int, pl: int, lo: int, hi: int } = {
    val hk = kb(l, h)
    val ak = kb(l, a)
    val b = rstart(l, hk)
    val e = rend(l, hk)
    val base = pre8(l, b)
    val inrow = ak >= b and ak <= e
    {
      pb: base,
      pl: pre8(l, e) - base,
      lo: if (inrow) lo2(a, h) - base else h - base,
      hi: if (inrow) hi2(a, h) - base else h - base,
    }
  }

  pure def ptext(s: S): List[int] = s.text.slice(kb(s.text, s.pb), kb(s.text, s.pb + s.pl))

  // Recomputes the UTF-16 fields from the byte fields.
  pure def fin(s: S): S = {
    val pt = ptext(s)
    {
      ...s,
      su_lo: pre16(pt, kb(pt, s.ls_lo)),
      su_hi: pre16(pt, kb(pt, s.ls_hi)),
      mu_lo: if (s.mk) pre16(pt, kb(pt, s.mf - s.pb)) else -1,
      mu_hi: if (s.mk) pre16(pt, kb(pt, s.mt - s.pb)) else -1,
    }
  }

  pure def reproj(s: S): S = {
    val p = proj_idle(s.text, s.sa, s.sh)
    fin({ ...s, pb: p.pb, pl: p.pl, ls_lo: p.lo, ls_hi: p.hi })
  }

  pure def clear_mark(s: S): S = { ...s, mk: false, mf: 0, mt: 0, rbk: false, rbb: 0, rbe: 0, rbo: List(), rba: 0, rbh: 0 }

  // ----- engine edit -----

  pure def edit_cap(s: S, ef: int, et: int, ins: List[int]): bool = {
    val changed = ef != et or length(ins) > 0
    length(splice(s.text, ef, et, ins)) <= MAX_TEXT and (if (changed) length(s.done) + 1 <= MAX_HIST else true)
  }

  // One accepted engine replacement: bumps the revision once and records history when the
  // edit changes anything (clearing redo). The composition fields are the caller's.
  pure def do_edit(s: S, ef: int, et: int, ins: List[int], nsa: int, nsh: int): S = {
    val nt = splice(s.text, ef, et, ins)
    val changed = ef != et or length(ins) > 0
    val entry = { bt: s.text, at: nt, bsa: s.sa, bsh: s.sh, asa: nsa, ash: nsh }
    {
      ...s,
      text: nt,
      sa: nsa,
      sh: nsh,
      rev: s.rev + 1,
      done: if (changed) s.done.append(entry) else s.done,
      undone: if (changed) List() else s.undone,
    }
  }

  // ----- native range resolution (UTF-16 against a scalar list) -----

  pure def units_ok(l: List[int], loc: int, n: int): bool =
    loc <= u16(l) and n <= u16(l) - loc and ku(l, loc) >= 0 and ku(l, loc + n) >= 0

  // The projection a native call acts on. A missing replacement over a selection whose
  // anchor leaves the projection while idle uses the joined prefix + suffix of the ordered
  // endpoints' rows, caret at the join.
  pure def eff(s: S, rmiss: bool): EP = {
    val outside = s.sa != s.sh and (s.sa < s.pb or s.sa > s.pb + s.pl or s.sh < s.pb or s.sh > s.pb + s.pl)
    if (not(s.mk) and rmiss and outside) {
      val lk = kb(s.text, lo2(s.sa, s.sh))
      val hk = kb(s.text, hi2(s.sa, s.sh))
      val b = rstart(s.text, lk)
      val e = rend(s.text, hk)
      val prefix = s.text.slice(b, lk)
      val suffix = s.text.slice(hk, e)
      { pt: prefix.concat(suffix), pb: pre8(s.text, b), pe: pre8(s.text, e), lo: b8(prefix), hi: b8(prefix), joined: true }
    } else {
      { pt: ptext(s), pb: s.pb, pe: s.pb + s.pl, lo: s.ls_lo, hi: s.ls_hi, joined: false }
    }
  }

  // Local scalar target [ta, tb): an explicit range wins, then the mark, then the selection.
  pure def target(s: S, ep: EP, rmiss: bool, rloc: int, rlen: int): { ok: bool, ta: int, tb: int } =
    if (rmiss)
      (if (s.mk) { ok: true, ta: kb(ep.pt, s.mf - ep.pb), tb: kb(ep.pt, s.mt - ep.pb) }
       else { ok: true, ta: kb(ep.pt, ep.lo), tb: kb(ep.pt, ep.hi) })
    else if (units_ok(ep.pt, rloc, rlen)) { ok: true, ta: ku(ep.pt, rloc), tb: ku(ep.pt, rloc + rlen) }
    else { ok: false, ta: 0, tb: 0 }

  // ----- transitions -----

  pure def reject(s: S): R = { st: s, ok: false, cap: true }
  pure def accept(s: S): R = { st: s, ok: true, cap: true }

  pure def do_mark(s: S, py: List[int], smiss: bool, sloc: int, slen: int, rmiss: bool, rloc: int, rlen: int): R = {
    val ep = eff(s, rmiss)
    val tg = target(s, ep, rmiss, rloc, rlen)
    val relok = if (smiss) true else units_ok(py, sloc, slen)
    if (not(tg.ok) or not(relok)) reject(s)
    else {
      val p = length(py)
      val ta = tg.ta
      val tb = tg.tb
      val nl = ep.pt.slice(0, ta).concat(py).concat(ep.pt.slice(tb, length(ep.pt)))
      val ri = if (smiss) p else ku(py, sloc)
      val rj = if (smiss) p else ku(py, sloc + slen)
      val sel_lo = if (p == 0) ta else ta + ri
      val sel_hi = if (p == 0) ta else ta + rj
      val ef = if (ep.joined) ep.pb else ep.pb + pre8(ep.pt, ta)
      val et = if (ep.joined) ep.pe else ep.pb + pre8(ep.pt, tb)
      val ins = if (ep.joined) nl else py
      val nsa = ep.pb + pre8(nl, sel_lo)
      val nsh = ep.pb + pre8(nl, sel_hi)
      val cap = edit_cap(s, ef, et, ins)
      val s1 = do_edit(s, ef, et, ins, nsa, nsh)
      if (p == 0) { st: reproj(clear_mark(s1)), ok: true, cap: cap }
      else {
        val starts = not(s.rbk)
        val orig = s.text.slice(kb(s.text, ep.pb), kb(s.text, ep.pe))
        val s2 = {
          ...s1,
          mk: true,
          mf: ep.pb + pre8(nl, ta),
          mt: ep.pb + pre8(nl, ta + p),
          rbk: true,
          rbb: if (starts) ep.pb else s.rbb,
          rbe: ep.pb + b8(nl),
          rbo: if (starts) orig else s.rbo,
          rba: if (starts) s.sa else s.rba,
          rbh: if (starts) s.sh else s.rbh,
          pb: ep.pb,
          pl: b8(nl),
          ls_lo: pre8(nl, sel_lo),
          ls_hi: pre8(nl, sel_hi),
        }
        { st: fin(s2), ok: true, cap: cap }
      }
    }
  }

  pure def do_commit(s: S, py: List[int], rmiss: bool, rloc: int, rlen: int): R = {
    val ep = eff(s, rmiss)
    val tg = target(s, ep, rmiss, rloc, rlen)
    if (not(tg.ok)) reject(s)
    else {
      val p = length(py)
      val ta = tg.ta
      val tb = tg.tb
      val nl = ep.pt.slice(0, ta).concat(py).concat(ep.pt.slice(tb, length(ep.pt)))
      val ef = if (ep.joined) ep.pb else ep.pb + pre8(ep.pt, ta)
      val et = if (ep.joined) ep.pe else ep.pb + pre8(ep.pt, tb)
      val ins = if (ep.joined) nl else py
      val caret = ep.pb + pre8(nl, ta + p)
      val cap = edit_cap(s, ef, et, ins)
      val s1 = do_edit(s, ef, et, ins, caret, caret)
      { st: reproj(clear_mark(s1)), ok: true, cap: cap }
    }
  }

  pure def do_unmark(s: S): R = if (s.mk) accept(reproj(clear_mark(s))) else accept(s)

  pure def do_cancel(s: S): R =
    if (not(s.mk)) accept(s)
    else {
      val same = s.text.slice(kb(s.text, s.rbb), kb(s.text, s.rbe)) == s.rbo
      if (same) accept(reproj(clear_mark({ ...s, sa: s.rba, sh: s.rbh })))
      else {
        val cap = edit_cap(s, s.rbb, s.rbe, s.rbo)
        val s1 = do_edit(s, s.rbb, s.rbe, s.rbo, s.rba, s.rbh)
        { st: reproj(clear_mark(s1)), ok: true, cap: cap }
      }
    }

  // Return and paste: one replacement of the ordered selection, caret after the payload.
  pure def do_replace_sel(s: S, py: List[int]): R = {
    val lo = lo2(s.sa, s.sh)
    val hi = hi2(s.sa, s.sh)
    val caret = lo + b8(py)
    val cap = edit_cap(s, lo, hi, py)
    { st: reproj(do_edit(s, lo, hi, py, caret, caret)), ok: true, cap: cap }
  }

  pure def do_delete_back(s: S): R = {
    val from = if (s.sa != s.sh) lo2(s.sa, s.sh) else prev8(s.text, s.sh)
    val endByte = if (s.sa != s.sh) hi2(s.sa, s.sh) else s.sh
    if (from == endByte) reject(s)
    else { st: reproj(do_edit(s, from, endByte, List(), from, from)), ok: true, cap: edit_cap(s, from, endByte, List()) }
  }

  pure def do_delete_fwd(s: S): R = {
    val from = if (s.sa != s.sh) lo2(s.sa, s.sh) else s.sh
    val endByte = if (s.sa != s.sh) hi2(s.sa, s.sh) else next8(s.text, s.sh)
    if (from == endByte) reject(s)
    else { st: reproj(do_edit(s, from, endByte, List(), from, from)), ok: true, cap: edit_cap(s, from, endByte, List()) }
  }

  pure def do_move_left(s: S, ex: bool): R = {
    val nx = if (not(ex) and s.sa != s.sh) lo2(s.sa, s.sh) else prev8(s.text, s.sh)
    accept(reproj({ ...s, sa: if (ex) s.sa else nx, sh: nx }))
  }

  pure def do_move_right(s: S, ex: bool): R = {
    val nx = if (not(ex) and s.sa != s.sh) hi2(s.sa, s.sh) else next8(s.text, s.sh)
    accept(reproj({ ...s, sa: if (ex) s.sa else nx, sh: nx }))
  }

  pure def do_select(s: S, a: int, h: int): R = accept(reproj({ ...s, sa: pre8(s.text, a), sh: pre8(s.text, h) }))

  pure def do_select_all(s: S): R = accept(reproj({ ...s, sa: 0, sh: b8(s.text) }))

  pure def do_undo(s: S): R =
    if (length(s.done) == 0) reject(s)
    else {
      val en = s.done.nth(length(s.done) - 1)
      accept(reproj(clear_mark({
        ...s,
        text: en.bt,
        sa: en.bsa,
        sh: en.bsh,
        rev: s.rev + 1,
        done: s.done.slice(0, length(s.done) - 1),
        undone: s.undone.append(en),
      })))
    }

  pure def do_redo(s: S): R =
    if (length(s.undone) == 0) reject(s)
    else {
      val en = s.undone.nth(length(s.undone) - 1)
      accept(reproj(clear_mark({
        ...s,
        text: en.at,
        sa: en.asa,
        sh: en.ash,
        rev: s.rev + 1,
        done: s.done.append(en),
        undone: s.undone.slice(0, length(s.undone) - 1),
      })))
    }

  // Blur finishes a composition by unmarking, then loses focus.
  pure def do_blur(s: S): R = {
    val s1 = if (s.mk) reproj(clear_mark(s)) else s
    accept({ ...s1, foc: false })
  }

  // ----- actions -----

  pure val PAY: Set[List[int]] =
    Set(List()).union(Set(0, 2, 3).map(x => List(x))).union(Set(0, 2, 3).map(x => Set(0, 2, 3).map(y => List(x, y))).flatten())

  pure val PASTE: Set[List[int]] =
    Set(0, 1, 2, 3).map(x => List(x)).union(Set(0, 1, 2, 3).map(x => Set(0, 1, 2, 3).map(y => List(x, y))).flatten())

  pure val EMPTY: S = {
    text: List(),
    sa: 0,
    sh: 0,
    mk: false,
    mf: 0,
    mt: 0,
    rbk: false,
    rbb: 0,
    rbe: 0,
    rbo: List(),
    rba: 0,
    rbh: 0,
    pb: 0,
    pl: 0,
    ls_lo: 0,
    ls_hi: 0,
    su_lo: 0,
    su_hi: 0,
    mu_lo: -1,
    mu_hi: -1,
    done: List(),
    undone: List(),
    rev: 0,
    foc: true,
    cmds: 0,
    status: "init",
    lst: "init",
  }

  action init = all {
    op' = "init",
    rm' = false,
    rl' = 0,
    rn' = 0,
    pay' = List(),
    sm' = false,
    sl' = 0,
    sn' = 0,
    xa' = 0,
    xh' = 0,
    ext' = false,
    st' = EMPTY,
    pre' = EMPTY,
    ok' = true,
  }

  // Records the op, every raw input (unused ones reset) and the post-state. Rejected steps
  // keep the pre-state apart from the diagnostics (cmds, status, lst).
  action emit(
    o: str,
    rm_: bool,
    rl_: int,
    rn_: int,
    py: List[int],
    sm_: bool,
    sl_: int,
    sn_: int,
    xa_: int,
    xh_: int,
    ex: bool,
    res: R
  ): bool = all {
    op' = o,
    rm' = rm_,
    rl' = if (rm_) 0 else rl_,
    rn' = if (rm_) 0 else rn_,
    pay' = py,
    sm' = sm_,
    sl' = if (sm_) 0 else sl_,
    sn' = if (sm_) 0 else sn_,
    xa' = xa_,
    xh' = xh_,
    ext' = ex,
    st' = { ...res.st, cmds: st.cmds + 1, status: if (res.ok) "ok" else "rejected", lst: o },
    pre' = st,
    ok' = res.ok,
  }

  action select_a = {
    nondet n_a = 0.to(MAX_TEXT).oneOf()
    nondet n_h = 0.to(MAX_TEXT).oneOf()
    all {
      st.foc,
      not(st.mk),
      n_a <= length(st.text),
      n_h <= length(st.text),
      emit("select", false, 0, 0, List(), false, 0, 0, n_a, n_h, false, do_select(st, n_a, n_h)),
    }
  }

  action move_left_a = {
    nondet n_e = Set(true, false).oneOf()
    all { st.foc, not(st.mk), emit("move_left", false, 0, 0, List(), false, 0, 0, 0, 0, n_e, do_move_left(st, n_e)) }
  }

  action move_right_a = {
    nondet n_e = Set(true, false).oneOf()
    all { st.foc, not(st.mk), emit("move_right", false, 0, 0, List(), false, 0, 0, 0, 0, n_e, do_move_right(st, n_e)) }
  }

  action mark_a = {
    nondet n_p = PAY.oneOf()
    nondet n_sm = Set(true, false).oneOf()
    nondet n_sl = 0.to(17).oneOf()
    nondet n_sn = 0.to(17).oneOf()
    nondet n_rl = 0.to(17).oneOf()
    nondet n_rn = 0.to(17).oneOf()
    nondet n_rm = Set(true, false).oneOf()
    val res = do_mark(st, n_p, n_sm, n_sl, n_sn, n_rm, n_rl, n_rn)
    all { st.foc, res.cap, emit("mark", n_rm, n_rl, n_rn, n_p, n_sm, n_sl, n_sn, 0, 0, false, res) }
  }

  action commit_a = {
    nondet n_p = PAY.oneOf()
    nondet n_rl = 0.to(17).oneOf()
    nondet n_rn = 0.to(17).oneOf()
    nondet n_rm = Set(true, false).oneOf()
    val res = do_commit(st, n_p, n_rm, n_rl, n_rn)
    all { st.foc, res.cap, emit("commit", n_rm, n_rl, n_rn, n_p, false, 0, 0, 0, 0, false, res) }
  }

  action unmark_a = all { st.foc, emit("unmark", false, 0, 0, List(), false, 0, 0, 0, 0, false, do_unmark(st)) }

  action cancel_a = {
    val res = do_cancel(st)
    all { st.foc, res.cap, emit("cancel", false, 0, 0, List(), false, 0, 0, 0, 0, false, res) }
  }

  action return_a = {
    val res = do_replace_sel(st, List(1))
    all { st.foc, not(st.mk), res.cap, emit("return", false, 0, 0, List(), false, 0, 0, 0, 0, false, res) }
  }

  action paste_a = {
    nondet n_p = PASTE.oneOf()
    val res = do_replace_sel(st, n_p)
    all { st.foc, not(st.mk), res.cap, emit("paste", false, 0, 0, n_p, false, 0, 0, 0, 0, false, res) }
  }

  action delete_back_a = {
    val res = do_delete_back(st)
    all { st.foc, not(st.mk), res.cap, emit("delete_backward", false, 0, 0, List(), false, 0, 0, 0, 0, false, res) }
  }

  action delete_fwd_a = {
    val res = do_delete_fwd(st)
    all { st.foc, not(st.mk), res.cap, emit("delete_forward", false, 0, 0, List(), false, 0, 0, 0, 0, false, res) }
  }

  action select_all_a = all {
    st.foc,
    not(st.mk),
    emit("select_all", false, 0, 0, List(), false, 0, 0, 0, 0, false, do_select_all(st)),
  }

  action undo_a = all { st.foc, not(st.mk), emit("undo", false, 0, 0, List(), false, 0, 0, 0, 0, false, do_undo(st)) }

  action redo_a = all { st.foc, not(st.mk), emit("redo", false, 0, 0, List(), false, 0, 0, 0, 0, false, do_redo(st)) }

  action blur_a = all { st.foc, emit("blur", false, 0, 0, List(), false, 0, 0, 0, 0, false, do_blur(st)) }

  action focus_a = all {
    not(st.foc),
    emit("focus", false, 0, 0, List(), false, 0, 0, 0, 0, false, accept({ ...st, foc: true })),
  }

  // When blurred only focus_a is enabled. Branch before choosing payloads
  // and ranges so the simulator never exhausts the disabled input product.
  action step = if (not(st.foc)) focus_a else any {
    select_a,
    move_left_a,
    move_right_a,
    mark_a,
    commit_a,
    unmark_a,
    cancel_a,
    return_a,
    paste_a,
    delete_back_a,
    delete_fwd_a,
    select_all_a,
    undo_a,
    redo_a,
    blur_a,
  }

  // ----- independent invariants (review contract) -----

  pure def strip(s: S): S = { ...s, cmds: 0, status: "", lst: "" }

  pure def entry_valid(en: Entry): bool =
    is_b(en.bt, en.bsa) and is_b(en.bt, en.bsh) and is_b(en.at, en.asa) and is_b(en.at, en.ash)

  // Live selection endpoints are scalar boundaries; saved ones are valid in their own snapshot.
  val inv_selection: bool = is_b(st.text, st.sa) and is_b(st.text, st.sh)
  val inv_snapshots: bool = st.done.concat(st.undone).foldl(true, (acc, en) => acc and entry_valid(en))

  // Idle implies no composition and no rollback; a composition implies rollback, and the
  // mark lies inside the fixed projection on scalar boundaries.
  val inv_mark: bool =
    if (st.mk)
      (st.rbk and st.pb <= st.mf and st.mf < st.mt and st.mt <= st.pb + st.pl and is_b(st.text, st.mf) and
        is_b(st.text, st.mt) and st.rbb == st.pb and st.rbe == st.pb + st.pl and st.rbb <= st.rbe and
        st.rbe <= b8(st.text))
    else
      (not(st.rbk) and st.mf == 0 and st.mt == 0 and length(st.rbo) == 0 and st.mu_lo == -1 and st.mu_hi == -1)

  // The session text is exactly a slice of the document, single line, and its selection is
  // the engine selection (composing) or the ordered/collapsed head-row selection (idle).
  val inv_projection: bool = {
    val inside = is_b(st.text, st.pb) and is_b(st.text, st.pb + st.pl)
    if (not(inside)) false
    else {
      val pt = ptext(st)
      val units_ok_ = ku(pt, st.su_lo) == kb(pt, st.ls_lo) and ku(pt, st.su_hi) == kb(pt, st.ls_hi) and
        st.su_lo >= 0 and st.su_lo <= st.su_hi and st.su_hi <= u16(pt)
      val marks_ok =
        if (st.mk) (st.mu_lo == pre16(pt, kb(pt, st.mf - st.pb)) and st.mu_hi == pre16(pt, kb(pt, st.mt - st.pb)))
        else true
      val sel_ok =
        if (st.mk) (st.sa - st.pb == st.ls_lo and st.sh - st.pb == st.ls_hi and st.ls_lo <= st.ls_hi)
        else {
          val p = proj_idle(st.text, st.sa, st.sh)
          p.pb == st.pb and p.pl == st.pl and p.lo == st.ls_lo and p.hi == st.ls_hi
        }
      and { not(has_lf(pt)), units_ok_, marks_ok, sel_ok, st.ls_lo >= 0, st.ls_hi <= st.pl }
    }
  }

  val inv_bounds: bool = length(st.text) <= MAX_TEXT and length(st.done) + length(st.undone) <= MAX_HIST

  // A rejection preserves every observable apart from the diagnostics.
  val inv_rejection: bool = not(ok) implies strip(st) == strip(pre)

  pure def doc_op(o: str): bool =
    o == "mark" or o == "commit" or o == "return" or o == "paste" or o == "delete_backward" or o == "delete_forward" or
      o == "undo" or o == "redo"

  // The revision rises exactly once per accepted replacement or restore (a cancel only when
  // it must change bytes), and never otherwise.
  val inv_revision: bool = {
    val cancel_changes = pre.mk and not(pre.text.slice(kb(pre.text, pre.rbb), kb(pre.text, pre.rbe)) == pre.rbo)
    val bump = if (not(ok)) 0 else if (doc_op(op)) 1 else if (op == "cancel" and cancel_changes) 1 else 0
    st.rev == pre.rev + bump
  }

  val inv_cmds: bool = op == "init" or st.cmds == pre.cmds + 1

  // A recorded edit pushes exactly one entry (clearing redo) that names the real pre/post
  // documents and selections; an unchanged edit leaves both stacks alone.
  val inv_history_push: bool =
    (ok and (op == "mark" or op == "commit" or op == "cancel" or op == "return" or op == "paste" or
      op == "delete_backward" or op == "delete_forward") and st.rev == pre.rev + 1) implies {
      val n = length(st.done)
      val unchanged = st.done == pre.done and st.undone == pre.undone
      val pushed = n == length(pre.done) + 1 and length(st.undone) == 0 and st.done.slice(0, n - 1) == pre.done and
        st.done.nth(n - 1).bt == pre.text and st.done.nth(n - 1).at == st.text and
        st.done.nth(n - 1).bsa == pre.sa and st.done.nth(n - 1).bsh == pre.sh and
        st.done.nth(n - 1).asa == st.sa and st.done.nth(n - 1).ash == st.sh
      unchanged or pushed
    }

  val inv_restore: bool = {
    val undo_ok = (op == "undo" and ok) implies
      (length(st.done) + 1 == length(pre.done) and length(st.undone) == length(pre.undone) + 1 and
        st.text == pre.done.nth(length(pre.done) - 1).bt and
        st.undone.nth(length(st.undone) - 1) == pre.done.nth(length(pre.done) - 1) and not(st.mk))
    val redo_ok = (op == "redo" and ok) implies
      (length(st.undone) + 1 == length(pre.undone) and length(st.done) == length(pre.done) + 1 and
        st.text == pre.undone.nth(length(pre.undone) - 1).at and
        st.done.nth(length(st.done) - 1) == pre.undone.nth(length(pre.undone) - 1) and not(st.mk))
    undo_ok and redo_ok
  }

  // Commit and an empty mark end the composition; unmark keeps bytes and selection.
  val inv_commit: bool = (op == "commit" and ok) implies (not(st.mk) and not(st.rbk))
  val inv_unmark: bool =
    (op == "unmark" or op == "blur") implies (st.text == pre.text and st.sa == pre.sa and st.sh == pre.sh and not(st.mk))

  // Cancel restores the original directed selection and drops the composition.
  val inv_cancel: bool =
    (op == "cancel" and ok and pre.mk) implies (not(st.mk) and st.sa == pre.rba and st.sh == pre.rbh)

  // Cancel, mark and commit never act on a divergent pair: after any step the projection
  // invariant holds (checked above) and focus follows the focus and blur actions only.
  val inv_focus: bool =
    if (op == "blur") not(st.foc)
    else if (op == "focus") st.foc
    else if (op == "init") st.foc
    else st.foc == pre.foc

  val safe: bool = and {
    inv_selection,
    inv_snapshots,
    inv_mark,
    inv_projection,
    inv_bounds,
    inv_rejection,
    inv_revision,
    inv_cmds,
    inv_history_push,
    inv_restore,
    inv_commit,
    inv_unmark,
    inv_cancel,
    inv_focus,
  }

  // ----- reachability witnesses -----
  // Each `w_*` is false exactly at a step that exhibits the scenario, so
  // `quint run --invariant w_x` returns a counterexample that is the witness trace.

  // Cancellation of a composition whose original selection was reversed across rows.
  val w_cancel_reversed_rows: bool =
    not(op == "cancel" and ok and pre.mk and pre.rba > pre.rbh and has_lf(pre.rbo))

  // An explicit replacement range while a composition is active.
  val w_override_marked: bool = not(op == "mark" and ok and pre.mk and not(rm))

  // A native range boundary inside a supplementary pair is a real rejection.
  val w_split_surrogate: bool =
    not((op == "mark" or op == "commit") and not(ok) and not(rm) and rl <= u16(ptext(pre)) and
      ku(ptext(pre), rl) < 0)

  // Undo directly after a commit leaves plain text with no mark.
  val w_undo_after_commit: bool = not(op == "undo" and ok and pre.lst == "commit" and not(st.mk))

  // Redo is lost once a new edit follows an undo.
  val w_redo_invalidated: bool =
    not(doc_op(op) and op != "undo" and op != "redo" and ok and length(pre.undone) > 0 and length(st.undone) == 0)

  // A missing replacement over a cross-row selection (joined projection).
  val w_joined_mark: bool = not(op == "mark" and ok and rm and not(pre.mk) and pre.sa != pre.sh and has_lf(
    pre.text.slice(kb(pre.text, lo2(pre.sa, pre.sh)), kb(pre.text, hi2(pre.sa, pre.sh)))
  ))

  // A changing cancellation recorded as a compensating edit.
  val w_cancel_compensates: bool = not(op == "cancel" and ok and pre.mk and st.rev == pre.rev + 1)

  // Fixed choices for the rare combinations. Exercise the same transition
  // functions and the same ITF emitter as the random walk.
  action pasteRows = emit("paste", false, 0, 0, List(0, 1), false, 0, 0, 0, 0, false,
    do_replace_sel(st, List(0, 1)))
  action selectBack = emit("select", false, 0, 0, List(), false, 0, 0, 2, 0, false,
    do_select(st, 2, 0))
  action startMark = emit("mark", true, 0, 0, List(2), true, 0, 0, 0, 0, false,
    do_mark(st, List(2), true, 0, 0, true, 0, 0))
  action replaceMark = emit("mark", false, 0, 1, List(3), true, 0, 0, 0, 0, false,
    do_mark(st, List(3), true, 0, 0, false, 0, 1))
  action commitEmoji = emit("commit", true, 0, 0, List(3), false, 0, 0, 0, 0, false,
    do_commit(st, List(3), true, 0, 0))
  action splitPair = emit("commit", false, 1, 0, List(2), false, 0, 0, 0, 0, false,
    do_commit(st, List(2), false, 1, 0))

  run joinedCancelTest =
    init.expect(safe)
      .then(pasteRows).expect(safe and ok)
      .then(selectBack).expect(safe and ok)
      .then(startMark).expect(safe and not(w_joined_mark))
      .then(replaceMark).expect(safe and not(w_override_marked))
      .then(cancel_a).expect(safe and not(w_cancel_reversed_rows) and not(w_cancel_compensates))

  run surrogateTest =
    init.expect(safe)
      .then(commitEmoji).expect(safe and ok)
      .then(splitPair).expect(safe and not(w_split_surrogate))

  run undoBranchTest =
    init.expect(safe)
      .then(commitEmoji).expect(safe and ok)
      .then(undo_a).expect(safe and not(w_undo_after_commit))
      .then(pasteRows).expect(safe and not(w_redo_invalidated))
}
