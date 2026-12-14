// Bounded, implementation-independent model of the editor engine's styles:
// owner-keyed decorations, edit mapping, language, exact token requests, reset
// and the published transition (style_docs/design.md, odin/editor/styles.qnt).
//
// Text is a list of scalar IDs: 0 = "a" (1 byte), 1 = LF (1 byte), 2 = "é" (2 bytes),
// 3 = "/" (1 byte), 4 = "*" (1 byte). Byte offsets, boundaries and rows are derived
// from the list, never stored. Languages: 0 = PlainText, 1 = Rust.
//
// Token oracle (Rust): maximal runs of "a" are `variable` (tag 1); "é", a lone "/" and a
// lone "*" are one-scalar `operator` tokens (tag 2); "//" starts a `comment` (tag 0) to the
// end of the row; "/*" opens a nested block comment closed by the matching "*/" (comment
// tokens end at the closing pair or the row end; an empty continuing row has no token).
// A token is encoded as from * 1000 + to * 10 + tag with row-relative byte offsets.
//
// Bounds: text <= 6 scalars, offsets 0..13, inserted lists <= 2 scalars, two owners
// (0 and 1), at most two marks or formats per setter, done + undone <= 3 entries,
// 60 steps (set by the runner). Default advance budget (2000) exceeds this domain, so
// every request is exact and catch up is always done; the native far-row test covers
// approximation and pending progress. Allocation failure and history eviction are not
// modeled. Revision exhaustion is not modeled.
//
// Every post-state records the operation and all arguments (unused ones reset to
// 0 / false / empty), the full state `st`, the pre-state `pre` and the status `ok`.
// Argument roles by op:
//   init: lg                                  replace: ev, rec, f, t, ins, na, nh
//   undo, redo, catch_up: none                set_doc: ins
//   set_marks: k, f, t, w, cnt                clear_marks, clear_fmts: k
//   set_fmts: k, f (position), cnt            set_language: lg
//   request: rf, rt                           set_read_only: rec
module styles {
  type Entry = {
    bt: List[int],
    at: List[int],
    bsa: int,
    bsh: int,
    asa: int,
    ash: int,
  }

  type Mk = { f: int, t: int, w: bool }
  type MO = { k: int, ms: List[Mk] }
  type FO = { k: int, ps: List[int] }
  type Tr = { kind: int, oldr: int, newr: int, first: int, last: int, delta: int }

  type S = {
    text: List[int],
    sa: int,
    sh: int,
    base: List[int],
    dirty: bool,
    ro: bool,
    done: List[Entry],
    undone: List[Entry],
    rev: int,
    lang: int,
    marks: List[MO], // ascending by owner, stable list order inside an owner
    fmts: List[FO],
    drev: int, // decoration store revision
    tr: Tr, // last document transition (kind 0 = initial, 1 = edit, 2 = reset)
    tk: List[List[int]], // tokens of the last request, one list per requested row
    tf: int, // first row of the last request
  }

  type R = { st: S, ok: bool, cap: bool }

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
  var k: int
  var w: bool
  var cnt: int
  var lg: int
  var rf: int
  var rt: int
  var st: S
  var pre: S
  var ok: bool

  // ----- text and boundaries (as in editor.qnt) -----

  pure def wid(x: int): int = if (x == 2) 2 else 1
  pure def bytes(l: List[int]): int = l.foldl(0, (a, x) => a + wid(x))
  pure def nrows(l: List[int]): int = 1 + l.foldl(0, (a, x) => if (x == 1) a + 1 else a)
  pure def lo2(a: int, b: int): int = if (a < b) a else b
  pure def hi2(a: int, b: int): int = if (a > b) a else b

  pure def is_b(l: List[int], p: int): bool =
    0.to(length(l)).exists(i => bytes(l.slice(0, i)) == p)

  pure def clamp_b(l: List[int], p: int): int =
    0.to(length(l)).fold(0, (acc, i) => {
      val b = bytes(l.slice(0, i))
      if (b <= p) b else acc
    })

  pure def k_at(l: List[int], p: int): int =
    0.to(length(l)).fold(0, (acc, i) => if (bytes(l.slice(0, i)) == p) i else acc)

  pure def prev_b(l: List[int], p: int): int = {
    val c = clamp_b(l, p)
    0.to(length(l)).fold(0, (acc, i) => {
      val b = bytes(l.slice(0, i))
      if (b < c) b else acc
    })
  }

