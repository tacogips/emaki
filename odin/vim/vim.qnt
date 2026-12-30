// Bounded, implementation-independent model of the Vim controller and its host
// (Rust crates/emaki-core/src/vim.rs at 6937479; Odin odin/vim). Written from the
// Rust semantics, not from the Odin code, so the replay in replay/main.odin is an
// independent comparison.
//
// Text is a list of scalar IDs: 0 = "a" (1 byte), 1 = LF (1), 2 = "é" (2),
// 3 = " " (1), 4 = "." (1), 5 = "中" (3). Words: ids 0, 2, 5; punctuation: 4;
// white space: 1, 3. Byte offsets, boundaries and rows are derived from the list.
//
// Bounds: text <= 8 scalars, pending <= 5 bytes, prompt <= 4 keys, register <= 8
// scalars, search query <= 4 keys, 60 steps (set by the runner), selections 0..16.
// A transition that would leave a bound is disabled before sampling (`within`).
// Counts saturate at 10000 as in Rust; the key set has the digits 0, 1, 2 and 9, so
// saturation needs 5+ digit sequences. Word-motion repetition is capped at
// length(text) + 1 applications, which is equivalent because each application
// either advances or reaches a fixed point. Allocation failure, UTF-8 validation
// errors, Overflow and unrepresentable sizes are not modeled (Odin tests cover them).
//
// Every post-state records the operation, all action inputs (unused ones reset to
// 0 / false / "" / empty), the full state `st` after the modeled host applied the
// effect, the pre-state `pre`, the consumed flag `con` and the raw effect `eff`.
// Ops: init (ins = the loaded text), key (key, ctrl), escape_state, boundary,
// blur, tap, select (ia, ih), host_edit (ia, ih, ins: an edit made by the host
// outside the controller). host_edit floors ia/ih to boundaries, replaces the span
// between them with ins and collapses the selection after the insertion; the
// controller state, including a raw visual anchor, is not touched, so the anchor
// can become stale. The op strings are stable literals shared with replay/main.odin.
//
// Effect kinds (Eff.k): 0 None, 1 Move(a, h), 2 Replace(f, t, ins, na, nh),
// 3 Undo, 4 Redo, 5 Ex command (name, args). Mode ids: 0 Normal, 1 Insert,
// 2 Replace (no entry key: Odin reaches it only through a test fixture),
// 3 Visual, 4 VisualLine, 5 OperatorPending. Prompt kinds: 0 Ex, 1 forward,
// 2 backward. Message kinds: 0 none, 1 "n line(s) yanked", 2 "Pattern not found: q".
module vim {
  type Msg = { k: int, n: int, q: List[str] }

  type Eff = {
    k: int,
    a: int,
    h: int,
    f: int,
    t: int,
    ins: List[int],
    na: int,
    nh: int,
    name: List[str],
    args: List[str],
  }

  type S = {
    text: List[int],
    sa: int, // host selection anchor / head (bytes)
    sh: int,
    mode: int,
    pend: List[str],
    cnt: int, // 0 = absent
    pa: bool, // prompt active
    pk: int,
    pb: List[str], // prompt buffer (keys)
    msg: Msg,
    va: bool, // visual anchor present
    vanc: int, // raw visual anchor (bytes, may be stale after a host edit)
    reg: List[int],
    lw: bool,
    hs: bool, // last search present
    sk: int,
    sq: List[str],
  }

  type R = { s: S, con: bool, eff: Eff }
  type KC = { k: str, c: bool }

  var op: str
  var key: str
  var ctrl: bool
  var ia: int
  var ih: int
  var ins: List[int]
  var st: S
  var pre: S
  var con: bool
  var eff: Eff

  // ----- small arithmetic -----

  pure def lo2(a: int, b: int): int = if (a < b) a else b
  pure def hi2(a: int, b: int): int = if (a > b) a else b
  pure def clampn(col: int, len: int): int = if (len == 0) 0 else lo2(col, len - 1)

  // ----- text, bytes and boundaries -----

  pure def wid(x: int): int = if (x == 2) 2 else if (x == 5) 3 else 1
  pure def bytes(l: List[int]): int = l.foldl(0, (a, x) => a + wid(x))
  pure def posb(l: List[int], k: int): int = bytes(l.slice(0, k))

  pure def is_b(l: List[int], p: int): bool = 0.to(length(l)).exists(k => bytes(l.slice(0, k)) == p)

  // Largest boundary <= p (order independent).
  pure def clamp_b(l: List[int], p: int): int =
    0.to(length(l)).fold(0, (acc, k) => {
      val b = bytes(l.slice(0, k))
      if (b <= p and b > acc) b else acc
    })

  // Scalar index whose prefix has p bytes (p must be a boundary).
  pure def kat(l: List[int], p: int): int =
    0.to(length(l)).fold(0, (acc, k) => if (bytes(l.slice(0, k)) == p) k else acc)

  // ----- rows (scalar indices; an LF, id 1, ends the row it belongs to) -----

  pure def lfs(l: List[int]): List[int] =
    l.foldl({ i: 0, out: List() }, (a, x) => { i: a.i + 1, out: if (x == 1) a.out.append(a.i) else a.out }).out

  pure def nrows(l: List[int]): int = length(lfs(l)) + 1

  pure def line_of(l: List[int], k: int): int = lfs(l).foldl(0, (a, j) => if (j < k) a + 1 else a)

  pure def lstart(l: List[int], ln: int): int = {
    val c = lo2(hi2(ln, 0), nrows(l) - 1)
    if (c == 0) 0 else lfs(l).nth(c - 1) + 1
  }

