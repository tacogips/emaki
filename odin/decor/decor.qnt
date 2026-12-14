// Bounded, implementation-independent model of odin/decor.
//
// Document: a list of scalar tokens with fixed UTF-8 byte widths, written by hand
// (the Odin replay renders the same tokens itself and compares real text):
//
//   token  text  bytes
//   0      "a"   1
//   1      "猫"  3
//   2      "🙂"  4
//   3      "\n"  1
//   4      "é"   2
//
// Owners are indices 0..2 named "z", "a", "ab" by the replay. Ascending owner
// BYTES order is a(1), ab(2), z(0): ORDER lists owner indices in that order and
// RANK is the inverse permutation written separately for the order invariant.
//
// Mark styles are catalog ids 0..3 (id 1 is the only one with a minimum width).
// Format styles are ids 0..2. Offsets are byte offsets; mapping inputs
// need not be scalar boundaries: a non-boundary or out-of-range edit is rejected
// by the document and must not trigger mapping.
//
// Each post-state records the operation (initially "init") with all of its
// inputs, the optional status, the full store, resolved rows, query outputs and
// witness copies of the pre-state, so every invariant is checkable on one state.
module decor {
  type Mk = { f: int, t: int, st: int }
  type Fm = { pos: int, st: int }
  type Row = { o: int, f: int, t: int, st: int }
  type Ln = { line: int, st: int }

  pure val WIDTH: List[int] = [1, 3, 4, 1, 2]
  pure val LF: int = 3
  pure val ORDER: List[int] = [1, 2, 0]
  pure val RANK: List[int] = [2, 0, 1]
  pure val OFFMAX: int = 14
  pure val DOCS: Set[List[int]] = Set(List(), [0, 1, 2, 3, 0], [4, 3, 3], [1, 3, 0, 0])
  pure val INSS: Set[List[int]] = Set(List(), [2], [4], [3], [0, 0], [1])

  var op: str
  var owner: int
  var in_marks: List[Mk]
  var in_fmts: List[Fm]
  var ef: int
  var et: int
  var ins: List[int]
  var qlo: int
  var qhi: int
  var doc: List[int]
  var rev: int
  var m_has: List[bool]
  var m_list: List[List[Mk]]
  var f_has: List[bool]
  var f_list: List[List[Fm]]
  var status: str
  var all_marks: List[Row]
  var lines: List[Ln]
  var q_spans: List[int]
  var q_points: List[int]
  var first_fmt: List[int]
  var pre_rev: int
  var pre_doc: List[int]
  var pre_m_has: List[bool]
  var pre_m_list: List[List[Mk]]
  var pre_f_has: List[bool]
  var pre_f_list: List[List[Fm]]
  var pre_fresh: bool

  // ----- pure helpers -----

  pure def max2(a: int, b: int): int = if (a > b) a else b
  pure def min2(a: int, b: int): int = if (a < b) a else b
  pure def lmap(l: List[a], f: (a) => b): List[b] = l.foldl(List(), (acc, x) => acc.append(f(x)))
  pure def any_true(l: List[bool]): bool = l.foldl(false, (acc, x) => acc or x)

  pure def dlen(d: List[int]): int = d.foldl(0, (acc, k) => acc + WIDTH.nth(k))
  pure def pb(d: List[int], i: int): int = dlen(d.slice(0, i))
  pure def is_bnd(d: List[int], p: int): bool = 0.to(length(d)).exists(i => pb(d, i) == p)
  pure def tok_at(d: List[int], p: int): int =
    if (is_bnd(d, p)) range(0, length(d) + 1).select(i => pb(d, i) == p).nth(0) else 0

  // Byte offsets just after each LF token; a line is the count of those at or before p.
  pure def lf_ends(d: List[int]): Set[int] =
    range(0, length(d)).select(i => d.nth(i) == LF).foldl(Set(), (acc, i) => acc.union(Set(pb(d, i + 1))))
  pure def line_of(d: List[int], p: int): int = lf_ends(d).filter(e => e <= min2(p, dlen(d))).size()

  pure def has_w(st: int): bool = st == 1

  pure def v_marks(l: List[Mk], n: int): List[Mk] = l.select(m => m.f <= m.t and m.t <= n)
  pure def v_fmts(l: List[Fm], n: int): List[Fm] = l.select(x => x.pos <= n)