  pure def next_b(l: List[int], p: int): int = {
    val c = clamp_b(l, p)
    0.to(length(l)).fold(bytes(l), (acc, i) => {
      val b = bytes(l.slice(0, i))
      if (b > c and b < acc) b else acc
    })
  }

  // Number of LFs that end at or before byte p: the row containing p.
  pure def lf_before(l: List[int], p: int): int =
    range(0, length(l)).foldl(0, (acc, i) =>
      if (l.nth(i) == 1 and bytes(l.slice(0, i + 1)) <= lo2(p, bytes(l))) acc + 1 else acc
    )

  // Emaki.Doc mapPos.
  pure def map_pos(ef: int, et: int, kk: int, aft: bool, pos: int): int =
    if (pos < ef) pos
    else if (pos > et) pos - (et - ef) + kk
    else if (ef < et and pos == ef) ef
    else if (ef < et and pos == et) ef + kk
    else if (aft) ef + kk
    else ef

  // ----- decorations -----

  // Mark::map_through: start After, end Before; drop unless increasing or min_width.
  pure def map_mk(ef: int, et: int, kk: int, m: Mk): List[Mk] = {
    val a = map_pos(ef, et, kk, true, m.f)
    val b = map_pos(ef, et, kk, false, m.t)
    if (a >= b and not(m.w)) List() else List({ f: a, t: hi2(a, b), w: m.w })
  }

  pure def map_ms(ef: int, et: int, kk: int, ms: List[Mk]): List[Mk] =
    ms.foldl(List(), (acc, m) => acc.concat(map_mk(ef, et, kk, m)))

  // Format anchors strictly inside the replaced interval drop; survivors map Before.
  pure def map_ps(ef: int, et: int, kk: int, ps: List[int]): List[int] =
    ps.foldl(List(), (acc, p) => if (ef < p and p < et) acc else acc.append(map_pos(ef, et, kk, false, p)))

  pure def map_marks(ef: int, et: int, kk: int, os: List[MO]): List[MO] =
    os.foldl(List(), (acc, o) => acc.append({ k: o.k, ms: map_ms(ef, et, kk, o.ms) }))

  pure def map_fmts(ef: int, et: int, kk: int, os: List[FO]): List[FO] =
    os.foldl(List(), (acc, o) => acc.append({ k: o.k, ps: map_ps(ef, et, kk, o.ps) }))

  pure def has_m(os: List[MO], kk: int): bool = os.foldl(false, (a, o) => a or o.k == kk)
  pure def has_f(os: List[FO], kk: int): bool = os.foldl(false, (a, o) => a or o.k == kk)

  pure def upsert_m(os: List[MO], kk: int, ms: List[Mk]): List[MO] =
    if (has_m(os, kk)) os.foldl(List(), (acc, o) => acc.append(if (o.k == kk) { k: kk, ms: ms } else o))
    else os.select(o => o.k < kk).append({ k: kk, ms: ms }).concat(os.select(o => o.k > kk))

  pure def upsert_f(os: List[FO], kk: int, ps: List[int]): List[FO] =
    if (has_f(os, kk)) os.foldl(List(), (acc, o) => acc.append(if (o.k == kk) { k: kk, ps: ps } else o))
    else os.select(o => o.k < kk).append({ k: kk, ps: ps }).concat(os.select(o => o.k > kk))

  // ----- tokens (independent oracle) -----

  type TS = { d: int, cs: int, ws: int, skip: bool, stop: bool, toks: List[int] }

  pure def enc(a: int, b: int, g: int): int = a * 1000 + b * 10 + g

  pure def scan_scalar(s: TS, row: List[int], i: int): TS = {
    val x = row.nth(i)
    val y = if (i + 1 < length(row)) row.nth(i + 1) else -1
    val bi = bytes(row.slice(0, i))
    if (s.stop) s
    else if (s.skip) { ...s, skip: false }
    else if (s.d > 0) {
      if (x == 3 and y == 4) { ...s, d: s.d + 1, skip: true }
      else if (x == 4 and y == 3) {
        if (s.d == 1) { ...s, d: 0, skip: true, cs: -1, toks: s.toks.append(enc(s.cs, bi + 2, 0)) }
        else { ...s, d: s.d - 1, skip: true }
      } else s
    } else {
      val s0 = if (x != 0 and s.ws >= 0) { ...s, ws: -1, toks: s.toks.append(enc(s.ws, bi, 1)) } else s
      if (x == 0) (if (s0.ws >= 0) s0 else { ...s0, ws: bi })
      else if (x == 3 and y == 3) { ...s0, stop: true, toks: s0.toks.append(enc(bi, bytes(row), 0)) }
      else if (x == 3 and y == 4) { ...s0, d: 1, cs: bi, skip: true }
      else if (x == 2) { ...s0, toks: s0.toks.append(enc(bi, bi + 2, 2)) }
      else { ...s0, toks: s0.toks.append(enc(bi, bi + 1, 2)) }
    }
  }

