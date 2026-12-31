// Bounded, implementation-independent model of the document History.
//
// Entries are catalog keys 0..5. The literal UTF-8 charges below are written
// here by hand (128 + len(removed) + len(inserted) of the replay catalog); the Odin
// replay builds normal entries from its own catalog and computes costs itself,
// so a wrong charge on either side shows up as a state mismatch.
//
//   key  before -> after      bytes  charge
//   0    "a" -> "b"           1+1    130
//   1    "a" -> "ab"          0+1    129
//   2    "ab" -> "abc"        0+1    129
//   3    "漢" -> "😀"          3+4    135
//   4    "" -> 138 ASCII      0+138  266
//   5    "b" -> "c"           1+1    130   (second distinct equal-cost entry)
//
// Budgets are {0, 130, 260, 265}. Any three entries cost at least 387 > 265, so
// no state retains more than two entries in total. A push can transiently hold
// three, and a fold of three trim steps removes every excess entry.
//
// The post-state records the action (op, budget, key) with canonical unused
// fields, the optional returned entry (has_ret, ret), and witness copies of the
// pre-state (pre_done, pre_undone, pre_reduced). The witnesses make the
// transition properties checkable on a single state.
module history {
  type Trim = { d: List[int], u: List[int], r: bool }

  pure val CHARGE: List[int] = [130, 129, 129, 135, 266, 130]
  pure val BUDGETS: Set[int] = Set(0, 130, 260, 265)
  pure val KEYS: Set[int] = 0.to(5)

  var op: str
  var budget: int
  var key: int
  var done: List[int] // oldest first, back = next undo
  var undone: List[int] // oldest first, back = next redo
  var reduced: bool
  var has_ret: bool
  var ret: int
  var total: int
  var pre_done: List[int]
  var pre_undone: List[int]
  var pre_reduced: bool

  pure def total_of(xs: List[int]): int = xs.foldl(0, (acc, k) => acc + CHARGE.nth(k))
  pure def last_of(xs: List[int]): int = xs.nth(length(xs) - 1)
  pure def init_of(xs: List[int]): List[int] = xs.slice(0, length(xs) - 1)

  // Evict the oldest done entry, else the oldest undone entry, while over budget.
  pure def trim_step(s: Trim, b: int): Trim =
    if (total_of(s.d) + total_of(s.u) <= b) s
    else if (length(s.d) > 0) { d: s.d.tail(), u: s.u, r: true }
    else if (length(s.u) > 0) { d: s.d, u: s.u.tail(), r: true }
    else s

  pure def trim_all(s: Trim, b: int): Trim = s.trim_step(b).trim_step(b).trim_step(b)

  // ----- actions -----

  action init_a(b: int): bool = all {
    BUDGETS.contains(b),
    op' = "init",
    budget' = b,
    key' = 0,
    done' = List(),
    undone' = List(),
    reduced' = false,
    has_ret' = false,
    ret' = 0,
    total' = 0,
    pre_done' = List(),
    pre_undone' = List(),
    pre_reduced' = false,
  }

  action init = {
    nondet b = BUDGETS.oneOf()
    init_a(b)
  }

  // Push clears redo (without setting reduced), appends, then trims done first.
  action push_a(k: int): bool = {
    val t = trim_all({ d: done.append(k), u: List(), r: reduced }, budget)
    all {
      op' = "push",
      budget' = budget,
      key' = k,
      done' = t.d,
      undone' = t.u,
      reduced' = t.r,
      has_ret' = false,
      ret' = 0,
      total' = total_of(t.d) + total_of(t.u),
      pre_done' = done,
      pre_undone' = undone,
      pre_reduced' = reduced,
    }
  }

  action undo_a: bool = all {
    op' = "undo",
    budget' = budget,
    key' = 0,
    reduced' = reduced,
    total' = total,
    pre_done' = done,
    pre_undone' = undone,
    pre_reduced' = reduced,
    if (length(done) > 0) all {
      done' = init_of(done),
      undone' = undone.append(last_of(done)),
      has_ret' = true,
      ret' = last_of(done),
    } else all {
      done' = done,
      undone' = undone,
      has_ret' = false,
      ret' = 0,
    },
  }

  action redo_a: bool = all {
    op' = "redo",
    budget' = budget,
    key' = 0,
    reduced' = reduced,
    total' = total,
    pre_done' = done,
    pre_undone' = undone,
    pre_reduced' = reduced,
    if (length(undone) > 0) all {
      undone' = init_of(undone),
      done' = done.append(last_of(undone)),
      has_ret' = true,
      ret' = last_of(undone),
    } else all {
      done' = done,
      undone' = undone,
      has_ret' = false,
      ret' = 0,
    },
  }

