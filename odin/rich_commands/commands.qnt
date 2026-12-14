// Independent model of odin/rich_commands, written from design.md and the Rust
// sources (commands.rs, rich_editor.rs RichHistory, input.rs), not from the Odin
// code.
//
// Text is a list of scalar tokens with derived widths:
//
//   token  scalar        bytes  UTF-16 units
//   0      "a"           1      1
//   1      "日"          3      1
//   2      "😀"          4      2   (supplementary: a surrogate pair)
//   3      "\n"          1      1   (LF belongs to the preceding line)
//   4      U+FFFC        3      1   (a registered element anchor)
//
// Selections are directed token indices. Spans, anchors and the raw composition
// are byte offsets, so the model checks the same byte arithmetic as the
// implementation. The raw composition may be stale (outside the text or inside
// a scalar) after undo; the unit range is derived by flooring and clamping.
//
// History is modelled exactly as Rust does: a core stack of text snapshots and a
// rich stack of logical before/after store snapshots (Text or Format kind),
// oldest first, back = next to pop. The Odin implementation keeps one image per
// entry and swaps it; the model deliberately does not. Traces stay inside the
// real limits (32 MiB core budget, 1,000 rich entries), so eviction never
// happens here; it is proved in proofs/Commands.lean and tested in Odin.
//
// Every post-state records the operation and all of its inputs (op = "init"
// initially) plus the observable result.
module commands {
  type Sp = { f: int, t: int, b: int }          // bold: 0 absent, 1 true, 2 false
  type An = { id: int, pos: int }
  type Store = { sp: List[Sp], an: List[An], nid: int, blk: List[int] }
  type Core = { bt: List[int], at: List[int], bsa: int, bsh: int, asa: int, ash: int, tag: int }
  type Rich = { kind: int, before: Store, after: Store, tag: int }   // kind: 0 Text, 1 Format
  type World = {
    text: List[int], sa: int, sh: int,
    mp: bool, mf: int, mt: int,
    st: Store, rev: int,
    cu: List[Core], cr: List[Core],
    ru: List[Rich], rr: List[Rich],
    ctr: int
  }
  type Res = { w: World, ok: bool }

  pure val BW: List[int] = [1, 3, 4, 1, 3]
  pure val UW: List[int] = [1, 1, 2, 1, 1]
  pure val MAXLEN: int = 5
  pure val MAXBYTES: int = 20
  pure val RICH_MAX: int = 1000
  pure val INIT_TEXTS: List[List[int]] = [List(), [0], [1, 2], [2, 0, 3], [1, 3, 2, 0], [0, 2, 0]]
  pure val LINES: int = 6

  var op: str
  var tok: int
  var p: int
  var q: int
  var r: int
  var s: int
  var b1: bool
  var b2: bool
  var res: bool
  var text: List[int]
  var sa: int
  var sh: int
  var mp: bool
  var mf: int
  var mt: int
  var muf: int
  var mut: int
  var sp: List[Sp]
  var an: List[An]
  var nid: int
  var blk: List[int]
  var rev: int
  var cu: List[Core]
  var cr: List[Core]
  var ru: List[Rich]
  var rr: List[Rich]
  var ctr: int

  // ----- arithmetic helpers -----

  pure def imin(a: int, b: int): int = if (a < b) a else b
  pure def imax(a: int, b: int): int = if (a > b) a else b

  pure def bsum(t: List[int], n: int): int = t.slice(0, n).foldl(0, (a, k) => a + BW.nth(k))
  pure def usum(t: List[int], n: int): int = t.slice(0, n).foldl(0, (a, k) => a + UW.nth(k))

  pure def maxof(xs: Set[int]): int = xs.fold(0, (m, i) => if (i > m) i else m)

  // Greatest boundary index whose byte (unit) offset does not exceed the request.
  pure def idx_of_bytes(t: List[int], b: int): int =
    maxof(0.to(length(t)).filter(i => bsum(t, i) <= b))
  pure def idx_of_units(t: List[int], u: int): int =
    maxof(0.to(length(t)).filter(i => usum(t, i) <= u))

  pure def line_of(t: List[int], i: int): int =
    t.slice(0, i).foldl(0, (a, k) => if (k == 3) a + 1 else a)