  pure def row_scan(row: List[int], d0: int): { d: int, toks: List[int] } = {
    val total = bytes(row)
    val init: TS = { d: d0, cs: if (d0 > 0) 0 else -1, ws: -1, skip: false, stop: false, toks: List() }
    val fin = range(0, length(row)).foldl(init, (s, i) => scan_scalar(s, row, i))
    val w1 = if (fin.ws >= 0) fin.toks.append(enc(fin.ws, total, 1)) else fin.toks
    val c1 = if (fin.d > 0 and not(fin.stop) and total > 0) w1.append(enc(fin.cs, total, 0)) else w1
    { d: if (fin.stop) 0 else fin.d, toks: c1 }
  }

  pure def rows_of(l: List[int]): List[List[int]] =
    l.foldl(List(List()), (acc, x) =>
      if (x == 1) acc.append(List())
      else acc.replaceAt(length(acc) - 1, acc.nth(length(acc) - 1).append(x))
    )

  pure def scan_all(rows: List[List[int]], lang: int): List[List[int]] =
    rows.foldl({ d: 0, out: List() }, (a, r) => {
      val rs = if (lang == 1) row_scan(r, a.d) else { d: 0, toks: List() }
      { d: rs.d, out: a.out.append(rs.toks) }
    }).out

  // ----- transitions as pure functions -----

  pure def reject(s: S): R = { st: s, ok: false, cap: true }

  pure def norm(s: S): S = { ...s, dirty: s.text != s.base }

  // engine_apply_edit: edit, selection, history, decorations (mapped once), transition.
  pure def repl(s: S, e: int, r: bool, ef: int, et: int, i: List[int], a: int, h: int): R = {
    val changed = ef != et or length(i) > 0
    if (s.ro and changed and e <= 3) reject(s)
    else if (not(ef <= et and et <= bytes(s.text) and is_b(s.text, ef) and is_b(s.text, et))) reject(s)
    else {
      val nt = s.text.slice(0, k_at(s.text, ef)).concat(i).concat(s.text.slice(k_at(s.text, et), length(s.text)))
      val sa2 = clamp_b(nt, a)
      val sh2 = clamp_b(nt, h)
      val kk = bytes(i)
      val recorded = r and changed
      val entry = { bt: s.text, at: nt, bsa: s.sa, bsh: s.sh, asa: sa2, ash: sh2 }
      val done2 = if (recorded) s.done.append(entry) else s.done
      val undone2 = if (recorded) List() else s.undone
      val owners = length(s.marks) + length(s.fmts) > 0
      val tr2 = {
        kind: 1,
        oldr: s.rev,
        newr: s.rev + 1,
        first: lf_before(s.text, ef),
        last: lf_before(nt, ef + kk),
        delta: nrows(nt) - nrows(s.text),
      }
      val s2 = norm({
        ...s,
        text: nt,
        sa: sa2,
        sh: sh2,
        done: done2,
        undone: undone2,
        rev: s.rev + 1,
        marks: map_marks(ef, et, kk, s.marks),
        fmts: map_fmts(ef, et, kk, s.fmts),
        drev: if (owners) s.drev + 1 else s.drev,
        tr: tr2,
      })
      { st: s2, ok: true, cap: length(nt) <= MAX_TEXT and length(done2) + length(undone2) <= MAX_STACK }
    }
  }

  // Restore: text and selection only; decorations are raw and unchanged; the lexer resets.
  pure def do_undo(s: S): R =
    if (length(s.done) == 0) reject(s)
    else {
      val n = length(s.done)
      val en = s.done.nth(n - 1)
      val s2 = norm({
        ...s,
        text: en.bt,
        sa: lo2(en.bsa, bytes(en.bt)),
        sh: lo2(en.bsh, bytes(en.bt)),
        done: s.done.slice(0, n - 1),
        undone: s.undone.append(en),
        rev: s.rev + 1,
        tr: { kind: 2, oldr: s.rev, newr: s.rev + 1, first: 0, last: 0, delta: 0 },
      })
      { st: s2, ok: true, cap: true }
    }

