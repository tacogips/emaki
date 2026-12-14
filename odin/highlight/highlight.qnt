// Bounded, implementation-independent model of the incremental highlighter
// (odin/highlight, Highlight.lean, design.md "Reviewed incremental invariants").
//
// Bounds: documents of 1..8 rows. The stride K and the per-advance budget B are
// chosen at init from CFGS: (2,1) and (4,1) cover B = 1 < K, (4,2) covers
// 1 < B < K, and (2,2) covers B >= K. They are state (cfg_k, cfg_b) so the
// Odin replay builds the real highlighter with exactly the same options.
// The row alphabet is a Rust-like one: 0 = ordinary text ("x"), 1 = block
// comment opener ("/*"), 2 = closer ("*/"). The tokenizer state is the nesting
// depth d >= 0 (Rust BlockComment depth):
//   opener: d + 1       closer: d - 1 if d > 0, else d       text: d
// The truth for every check is an independent prefix fold over the bounded
// row list (fold_to); the implementation under test is never consulted.
//
// Edits replace whole rows [a, b) of the current document by `ins` and are
// mapped to byte edits by the replay (replacement, insertion before a row,
// append after the last row, deletion of rows with the adjoining LF):
//   replacement (b > a, k > 0)           f = a      g = a + k - 1
//   deletion, b < n                      f = a      g = a
//   deletion through EOF (b = n, a >= 1) f = a - 1  g = a - 1
//   insertion before row a (a < n)       f = a      g = a + k
//   append after the last row (a = n)    f = n - 1  g = n - 1 + k
// f is the old row containing edit.from, g the new row containing the end of
// the insertion, d = new rows - old rows (aligned when d % K = 0). The
// invariant restates (f, g, d) semantically: rows before f are identical and
// every new row i > g equals the old row i - d.
//
// Bookmark. With B < K an approximate request leaves the cursor below the
// requested row. catch_up keeps the exact state at that row (mark, mark_st)
// the moment the cursor sits on it; a forward checkpoint jump may not skip the
// requested row before that. A request for exactly that row resumes from the
// bookmark. Every other request, edit and reset clears it. The bookmark adds
// no tokenizer step: catch_up still advances min(B, target - cursor) rows.
//
// The post-state records the action (op) and all its inputs with canonical
// unused values (0, List()), per-action observations (ret_*, pending, work)
// that are cleared on unrelated steps, witnesses of the pre-state (pre_*),
// the immediately preceding document (prev_doc, shift, edit_f) and the last
// request status (approx), which is retained across unrelated steps.
module highlight {
  pure val MAXN: int = 8
  pure val KINDS: Set[int] = Set(0, 1, 2)
  pure val CFGS: Set[{ k: int, b: int }] = Set(
    { k: 2, b: 1 }, { k: 4, b: 1 }, { k: 4, b: 2 }, { k: 2, b: 2 }
  )
  pure val INS: Set[List[int]] = Set(
    List(), List(0), List(1), List(2), List(1, 2), List(2, 1), List(0, 0),
    List(1, 1), List(2, 0), List(0, 1, 2), List(1, 0, 2), List(1, 1, 2)
  )

  type Adv = {
    cur: int, cs: int, live: int -> int, stale: int -> int, work: int,
    mark: int, mst: int
  }
  type Scan = { st: int, a: Adv, ents: List[int] }
  type Fg = { f: int, g: int }
  type Fold = { st: int, out: List[int] }

  var cfg_k: int
  var cfg_b: int
  var op: str
  var in_a: int
  var in_b: int
  var in_ins: List[int]
  var in_n: int
  var in_code: int
  var in_from: int
  var in_to: int
  var doc: List[int]
  var prev_doc: List[int]
  var shift: int
  var edit_f: int
  var live: int -> int
  var stale: int -> int
  var changed: int
  var cursor: int
  var cstate: int
  var requested: int
  var furthest: int
  var approx: bool
  var mark: int
  var mark_st: int
  var ret_states: List[int]
  var ret_exact: bool
  var ret_from: int
  var pending: bool
  var work: int
  var pre_live: int -> int
  var pre_stale: int -> int
  var pre_cursor: int
  var pre_cstate: int
  var pre_furthest: int
  var pre_approx: bool
  var pre_mark: int