  // Position mapping through the cut [f, t) replaced by k bytes (document edit_map_pos).
  pure def mpos(f: int, t: int, k: int, after: bool, x: int): int =
    if (x < f) x
    else if (x > t) x - (t - f) + k
    else if (f < t and x == f) f
    else if (f < t and x == t) f + k
    else if (after) f + k
    else f

  // ----- store mapping -----

  pure def map_span(acc: List[Sp], x: Sp, f: int, t: int, k: int): List[Sp] = {
    val nf = mpos(f, t, k, true, x.f)
    val nt = mpos(f, t, k, false, x.t)
    if (nf < nt) acc.append({ f: nf, t: nt, b: x.b }) else acc
  }

  pure def map_anchor(acc: List[An], x: An, f: int, t: int, k: int): List[An] =
    if (f <= x.pos and x.pos < t) acc
    else acc.append({ id: x.id, pos: mpos(f, t, k, true, x.pos) })

  pure def map_store(s0: Store, f: int, t: int, k: int): Store = {
    sp: s0.sp.foldl(List(), (acc, x) => map_span(acc, x, f, t, k)),
    an: s0.an.foldl(List(), (acc, x) => map_anchor(acc, x, f, t, k)),
    nid: s0.nid,
    blk: s0.blk
  }

  pure val EMPTY_STORE: Store = { sp: List(), an: List(), nid: 1, blk: [0, 0, 0, 0, 0, 0] }

  // ----- the text transaction shared by edit, insert, insert_element and IME -----

  pure def push_text(w: World, nt: List[int], nsa: int, nsh: int, nmp: bool, nmf: int, nmt: int,
                     nst: Store, pushed: bool): World = {
    val core: Core = { bt: w.text, at: nt, bsa: w.sa, bsh: w.sh, asa: nsa, ash: nsh, tag: w.ctr }
    val entry: Rich = { kind: 0, before: w.st, after: nst, tag: w.ctr }
    {
      text: nt, sa: nsa, sh: nsh, mp: nmp, mf: nmf, mt: nmt,
      st: if (pushed) nst else w.st,
      rev: w.rev + 1,
      cu: if (pushed) w.cu.append(core) else w.cu,
      cr: if (pushed) List() else w.cr,
      ru: if (pushed) w.ru.append(entry) else w.ru,
      rr: if (pushed) List() else w.rr,
      ctr: if (pushed) w.ctr + 1 else w.ctr
    }
  }

  // Replace tokens [i, j) by `ins`; the next selection is a cursor at `cur`.
  pure def do_edit(w: World, i: int, j: int, ins: List[int], cur: int): World = {
    val f = bsum(w.text, i)
    val t = bsum(w.text, j)
    val k = bsum(ins, length(ins))
    val nt = w.text.slice(0, i).concat(ins).concat(w.text.slice(j, length(w.text)))
    val pushed = f != t or length(ins) > 0
    val nmf = if (w.mp) mpos(f, t, k, false, w.mf) else w.mf
    val nmt = if (w.mp) mpos(f, t, k, true, w.mt) else w.mt
    push_text(w, nt, imin(cur, length(nt)), imin(cur, length(nt)), w.mp, nmf, nmt,
              map_store(w.st, f, t, k), pushed)
  }

  pure def do_insert(w: World, t0: int): World = {
    val lo = imin(w.sa, w.sh)
    val hi = imax(w.sa, w.sh)
    val ins = if (t0 < 0) List() else [t0]
    do_edit(w, lo, hi, ins, lo + length(ins))
  }

  pure def do_image(w: World): World = {
    val lo = imin(w.sa, w.sh)
    val hi = imax(w.sa, w.sh)
    val f = bsum(w.text, lo)
    val t = bsum(w.text, hi)
    val s1 = map_store(w.st, f, t, 0)
    val s2 = map_store(s1, f, f, 3)
    val s3: Store = { sp: s2.sp, an: s2.an.append({ id: s1.nid, pos: f }), nid: s1.nid + 1, blk: s2.blk }
    val nt = w.text.slice(0, lo).concat([4]).concat(w.text.slice(hi, length(w.text)))
    val nmf = if (w.mp) mpos(f, t, 3, false, w.mf) else w.mf
    val nmt = if (w.mp) mpos(f, t, 3, true, w.mt) else w.mt
    push_text(w, nt, lo + 1, lo + 1, w.mp, nmf, nmt, s3, true)
  }