  pure def do_redo(s: S): R =
    if (length(s.undone) == 0) reject(s)
    else {
      val n = length(s.undone)
      val en = s.undone.nth(n - 1)
      val s2 = norm({
        ...s,
        text: en.at,
        sa: lo2(en.asa, bytes(en.at)),
        sh: lo2(en.ash, bytes(en.at)),
        undone: s.undone.slice(0, n - 1),
        done: s.done.append(en),
        rev: s.rev + 1,
        tr: { kind: 2, oldr: s.rev, newr: s.rev + 1, first: 0, last: 0, delta: 0 },
      })
      { st: s2, ok: true, cap: true }
    }

  pure def do_set_doc(s: S, i: List[int]): R = {
    val s2 = norm({
      ...s,
      text: i,
      base: i,
      sa: 0,
      sh: 0,
      rev: s.rev + 1,
      tr: { kind: 2, oldr: s.rev, newr: s.rev + 1, first: 0, last: 0, delta: 0 },
    })
    { st: s2, ok: true, cap: true }
  }

  pure def copies(n: int, m: Mk): List[Mk] = range(0, n).foldl(List(), (acc, i) => acc.append(m))
  pure def copies_p(n: int, p: int): List[int] = range(0, n).foldl(List(), (acc, i) => acc.append(p))

  // Setters filter invalid entries but still replace the owner and bump once.
  pure def do_set_marks(s: S, kk: int, a: int, b: int, ww: bool, n: int): R = {
    val valid = a <= b and b <= bytes(s.text)
    val ms = if (valid) copies(n, { f: a, t: b, w: ww }) else List()
    { st: { ...s, marks: upsert_m(s.marks, kk, ms), drev: s.drev + 1 }, ok: true, cap: true }
  }

  pure def do_set_fmts(s: S, kk: int, p: int, n: int): R = {
    val ps = if (p <= bytes(s.text)) copies_p(n, p) else List()
    { st: { ...s, fmts: upsert_f(s.fmts, kk, ps), drev: s.drev + 1 }, ok: true, cap: true }
  }

  // A missing owner does nothing and does not bump.
  pure def do_clear_marks(s: S, kk: int): R =
    if (has_m(s.marks, kk)) { st: { ...s, marks: s.marks.select(o => o.k != kk), drev: s.drev + 1 }, ok: true, cap: true }
    else { st: s, ok: true, cap: true }

  pure def do_clear_fmts(s: S, kk: int): R =
    if (has_f(s.fmts, kk)) { st: { ...s, fmts: s.fmts.select(o => o.k != kk), drev: s.drev + 1 }, ok: true, cap: true }
    else { st: s, ok: true, cap: true }

  // set_language: bump once, keep the last document transition, reset the lexer.
  pure def do_set_language(s: S, l: int): R = { st: { ...s, lang: l, rev: s.rev + 1 }, ok: true, cap: true }

  // tokens_for_lines: clamped half-open range, exact in this domain.
  pure def do_request(s: S, a: int, b: int): R = {
    val n = nrows(s.text)
    val first = lo2(a, n)
    val last = hi2(first, lo2(b, n))
    val all_rows = scan_all(rows_of(s.text), s.lang)
    { st: { ...s, tk: all_rows.slice(first, last), tf: first }, ok: true, cap: true }
  }

  // ----- recording a step -----

  action emit(o: str, e: int, r: bool, ef: int, et: int, i: List[int], a: int, h: int, kk: int, ww: bool, c: int, l: int, qa: int, qb: int, res: R): bool = all {
    op' = o,
    ev' = e,
    rec' = r,
    f' = ef,
    t' = et,
    ins' = i,
    na' = a,
    nh' = h,
    k' = kk,
    w' = ww,
    cnt' = c,
    lg' = l,
    rf' = qa,
    rt' = qb,
    st' = res.st,
    pre' = st,
    ok' = res.ok,
  }

  // ----- actions -----

  pure val INS: Set[List[int]] =
    Set(List()).union(0.to(4).map(x => List(x))).union(0.to(4).map(x => 0.to(4).map(y => List(x, y))).flatten())

  pure val LOADS: Set[List[int]] =
    INS.union(Set(List(3, 4, 0, 1, 0), List(3, 4, 1, 4, 3, 0), List(3, 3, 0, 1, 3, 4), List(2, 1, 0, 3, 4)))