  pure def lend(l: List[int], ln: int): int = {
    val c = lo2(hi2(ln, 0), nrows(l) - 1)
    val f = lfs(l)
    if (c < length(f)) f.nth(c) else length(l)
  }

  // line_col_to_offset in scalar indices: a column past the row end gives the row end.
  pure def lco(l: List[int], ln: int, c: int): int = lstart(l, ln) + lo2(c, lend(l, ln) - lstart(l, ln))

  // ----- word classes and runs -----

  pure def ws(x: int): bool = x == 1 or x == 3
  pure def cls(x: int): int = if (x == 4) 1 else 0

  // Advance while pred holds (at most length(l) + 1 steps, so it always stops).
  pure def skip(l: List[int], k: int, pred: (int) => bool): int =
    0.to(length(l)).fold(k, (j, _) => if (j < length(l)) (if (pred(l.nth(j))) j + 1 else j) else j)

  pure def bskip(l: List[int], k: int, pred: (int) => bool): int =
    0.to(length(l)).fold(k, (j, _) => if (j > 0) (if (pred(l.nth(j - 1))) j - 1 else j) else j)

  pure def nws(l: List[int], k: int): int =
    if (k >= length(l)) length(l)
    else {
      val c0 = l.nth(k)
      val j1 = if (ws(c0)) k else skip(l, k, x => not(ws(x)) and cls(x) == cls(c0))
      skip(l, j1, x => ws(x))
    }

  pure def pws(l: List[int], k: int): int = {
    val j1 = bskip(l, k, x => ws(x))
    if (j1 == 0) 0
    else {
      val cl = cls(l.nth(j1 - 1))
      bskip(l, j1, x => not(ws(x)) and cls(x) == cl)
    }
  }

  pure def nwe(l: List[int], k: int): int =
    if (k >= length(l)) k
    else {
      val j1 = skip(l, k + 1, x => ws(x))
      if (j1 >= length(l)) k
      else {
        val c = cls(l.nth(j1))
        skip(l, j1 + 1, x => not(ws(x)) and cls(x) == c) - 1
      }
    }

  pure def rep_w(l: List[int], k: int, cnt: int): int =
    1.to(lo2(cnt, length(l) + 1)).fold(k, (p, _) => nws(l, p))
  pure def rep_b(l: List[int], k: int, cnt: int): int =
    1.to(lo2(cnt, length(l) + 1)).fold(k, (p, _) => pws(l, p))
  pure def rep_e(l: List[int], k: int, cnt: int): int =
    1.to(lo2(cnt, length(l) + 1)).fold(k, (p, _) => nwe(l, p))

  pure val MOTIONS: Set[str] = Set("h", "j", "k", "l", "0", "^", "$", "w", "b", "e", "G")

  // Motion target as a scalar index from the head scalar index hk.
  pure def mtarget(l: List[int], hk: int, k: str, cnt: int): int = {
    val ln = line_of(l, hk)
    val col = hk - lstart(l, ln)
    val len = lend(l, ln) - lstart(l, ln)
    if (k == "h") lco(l, ln, hi2(col - cnt, 0))
    else if (k == "l") lco(l, ln, clampn(col + cnt, len))
    else if (k == "j") {
      val nl = lo2(ln + cnt, nrows(l) - 1)
      lco(l, nl, clampn(col, lend(l, nl) - lstart(l, nl)))
    } else if (k == "k") {
      val nl = hi2(ln - cnt, 0)
      lco(l, nl, clampn(col, lend(l, nl) - lstart(l, nl)))
    } else if (k == "0") lstart(l, ln)
    else if (k == "^") skip(l, lstart(l, ln), x => x == 3)
    else if (k == "$") lco(l, ln, clampn(len, len))
    else if (k == "G") lstart(l, nrows(l) - 1)
    else if (k == "w") rep_w(l, hk, cnt)
    else if (k == "b") rep_b(l, hk, cnt)
    else if (k == "e") rep_e(l, hk, cnt)
    else hk
  }

  // ----- prompt helpers -----

  // The scalar a typed key produces; keys outside the text alphabet never match.
  pure def kid(x: str): int =
    if (x == "a") 0 else if (x == " ") 3 else if (x == ".") 4 else if (x == "é") 2 else if (x == "中") 5 else -1

  pure def isdig(x: str): bool = x == "0" or x == "1" or x == "2" or x == "9"
  pure def dv(x: str): int = if (x == "1") 1 else if (x == "2") 2 else if (x == "9") 9 else 0

  pure def qids(q: List[str]): List[int] = q.foldl(List(), (a, x) => a.append(kid(x)))

  pure def lead_sp(l: List[str]): int =
    l.foldl({ n: 0, g: true }, (a, x) => if (a.g and x == " ") { n: a.n + 1, g: true } else { n: a.n, g: false }).n

  pure def rev_s(l: List[str]): List[str] = l.foldl(List(), (a, x) => List(x).concat(a))

  pure def trimmed(l: List[str]): List[str] = {
    val lead = lead_sp(l)
    if (lead >= length(l)) List() else l.slice(lead, length(l) - lead_sp(rev_s(l)))
  }

  pure def first_space(l: List[str]): int =
    0.to(length(l)).fold(length(l), (acc, i) => if (i < length(l)) (if (l.nth(i) == " " and i < acc) i else acc) else acc)

  pure def match_at(l: List[int], qi: List[int], j: int, lo: int, hi: int): bool =
    if (j >= lo and j + length(qi) <= hi) l.slice(j, j + length(qi)) == qi else false