  // ----- formatting -----

  pure def with_format(w: World, nst: Store): World = w.with("st", nst)
    .with("ru", w.ru.append({ kind: 1, before: w.st, after: nst, tag: -1 }))
    .with("rr", List())

  // 0 none, 1 explicit true, 2 explicit false: the newest covering span with the flag present.
  pure def cover_flag(sp0: List[Sp], fb: int, tb: int): int =
    sp0.foldl(0, (acc, x) => if (x.f <= fb and x.t >= tb and x.b != 0) x.b else acc)

  pure def do_bold(w: World): Res =
    if (w.sa == w.sh) { w: w, ok: false }
    else {
      val fb = bsum(w.text, imin(w.sa, w.sh))
      val tb = bsum(w.text, imax(w.sa, w.sh))
      val negated = if (cover_flag(w.st.sp, fb, tb) == 1) 2 else 1
      val nst: Store = { sp: w.st.sp.append({ f: fb, t: tb, b: negated }), an: w.st.an, nid: w.st.nid, blk: w.st.blk }
      { w: with_format(w, nst), ok: true }
    }

  pure def do_align(w: World, a: int): Res = {
    val line = line_of(w.text, w.sh)
    val nst: Store = { sp: w.st.sp, an: w.st.an, nid: w.st.nid, blk: w.st.blk.replaceAt(line, a) }
    { w: with_format(w, nst), ok: true }
  }

  // ----- undo and redo -----

  pure def drop_last_c(l: List[Core]): List[Core] = l.slice(0, length(l) - 1)
  pure def drop_last_r(l: List[Rich]): List[Rich] = l.slice(0, length(l) - 1)

  pure def do_undo(w: World): Res =
    if (length(w.ru) == 0) { w: w, ok: false }
    else {
      val e = w.ru.nth(length(w.ru) - 1)
      if (e.kind == 1) {
        { w: w.with("st", e.before).with("ru", drop_last_r(w.ru)).with("rr", w.rr.append(e)), ok: true }
      } else if (length(w.cu) == 0) { w: w, ok: false }
      else {
        val c = w.cu.nth(length(w.cu) - 1)
        {
          w: w.with("text", c.bt)
              .with("sa", imin(c.bsa, length(c.bt))).with("sh", imin(c.bsh, length(c.bt)))
              .with("rev", w.rev + 1).with("st", e.before)
              .with("cu", drop_last_c(w.cu)).with("cr", w.cr.append(c))
              .with("ru", drop_last_r(w.ru)).with("rr", w.rr.append(e)),
          ok: true
        }
      }
    }

  pure def do_redo(w: World): Res =
    if (length(w.rr) == 0) { w: w, ok: false }
    else {
      val e = w.rr.nth(length(w.rr) - 1)
      if (e.kind == 1) {
        { w: w.with("st", e.after).with("rr", drop_last_r(w.rr)).with("ru", w.ru.append(e)), ok: true }
      } else if (length(w.cr) == 0) { w: w, ok: false }
      else {
        val c = w.cr.nth(length(w.cr) - 1)
        {
          w: w.with("text", c.at)
              .with("sa", imin(c.asa, length(c.at))).with("sh", imin(c.ash, length(c.at)))
              .with("rev", w.rev + 1).with("st", e.after)
              .with("cr", drop_last_c(w.cr)).with("cu", w.cu.append(c))
              .with("rr", drop_last_r(w.rr)).with("ru", w.ru.append(e)),
          ok: true
        }
      }
    }

  // ----- selection, IME -----

  pure def do_select(w: World, bytes_a: int, bytes_h: int): World =
    w.with("sa", idx_of_bytes(w.text, bytes_a)).with("sh", idx_of_bytes(w.text, bytes_h))