  pure def empty_state(l: int): S = {
    text: List(),
    sa: 0,
    sh: 0,
    base: List(),
    dirty: false,
    ro: false,
    done: List(),
    undone: List(),
    rev: 0,
    lang: l,
    marks: List(),
    fmts: List(),
    drev: 0,
    tr: { kind: 0, oldr: 0, newr: 0, first: 0, last: 0, delta: 0 },
    tk: List(),
    tf: 0,
  }

  action startLanguage(l: int): bool = {
    all {
      op' = "init",
      ev' = 0,
      rec' = false,
      f' = 0,
      t' = 0,
      ins' = List(),
      na' = 0,
      nh' = 0,
      k' = 0,
      w' = false,
      cnt' = 0,
      lg' = l,
      rf' = 0,
      rt' = 0,
      st' = empty_state(l),
      pre' = empty_state(l),
      ok' = true,
    }
  }

  action init = {
    nondet l = Set(0, 1).oneOf()
    startLanguage(l)
  }

  action replace_any = {
    nondet e = 0.to(5).oneOf()
    nondet r = Set(true, false).oneOf()
    // Three of four draws stay inside the text (ordered, possibly on a scalar
    // interior) so accepted replacements dominate; the fourth is anywhere in 0..13
    // and exercises rejection.
    val n = bytes(st.text)
    nondet inb = Set(true, true, true, false).oneOf()
    nondet ef0 = 0.to(n).oneOf()
    nondet et0 = ef0.to(n).oneOf()
    nondet efx = 0.to(13).oneOf()
    nondet etx = 0.to(13).oneOf()
    val ef = if (inb) ef0 else efx
    val et = if (inb) et0 else etx
    nondet i = INS.oneOf()
    nondet a = 0.to(13).oneOf()
    nondet h = 0.to(13).oneOf()
    val res = repl(st, e, r, ef, et, i, a, h)
    all { res.cap, emit("replace", e, r, ef, et, i, a, h, 0, false, 0, 0, 0, 0, res) }
  }

  action undo_a = emit("undo", 0, false, 0, 0, List(), 0, 0, 0, false, 0, 0, 0, 0, do_undo(st))
  action redo_a = emit("redo", 0, false, 0, 0, List(), 0, 0, 0, false, 0, 0, 0, 0, do_redo(st))

  action set_doc_any = {
    nondet i = LOADS.oneOf()
    emit("set_doc", 0, false, 0, 0, i, 0, 0, 0, false, 0, 0, 0, 0, do_set_doc(st, i))
  }

  action set_marks_any = {
    nondet kk = 0.to(1).oneOf()
    // Mostly valid ranges inside the text so owners hold marks that edits can drop.
    val n = bytes(st.text)
    nondet inb = Set(true, true, true, false).oneOf()
    nondet a0 = 0.to(n).oneOf()
    nondet b0 = a0.to(n).oneOf()
    nondet ax = 0.to(8).oneOf()
    nondet bx = 0.to(8).oneOf()
    val a = if (inb) a0 else ax
    val b = if (inb) b0 else bx
    nondet ww = Set(true, false).oneOf()
    nondet c = 0.to(2).oneOf()
    emit("set_marks", 0, false, a, b, List(), 0, 0, kk, ww, c, 0, 0, 0, do_set_marks(st, kk, a, b, ww, c))
  }

  action set_fmts_any = {
    nondet kk = 0.to(1).oneOf()
    val n = bytes(st.text)
    nondet inb = Set(true, true, true, false).oneOf()
    nondet p0 = 0.to(n).oneOf()
    nondet px = 0.to(8).oneOf()
    val p = if (inb) p0 else px
    nondet c = 0.to(2).oneOf()
    emit("set_fmts", 0, false, p, 0, List(), 0, 0, kk, false, c, 0, 0, 0, do_set_fmts(st, kk, p, c))
  }

  action clear_marks_any = {
    nondet kk = 0.to(1).oneOf()
    emit("clear_marks", 0, false, 0, 0, List(), 0, 0, kk, false, 0, 0, 0, 0, do_clear_marks(st, kk))
  }

  action clear_fmts_any = {
    nondet kk = 0.to(1).oneOf()
    emit("clear_fmts", 0, false, 0, 0, List(), 0, 0, kk, false, 0, 0, 0, 0, do_clear_fmts(st, kk))
  }

  action set_language_any = {
    nondet l = Set(0, 1).oneOf()
    emit("set_language", 0, false, 0, 0, List(), 0, 0, 0, false, 0, l, 0, 0, do_set_language(st, l))
  }