  // ----- pure helpers -----

  pure def imin(a: int, b: int): int = if (a < b) a else b
  pure def imax(a: int, b: int): int = if (a > b) a else b

  pure def lex(d: int, r: int): int =
    if (r == 1) d + 1 else if (r == 2) (if (d > 0) d - 1 else d) else d

  // Clamped slice [a, b).
  pure def sl(rows: List[int], a: int, b: int): List[int] = {
    val lo = imax(a, 0)
    val hi = imin(b, length(rows))
    if (lo >= hi) List() else rows.slice(lo, hi)
  }

  // Independent truth: the state after folding rows [0, n).
  pure def fold_to(rows: List[int], n: int): int =
    sl(rows, 0, n).foldl(0, (d, r) => lex(d, r))

  // Entry state of each row in [lo, hi) when scanning from state st0 at row lo.
  pure def entry_states(rows: List[int], st0: int, lo: int, hi: int): List[int] =
    range(lo, hi).foldl(
      { st: st0, out: List() },
      (acc, i) => { st: lex(acc.st, rows.nth(i)), out: acc.out.append(acc.st) }
    ).out

  pure def pow3(n: int): int = range(0, n).foldl(1, (a, _) => a * 3)
  pure def row_at(code: int, i: int): int = range(0, i).foldl(code, (c, _) => c / 3) % 3
  pure def doc_of(n: int, code: int): List[int] =
    range(0, n).foldl(List(), (acc, i) => acc.append(row_at(code, i)))

  pure def max_key_le(m: int -> int, x: int): int =
    m.keys().filter(k => k <= x).fold(0, (a, k) => if (k > a) k else a)

  pure def drop_key(m: int -> int, k0: int): int -> int =
    m.keys().exclude(Set(k0)).mapBy(k => m.get(k))

  // Record an exact boundary: only aligned lines; promote every later stale
  // entry iff stale[line] equals the state and line > changed, else drop only
  // stale[line] (Highlight.lean converge_checkpoint / promote_sound).
  pure def record(a: Adv, line: int, s: int, changed_through: int, k: int): Adv =
    if (line % k != 0) a
    else {
      val live1 = a.live.put(line, s)
      if (a.stale.keys().contains(line) and line > changed_through and a.stale.get(line) == s) {
        val later = a.stale.keys().filter(i => i > line)
        { ...a, live: later.fold(live1, (m, i) => m.put(i, a.stale.get(i))), stale: Map() }
      } else {
        { ...a, live: live1, stale: drop_key(a.stale, line) }
      }
    }

  // Bookmark capture: while holding row `hold` (>= 0) and none is kept, keep the
  // exact cursor state the moment the cursor sits on it.
  pure def capture(a: Adv, hold: int): Adv =
    if (hold >= 0 and a.mark < 0 and a.cur == hold) { ...a, mark: hold, mst: a.cs } else a

  // One advance call: at most b sequential transitions toward target (clamped
  // to the row count), recording each boundary and jumping to a live aligned
  // boundary at floor(target / k) * k when it is ahead. While holding a row, a
  // jump may not skip over it before the bookmark exists (landing on it is fine).
  pure def advance(a0: Adv, rows: List[int], target: int, changed_through: int, k: int, b: int, hold: int): Adv = {
    val t = imin(target, length(rows))
    range(0, b).foldl(capture(a0, hold), (a, _) =>
      if (a.cur < t) {
        val ns = lex(a.cs, rows.nth(a.cur))
        val a1 = capture(
          record({ ...a, cur: a.cur + 1, cs: ns, work: a.work + 1 }, a.cur + 1, ns, changed_through, k),
          hold
        )
        val aligned = (t / k) * k
        if (aligned > a1.cur and a1.live.keys().contains(aligned) and (hold < 0 or aligned <= hold or a1.cur >= hold))
          capture({ ...a1, cur: aligned, cs: a1.live.get(aligned) }, hold)
        else a1
      } else a
    )
  }