  // Smallest / largest match start with the whole match inside [lo, hi), or -1.
  pure def first_match(l: List[int], qi: List[int], lo: int, hi: int): int =
    0.to(length(l)).fold(-1, (acc, j) => if (match_at(l, qi, j, lo, hi) and (acc < 0 or j < acc)) j else acc)

  pure def last_match(l: List[int], qi: List[int], lo: int, hi: int): int =
    0.to(length(l)).fold(-1, (acc, j) => if (match_at(l, qi, j, lo, hi) and j > acc) j else acc)

  // Scalar index of a found match or -1. kind 1: forward, 2: backward.
  pure def search_pos(l: List[int], hk: int, kind: int, q: List[str]): int = {
    val qi = qids(q)
    val n = length(l)
    if (kind == 1) {
      val from = if (hk < n) hk + 1 else n
      val a = first_match(l, qi, from, n)
      if (a >= 0) a else first_match(l, qi, 0, from)
    } else {
      val b = last_match(l, qi, 0, hk)
      if (b >= 0) b else last_match(l, qi, hk, n)
    }
  }

  pure val NOMSG: Msg = { k: 0, n: 0, q: List() }
  pure val E_NONE: Eff = { k: 0, a: 0, h: 0, f: 0, t: 0, ins: List(), na: 0, nh: 0, name: List(), args: List() }
  pure def e_move(a: int, h: int): Eff = { ...E_NONE, k: 1, a: a, h: h }
  pure def e_repl(f: int, t: int, i: List[int], na: int, nh: int): Eff = { ...E_NONE, k: 2, f: f, t: t, ins: i, na: na, nh: nh }

  pure def res(s: S, c: bool, e: Eff): R = { s: s, con: c, eff: e }

  // A search: Move on a hit, otherwise None plus the miss message; an empty query does nothing.
  pure def search_res(s: S, hk: int, kind: int, q: List[str]): { eff: Eff, msg: Msg } =
    if (length(q) == 0) { eff: E_NONE, msg: s.msg }
    else {
      val p = search_pos(s.text, hk, kind, q)
      if (p >= 0) { eff: e_move(posb(s.text, p), posb(s.text, p)), msg: s.msg }
      else { eff: E_NONE, msg: { k: 2, n: 0, q: q } }
    }

  // ----- controller transitions -----

  // handle_escape: mode, pending, count, prompt and anchor reset; message, register and search stay.
  pure def reset(s: S): S = { ...s, mode: 0, pend: List(), cnt: 0, pa: false, pk: 0, pb: List(), va: false, vanc: 0 }

  pure def clearp(s: S): S = { ...s, pend: List(), cnt: 0 }

  pure def lastp(s: S): str = if (length(s.pend) == 0) "" else s.pend.nth(length(s.pend) - 1)

  pure def move_eff(s: S, b: int): Eff = if (s.va) e_move(s.vanc, b) else e_move(b, b)

  // Escape (and Ctrl-[) always wins; from Insert it steps one scalar left on the row.
  pure def esc_key(s: S): R = {
    val hk = kat(s.text, s.sh)
    val s1 = reset(s)
    if (s.mode == 1) {
      val ln = line_of(s.text, hk)
      val col = hk - lstart(s.text, ln)
      val len = lend(s.text, ln) - lstart(s.text, ln)
      val idx = lco(s.text, ln, clampn(hi2(col - 1, 0), len))
      res(s1, true, e_move(posb(s.text, idx), posb(s.text, idx)))
    } else res(s1, true, e_move(s.sh, s.sh))
  }

  pure def submit(s: S): R = {
    val closed = { ...s, pa: false, pk: 0, pb: List() }
    if (s.pk == 0) {
      val tr = trimmed(s.pb)
      if (length(tr) > 0 and tr.foldl(true, (a, x) => a and isdig(x))) {
        val v = tr.foldl(0, (a, x) => a * 10 + dv(x))
        val tl = lo2(hi2(v - 1, 0), nrows(s.text) - 1)
        val p = posb(s.text, lstart(s.text, tl))
        res(closed, true, e_move(p, p))
      } else if (tr == List("n", "o", "h")) res({ ...closed, hs: false, sk: 0, sq: List() }, true, E_NONE)
      else {
        val sp = first_space(tr)
        val name = tr.slice(0, sp)
        val args = if (sp < length(tr)) trimmed(tr.slice(sp + 1, length(tr))) else List()
        if (length(name) == 0) res(closed, true, E_NONE)
        else res(closed, true, { ...E_NONE, k: 5, name: name, args: args })
      }
    } else {
      val hk = kat(s.text, s.sh)
      val r = search_res(s, hk, s.pk, s.pb)
      res({ ...closed, hs: true, sk: s.pk, sq: s.pb, msg: r.msg }, true, r.eff)
    }
  }

  // Prompt keys consume everything; named keys and Ctrl combinations are ignored.
  pure def prompt_key(s: S, k: str, c: bool): R =
    if (k == "enter") submit(s)
    else if (k == "backspace") {
      if (length(s.pb) == 0) res({ ...s, pa: false, pk: 0 }, true, E_NONE)
      else res({ ...s, pb: s.pb.slice(0, length(s.pb) - 1) }, true, E_NONE)
    } else if (not(c)) res({ ...s, pb: s.pb.append(k) }, true, E_NONE)
    else res(s, true, E_NONE)

  // Characterwise operator over the scalar span [f, t); an empty span changes nothing.
  pure def rcommit(s: S, o: str, f: int, t: int): R =
    if (f >= t) res(s, true, E_NONE)
    else {
      val s1 = { ...s, reg: s.text.slice(f, t), lw: false }
      if (o == "y") res(s1, true, e_move(posb(s.text, f), posb(s.text, f)))
      else {
        val s2 = if (o == "c") { ...s1, mode: 1 } else s1
        res(s2, true, e_repl(posb(s.text, f), posb(s.text, t), List(), posb(s.text, f), posb(s.text, f)))
      }
    }