  action request_any = {
    nondet a = 0.to(8).oneOf()
    nondet b = 0.to(8).oneOf()
    emit("request", 0, false, 0, 0, List(), 0, 0, 0, false, 0, 0, a, b, do_request(st, a, b))
  }

  // Dormant or exact in this domain: always done, nothing changes.
  action catch_up_a = emit("catch_up", 0, false, 0, 0, List(), 0, 0, 0, false, 0, 0, 0, 0, { st: st, ok: true, cap: true })

  action set_read_only_any = {
    nondet r = Set(true, false).oneOf()
    emit("set_read_only", 0, r, 0, 0, List(), 0, 0, 0, false, 0, 0, 0, 0, { st: { ...st, ro: r }, ok: true, cap: true })
  }

  action step = any {
    replace_any,
    undo_a,
    redo_a,
    set_doc_any,
    set_marks_any,
    set_fmts_any,
    clear_marks_any,
    clear_fmts_any,
    set_language_any,
    request_any,
    catch_up_a,
    set_read_only_any,
  }

  // ----- independent invariants (review contract) -----

  pure def entry_valid(en: Entry): bool =
    is_b(en.bt, en.bsa) and is_b(en.bt, en.bsh) and is_b(en.at, en.asa) and is_b(en.at, en.ash)

  pure def owners_ascending_m(os: List[MO]): bool =
    if (length(os) < 2) true else range(1, length(os)).foldl(true, (a, i) => a and os.nth(i - 1).k < os.nth(i).k)

  pure def owners_ascending_f(os: List[FO]): bool =
    if (length(os) < 2) true else range(1, length(os)).foldl(true, (a, i) => a and os.nth(i - 1).k < os.nth(i).k)

  pure def mark_count(os: List[MO]): int = os.foldl(0, (a, o) => a + length(o.ms))
  pure def fmt_count(os: List[FO]): int = os.foldl(0, (a, o) => a + length(o.ps))

  val inv_selection: bool = is_b(st.text, st.sa) and is_b(st.text, st.sh)
  val inv_snapshots: bool = st.done.concat(st.undone).foldl(true, (acc, en) => acc and entry_valid(en))
  val inv_dirty: bool = st.dirty == (st.text != st.base)
  val inv_bounds: bool = length(st.done) + length(st.undone) <= MAX_STACK and length(st.text) <= MAX_TEXT

  // Ordered owners in both independent namespaces.
  val inv_owner_order: bool = owners_ascending_m(st.marks) and owners_ascending_f(st.fmts)

  pure def doc_op(o: str): bool = o == "replace" or o == "undo" or o == "redo" or o == "set_doc"

  // A rejected replacement, undo or redo is the identity.
  val inv_rejection: bool = (not(ok) and (op == "replace" or op == "undo" or op == "redo")) implies st == pre

  // Editor revision: one bump per accepted document change and per language assignment.
  val inv_revision: bool = {
    val bumps = ok and (doc_op(op) or op == "set_language")
    st.rev == pre.rev + (if (bumps) 1 else 0)
  }

  // Decoration store revision: setters bump once, clear bumps iff the owner existed,
  // an accepted replacement bumps once iff any owner key exists, nothing else touches it.
  val inv_store_revision: bool = {
    val owners = length(pre.marks) + length(pre.fmts) > 0
    val expected_delta =
      if (op == "set_marks" or op == "set_fmts") 1
      else if (op == "clear_marks") (if (has_m(pre.marks, k)) 1 else 0)
      else if (op == "clear_fmts") (if (has_f(pre.fmts, k)) 1 else 0)
      else if (op == "replace" and ok) (if (owners) 1 else 0)
      else 0
    st.drev == pre.drev + expected_delta
  }

  // Raw decorations are retained across restore, load, language, requests and catch up.
  val inv_raw_retained: bool =
    (op == "undo" or op == "redo" or op == "set_doc" or op == "set_language" or op == "request" or
      op == "catch_up" or op == "set_read_only") implies (st.marks == pre.marks and st.fmts == pre.fmts and st.drev == pre.drev)

  // Mapping never creates entries; without min_width a surviving mark is non-empty; every
  // mark stays ordered.
  val inv_mapping: bool =
    (op == "replace" and ok) implies (
      mark_count(st.marks) <= mark_count(pre.marks) and
      fmt_count(st.fmts) <= fmt_count(pre.fmts) and
      length(st.marks) == length(pre.marks) and length(st.fmts) == length(pre.fmts) and
      st.marks.foldl(true, (a, o) => a and o.ms.foldl(true, (b, m) => b and m.f <= m.t))
    )

