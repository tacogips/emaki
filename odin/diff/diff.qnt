// Bounded, implementation-independent model of package diff.
//
// The model does not run Myers. Expected results come from definitions that
// share no code or algorithm with the Odin package:
//   * source/target projections by filtering (kind 1 = Delete and 2 = Insert
//     are dropped from the target and source respectively),
//   * minimum cost n + m - 2 * LCS where LCS is the longest word that is a
//     subsequence of both inputs, found by enumerating all subsequences,
//   * hunk lengths with a branch before subtracting and fillers as the excess.
//
// Operation kinds: 0 Equal, 1 Delete, 2 Insert. Values are symbols 0 and 1.
// Actions (the replay driver runs the real package on exactly these inputs):
//   diff   - a, b, budget: expected success iff min(budget, n + m) >= min cost
//   apply  - a, ops: expected accepted iff the filtered source equals a
//   align  - hunk endpoints, including 2^63 and 2^64 - 1
// Scripts for `apply` are valid projections, mutated, truncated or extended
// sources, or arbitrary words, so rejections are exercised.
//
// Sampled coverage only. It is not a proof (see proofs/Diff.lean) and says
// nothing about parity with the Rust script tie breaking (the coordinator's
// differential harness covers that).
module diff {
  type Op = { kind: int, v: int }
  type In = {
    a: List[int], b: List[int], ops: List[Op], budget: int,
    a_from: int, a_to: int, b_from: int, b_to: int,
  }
  type Res = {
    ok: bool, out: List[int], cost: int,
    paired: int, removed: int, added: int, a_fill: int, b_fill: int,
  }

  pure val NO_IN: In = {
    a: [], b: [], ops: [], budget: 0, a_from: 0, a_to: 0, b_from: 0, b_to: 0,
  }
  pure val NO_RES: Res = {
    ok: false, out: [], cost: 0, paired: 0, removed: 0, added: 0, a_fill: 0, b_fill: 0,
  }

  pure val TWO63 = 9223372036854775808
  pure val MAX64 = 18446744073709551615

  var op: str
  var inp: In
  var res: Res

  // ----- generators -----

  pure val SYMS: Set[Op] = Set(
    { kind: 0, v: 0 }, { kind: 0, v: 1 },
    { kind: 1, v: 0 }, { kind: 1, v: 1 },
    { kind: 2, v: 0 }, { kind: 2, v: 1 },
  )
  pure def extW(s: Set[List[int]]): Set[List[int]] =
    s.union(s.map(w => w.append(0))).union(s.map(w => w.append(1)))
  pure val WORDS: Set[List[int]] = extW(extW(extW(Set([]))))
  pure def extS(s: Set[List[Op]]): Set[List[Op]] =
    s.union(s.map(w => SYMS.map(o => w.append(o))).flatten())
  pure val SCRIPTS: Set[List[Op]] = extS(extS(extS(Set([]))))
  pure val BUDGETS: Set[int] = Set(0, 1, 2, 3, 4, 5, 6, 7, TWO63, MAX64)
  pure val ENDS: Set[int] = Set(0, 1, 2, 3, 5, TWO63, MAX64)

  // ----- pure helpers -----

  pure def min2(x: int, y: int): int = if (x < y) x else y
  pure def max2(x: int, y: int): int = if (x > y) x else y

  pure def srcProj(ops: List[Op]): List[int] =
    ops.foldl([], (acc, o) => if (o.kind == 2) acc else acc.append(o.v))
  pure def tgtProj(ops: List[Op]): List[int] =
    ops.foldl([], (acc, o) => if (o.kind == 1) acc else acc.append(o.v))
  pure def costOf(ops: List[Op]): int =
    ops.foldl(0, (acc, o) => if (o.kind == 0) acc else acc + 1)
  pure def eqOf(ops: List[Op]): int =
    ops.foldl(0, (acc, o) => if (o.kind == 0) acc + 1 else acc)

  // All subsequences (as words) of a list.
  pure def subseqs(l: List[int]): Set[List[int]] =
    l.foldl(Set([]), (s, x) => s.union(s.map(w => w.append(x))))
  pure def lcsLen(a: List[int], b: List[int]): int = {
    val sb = subseqs(b)
    subseqs(a).filter(w => sb.contains(w)).fold(0, (m, w) => max2(m, length(w)))
  }
  pure def minCost(a: List[int], b: List[int]): int =
    length(a) + length(b) - 2 * lcsLen(a, b)
  pure def effBudget(i: In): int = min2(i.budget, length(i.a) + length(i.b))

  pure def span(f: int, t: int): int = if (t > f) t - f else 0

  pure def alignOf(af: int, ato: int, bf: int, bto: int): Res = {
    val da = span(af, ato)
    val db = span(bf, bto)
    val p = min2(da, db)
    {
      ...NO_RES,
      paired: p,
      removed: da - p,
      added: db - p,
      a_fill: if (db > da) db - da else 0,
      b_fill: if (da > db) da - db else 0,
    }
  }

  // ----- actions -----

  action post(o: str, i: In, r: Res): bool = all {
    op' = o,
    inp' = i,
    res' = r,
  }

  action init = post("init", NO_IN, NO_RES)

  action diffA(a: List[int], b: List[int], bud: int): bool = {
    val i = { ...NO_IN, a: a, b: b, budget: bud }
    val found = effBudget(i) >= minCost(a, b)
    post(
      "diff",
      i,
      { ...NO_RES, ok: found, out: if (found) b else [], cost: if (found) minCost(a, b) else 0 },
    )
  }

  action applyA(ops: List[Op], a: List[int]): bool = {
    val acc = srcProj(ops) == a
    post(
      "apply",
      { ...NO_IN, a: a, ops: ops },
      { ...NO_RES, ok: acc, out: if (acc) tgtProj(ops) else [], cost: if (acc) costOf(ops) else 0 },
    )
  }