  // dd / cc / yy. The count is 1 in practice because starting an operator drops it.
  pure def lineop(s: S, o: str, cnt: int, hk: int): R = {
    val l = s.text
    val sl = line_of(l, hk)
    val last = nrows(l) - 1
    val el = lo2(sl + cnt - 1, last)
    val rs = lstart(l, sl)
    val re = lend(l, el)
    val f0 = if (el < last) rs else if (sl > 0) rs - 1 else rs
    val t0 = if (el < last) re + 1 else re
    val f = if (o == "c") rs else f0
    val t = if (o == "c") re else t0
    val s1 = { ...s, mode: if (o == "c") 1 else 0, pend: List(), cnt: 0, reg: l.slice(rs, re), lw: true }
    if (o == "y") res({ ...s1, msg: { k: 1, n: el - sl + 1, q: List() } }, true, E_NONE)
    else res(s1, true, e_repl(posb(l, f), posb(l, t), List(), posb(l, f), posb(l, f)))
  }

  // The register without its trailing LFs (linewise paste).
  pure def trim_lf(r: List[int]): List[int] = {
    val rv = r.foldl(List(), (a, x) => List(x).concat(a))
    val tl = rv.foldl({ n: 0, g: true }, (a, x) => if (a.g and x == 1) { n: a.n + 1, g: true } else { n: a.n, g: false }).n
    r.slice(0, length(r) - tl)
  }

  // Non-prefix commands, after the message was cleared. s0 has its message cleared.
  pure def ordinary(s0: S, k: str, cnt: int, hk: int): R = {
    val l = s0.text
    val ln = line_of(l, hk)
    val ls = lstart(l, ln)
    val le = lend(l, ln)
    val s1 = clearp(s0)
    val hb = s0.sh
    if (MOTIONS.contains(k)) res(s1, true, move_eff(s1, posb(l, mtarget(l, hk, k, cnt))))
    else if (k == "g") res({ ...s0, cnt: 0, pend: s0.pend.append("g") }, true, E_NONE)
    else if (k == "d" or k == "c" or k == "y") res({ ...s0, cnt: 0, mode: 5, pend: s0.pend.append(k) }, true, E_NONE)
    else if (k == "i") res({ ...s1, mode: 1 }, true, e_move(hb, hb))
    else if (k == "a") {
      val nx = if (hk < le) hk + 1 else hk
      res({ ...s1, mode: 1 }, true, e_move(posb(l, nx), posb(l, nx)))
    } else if (k == "I") {
      val ix = skip(l, ls, x => x == 3)
      res({ ...s1, mode: 1 }, true, e_move(posb(l, ix), posb(l, ix)))
    } else if (k == "A") res({ ...s1, mode: 1 }, true, e_move(posb(l, le), posb(l, le)))
    else if (k == "o") {
      val eb = posb(l, le)
      res({ ...s1, mode: 1 }, true, e_repl(eb, eb, List(1), eb + 1, eb + 1))
    } else if (k == "O") {
      val sb = posb(l, ls)
      res({ ...s1, mode: 1 }, true, e_repl(sb, sb, List(1), sb, sb))
    } else if (k == "v") {
      if (s0.mode == 3) res(reset(s1), true, e_move(hb, hb))
      else res({ ...s1, mode: 3, va: true, vanc: hb }, true, e_move(hb, hb))
    } else if (k == "V") {
      if (s0.mode == 4) res(reset(s1), true, e_move(hb, hb))
      else res({ ...s1, mode: 4, va: true, vanc: hb }, true, e_move(posb(l, ls), posb(l, le)))
    } else if (k == "x") {
      if (hk < le) res({ ...s1, reg: List(l.nth(hk)), lw: false }, true, e_repl(posb(l, hk), posb(l, hk + 1), List(), posb(l, hk), posb(l, hk)))
      else res(s1, true, E_NONE)
    } else if (k == "p") {
      if (length(s0.reg) == 0) res(s1, true, E_NONE)
      else if (s0.lw) {
        val eb = posb(l, le)
        res(s1, true, e_repl(eb, eb, List(1).concat(trim_lf(s0.reg)), eb + 1, eb + 1))
      } else {
        val at = if (hk < le) hk + 1 else hk
        val ab = posb(l, at)
        val cur = hi2(ab + bytes(s0.reg) - 1, ab)
        res(s1, true, e_repl(ab, ab, s0.reg, cur, cur))
      }
    } else if (k == "u") res(s1, true, { ...E_NONE, k: 3 })
    else if (k == ":") res({ ...s1, pa: true, pk: 0, pb: List() }, true, E_NONE)
    else if (k == "/") res({ ...s1, pa: true, pk: 1, pb: List() }, true, E_NONE)
    else if (k == "?") res({ ...s1, pa: true, pk: 2, pb: List() }, true, E_NONE)
    else if (k == "n" or k == "N") {
      if (s0.hs) {
        val kind = if (k == "n") s0.sk else if (s0.sk == 1) 2 else 1
        val r = search_res(s1, hk, kind, s0.sq)
        res({ ...s1, msg: r.msg }, true, r.eff)
      } else res(s1, true, E_NONE)
    } else res(s1, true, E_NONE)
  }