  // Setters: the owner holds the filtered copies, other owners are untouched.
  val inv_set_marks: bool =
    (op == "set_marks") implies {
      val valid = f <= t and t <= bytes(pre.text)
      val want = if (valid) cnt else 0
      st.marks.select(o => o.k == k).foldl(0, (a, o) => a + length(o.ms)) == want and
      length(st.marks.select(o => o.k == k)) == 1 and
      st.marks.select(o => o.k != k) == pre.marks.select(o => o.k != k) and
      st.fmts == pre.fmts
    }

  val inv_set_fmts: bool =
    (op == "set_fmts") implies {
      val want = if (f <= bytes(pre.text)) cnt else 0
      st.fmts.select(o => o.k == k).foldl(0, (a, o) => a + length(o.ps)) == want and
      length(st.fmts.select(o => o.k == k)) == 1 and
      st.fmts.select(o => o.k != k) == pre.fmts.select(o => o.k != k) and
      st.marks == pre.marks
    }

  val inv_clear: bool =
    and {
      (op == "clear_marks") implies (not(has_m(st.marks, k)) and st.fmts == pre.fmts and st.text == pre.text),
      (op == "clear_fmts") implies (not(has_f(st.fmts, k)) and st.marks == pre.marks and st.text == pre.text),
    }

  // Transition witnesses derived by independent LF counting.
  val inv_transition: bool =
    and {
      (op == "replace" and ok) implies (
        st.tr.kind == 1 and st.tr.oldr == pre.rev and st.tr.newr == st.rev and
        st.tr.first == lf_before(pre.text, f) and st.tr.last == lf_before(st.text, f + bytes(ins)) and
        st.tr.delta == nrows(st.text) - nrows(pre.text) and st.tr.first <= st.tr.last
      ),
      ((op == "undo" or op == "redo" or op == "set_doc") and ok) implies
        (st.tr == { kind: 2, oldr: pre.rev, newr: st.rev, first: 0, last: 0, delta: 0 }),
      (not(ok) or not(doc_op(op))) implies st.tr == pre.tr,
    }

  // Language assignment keeps text, selection and the last transition.
  val inv_language: bool =
    (op == "set_language") implies (st.lang == lg and st.text == pre.text and st.sa == pre.sa and st.sh == pre.sh)

  // Row boundaries: rows_of splits exactly at LF scalars.
  val inv_rows: bool = length(rows_of(st.text)) == nrows(st.text)

  // A request returns the clamped range; rows are tokenized sequentially by the oracle,
  // tokens are ordered, non-overlapping and inside the row; PlainText has none.
  pure def tokens_wf(row: List[int], toks: List[int]): bool = {
    val total = bytes(row)
    range(0, length(toks)).foldl(true, (a, i) => {
      val tk = toks.nth(i)
      val fr = tk / 1000
      val end_byte = (tk % 1000) / 10
      val prev_end = if (i == 0) 0 else (toks.nth(i - 1) % 1000) / 10
      a and fr < end_byte and end_byte <= total and fr >= prev_end
    })
  }

  val inv_request: bool =
    (op == "request") implies {
      val n = nrows(pre.text)
      val first = lo2(rf, n)
      val last = hi2(first, lo2(rt, n))
      val rows = rows_of(pre.text)
      st.tf == first and length(st.tk) == last - first and st.text == pre.text and
      range(0, length(st.tk)).foldl(true, (a, i) =>
        a and tokens_wf(rows.nth(first + i), st.tk.nth(i)) and (pre.lang == 0 implies length(st.tk.nth(i)) == 0)
      )
    }

  // Read-only: no denied user edit ever changes the text.
  val inv_read_only: bool =
    (op == "replace" and pre.ro and ev <= 3 and (f != t or length(ins) > 0)) implies (not(ok) and st.text == pre.text)

  val safe: bool = and {
    inv_selection,
    inv_snapshots,
    inv_dirty,
    inv_bounds,
    inv_owner_order,
    inv_rejection,
    inv_revision,
    inv_store_revision,
    inv_raw_retained,
    inv_mapping,
    inv_set_marks,
    inv_set_fmts,
    inv_clear,
    inv_transition,
    inv_language,
    inv_rows,
    inv_request,
    inv_read_only,
  }