  // Resolve the target (explicit, else mark, else selection), replace, then mark.
  pure def do_ime(w: World, has_target: bool, up: int, uq: int, t0: int, commit: bool,
                  has_rel: bool, rs: int, rt: int): World = {
    val ins = if (t0 < 0) List() else [t0]
    val i = if (has_target) idx_of_units(w.text, up)
            else if (w.mp) idx_of_bytes(w.text, w.mf)
            else imin(w.sa, w.sh)
    val j0 = if (has_target) idx_of_units(w.text, uq)
             else if (w.mp) idx_of_bytes(w.text, w.mt)
             else imax(w.sa, w.sh)
    val j = imax(j0, i)
    val start_bytes = bsum(w.text, i)
    val e = do_edit(w, i, j, ins, i + length(ins))
    if (commit) e.with("mp", false).with("mf", 0).with("mt", 0)
    else {
      val m = e.with("mp", length(ins) > 0)
               .with("mf", if (length(ins) > 0) start_bytes else 0)
               .with("mt", if (length(ins) > 0) start_bytes + bsum(ins, length(ins)) else 0)
      if (has_rel) m.with("sa", i + idx_of_units(ins, rs)).with("sh", i + idx_of_units(ins, rt)) else m
    }
  }

  pure def do_unmark(w: World): World = w.with("mp", false).with("mf", 0).with("mt", 0)

  // Unit range of the raw mark against the current text.
  pure def mark_units_from(w: World): int = if (w.mp) usum(w.text, idx_of_bytes(w.text, w.mf)) else 0
  pure def mark_units_to(w: World): int = if (w.mp) usum(w.text, idx_of_bytes(w.text, w.mt)) else 0

  // ----- state plumbing -----

  val cur: World = {
    text: text, sa: sa, sh: sh, mp: mp, mf: mf, mt: mt,
    st: { sp: sp, an: an, nid: nid, blk: blk }, rev: rev,
    cu: cu, cr: cr, ru: ru, rr: rr, ctr: ctr
  }

  action emit(o: str, k: int, a1: int, a2: int, a3: int, a4: int, f1: bool, f2: bool,
              w: World, ok: bool): bool = all {
    op' = o, tok' = k, p' = a1, q' = a2, r' = a3, s' = a4, b1' = f1, b2' = f2, res' = ok,
    text' = w.text, sa' = w.sa, sh' = w.sh,
    mp' = w.mp, mf' = w.mf, mt' = w.mt,
    muf' = mark_units_from(w), mut' = mark_units_to(w),
    sp' = w.st.sp, an' = w.st.an, nid' = w.st.nid, blk' = w.st.blk,
    rev' = w.rev, cu' = w.cu, cr' = w.cr, ru' = w.ru, rr' = w.rr, ctr' = w.ctr,
  }

  action init_a(n: int): bool = all {
    INIT_TEXTS.indices().contains(n),
    emit("init", 0, n, 0, 0, 0, false, false,
         {
           text: INIT_TEXTS.nth(n), sa: 0, sh: 0, mp: false, mf: 0, mt: 0,
           st: EMPTY_STORE, rev: 0, cu: List(), cr: List(), ru: List(), rr: List(), ctr: 0
         }, false),
  }

  action init = {
    nondet n = INIT_TEXTS.indices().oneOf()
    init_a(n)
  }

  action select_a(ba: int, bh: int): bool = all {
    ba >= 0 and ba <= MAXBYTES + 2, bh >= 0 and bh <= MAXBYTES + 2,
    emit("select", 0, ba, bh, 0, 0, false, false, do_select(cur, ba, bh), true),
  }

  // Replace the ordered selection by one token, or by nothing when t0 is -1.
  action insert_a(t0: int): bool = all {
    t0 >= -1 and t0 <= 3,
    length(cur.text) - (imax(cur.sa, cur.sh) - imin(cur.sa, cur.sh)) + (if (t0 < 0) 0 else 1) <= MAXLEN,
    emit("insert", t0, 0, 0, 0, 0, false, false, do_insert(cur, t0), true),
  }

  action image_a: bool = all {
    length(cur.text) - (imax(cur.sa, cur.sh) - imin(cur.sa, cur.sh)) + 1 <= MAXLEN,
    emit("image", 0, 0, 0, 0, 0, false, false, do_image(cur), true),
  }

  action bold_a: bool = {
    val x = do_bold(cur)
    emit("bold", 0, 0, 0, 0, 0, false, false, x.w, x.ok)
  }

  action align_a(a: int): bool = all {
    a >= 0 and a <= 3,
    emit("align", 0, 0, 0, a, 0, false, false, do_align(cur, a).w, true),
  }