  // Position mapping (edit [f, t) replaced by k bytes).
  pure def mp(f: int, t: int, k: int, after: bool, p: int): int =
    if (p < f) p
    else if (p > t) p - (t - f) + k
    else if (f < t) (if (p == f) f else if (p == t) f + k else if (after) f + k else f)
    else (if (after) f + k else f)

  pure def map_mk(f: int, t: int, k: int, m: Mk): List[Mk] = {
    val a = mp(f, t, k, true, m.f)
    val b = mp(f, t, k, false, m.t)
    if (a >= b and not(has_w(m.st))) List() else List({ f: a, t: max2(a, b), st: m.st })
  }

  pure def map_fm(f: int, t: int, k: int, x: Fm): List[Fm] =
    if (x.pos > f and x.pos < t) List() else List({ pos: mp(f, t, k, false, x.pos), st: x.st })

  pure def map_marks(ml: List[List[Mk]], f: int, t: int, k: int): List[List[Mk]] =
    lmap(ml, l => l.foldl(List(), (acc, m) => acc.concat(map_mk(f, t, k, m))))

  pure def map_fmts(fl: List[List[Fm]], f: int, t: int, k: int): List[List[Fm]] =
    lmap(fl, l => l.foldl(List(), (acc, x) => acc.concat(map_fm(f, t, k, x))))

  // A second, structurally different formulation of the same mapping, used only by invariants.
  pure def mp2(f: int, t: int, k: int, after: bool, p: int): int =
    if (p < f) p
    else if (p > t or (p == t and f < t)) p + k - (t - f)
    else if (p == f and f < t) f
    else if (after) f + k
    else f

  pure def alt_mk(f: int, t: int, k: int, m: Mk): List[Mk] = {
    val a = mp2(f, t, k, true, m.f)
    val b = mp2(f, t, k, false, m.t)
    if (a < b or has_w(m.st)) List({ f: a, t: if (a > b) a else b, st: m.st }) else List()
  }

  pure def alt_fm(f: int, t: int, k: int, x: Fm): List[Fm] =
    if (f < x.pos and x.pos < t) List() else List({ pos: mp2(f, t, k, false, x.pos), st: x.st })

  pure def alt_marks(l: List[Mk], f: int, t: int, k: int): List[Mk] =
    l.foldl(List(), (acc, m) => acc.concat(alt_mk(f, t, k, m)))

  pure def alt_fmts(l: List[Fm], f: int, t: int, k: int): List[Fm] =
    l.foldl(List(), (acc, x) => acc.concat(alt_fm(f, t, k, x)))

  // Canonical traversal: owners by ascending bytes, then list index.
  pure def rows_of(ml: List[List[Mk]]): List[Row] =
    ORDER.foldl(List(), (acc, o) =>
      acc.concat(ml.nth(o).foldl(List(), (a2, m) => a2.append({ o: o, f: m.f, t: m.t, st: m.st }))))

  pure def lines_of(fl: List[List[Fm]], d: List[int]): List[Ln] =
    ORDER.foldl(List(), (acc, o) =>
      acc.concat(fl.nth(o).foldl(List(), (a2, x) => a2.append({ line: line_of(d, x.pos), st: x.st }))))

  pure def first_of(ls: List[Ln], l: int): int = {
    val hits = range(0, length(ls)).select(i => ls.nth(i).line == l)
    if (length(hits) == 0) -1 else hits.nth(0)
  }

  pure def first_fmts(ls: List[Ln], d: List[int]): List[int] =
    lmap(range(0, lf_ends(d).size() + 1), l => first_of(ls, l))

  // Viewport queries over the ordered rows (window clipped to the document).
  pure def span_hit(r: Row, d: List[int], lo: int, hi: int): bool = {
    val l = min2(lo, dlen(d))
    val h = min2(hi, dlen(d))
    l < h and r.f < r.t and r.f < h and r.t > l
  }

  pure def point_hit(r: Row, d: List[int], lo: int, hi: int): bool = {
    val n = dlen(d)
    val l = min2(lo, n)
    val h = min2(hi, n)
    r.f == r.t and has_w(r.st) and ((l < h and r.f >= l and r.f < h) or (r.f == n and lo <= n and hi >= n))
  }

  pure def q_spans_of(rs: List[Row], d: List[int], lo: int, hi: int): List[int] =
    range(0, length(rs)).select(i => span_hit(rs.nth(i), d, lo, hi))