  // ----- reachability witnesses (each `never_*` is expected to be violated) -----

  // Tag 0 is a comment: the token code is from * 1000 + to * 10 + tag.
  val never_comment_token: bool =
    not(op == "request" and st.lang == 1 and st.tk.foldl(false, (a, r) => a or r.foldl(false, (b, x) => b or x % 10 == 0)))
  val never_mark_dropped: bool = not(op == "replace" and ok and mark_count(st.marks) < mark_count(pre.marks))
  val never_format_dropped: bool = not(op == "replace" and ok and fmt_count(st.fmts) < fmt_count(pre.fmts))
  val never_stale_after_load: bool = not(op == "set_doc" and mark_count(pre.marks) > 0)

  // The model's language 1 denotes Rust. A single slash must be an operator.
  run rustSlashTest =
    startLanguage(1)
      .then(emit("set_doc", 0, false, 0, 0, List(3), 0, 0, 0, false, 0, 0, 0, 0, do_set_doc(st, List(3))))
      .then(emit("request", 0, false, 0, 0, List(), 0, 0, 0, false, 0, 0, 0, 1, do_request(st, 0, 1)))
      .expect(safe and st.tk == List(List(12)))

  // A deletion that covers a non-min_width mark drops it; the owner key stays.
  run markDropTest =
    startLanguage(0)
      .then(emit("set_doc", 0, false, 0, 0, List(0, 0, 0), 0, 0, 0, false, 0, 0, 0, 0, do_set_doc(st, List(0, 0, 0))))
      .then(emit("set_marks", 0, false, 0, 2, List(), 0, 0, 0, false, 1, 0, 0, 0, do_set_marks(st, 0, 0, 2, false, 1)))
      .then(emit("replace", 0, true, 0, 2, List(), 0, 0, 0, false, 0, 0, 0, 0, repl(st, 0, true, 0, 2, List(), 0, 0)))
      .expect(safe and ok and mark_count(pre.marks) == 1 and mark_count(st.marks) == 0 and length(st.marks) == 1)

  // A format anchor strictly inside the replaced interval is dropped.
  run formatDropTest =
    startLanguage(0)
      .then(emit("set_doc", 0, false, 0, 0, List(0, 0, 0), 0, 0, 0, false, 0, 0, 0, 0, do_set_doc(st, List(0, 0, 0))))
      .then(emit("set_fmts", 0, false, 1, 0, List(), 0, 0, 0, false, 1, 0, 0, 0, do_set_fmts(st, 0, 1, 1)))
      .then(emit("replace", 0, true, 0, 2, List(), 0, 0, 0, false, 0, 0, 0, 0, repl(st, 0, true, 0, 2, List(), 0, 0)))
      .expect(safe and ok and fmt_count(pre.fmts) == 1 and fmt_count(st.fmts) == 0 and length(st.fmts) == 1)

  // Rust line comment: "//a" is one comment token over the whole row.
  run rustLineCommentTest =
    startLanguage(1)
      .then(emit("set_doc", 0, false, 0, 0, List(3, 3, 0), 0, 0, 0, false, 0, 0, 0, 0, do_set_doc(st, List(3, 3, 0))))
      .then(emit("request", 0, false, 0, 0, List(), 0, 0, 0, false, 0, 0, 0, 1, do_request(st, 0, 1)))
      .expect(safe and st.tk == List(List(30)))

  // Rust block comment on one row: "/*a*/" is one comment token.
  run rustBlockCommentTest =
    startLanguage(1)
      .then(emit("set_doc", 0, false, 0, 0, List(3, 4, 0, 4, 3), 0, 0, 0, false, 0, 0, 0, 0, do_set_doc(st, List(3, 4, 0, 4, 3))))
      .then(emit("request", 0, false, 0, 0, List(), 0, 0, 0, false, 0, 0, 0, 1, do_request(st, 0, 1)))
      .expect(safe and st.tk == List(List(50)))

  // Rust block comment across a row break: both rows carry a comment token.
  run rustMultiRowBlockCommentTest =
    startLanguage(1)
      .then(emit("set_doc", 0, false, 0, 0, List(3, 4, 1, 4, 3), 0, 0, 0, false, 0, 0, 0, 0, do_set_doc(st, List(3, 4, 1, 4, 3))))
      .then(emit("request", 0, false, 0, 0, List(), 0, 0, 0, false, 0, 0, 0, 2, do_request(st, 0, 2)))
      .expect(safe and st.tk == List(List(20), List(20)))
}