  // Command dispatch: the message is cleared first; then Ctrl keys, count digits,
  // operator-pending, the g prefix, visual operators and the ordinary commands.
  pure def dispatch(s: S, k: str, c: bool): R = {
    val s0 = { ...s, msg: NOMSG }
    val l = s.text
    val n = length(l)
    val hk = kat(l, s.sh)
    val cnt = if (s.cnt == 0) 1 else s.cnt
    if (c) {
      if (k == "r" and s.mode == 0) res(clearp(s0), true, { ...E_NONE, k: 4 })
      else res(s0, false, E_NONE)
    } else if (isdig(k) and (k != "0" or s.cnt != 0)) {
      res({ ...s0, cnt: lo2(10000, s.cnt * 10 + dv(k)), pend: s0.pend.append(k) }, true, E_NONE)
    } else if (s.mode == 5) {
      val o = if (length(s.pend) == 0) "d" else lastp(s)
      val s1 = { ...s0, mode: 0, pend: List(), cnt: 0 }
      if (k == o) lineop(s1, o, cnt, hk)
      else if (k == "$" or k == "w") {
        val tk = mtarget(l, hk, k, cnt)
        rcommit(s1, o, lo2(hk, tk), hi2(hk, tk))
      } else res(s1, true, E_NONE)
    } else if (lastp(s) == "g") {
      val s1 = clearp(s0)
      if (k == "g") {
        val tl = lo2(hi2(cnt - 1, 0), nrows(l) - 1)
        res(s1, true, move_eff(s1, posb(l, lstart(l, tl))))
      } else res(s1, true, E_NONE)
    } else if ((s.mode == 3 or s.mode == 4) and (k == "d" or k == "x" or k == "c" or k == "y")) {
      val o = if (k == "x") "d" else k
      val klo = kat(l, lo2(s.sa, s.sh))
      val khi = kat(l, hi2(s.sa, s.sh))
      val f = if (s.mode == 4) lstart(l, line_of(l, klo)) else klo
      val t = if (s.mode == 4) lo2(lend(l, line_of(l, khi)) + 1, n) else lo2(khi + 1, n)
      val s1 = { ...s0, mode: 0, va: false, vanc: 0, pend: List(), cnt: 0 }
      rcommit(s1, o, f, t)
    } else ordinary(s0, k, cnt, hk)
  }

  // handle_key: escape, then the prompt, then Insert/Replace pass-through, then dispatch.
  pure def key_step(s: S, k: str, c: bool): R =
    if (k == "escape" or (c and k == "[")) esc_key(s)
    else if (s.pa) prompt_key(s, k, c)
    else if (s.mode == 1 or s.mode == 2) res(s, false, E_NONE)
    else dispatch(s, k, c)

  // The modeled host: Move sets the selection, Replace applies one edit and sets the
  // explicit selection; both endpoints are floored to scalar boundaries independently.
  pure def host(r: R): S = {
    val e = r.eff
    val s = r.s
    if (e.k == 1) { ...s, sa: clamp_b(s.text, e.a), sh: clamp_b(s.text, e.h) }
    else if (e.k == 2) {
      val nt = s.text.slice(0, kat(s.text, e.f)).concat(e.ins).concat(s.text.slice(kat(s.text, e.t), length(s.text)))
      { ...s, text: nt, sa: clamp_b(nt, e.na), sh: clamp_b(nt, e.nh) }
    } else s
  }

  pure def within(s: S): bool =
    length(s.text) <= 8 and length(s.pend) <= 5 and length(s.pb) <= 4 and length(s.reg) <= 8 and length(s.sq) <= 4

  // ----- recording a step -----

  action emit(o: str, k: str, c: bool, a: int, h: int, i: List[int], s2: S, cn: bool, e: Eff): bool = all {
    op' = o,
    key' = k,
    ctrl' = c,
    ia' = a,
    ih' = h,
    ins' = i,
    st' = s2,
    pre' = st,
    con' = cn,
    eff' = e,
  }

  // ----- actions -----

  pure val KEYS: Set[str] = Set(
    "h", "j", "k", "l", "0", "1", "2", "9", "^", "$", "w", "b", "e", "G", "g", "i", "a", "I", "A", "o", "O", "v", "V",
    "d", "c", "y", "x", "p", "u", ":", "/", "?", "n", "N", "enter", "backspace", "escape", "R", " ", ".", "é", "中",
  )

  pure val PAIRS: Set[KC] =
    KEYS.map(k => { k: k, c: false }).union(Set({ k: "r", c: true }, { k: "[", c: true }, { k: "x", c: true }))

  pure val FIXTURES: Set[List[int]] = Set(
    List(),
    List(0),
    List(0, 3, 0),
    List(2, 4, 5, 1, 0),
    List(0, 1, 1, 0),
    List(3, 3, 0, 1, 3, 0, 2, 0),
    List(0, 1, 0, 1),
    List(0, 0, 0, 0),
  )

  pure def init_s(t: List[int]): S = {
    text: t,
    sa: 0,
    sh: 0,
    mode: 0,
    pend: List(),
    cnt: 0,
    pa: false,
    pk: 0,
    pb: List(),
    msg: NOMSG,
    va: false,
    vanc: 0,
    reg: List(),
    lw: false,
    hs: false,
    sk: 0,
    sq: List(),
  }

  action init_t(t: List[int]): bool = all {
    op' = "init",
    key' = "",
    ctrl' = false,
    ia' = 0,
    ih' = 0,
    ins' = t,
    st' = init_s(t),
    pre' = init_s(t),
    con' = false,
    eff' = E_NONE,
  }

  action init = {
    nondet t = FIXTURES.oneOf()
    init_t(t)
  }