  pure def q_points_of(rs: List[Row], d: List[int], lo: int, hi: int): List[int] =
    range(0, length(rs)).select(i => point_hit(rs.nth(i), d, lo, hi))

  pure def fresh_chk(ml: List[List[Mk]], fl: List[List[Fm]], d: List[int]): bool = {
    val n = dlen(d)
    and {
      ml.foldl(true, (acc, l) => acc and l.foldl(true, (b, m) => b and m.f <= m.t and m.t <= n)),
      fl.foldl(true, (acc, l) => acc and l.foldl(true, (b, x) => b and x.pos <= n)),
    }
  }

  // ----- actions -----

  // Records the operation, its inputs, the new store and every derived output.
  action commit(opn: str, o: int, im: List[Mk], inputFormats: List[Fm], f: int, t: int, i: List[int], st: str,
                d2: List[int], r2: int, mh: List[bool], ml: List[List[Mk]], fh: List[bool], fl: List[List[Fm]]): bool = {
    nondet lo = 0.to(OFFMAX).oneOf()
    nondet hi = 0.to(OFFMAX).oneOf()
    all {
      op' = opn,
      owner' = o,
      in_marks' = im,
      in_fmts' = inputFormats,
      ef' = f,
      et' = t,
      ins' = i,
      qlo' = lo,
      qhi' = hi,
      doc' = d2,
      rev' = r2,
      m_has' = mh,
      m_list' = ml,
      f_has' = fh,
      f_list' = fl,
      status' = st,
      all_marks' = rows_of(ml),
      lines' = lines_of(fl, d2),
      q_spans' = q_spans_of(rows_of(ml), d2, lo, hi),
      q_points' = q_points_of(rows_of(ml), d2, lo, hi),
      first_fmt' = first_fmts(lines_of(fl, d2), d2),
      pre_rev' = rev,
      pre_doc' = doc,
      pre_m_has' = m_has,
      pre_m_list' = m_list,
      pre_f_has' = f_has,
      pre_f_list' = f_list,
      pre_fresh' = fresh_chk(m_list, f_list, doc),
    }
  }

  action init = {
    nondet d = DOCS.oneOf()
    all {
      op' = "init",
      owner' = 0,
      in_marks' = List(),
      in_fmts' = List(),
      ef' = 0,
      et' = 0,
      ins' = List(),
      qlo' = 0,
      qhi' = 0,
      doc' = d,
      rev' = 0,
      m_has' = [false, false, false],
      m_list' = [List(), List(), List()],
      f_has' = [false, false, false],
      f_list' = [List(), List(), List()],
      status' = "ok",
      all_marks' = List(),
      lines' = List(),
      q_spans' = List(),
      q_points' = List(),
      first_fmt' = first_fmts(List(), d),
      pre_rev' = 0,
      pre_doc' = d,
      pre_m_has' = [false, false, false],
      pre_m_list' = [List(), List(), List()],
      pre_f_has' = [false, false, false],
      pre_f_list' = [List(), List(), List()],
      pre_fresh' = true,
    }
  }

  action set_marks_a = {
    nondet o = 0.to(2).oneOf()
    nondet n = 0.to(2).oneOf()
    nondet f1 = 0.to(OFFMAX).oneOf()
    nondet t1 = 0.to(OFFMAX).oneOf()
    nondet s1 = 0.to(3).oneOf()
    nondet f2 = 0.to(OFFMAX).oneOf()
    nondet t2 = 0.to(OFFMAX).oneOf()
    nondet s2 = 0.to(3).oneOf()
    val lst = List({ f: f1, t: t1, st: s1 }, { f: f2, t: t2, st: s2 }).slice(0, n)
    commit("set_marks", o, lst, List(), 0, 0, List(), "ok", doc, rev + 1,
           m_has.replaceAt(o, true), m_list.replaceAt(o, v_marks(lst, dlen(doc))), f_has, f_list)
  }

  action set_fmts_a = {
    nondet o = 0.to(2).oneOf()
    nondet n = 0.to(2).oneOf()
    nondet p1 = 0.to(OFFMAX).oneOf()
    nondet s1 = 0.to(2).oneOf()
    nondet p2 = 0.to(OFFMAX).oneOf()
    nondet s2 = 0.to(2).oneOf()
    val lst = List({ pos: p1, st: s1 }, { pos: p2, st: s2 }).slice(0, n)
    commit("set_fmts", o, List(), lst, 0, 0, List(), "ok", doc, rev + 1,
           m_has, m_list, f_has.replaceAt(o, true), f_list.replaceAt(o, v_fmts(lst, dlen(doc))))
  }