  action alignA(af: int, ato: int, bf: int, bto: int): bool =
    post(
      "align",
      { ...NO_IN, a_from: af, a_to: ato, b_from: bf, b_to: bto },
      alignOf(af, ato, bf, bto),
    )

  action step = {
    nondet a = WORDS.oneOf()
    nondet b = WORDS.oneOf()
    nondet bud = BUDGETS.oneOf()
    nondet s = SCRIPTS.oneOf()
    nondet w = WORDS.oneOf()
    nondet mode = Set(0, 1, 2, 3, 4).oneOf()
    nondet af = ENDS.oneOf()
    nondet ato = ENDS.oneOf()
    nondet bf = ENDS.oneOf()
    nondet bto = ENDS.oneOf()
    // Source for apply: the valid projection (0), a random word (1), the
    // projection truncated (2) or extended (3) or with a changed last value (4).
    val sp = srcProj(s)
    val src =
      if (mode == 0) sp
      else if (mode == 1) w
      else if (mode == 2) sp.slice(0, max2(length(sp) - 1, 0))
      else if (mode == 3) sp.append(0)
      else if (length(sp) == 0) [1]
      else sp.replaceAt(length(sp) - 1, 1 - sp.nth(length(sp) - 1))
    any {
      diffA(a, b, bud),
      applyA(s, src),
      alignA(af, ato, bf, bto),
    }
  }

  // ----- invariants -----

  pure def transOk(o: str, i: In, r: Res): bool =
    if (o == "init") r == NO_RES and i == NO_IN
    else if (o == "diff") {
      val mc = minCost(i.a, i.b)
      val eff = effBudget(i)
      and {
        r.ok == (eff >= mc),
        r.ok implies and {
          r.cost == mc,
          r.out == i.b,
          // cost is n + m - 2 * (a common subsequence length)
          r.cost >= max2(length(i.a) - length(i.b), length(i.b) - length(i.a)),
          r.cost <= length(i.a) + length(i.b),
          (length(i.a) + length(i.b) - r.cost) % 2 == 0,
        },
        not(r.ok) implies and { r.cost == 0, r.out == [], eff < mc },
        r.paired == 0 and r.removed == 0 and r.added == 0,
      }
    }
    else if (o == "apply") {
      val sp = srcProj(i.ops)
      and {
        r.ok == (sp == i.a),
        r.ok implies and {
          r.out == tgtProj(i.ops),
          r.cost == costOf(i.ops),
          // balance: n + m = 2 * equals + cost
          length(i.a) + length(r.out) == 2 * eqOf(i.ops) + r.cost,
        },
        not(r.ok) implies and { sp != i.a, r.out == [], r.cost == 0 },
      }
    }
    else if (o == "align") {
      val da = span(i.a_from, i.a_to)
      val db = span(i.b_from, i.b_to)
      val h = max2(da, db)
      and {
        r.paired == min2(da, db),
        r.paired + r.removed == da,
        r.paired + r.added == db,
        da + r.a_fill == h,
        db + r.b_fill == h,
        r.a_fill == 0 or r.b_fill == 0,
        r.removed == 0 or r.added == 0,
        not(r.ok) and r.out == [] and r.cost == 0,
      }
    }
    else false

  val safe = transOk(op, inp, res)

  // ----- witnesses (deterministic runs) -----

  // Rust unit example shape: a b c d -> a x c y d is not expressible in two
  // symbols; use ab -> ba (cost 2) at budgets 1 and 2.
  run limit_miss_run = init.then(diffA([0, 1], [1, 0], 1)).expect(not(res.ok) and res.cost == 0)
  run limit_hit_run = init.then(diffA([0, 1], [1, 0], 2)).expect(res.ok and res.cost == 2 and res.out == [1, 0])
  run huge_budget_run = init.then(diffA([0, 0], [0], MAX64)).expect(res.ok and res.cost == 1)
  run identical_zero_budget_run = init.then(diffA([1, 0, 1], [1, 0, 1], 0)).expect(res.ok and res.cost == 0)
  run gap_run = init.then(diffA([], [0, 1, 0], 2)).expect(not(res.ok))

  run apply_ok_run = init.then(applyA([{ kind: 1, v: 0 }, { kind: 0, v: 1 }, { kind: 2, v: 0 }], [0, 1]))
    .expect(res.ok and res.out == [1, 0] and res.cost == 2)
  run reject_wrong_equal_run = init.then(applyA([{ kind: 0, v: 1 }], [0])).expect(not(res.ok))
  run reject_wrong_delete_run = init.then(applyA([{ kind: 1, v: 1 }], [0])).expect(not(res.ok))
  run reject_missing_input_run = init.then(applyA([{ kind: 0, v: 0 }], [])).expect(not(res.ok))
  run reject_trailing_input_run = init.then(applyA([], [0])).expect(not(res.ok))
  run reject_bad_final_op_run =
    init.then(applyA([{ kind: 0, v: 0 }, { kind: 2, v: 1 }, { kind: 0, v: 1 }], [0, 0])).expect(not(res.ok))
  run accept_empty_run = init.then(applyA([], [])).expect(res.ok and res.out == [])

  run align_example_run = init.then(alignA(2, 7, 2, 4))
    .expect(res.paired == 2 and res.removed == 3 and res.added == 0 and res.a_fill == 0 and res.b_fill == 3)
  run align_reversed_run = init.then(alignA(5, 2, 0, 3))
    .expect(res.paired == 0 and res.added == 3 and res.a_fill == 3)
  run align_max_run = init.then(alignA(0, MAX64, 0, 0))
    .expect(res.removed == MAX64 and res.b_fill == MAX64)
}