  action key_do(k: str, c: bool): bool = {
    val r = key_step(st, k, c)
    val s2 = host(r)
    all { within(s2), emit("key", k, c, 0, 0, List(), s2, r.con, r.eff) }
  }

  action key_any = {
    nondet kc = PAIRS.oneOf()
    key_do(kc.k, kc.c)
  }

  // The host edits the text behind the controller's back (span between the floored
  // offsets) and collapses the selection after the insertion.
  pure def host_edited(s: S, a: int, h: int, i: List[int]): S = {
    val fb = clamp_b(s.text, lo2(a, h))
    val tb = clamp_b(s.text, hi2(a, h))
    val nt = s.text.slice(0, kat(s.text, fb)).concat(i).concat(s.text.slice(kat(s.text, tb), length(s.text)))
    { ...s, text: nt, sa: fb + bytes(i), sh: fb + bytes(i) }
  }

  action host_edit_do(a: int, h: int, i: List[int]): bool = {
    val s2 = host_edited(st, a, h, i)
    all { within(s2), emit("host_edit", "", false, a, h, i, s2, false, E_NONE) }
  }

  pure val HOST_INS: Set[List[int]] = Set(List(), List(0), List(1), List(2, 5), List(4, 3))

  action host_edit_a = {
    nondet a = 0.to(16).oneOf()
    nondet h = 0.to(16).oneOf()
    nondet i = HOST_INS.oneOf()
    host_edit_do(a, h, i)
  }

  action escape_a = emit("escape_state", "", false, 0, 0, List(), reset(st), false, E_NONE)

  action boundary_a = emit("boundary", "", false, 0, 0, List(), { ...reset(st), msg: NOMSG }, false, E_NONE)

  action blur_a = emit("blur", "", false, 0, 0, List(),
    { ...st, mode: if (st.mode == 5) 0 else st.mode, pend: List(), cnt: 0 }, false, E_NONE)

  action tap_a = emit("tap", "", false, 0, 0, List(),
    if (st.pa) st else { ...reset(st), mode: if (st.mode == 1) 0 else 1 }, false, E_NONE)

  action select_a = {
    nondet a = 0.to(16).oneOf()
    nondet h = 0.to(16).oneOf()
    emit("select", "", false, a, h, List(), { ...st, sa: clamp_b(st.text, a), sh: clamp_b(st.text, h) }, false, E_NONE)
  }

  action step = any {
    key_any,
    key_any,
    key_any,
    key_any,
    escape_a,
    boundary_a,
    blur_a,
    tap_a,
    select_a,
    host_edit_a,
  }

  // ----- independent invariants (review contract) -----

  pure def sel_valid(s: S): bool = is_b(s.text, s.sa) and is_b(s.text, s.sh)

  val is_esc: bool = op == "escape_state" or op == "boundary" or (op == "key" and (key == "escape" or (ctrl and key == "[")))

  // The host selection is always on scalar boundaries after the modeled host ran.
  val inv_selection: bool = sel_valid(st)

  // A present count is in 1..10000 (0 is the absent marker).
  val inv_count: bool = st.cnt >= 0 and st.cnt <= 10000

  // Mode ids stay in range; Replace has no entry key.
  val inv_mode: bool = st.mode >= 0 and st.mode <= 5 and st.mode != 2

  // The prompt buffer is empty and of kind Ex while closed; kinds stay in range.
  val inv_prompt: bool = st.pk >= 0 and st.pk <= 2 and (not(st.pa) implies (length(st.pb) == 0 and st.pk == 0))

  // Visual modes always carry an anchor (a stale value is allowed).
  val inv_anchor: bool = (st.mode == 3 or st.mode == 4) implies st.va

  // Pending bytes are digits and the prefix letters; operator-pending has a pending byte
  // that is an operator letter or a digit typed after it.
  val inv_pending: bool = st.pend.foldl(true, (a, x) => a and (isdig(x) or x == "g" or x == "d" or x == "c" or x == "y"))
  val inv_op_pending: bool =
    (st.mode == 5) implies
      (length(st.pend) > 0 and (lastp(st) == "d" or lastp(st) == "c" or lastp(st) == "y" or isdig(lastp(st))))

  // A linewise register is row text: it never contains an LF.
  val inv_linewise: bool = st.lw implies st.reg.foldl(true, (a, x) => a and x != 1)

  // The yank message always reports one row; a miss message carries its query.
  val inv_message: bool = and {
    st.msg.k >= 0 and st.msg.k <= 2,
    (st.msg.k == 1) implies st.msg.n == 1,
    (st.msg.k == 2) implies length(st.msg.q) > 0,
  }

  pure def reset_ok(s: S, p: S): bool =
    s.mode == 0 and length(s.pend) == 0 and s.cnt == 0 and not(s.pa) and s.pk == 0 and length(s.pb) == 0 and
      not(s.va) and s.vanc == 0 and s.reg == p.reg and s.lw == p.lw and s.hs == p.hs and s.sk == p.sk and s.sq == p.sq

  // Escape, boundary and Ctrl-[ reset exactly the projection; the register and last search survive.
  val inv_reset: bool = is_esc implies
    (reset_ok(st, pre) and (if (op == "boundary") st.msg == NOMSG else st.msg == pre.msg))

  // The escape key consumes and emits a collapsed Move without touching the text.
  val inv_escape_key: bool = (op == "key" and (key == "escape" or (ctrl and key == "["))) implies
    (con and eff.k == 1 and eff.a == eff.h and st.text == pre.text)

