// One cacheable unwrapped segment "a😀b". Only op and failAlloc drive replay.
// Counters are deltas for this action. Faults target boundary allocation only.
module mapping {
  var op: str
  var failAlloc: bool
  var cached: bool
  var planBytes: List[int]
  var error: str
  var hit: bool
  var calls: int
  var lines: int
  var released: int

  action init = all {
    op' = "init", failAlloc' = false, cached' = false, planBytes' = [],
    error' = "None", hit' = false, calls' = 0, lines' = 0, released' = 0
  }

  action invalidate = all {
    op' = "invalidate", failAlloc' = false, cached' = false, planBytes' = planBytes,
    error' = "None", hit' = false, calls' = 0, lines' = 0, released' = 0
  }

  action build(fault: bool): bool = {
    val failed = fault and not(cached)
    all {
      op' = "build", failAlloc' = fault, cached' = not(failed),
      planBytes' = if (failed) planBytes else [0, 1, 5, 6],
      error' = if (failed) "Out_Of_Memory" else "None",
      hit' = cached, calls' = if (cached) 0 else 1, lines' = 0,
      released' = if (cached or failed) 0 else 1
    }
  }

  action step = any { invalidate, build(true), build(false) }

  val safe = and {
    lines == 0, planBytes == [] or planBytes == [0, 1, 5, 6],
    if (op == "build") and {
      calls + (if (hit) 1 else 0) == 1,
      if (error == "Out_Of_Memory")
        failAlloc and not(hit) and not(cached) and released == 0
      else error == "None" and cached and planBytes != [] and released == calls
        and (hit or not(failAlloc))
    } else and {
      op == "invalidate" or (op == "init" and planBytes == []),
      not(failAlloc), not(hit), not(cached), error == "None", calls == 0, released == 0
    }
  }

  run retryTest = init.then(build(true))
    .then(all { assert(safe and planBytes == []), build(false) })
    .then(all { assert(safe and calls == 1), build(true) })
    .then(all { assert(safe and hit), invalidate })
    .then(build(true))
    .then(all { assert(safe and planBytes != [] and not(cached)), build(false) })
    .then(all { assert(safe and cached and calls == 1), invalidate })
}