  action clear_marks_a = {
    nondet o = 0.to(2).oneOf()
    if (m_has.nth(o))
      commit("clear_marks", o, List(), List(), 0, 0, List(), "ok", doc, rev + 1,
             m_has.replaceAt(o, false), m_list.replaceAt(o, List()), f_has, f_list)
    else
      commit("clear_marks", o, List(), List(), 0, 0, List(), "noop", doc, rev, m_has, m_list, f_has, f_list)
  }

  action clear_fmts_a = {
    nondet o = 0.to(2).oneOf()
    if (f_has.nth(o))
      commit("clear_fmts", o, List(), List(), 0, 0, List(), "ok", doc, rev + 1,
             m_has, m_list, f_has.replaceAt(o, false), f_list.replaceAt(o, List()))
    else
      commit("clear_fmts", o, List(), List(), 0, 0, List(), "noop", doc, rev, m_has, m_list, f_has, f_list)
  }

  // The document applies the edit first. Only an accepted edit maps the store.
  action edit_a = {
    nondet f = 0.to(OFFMAX).oneOf()
    nondet t = 0.to(OFFMAX).oneOf()
    nondet piece = INSS.oneOf()
    val n = dlen(doc)
    val accepted = f <= t and t <= n and is_bnd(doc, f) and is_bnd(doc, t)
    val k = dlen(piece)
    val d2 = doc.slice(0, tok_at(doc, f)).concat(piece).concat(doc.slice(tok_at(doc, t), length(doc)))
    val bump = if (any_true(m_has) or any_true(f_has)) 1 else 0
    if (accepted)
      commit("edit", 0, List(), List(), f, t, piece, "ok", d2, rev + bump,
             m_has, map_marks(m_list, f, t, k), f_has, map_fmts(f_list, f, t, k))
    else
      commit("edit", 0, List(), List(), f, t, piece, "rejected", doc, rev, m_has, m_list, f_has, f_list)
  }

  // A reset replaces the document without mapping: entries and revision stay.
  action reset_a = {
    nondet d2 = DOCS.oneOf()
    commit("reset", 0, List(), List(), 0, 0, d2, "ok", d2, rev, m_has, m_list, f_has, f_list)
  }

  action step = any {
    set_marks_a,
    set_fmts_a,
    clear_marks_a,
    clear_fmts_a,
    edit_a,
    reset_a,
  }

  // ----- independent invariants -----

  val others_marks_same: bool =
    0.to(2).forall(o => o != owner implies (m_has.nth(o) == pre_m_has.nth(o) and m_list.nth(o) == pre_m_list.nth(o)))

  val others_fmts_same: bool =
    0.to(2).forall(o => o != owner implies (f_has.nth(o) == pre_f_has.nth(o) and f_list.nth(o) == pre_f_list.nth(o)))

  val any_pre: bool = any_true(pre_m_has) or any_true(pre_f_has)

  // One increment per successful set, per clear of an existing entry, and per
  // accepted edit when any key exists; none for no-ops, rejections and resets.
  val inv_rev: bool =
    if (op == "init") rev == 0
    else if (op == "set_marks" or op == "set_fmts") rev == pre_rev + 1
    else if (op == "clear_marks") (if (pre_m_has.nth(owner)) rev == pre_rev + 1 else rev == pre_rev)
    else if (op == "clear_fmts") (if (pre_f_has.nth(owner)) rev == pre_rev + 1 else rev == pre_rev)
    else if (op == "edit") (if (status == "ok" and any_pre) rev == pre_rev + 1 else rev == pre_rev)
    else rev == pre_rev

  val inv_init: bool =
    op == "init" implies and {
      all_marks == List(),
      lines == List(),
      not(any_true(m_has)),
      not(any_true(f_has)),
    }

  // Stable filter by from <= to <= len (computed with a fold, not select).
  val inv_set_marks: bool =
    op == "set_marks" implies and {
      m_has.nth(owner),
      m_list.nth(owner) == in_marks.foldl(List(), (a, m) => if (m.f <= m.t and m.t <= dlen(doc)) a.append(m) else a),
      doc == pre_doc,
      f_has == pre_f_has,
      f_list == pre_f_list,
      others_marks_same,
    }