  // Blur clears pending and count, leaves only operator-pending, keeps prompt and anchor.
  val inv_blur: bool = (op == "blur") implies and {
    st.mode != 5,
    length(st.pend) == 0,
    st.cnt == 0,
    st.pa == pre.pa,
    st.pb == pre.pb,
    st.va == pre.va,
    st.vanc == pre.vanc,
    pre.mode != 5 implies st.mode == pre.mode,
    st.text == pre.text,
    st.msg == pre.msg,
  }

  // Tap is the identity while a prompt is open, otherwise a reset into Insert or Normal.
  val inv_tap: bool = (op == "tap") implies
    (if (pre.pa) st == pre
     else (st.mode == (if (pre.mode == 1) 0 else 1) and length(st.pend) == 0 and st.cnt == 0 and not(st.pa) and not(st.va)))

  // Insert and Replace pass every non-escape key through: not consumed, no effect, no change.
  val inv_passthrough: bool = (op == "key" and (pre.mode == 1 or pre.mode == 2) and not(pre.pa) and not(is_esc)) implies
    (not(con) and eff.k == 0 and st == pre)

  // Prompt keys consume and never touch the text.
  val inv_prompt_keys: bool = (op == "key" and pre.pa and not(is_esc) and key != "enter") implies
    (con and eff.k == 0 and st.text == pre.text and st.sa == pre.sa and st.sh == pre.sh)

  // A digit accumulates literally into pending and saturates the count at 10000.
  val inv_digit: bool =
    (op == "key" and not(ctrl) and not(pre.pa) and pre.mode != 1 and pre.mode != 2 and isdig(key) and
      (key != "0" or pre.cnt != 0)) implies
      (con and eff.k == 0 and st.cnt == lo2(10000, pre.cnt * 10 + dv(key)) and length(st.pend) == length(pre.pend) + 1)

  // Every Replace is a valid pre-edit span; its raw next cursor is inside the prospective
  // text (it may be mid-scalar: only the applied selection is a boundary).
  val inv_edit: bool = (op == "key" and eff.k == 2) implies and {
    eff.f <= eff.t,
    eff.t <= bytes(pre.text),
    is_b(pre.text, eff.f),
    is_b(pre.text, eff.t),
    eff.na <= bytes(st.text),
    eff.nh <= bytes(st.text),
    bytes(st.text) == bytes(pre.text) - (eff.t - eff.f) + bytes(eff.ins),
  }

  // An Ex command always has a non-empty name without white space.
  val inv_ex: bool = (op == "key" and eff.k == 5) implies
    (length(eff.name) > 0 and eff.name.foldl(true, (a, x) => a and x != " "))

  // Non-key operations change nothing about the text.
  val inv_text_stable: bool = (op != "key" and op != "init" and op != "host_edit") implies st.text == pre.text

  // A host edit touches only the text and the selection: the whole controller state,
  // including the raw visual anchor, is identical (a shrunk text leaves it stale).
  val inv_host_edit: bool = (op == "host_edit") implies
    (not(con) and eff.k == 0 and { ...st, text: pre.text, sa: pre.sa, sh: pre.sh } == pre and st.sa == st.sh)

  val safe: bool = and {
    inv_selection,
    inv_count,
    inv_mode,
    inv_prompt,
    inv_anchor,
    inv_pending,
    inv_op_pending,
    inv_linewise,
    inv_message,
    inv_reset,
    inv_escape_key,
    inv_blur,
    inv_tap,
    inv_passthrough,
    inv_prompt_keys,
    inv_digit,
    inv_edit,
    inv_ex,
    inv_text_stable,
    inv_host_edit,
  }

  // ----- reachability witnesses -----
  //
  // Each `never_*` is expected to be VIOLATED: a counterexample is a trace that reaches
  // the case. Run `quint run --invariant never_X vim.qnt` to obtain it. Reached cases are
  // reported separately from the randomized sample count; they are not proof coverage.

  val never_line_delete: bool = not(op == "key" and key == "d" and eff.k == 2 and pre.mode == 5)
  val never_yank_message: bool = not(op == "key" and st.msg.k == 1)
  val never_search_hit: bool = not(op == "key" and key == "enter" and pre.pa and pre.pk >= 1 and eff.k == 1)
  val never_search_miss: bool = not(op == "key" and st.msg.k == 2)
  val never_ex_command: bool = not(op == "key" and eff.k == 5)
  val never_ex_line: bool = not(op == "key" and key == "enter" and pre.pa and pre.pk == 0 and eff.k == 1)
  val never_noh: bool = not(op == "key" and key == "enter" and pre.hs and not(st.hs) and pre.pa)
  val never_visual_delete: bool = not(op == "key" and (pre.mode == 3 or pre.mode == 4) and eff.k == 2)
  val never_paste_mid_scalar: bool = not(op == "key" and key == "p" and eff.k == 2 and not(is_b(st.text, eff.na)))
  val never_count_cap: bool = not(op == "key" and st.cnt == 10000)
  val never_stale_anchor: bool = not(st.va and st.vanc > bytes(st.text))
  val never_host_edit: bool = not(op == "host_edit" and pre.text != st.text)
  val never_insert_escape: bool = not(op == "key" and key == "escape" and pre.mode == 1 and eff.a != pre.sh)

  // ----- deterministic witnesses -----
  //
  // Each `run` drives a fixed action sequence and asserts `safe` plus the exact result.
  // The random sampler rarely reaches these cases, so
  //   quint test odin/vim/vim.qnt --backend typescript --out-itf "$(raven home --create)/vim-{test}.itf.json"
  // writes one ITF trace per run and `"$(raven home --create)/vim-replay" <files>` replays each against the
  // real controller. Every run also asserts that its `never_*` witness is violated.

  action k(x: str): bool = key_do(x, false)