  // Public pushes already restore the bound, so a standalone trim is a no-op
  // from every reachable state. Over-budget stacks are covered by unit tests.
  action trim_a: bool = {
    val t = trim_all({ d: done, u: undone, r: reduced }, budget)
    all {
      op' = "trim",
      budget' = budget,
      key' = 0,
      done' = t.d,
      undone' = t.u,
      reduced' = t.r,
      has_ret' = false,
      ret' = 0,
      total' = total_of(t.d) + total_of(t.u),
      pre_done' = done,
      pre_undone' = undone,
      pre_reduced' = reduced,
    }
  }

  action reset_a: bool = all {
    op' = "reset",
    budget' = budget,
    key' = 0,
    done' = List(),
    undone' = List(),
    reduced' = false,
    has_ret' = false,
    ret' = 0,
    total' = 0,
    pre_done' = done,
    pre_undone' = undone,
    pre_reduced' = reduced,
  }

  action push_any = {
    nondet k = KEYS.oneOf()
    push_a(k)
  }

  action step = any {
    push_any,
    undo_a,
    redo_a,
    trim_a,
    reset_a,
  }

  // ----- independent invariants -----

  val in_catalog: bool =
    done.foldl(true, (acc, k) => acc and KEYS.contains(k)) and
    undone.foldl(true, (acc, k) => acc and KEYS.contains(k)) and
    pre_done.foldl(true, (acc, k) => acc and KEYS.contains(k)) and
    pre_undone.foldl(true, (acc, k) => acc and KEYS.contains(k))

  val inv_budget: bool = BUDGETS.contains(budget)

  // Exact sum over both stacks, within the budget, at most two entries retained.
  val inv_total: bool =
    total == total_of(done) + total_of(undone) and
    total <= budget and
    length(done) + length(undone) <= 2

  val inv_init: bool =
    op == "init" implies
      (length(done) == 0 and length(undone) == 0 and not(reduced) and total == 0 and not(has_ret))

  // The retained done stack is the longest newest-first prefix of
  // pre_done ++ [key] that fits; redo is empty; reduced only grows by eviction.
  val inv_push: bool =
    op == "push" implies {
      val full = pre_done.append(key)
      val n = length(done)
      and {
        length(undone) == 0,
        not(has_ret),
        n <= length(full),
        done == full.slice(length(full) - n, length(full)),
        total_of(done) <= budget,
        if (n == length(full)) true else total_of(full.slice(length(full) - n - 1, length(full))) > budget,
        reduced == (pre_reduced or n < length(full)),
      }
    }

  val inv_undo: bool =
    op == "undo" implies {
      val m = length(pre_done)
      if (m > 0)
        (and {
          has_ret,
          ret == pre_done.nth(m - 1),
          done == pre_done.slice(0, m - 1),
          undone == pre_undone.append(ret),
          reduced == pre_reduced,
          total == total_of(pre_done) + total_of(pre_undone),
        })
      else
        (and {
          not(has_ret),
          done == pre_done,
          undone == pre_undone,
          reduced == pre_reduced,
        })
    }

  val inv_redo: bool =
    op == "redo" implies {
      val m = length(pre_undone)
      if (m > 0)
        (and {
          has_ret,
          ret == pre_undone.nth(m - 1),
          undone == pre_undone.slice(0, m - 1),
          done == pre_done.append(ret),
          reduced == pre_reduced,
          total == total_of(pre_done) + total_of(pre_undone),
        })
      else
        (and {
          not(has_ret),
          done == pre_done,
          undone == pre_undone,
          reduced == pre_reduced,
        })
    }

  val inv_trim: bool =
    op == "trim" implies
      (done == pre_done and undone == pre_undone and reduced == pre_reduced and not(has_ret))

  val inv_reset: bool =
    op == "reset" implies
      (length(done) == 0 and length(undone) == 0 and not(reduced) and total == 0 and not(has_ret))

  // reduced persists across everything except reset (and init).
  val inv_sticky: bool =
    (op == "push" or op == "undo" or op == "redo" or op == "trim") implies (pre_reduced implies reduced)

  val inv_ret_canonical: bool = not(has_ret) implies ret == 0

  val safe: bool = and {
    in_catalog,
    inv_budget,
    inv_total,
    inv_init,
    inv_push,
    inv_undo,
    inv_redo,
    inv_trim,
    inv_reset,
    inv_sticky,
    inv_ret_canonical,
  }
}