  pure def edit_fg(n: int, a: int, b: int, k: int): Fg =
    if (b > a and k > 0) { f: a, g: a + k - 1 }
    else if (b > a) (if (b < n) { f: a, g: a } else { f: a - 1, g: a - 1 })
    else if (a < n) { f: a, g: a + k }
    else { f: n - 1, g: n - 1 + k }

  // ----- grouped assignments (canonical values for unused fields) -----

  action clear_edit_in: bool = all { in_a' = 0, in_b' = 0, in_ins' = List() }
  action clear_init_in: bool = all { in_n' = 0, in_code' = 0 }
  action clear_req_in: bool = all { in_from' = 0, in_to' = 0 }
  action clear_ret: bool = all { ret_states' = List(), ret_exact' = false, ret_from' = 0 }
  action clear_obs: bool = all { clear_ret, pending' = false, work' = 0 }
  action clear_mark: bool = all { mark' = -1, mark_st' = 0 }
  action keep_cfg: bool = all { cfg_k' = cfg_k, cfg_b' = cfg_b }
  action keep_doc: bool = all {
    doc' = doc,
    prev_doc' = prev_doc,
    shift' = shift,
    edit_f' = edit_f,
    changed' = changed,
  }
  action save_pre: bool = all {
    pre_live' = live,
    pre_stale' = stale,
    pre_cursor' = cursor,
    pre_cstate' = cstate,
    pre_furthest' = furthest,
    pre_approx' = approx,
    pre_mark' = mark,
  }

  // ----- actions -----

  action init = {
    nondet n = 1.to(MAXN).oneOf()
    nondet code = 0.to(pow3(n) - 1).oneOf()
    nondet cfg = CFGS.oneOf()
    val d0 = doc_of(n, code)
    all {
      cfg_k' = cfg.k,
      cfg_b' = cfg.b,
      op' = "init",
      in_n' = n,
      in_code' = code,
      clear_edit_in,
      clear_req_in,
      doc' = d0,
      prev_doc' = d0,
      shift' = 0,
      edit_f' = 0,
      live' = Map(0 -> 0),
      stale' = Map(),
      changed' = 0,
      cursor' = 0,
      cstate' = 0,
      requested' = 0,
      furthest' = 0,
      approx' = false,
      clear_mark,
      clear_obs,
      pre_live' = Map(0 -> 0),
      pre_stale' = Map(),
      pre_cursor' = 0,
      pre_cstate' = 0,
      pre_furthest' = 0,
      pre_approx' = false,
      pre_mark' = -1,
    }
  }

  // Replace rows [a, b) by ins. Rows before f keep their live checkpoints;
  // later live checkpoints become stale candidates (unchanged for d = 0,
  // shifted by d only if d % K = 0 and the new key is past g). The bookmark is
  // dropped.
  action edit_a(a: int, b: int, ins: List[int]): bool = {
    val n = length(doc)
    val k = length(ins)
    val nd = sl(doc, 0, a).concat(ins).concat(sl(doc, b, n))
    val fg = edit_fg(n, a, b, k)
    val d = length(nd) - n
    val kept = live.keys().filter(j => j <= fg.f)
    val newlive = kept.mapBy(j => live.get(j))
    val moved = live.keys().filter(j => j > fg.f and (d == 0 or (d % cfg_k == 0 and j + d > fg.g)))
    val newstale = moved.map(j => j + d).mapBy(i => live.get(i - d))
    val restart = (fg.f / cfg_k) * cfg_k
    val cur = if (kept.contains(restart)) restart else 0
    all {
      b > a or k > 0,
      length(nd) >= 1,
      length(nd) <= MAXN,
      keep_cfg,
      op' = "edit",
      in_a' = a,
      in_b' = b,
      in_ins' = ins,
      clear_init_in,
      clear_req_in,
      doc' = nd,
      prev_doc' = doc,
      shift' = d,
      edit_f' = fg.f,
      changed' = fg.g,
      live' = newlive,
      stale' = newstale,
      cursor' = cur,
      cstate' = newlive.get(cur),
      requested' = requested,
      furthest' = furthest,
      approx' = approx,
      clear_mark,
      clear_obs,
      save_pre,
    }
  }

  action edit = {
    nondet a = 0.to(length(doc)).oneOf()
    nondet b = a.to(length(doc)).oneOf()
    nondet ins = INS.oneOf()
    edit_a(a, b, ins)
  }

  // tokens_for_lines for rows [lo, hi) of the current document. A bookmark at
  // exactly lo is the exact cursor for the request; any bookmark is dropped.
  action request_a(lo: int, hi: int): bool = {
    val c = max_key_le(live, lo)
    val resume = mark >= 0 and mark == lo
    val restart = cursor > lo or c > cursor
    val a0: Adv = {
      cur: if (resume) lo else if (restart) c else cursor,
      cs: if (resume) mark_st else if (restart) live.get(c) else cstate,
      live: live,
      stale: stale,
      work: 0,
      mark: -1,
      mst: 0,
    }
    val a1 = advance(a0, doc, lo, changed, cfg_k, cfg_b, -1)
    val approx1 = a1.cur < lo
    val s0: Scan = { st: a1.cs, a: a1, ents: List() }
    val s1 = range(lo, hi).foldl(s0, (sc, i) => {
      val nxt = lex(sc.st, doc.nth(i))
      {
        st: nxt,
        a: if (approx1) sc.a else record(sc.a, i + 1, nxt, changed, cfg_k),
        ents: sc.ents.append(sc.st),
      }
    })
    all {
      keep_cfg,
      op' = "request",
      clear_edit_in,
      clear_init_in,
      in_from' = lo,
      in_to' = hi,
      keep_doc,
      live' = s1.a.live,
      stale' = s1.a.stale,
      cursor' = if (approx1) a1.cur else hi,
      cstate' = if (approx1) a1.cs else s1.st,
      requested' = lo,
      furthest' = imax(furthest, lo),
      approx' = approx1,
      clear_mark,
      ret_states' = s1.ents,
      ret_exact' = not(approx1),
      ret_from' = lo,
      pending' = false,
      work' = a1.work,
      save_pre,
    }
  }

  action request = {
    nondet lo = 0.to(length(doc)).oneOf()
    nondet hi = lo.to(length(doc)).oneOf()
    request_a(lo, hi)
  }

  // The renderer asks for the same first row again (after catch_up).
  action rerequest = {
    nondet hi = requested.to(length(doc)).oneOf()
    request_a(requested, hi)
  }

  // catch_up: one advance toward min(furthest, N); no restart; `approx` is kept.
  // With B < K after an approximate request that has not reached the requested
  // row, hold that row so the bookmark is captured when the cursor sits on it.
  action catch_up_a: bool = {
    val target = imin(furthest, length(doc))
    val holding = approx and cfg_b < cfg_k and mark < 0 and requested < target and cursor <= requested
    val a0: Adv = { cur: cursor, cs: cstate, live: live, stale: stale, work: 0, mark: mark, mst: mark_st }
    val a1 = advance(a0, doc, target, changed, cfg_k, cfg_b, if (holding) requested else -1)
    all {
      keep_cfg,
      op' = "catch_up",
      clear_edit_in,
      clear_init_in,
      clear_req_in,
      keep_doc,
      live' = a1.live,
      stale' = a1.stale,
      cursor' = a1.cur,
      cstate' = a1.cs,
      requested' = requested,
      furthest' = furthest,
      approx' = approx,
      mark' = a1.mark,
      mark_st' = a1.mst,
      clear_ret,
      pending' = a1.cur < target,
      work' = a1.work,
      save_pre,
    }
  }

  // reset / set_language: initial conditions, same document.
  action reset_a: bool = all {
    keep_cfg,
    op' = "reset",
    clear_edit_in,
    clear_init_in,
    clear_req_in,
    doc' = doc,
    prev_doc' = doc,
    shift' = 0,
    edit_f' = 0,
    changed' = 0,
    live' = Map(0 -> 0),
    stale' = Map(),
    cursor' = 0,
    cstate' = 0,
    requested' = 0,
    furthest' = 0,
    approx' = false,
    clear_mark,
    clear_obs,
    save_pre,
  }

  action step = any {
    edit,
    request,
    rerequest,
    catch_up_a,
    reset_a,
  }

  // ----- independent invariants -----

  val inv_cfg: bool = CFGS.contains({ k: cfg_k, b: cfg_b })

  val inv_shape: bool = and {
    length(doc) >= 1,
    length(doc) <= MAXN,
    length(prev_doc) >= 1,
    length(prev_doc) <= MAXN,
    doc.foldl(true, (ok, r) => ok and KINDS.contains(r)),
    prev_doc.foldl(true, (ok, r) => ok and KINDS.contains(r)),
  }

  // Every live boundary is aligned, in range and exact; the zero slot exists.
  val inv_live: bool = and {
    live.keys().contains(0),
    live.keys().forall(i => and {
      i >= 0,
      i <= length(doc),
      i % cfg_k == 0,
      live.get(i) == fold_to(doc, i),
    }),
  }

  val inv_cursor: bool = and {
    cursor >= 0,
    cursor <= length(doc),
    cstate == fold_to(doc, cursor),
  }

  val inv_bounds: bool = and {
    furthest >= 0,
    furthest <= MAXN,
    changed >= 0,
    work >= 0,
    work <= cfg_b,
    live.keys().intersect(stale.keys()).size() == 0,
  }

  // The bookmark is an exact state at the last requested row, strictly behind
  // the historical furthest row and not past the exact cursor. It exists only
  // while the last request was approximate and B < K.
  val inv_mark: bool = and {
    (mark < 0) implies (mark == -1 and mark_st == 0),
    (mark >= 0) implies and {
      cfg_b < cfg_k,
      approx,
      mark == requested,
      mark <= cursor,
      mark < length(doc),
      mark < furthest,
      mark_st == fold_to(doc, mark),
    },
  }

  // (f, g, d) are semantic: rows before f are identical, every new row i > g
  // equals the old row i - d, and f <= g.
  val inv_edit_shape: bool = and {
    shift == length(doc) - length(prev_doc),
    edit_f >= 0,
    edit_f <= changed,
    sl(doc, 0, edit_f) == sl(prev_doc, 0, edit_f),
    sl(doc, changed + 1, length(doc)) == sl(prev_doc, changed + 1 - shift, length(prev_doc)),
  }

  // Stale entries are candidates from the immediately preceding document: the
  // value is the exact old state at the shifted line, aligned, and promotable
  // entries (past changed_through) have a common suffix with the old document.
  val inv_stale: bool = stale.keys().forall(i => {
    val j = i - shift
    and {
      i >= 0,
      i <= length(doc),
      i % cfg_k == 0,
      j >= 0,
      j <= length(prev_doc),
      shift == 0 or shift % cfg_k == 0,
      stale.get(i) == fold_to(prev_doc, j),
      (i > changed) implies (sl(doc, i, length(doc)) == sl(prev_doc, j, length(prev_doc))),
    }
  })

  val inv_init: bool = op == "init" implies and {
    in_n >= 1,
    in_n <= MAXN,
    in_code >= 0,
    in_code < pow3(in_n),
    doc == doc_of(in_n, in_code),
    prev_doc == doc,
    live == Map(0 -> 0),
    stale.keys().size() == 0,
    cursor == 0,
    cstate == 0,
    furthest == 0,
    changed == 0,
    not(approx),
    mark == -1,
  }

  val inv_reset: bool = op == "reset" implies and {
    live == Map(0 -> 0),
    stale.keys().size() == 0,
    cursor == 0,
    cstate == 0,
    furthest == 0,
    changed == 0,
    not(approx),
    mark == -1,
    // The document is unchanged and becomes its own predecessor.
    prev_doc == doc,
    shift == 0,
    edit_f == 0,
  }

  val inv_edit: bool = op == "edit" implies and {
    in_a >= 0,
    in_a <= in_b,
    in_b <= length(prev_doc),
    in_b > in_a or length(in_ins) > 0,
    doc == sl(prev_doc, 0, in_a).concat(in_ins).concat(sl(prev_doc, in_b, length(prev_doc))),
    // Live boundaries at or before f survive unchanged.
    live == pre_live.keys().filter(k => k <= edit_f).mapBy(k => pre_live.get(k)),
    // Stale = later old live boundaries: unchanged for d = 0, else shifted by an
    // aligned d and kept only past g. Every candidate has an old live source.
    stale.keys().forall(i => pre_live.keys().exists(j => and {
      j > edit_f,
      i == j + shift,
      stale.get(i) == pre_live.get(j),
      shift == 0 or (shift % cfg_k == 0 and i > changed),
    })),
    pre_live.keys().forall(j =>
      (j > edit_f and (shift == 0 or (shift % cfg_k == 0 and j + shift > changed)))
        implies stale.keys().contains(j + shift)),
    // Restart at floor(f / K) * K if live, else zero.
    cursor == (if (live.keys().contains((edit_f / cfg_k) * cfg_k)) (edit_f / cfg_k) * cfg_k else 0),
    furthest == pre_furthest,
    approx == pre_approx,
    // Edits always drop the bookmark.
    mark == -1,
  }

  val inv_request: bool = op == "request" implies {
    val c = max_key_le(pre_live, in_from)
    val resumed = pre_mark >= 0 and pre_mark == in_from
    val start =
      if (resumed) in_from
      else if (pre_cursor > in_from or c > pre_cursor) c
      else pre_cursor
    and {
      in_from >= 0,
      in_from <= in_to,
      in_to <= length(doc),
      ret_from == in_from,
      length(ret_states) == in_to - in_from,
      furthest == imax(pre_furthest, in_from),
      (start < in_from) implies work >= 1,
      // A matching bookmark makes the request exact without any advance step.
      resumed implies and { work == 0, ret_exact },
      not(pending),
      mark == -1,
      ret_exact == not(approx),
      (if (ret_exact)
        and {
          ret_states == entry_states(doc, fold_to(doc, in_from), in_from, in_to),
          cursor == in_to,
        }
      else
        and {
          cursor < in_from,
          ret_states == entry_states(doc, cstate, in_from, in_to),
          // Speculative rows publish no checkpoint: every new live key is an
          // earlier candidate or lies at or before the exact cursor.
          live.keys().forall(k => pre_live.keys().contains(k) or pre_stale.keys().contains(k) or k <= cursor),
        }),
    }
  }

  // catch_up makes exactly the budgeted progress toward the historical target
  // (no early stop), keeps the bookmark and captures it when crossing the
  // requested row.
  val inv_catch: bool = op == "catch_up" implies {
    val target = imin(pre_furthest, length(doc))
    and {
      furthest == pre_furthest,
      approx == pre_approx,
      pending == (cursor < target),
      cursor >= pre_cursor,
      cursor <= imax(pre_cursor, target),
      (pre_cursor < target) implies (cursor >= pre_cursor + imin(cfg_b, target - pre_cursor)),
      (pre_mark >= 0) implies (mark == pre_mark),
      // Crossing or reaching the requested row never loses the bookmark.
      (pre_approx and cfg_b < cfg_k and pre_mark < 0 and pre_cursor <= requested and
        requested < target and cursor >= requested) implies (mark == requested),
      ret_states == List(),
      not(ret_exact),
    }
  }

  // Per-action observations and inputs are canonical on unrelated steps.
  val inv_clean: bool = and {
    (op != "request") implies and {
      in_from == 0,
      in_to == 0,
      ret_states == List(),
      not(ret_exact),
      ret_from == 0,
    },
    (op != "catch_up") implies not(pending),
    (op != "request" and op != "catch_up") implies (work == 0),
    (op != "catch_up") implies (mark == -1),
    (op != "edit") implies and { in_a == 0, in_b == 0, in_ins == List() },
    (op != "init") implies and { in_n == 0, in_code == 0 },
  }

  val safe: bool = and {
    inv_cfg,
    inv_shape,
    inv_live,
    inv_cursor,
    inv_bounds,
    inv_mark,
    inv_edit_shape,
    inv_stale,
    inv_init,
    inv_reset,
    inv_edit,
    inv_request,
    inv_catch,
    inv_clean,
  }

  // ----- coverage witnesses -----
  // Each `uncovered_*` invariant is expected to be VIOLATED by some bounded
  // run; a run that cannot violate it never exercised the behavior.

  // A request promoted later stale candidates into the live table.
  val witness_promote: bool =
    op == "request" and live.keys().exclude(pre_live.keys()).intersect(pre_stale.keys()).size() > 0
  // A stale candidate was rejected: the exact state differs at the same line.
  val witness_mismatch: bool =
    op == "request" and pre_stale.keys().exists(k => live.keys().contains(k) and live.get(k) != pre_stale.get(k))
  // A request restarted the cursor at a nonzero live boundary.
  val witness_restart: bool =
    op == "request" and max_key_le(pre_live, in_from) > 0 and
      (pre_cursor > in_from or max_key_le(pre_live, in_from) > pre_cursor)
  // catch_up advanced the cursor and finished.
  val witness_pending_done: bool = op == "catch_up" and pre_cursor < cursor and not(pending)
  val witness_unaligned_edit: bool = op == "edit" and shift % cfg_k != 0
  val witness_aligned_shift: bool = op == "edit" and shift != 0 and shift % cfg_k == 0 and stale.keys().size() > 0
  val witness_edit_while_approx: bool = op == "edit" and pre_approx
  // The bookmark was captured by a catch_up.
  val witness_mark_capture: bool = op == "catch_up" and pre_mark < 0 and mark >= 0
  // ... under a budget with 1 < B < K.
  val witness_mark_mid_budget: bool = op == "catch_up" and pre_mark < 0 and mark >= 0 and cfg_b > 1
  // ... and the cursor then moved on beyond the budget (a permitted jump).
  val witness_mark_jump: bool = op == "catch_up" and mark >= 0 and cursor - pre_cursor > cfg_b
  // A request resumed from the bookmark.
  val witness_mark_resume: bool = op == "request" and pre_mark >= 0 and pre_mark == in_from
  // A bookmark was dropped by a different request or by an edit.
  val witness_mark_dropped: bool = op == "request" and pre_mark >= 0 and pre_mark != in_from
  val witness_mark_edit: bool = op == "edit" and pre_mark >= 0
  // 1 < B < K with a nonzero catch_up progress.
  val witness_mid_budget: bool = op == "catch_up" and cfg_b > 1 and cfg_b < cfg_k and pre_cursor < cursor

  val uncovered_promote: bool = not(witness_promote)
  val uncovered_mismatch: bool = not(witness_mismatch)
  val uncovered_restart: bool = not(witness_restart)
  val uncovered_pending_done: bool = not(witness_pending_done)
  val uncovered_unaligned_edit: bool = not(witness_unaligned_edit)
  val uncovered_aligned_shift: bool = not(witness_aligned_shift)
  val uncovered_edit_while_approx: bool = not(witness_edit_while_approx)
  val uncovered_mark_capture: bool = not(witness_mark_capture)
  val uncovered_mark_mid_budget: bool = not(witness_mark_mid_budget)
  val uncovered_mark_jump: bool = not(witness_mark_jump)
  val uncovered_mark_resume: bool = not(witness_mark_resume)
  val uncovered_mark_dropped: bool = not(witness_mark_dropped)
  val uncovered_mark_edit: bool = not(witness_mark_edit)
  val uncovered_mid_budget: bool = not(witness_mid_budget)
}