  run yankMessageTest =
    init_t(List(0, 1, 0))
      .then(k("y")).expect(safe and st.mode == 5)
      .then(k("y")).expect(safe and st.msg == { k: 1, n: 1, q: List() } and st.reg == List(0) and st.lw and
        eff.k == 0 and st.mode == 0 and not(never_yank_message))

  run exLineTest =
    init_t(List(0, 1, 0, 1, 0))
      .then(k(":")).expect(safe and st.pa and st.pk == 0)
      .then(k("2")).expect(safe and st.pb == List("2"))
      .then(k("enter")).expect(safe and not(st.pa) and eff.k == 1 and st.sa == 2 and st.sh == 2 and not(never_ex_line))

  run searchHitAndNohTest =
    init_t(List(0, 3, 0))
      .then(k("/")).expect(safe and st.pa and st.pk == 1)
      .then(k("a")).expect(safe and st.pb == List("a"))
      .then(k("enter")).expect(safe and st.hs and st.sk == 1 and st.sq == List("a") and st.sa == 2 and st.sh == 2 and
        not(never_search_hit))
      .then(k(":")).expect(safe and st.pa and st.hs)
      .then(k("n")).then(k("o")).then(k("h")).expect(safe and st.pb == List("n", "o", "h"))
      .then(k("enter")).expect(safe and not(st.pa) and not(st.hs) and st.sq == List() and eff.k == 0 and not(never_noh))

  run searchMissTest =
    init_t(List(0))
      .then(k("/")).then(k(".")).expect(safe and st.pb == List("."))
      .then(k("enter")).expect(safe and st.hs and eff.k == 0 and st.msg == { k: 2, n: 0, q: List(".") } and
        not(never_search_miss))
      .then(k("n")).expect(safe and st.msg == { k: 2, n: 0, q: List(".") })

  run exCommandTest =
    init_t(List(0))
      .then(k(":")).then(k("a")).then(k(" ")).then(k("é")).expect(safe and st.pb == List("a", " ", "é"))
      .then(k("enter")).expect(safe and eff.k == 5 and eff.name == List("a") and eff.args == List("é") and
        not(never_ex_command))

  // Five nines saturate the count at 10000; the motion then clamps to the row end.
  run countCapTest =
    init_t(List(0, 0, 0, 0))
      .then(k("9")).then(k("9")).then(k("9")).then(k("9")).expect(safe and st.cnt == 9999)
      .then(k("9")).expect(safe and st.cnt == 10000 and not(never_count_cap))
      .then(k("l")).expect(safe and st.cnt == 0 and st.pend == List() and eff.k == 1 and st.sh == 3)

  // The host shrinks the text under a live visual anchor: the raw anchor stays stale,
  // Move forwards it raw and the host floors it, and the visual operator uses only the
  // (clamped) selection, never the anchor.
  run staleAnchorTest =
    init_t(List(0, 0, 0, 0))
      .then(k("l")).then(k("l")).then(k("l")).expect(safe and st.sh == 3)
      .then(k("v")).expect(safe and st.mode == 3 and st.va and st.vanc == 3)
      .then(host_edit_do(0, 4, List())).expect(safe and st.text == List() and st.sa == 0 and st.sh == 0 and
        st.mode == 3 and st.va and st.vanc == 3 and not(never_stale_anchor) and not(never_host_edit))
      .then(k("l")).expect(safe and eff.k == 1 and eff.a == 3 and eff.h == 0 and st.sa == 0 and st.sh == 0 and
        st.va and st.vanc == 3)
      .then(k("d")).expect(safe and eff.k == 0 and st.mode == 0 and not(st.va) and st.vanc == 0 and st.reg == List())

  // A host edit with mid-scalar endpoints floors both and inserts behind the controller.
  run hostEditFloorTest =
    init_t(List(2, 0))
      .then(host_edit_do(1, 3, List(5))).expect(safe and st.text == List(5) and st.sa == 3 and st.sh == 3 and not(st.va))
      .then(k("i")).expect(safe and st.mode == 1 and eff.k == 1 and st.sa == 3)

  run lineDeleteTest =
    init_t(List(0, 1, 0))
      .then(k("d")).expect(safe and st.mode == 5 and st.pend == List("d"))
      .then(k("d")).expect(safe and eff.k == 2 and eff.f == 0 and eff.t == 2 and st.text == List(0) and
        st.reg == List(0) and st.lw and not(never_line_delete))

  run visualDeleteTest =
    init_t(List(0, 3, 0))
      .then(k("l")).then(k("v")).then(k("l")).expect(safe and st.mode == 3 and st.sa == 1 and st.sh == 2)
      .then(k("d")).expect(safe and eff.k == 2 and st.text == List(0) and st.reg == List(3, 0) and not(st.lw) and
        st.mode == 0 and not(st.va) and not(never_visual_delete))

  // x then p: the raw paste cursor is the last inserted byte (mid-scalar), the host floors it.
  run pasteMidScalarTest =
    init_t(List(5, 0))
      .then(k("x")).expect(safe and st.text == List(0) and st.reg == List(5) and not(st.lw))
      .then(k("p")).expect(safe and st.text == List(0, 5) and eff.na == 3 and eff.nh == 3 and st.sa == 1 and
        st.sh == 1 and not(never_paste_mid_scalar))

  run insertEscapeTest =
    init_t(List(0, 0))
      .then(k("A")).expect(safe and st.mode == 1 and st.sh == 2)
      .then(k("escape")).expect(safe and st.mode == 0 and eff.k == 1 and eff.a == 1 and st.sh == 1 and
        not(never_insert_escape))
}