  action ime_a(is_commit: bool, has_target: bool, up: int, uq: int, t0: int,
               has_rel: bool, rs: int, rt: int): bool = all {
    up >= 0 and up <= 2 * MAXLEN + 2, uq >= 0 and uq <= 2 * MAXLEN + 2,
    t0 >= -1 and t0 <= 3,
    rs >= 0 and rs <= 3, rt >= 0 and rt <= 3,
    // Stay inside the text limit whatever the target resolves to.
    length(cur.text) + 1 <= MAXLEN,
    emit(if (is_commit) "commit" else "mark", t0, up, uq, rs, rt, has_target, has_rel,
         do_ime(cur, has_target, up, uq, t0, is_commit, has_rel, rs, rt), true),
  }

  action unmark_a: bool = emit("unmark", 0, 0, 0, 0, 0, false, false, do_unmark(cur), true)

  action undo_a: bool = {
    val x = do_undo(cur)
    emit("undo", 0, 0, 0, 0, 0, false, false, x.w, x.ok)
  }

  action redo_a: bool = {
    val x = do_redo(cur)
    emit("redo", 0, 0, 0, 0, 0, false, false, x.w, x.ok)
  }

  action step = {
    nondet ba = 0.to(MAXBYTES + 2).oneOf()
    nondet bh = 0.to(MAXBYTES + 2).oneOf()
    nondet t0 = (-1).to(3).oneOf()
    nondet al = 0.to(3).oneOf()
    nondet up = 0.to(2 * MAXLEN + 2).oneOf()
    nondet uq = 0.to(2 * MAXLEN + 2).oneOf()
    nondet rs = 0.to(3).oneOf()
    nondet rt = 0.to(3).oneOf()
    nondet has_target = Set(true, false).oneOf()
    nondet has_rel = Set(true, false).oneOf()
    any {
      select_a(ba, bh),
      insert_a(t0),
      image_a,
      bold_a,
      align_a(al),
      ime_a(false, has_target, up, uq, t0, has_rel, rs, rt),
      ime_a(true, has_target, up, uq, t0, has_rel, rs, rt),
      unmark_a,
      undo_a,
      redo_a,
    }
  }

  // ----- independent invariants -----

  pure def tokens_ok(t: List[int]): bool =
    length(t) <= MAXLEN + 1 and t.foldl(true, (ok, k) => ok and k >= 0 and k <= 4)

  pure def span_ok(x: Sp, nbytes: int): bool = x.f >= 0 and x.f < x.t and x.t <= nbytes

  pure def count_id(l: List[An], id: int): int = l.foldl(0, (c, y) => if (y.id == id) c + 1 else c)
  pure def count_pos(l: List[An], pos: int): int = l.foldl(0, (c, y) => if (y.pos == pos) c + 1 else c)

  // Each registered anchor sits on a boundary holding an anchor token, one per token.
  pure def anchors_ok(t: List[int], l: List[An], next_id: int): bool =
    l.foldl(true, (ok, x) =>
      ok and count_id(l, x.id) == 1 and count_pos(l, x.pos) == 1 and x.id < next_id and
      0.to(length(t) - 1).exists(i => bsum(t, i) == x.pos and t.nth(i) == 4)) and
    t.foldl(0, (c, k) => if (k == 4) c + 1 else c) == length(l)

  pure def store_ok(t: List[int], s0: Store): bool =
    s0.sp.foldl(true, (ok, x) => ok and span_ok(x, bsum(t, length(t)))) and
    anchors_ok(t, s0.an, s0.nid) and length(s0.blk) == LINES

  // A snapshot is valid in its own text: tokens, selection endpoints.
  pure def core_ok(c: Core): bool =
    tokens_ok(c.bt) and tokens_ok(c.at) and
    c.bsa >= 0 and c.bsa <= length(c.bt) and c.bsh >= 0 and c.bsh <= length(c.bt) and
    c.asa >= 0 and c.asa <= length(c.at) and c.ash >= 0 and c.ash <= length(c.at)

  pure def rich_tags(l: List[Rich]): List[int] =
    l.foldl(List(), (a, e) => if (e.kind == 0) a.append(e.tag) else a)
  pure def core_tags(l: List[Core]): List[int] = l.foldl(List(), (a, c) => a.append(c.tag))