  val inv_set_fmts: bool =
    op == "set_fmts" implies and {
      f_has.nth(owner),
      f_list.nth(owner) == in_fmts.foldl(List(), (a, x) => if (x.pos <= dlen(doc)) a.append(x) else a),
      doc == pre_doc,
      m_has == pre_m_has,
      m_list == pre_m_list,
      others_fmts_same,
    }

  val inv_clear: bool = and {
    op == "clear_marks" implies and {
      not(m_has.nth(owner)),
      m_list.nth(owner) == List(),
      (status == "ok") == pre_m_has.nth(owner),
      f_has == pre_f_has,
      f_list == pre_f_list,
      others_marks_same,
    },
    op == "clear_fmts" implies and {
      not(f_has.nth(owner)),
      f_list.nth(owner) == List(),
      (status == "ok") == pre_f_has.nth(owner),
      m_has == pre_m_has,
      m_list == pre_m_list,
      others_fmts_same,
    },
  }

  val acc_edit: bool = ef <= et and et <= dlen(pre_doc) and is_bnd(pre_doc, ef) and is_bnd(pre_doc, et)

  val inv_edit: bool =
    op == "edit" implies (
      if (status == "ok") and {
        acc_edit,
        dlen(doc) == dlen(pre_doc) - (et - ef) + dlen(ins),
        0.to(2).forall(o =>
          m_list.nth(o) == alt_marks(pre_m_list.nth(o), ef, et, dlen(ins)) and
          f_list.nth(o) == alt_fmts(pre_f_list.nth(o), ef, et, dlen(ins))),
        m_has == pre_m_has,
        f_has == pre_f_has,
        pre_fresh implies fresh_chk(m_list, f_list, doc),
      } else and {
        status == "rejected",
        not(acc_edit),
        doc == pre_doc,
        m_has == pre_m_has,
        m_list == pre_m_list,
        f_has == pre_f_has,
        f_list == pre_f_list,
      }
    )

  val inv_reset: bool =
    op == "reset" implies and {
      doc == ins,
      m_has == pre_m_has,
      m_list == pre_m_list,
      f_has == pre_f_has,
      f_list == pre_f_list,
    }

  // Iteration order: owner rank never decreases, each owner's subsequence is its
  // own list, and nothing is lost.
  val inv_order: bool = and {
    all_marks.indices().forall(i =>
      all_marks.indices().forall(j => i < j implies RANK.nth(all_marks.nth(i).o) <= RANK.nth(all_marks.nth(j).o))),
    0.to(2).forall(o =>
      all_marks.select(r => r.o == o).foldl(List(), (a, r) => a.append({ f: r.f, t: r.t, st: r.st })) == m_list.nth(o)),
    length(all_marks) == m_list.foldl(0, (a, l) => a + length(l)),
    m_list.foldl(true, (a, l) => a and l.foldl(true, (b, m) => b and m.f <= m.t)),
  }

  val inv_lines: bool = and {
    length(lines) == f_list.foldl(0, (a, l) => a + length(l)),
    lines.indices().forall(i => lines.nth(i).line >= 0 and lines.nth(i).line <= lf_ends(doc).size()),
    length(first_fmt) == lf_ends(doc).size() + 1,
    first_fmt.indices().forall(l =>
      first_fmt.nth(l) == -1 or
      (lines.nth(first_fmt.nth(l)).line == l and
       range(0, first_fmt.nth(l)).foldl(true, (a, i) => a and lines.nth(i).line != l))),
  }

  val inv_query: bool = and {
    q_spans.indices().forall(a => q_spans.nth(a) >= 0 and q_spans.nth(a) < length(all_marks)),
    q_spans.indices().forall(a => q_spans.indices().forall(b => a < b implies q_spans.nth(a) < q_spans.nth(b))),
    all_marks.indices().forall(i =>
      q_spans.foldl(false, (x, v) => x or v == i) == span_hit(all_marks.nth(i), doc, qlo, qhi)),
    all_marks.indices().forall(i =>
      q_points.foldl(false, (x, v) => x or v == i) == point_hit(all_marks.nth(i), doc, qlo, qhi)),
  }

  val safe: bool = and {
    inv_rev,
    inv_init,
    inv_set_marks,
    inv_set_fmts,
    inv_clear,
    inv_edit,
    inv_reset,
    inv_order,
    inv_lines,
    inv_query,
  }
}