  // The Text projection of a rich stack pairs, in order, with the reachable suffix of the core stack.
  pure def paired(rs0: List[Rich], cs0: List[Core]): bool = {
    val rt = rich_tags(rs0)
    val ct = core_tags(cs0)
    length(rt) <= length(ct) and rt == ct.slice(length(ct) - length(rt), length(ct))
  }

  val sel_ok: bool = sa >= 0 and sa <= length(text) and sh >= 0 and sh <= length(text)
  val doc_ok: bool = tokens_ok(text) and store_ok(text, { sp: sp, an: an, nid: nid, blk: blk })
  val saved_ok: bool =
    cu.foldl(true, (ok, c) => ok and core_ok(c)) and cr.foldl(true, (ok, c) => ok and core_ok(c))
  val stacks_ok: bool =
    length(ru) <= RICH_MAX and length(rr) <= RICH_MAX and paired(ru, cu) and paired(rr, cr)
  // Stale raw composition and surplus core redo are allowed: nothing is required of them.
  val inv_rev: bool = rev >= 0 and ctr >= 0

  val safe: bool = sel_ok and doc_ok and saved_ok and stacks_ok and inv_rev

  // ----- executable cases -----

  action commit_after_mark: bool = ime_a(true, false, 0, 0, 2, false, 0, 0)

  // Mixed formatting and branching: bold, align, replace, undo all three, redo all three, branch.
  run mixed_format_branch_run = init_a(3)
    .then(select_a(0, 4))
    .then(bold_a)
    .then(align_a(1))
    .then(insert_a(1))
    .then(undo_a)
    .then(undo_a)
    .then(undo_a)
    .then(redo_a)
    .then(redo_a)
    .then(redo_a)
    .then(all { assert(text == [1, 0, 3] and blk.nth(0) == 1 and length(sp) == 1), insert_a(0) })
    .then(undo_a)
    .then(undo_a)
    .then(insert_a(0))
    .then(all { assert(length(rr) == 0 and length(cr) == 0), redo_a })

  // IME over supplementary text: mark replaces the surrogate pair, commit, undo, empty mark.
  run ime_supplementary_run = init_a(5)
    .then(ime_a(false, true, 1, 3, 1, true, 0, 1))
    .then(all { assert(mp and muf == 1 and mut == 2 and text == [0, 1, 0]), commit_after_mark })
    .then(undo_a)
    .then(ime_a(false, true, 1, 2, -1, false, 0, 0))
    .then(all { assert(not(mp) and text == [0, 0]), unmark_a })

  // Anchor movement: an image, bold after it, a mark before it, then undo and redo everything.
  run anchor_movement_run = init_a(0)
    .then(insert_a(0))
    .then(insert_a(0))
    .then(select_a(1, 1))
    .then(image_a)
    .then(all { assert(an == [{ id: 1, pos: 1 }] and text == [0, 4, 0]), select_a(4, 5) })
    .then(bold_a)
    .then(select_a(0, 0))
    .then(ime_a(false, false, 0, 0, 0, false, 0, 0))
    .then(all { assert(an == [{ id: 1, pos: 2 }] and sp == [{ f: 5, t: 6, b: 1 }]), undo_a })
    .then(undo_a)
    .then(undo_a)
    .then(redo_a)
    .then(redo_a)
    .then(redo_a)

  // Empty edits move the selection and advance the revision but push nothing.
  run empty_edit_run = init_a(1)
    .then(select_a(0, 1))
    .then(insert_a(-1))
    .then(select_a(0, 0))
    .then(insert_a(-1))
    .then(all { assert(rev == 2 and length(cu) == 1 and length(ru) == 1), undo_a })
    .then(undo_a)
    .then(redo_a)

  // Undo and redo with nothing to do report false and change nothing.
  run no_history_run = init_a(2)
    .then(all { assert(true), undo_a })
    .then(all { assert(not(res) and rev == 0), redo_a })
    .then(all { assert(not(res)), bold_a })
    .then(all { assert(not(res) and length(ru) == 0), align_a(2) })
    .then(all { assert(length(ru) == 1 and res), undo_a })
    .then(all { assert(res and length(rr) == 1), undo_a })
}
