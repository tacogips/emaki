// State model of the publication gate of odin/typeset (design.md, "Publication and cancellation").
// It restates the flight machine of model.odin with unbounded integers. A flight prepares a
// private scratch directory, launches one compiler child, collects pages and publishes only a
// validated page set after the child is reaped and the scratch tree is removed.
//
// Phases      0 idle  1 prepared  2 running  3 aborting  4 exited  5 reaped  6 validated
//             7 cleaned  8 published
// Verdicts    0 none  1 pages  2 worker_failed  3 temporary  4 invalid  5 cancelled
// Operations  prepare launch exit abort reap page validate cleanup publish retry
//
// Per operation the used inputs are
//   prepare launch validate cleanup  ok
//   exit                             ok, kind (kind 1 is a signal death, else a definitive exit)
//   abort                            kind (0 timeout, 1 wait failure, 2 cancellation)
//   page                             ok, kind (1 provider allocation failure), w, h, n (encoded bytes)
//   reap                             kind (0 confirmed by wait, 1 ownership lost, not counted)
//   publish retry                    nothing
// Unused inputs are recorded as true for ok and 0 otherwise. The replay rejects anything else.
//
// Page admission is the budget of limits.odin. A page needs 1 <= w, h <= 8192, n >= 1, fewer than 32
// pages, an area of at most 16000000 pixels and running sums within 16000000 pixels and 67108864
// encoded bytes. A refused page poisons the flight and zeroes the totals, so a partial page set
// can never be published.
module typeset {
  type F = {
    phase: int,
    verdict: int,
    owned: bool,
    scratch: bool,
    bad: bool,
    published: bool,
    launches: int,
    reaps: int,
    lost: int,
    attempts: int,
    pages: int,
    total: int,
    pixels: int,
    bytes: int
  }

  pure val MAX_PAGES: int = 32
  pure val MAX_DIM: int = 8192
  pure val MAX_PIXELS: int = 16000000
  pure val MAX_BYTES: int = 67108864

  pure val EMPTY: F = {
    phase: 0, verdict: 0, owned: false, scratch: false, bad: false, published: false,
    launches: 0, reaps: 0, lost: 0, attempts: 0, pages: 0, total: 0, pixels: 0, bytes: 0
  }

  var f: F
  var op: str
  var aok: bool
  var akind: int
  var aw: int
  var ah: int
  var an: int

  pure def admit(s: F, w: int, h: int, e: int): bool = and {
    w >= 1, w <= MAX_DIM, h >= 1, h <= MAX_DIM,
    e >= 1,
    s.pages < MAX_PAGES,
    w * h <= MAX_PIXELS,
    s.pixels + w * h <= MAX_PIXELS,
    s.bytes + e <= MAX_BYTES
  }

  pure def permitted(s: F, o: str, k: int): bool =
    if (o == "prepare") s.phase == 0
    else if (o == "launch") s.phase == 1
    else if (o == "exit") and { s.phase == 2, s.owned }
    else if (o == "abort") and { s.phase == 2, k >= 0, k <= 2 }
    else if (o == "reap") and { s.phase == 3, s.owned, k >= 0, k <= 1 }
    else if (o == "page") and { s.phase == 4, not(s.bad) }
    else if (o == "validate") s.phase == 4
    else if (o == "cleanup") and { or { s.phase == 5, s.phase == 6 }, not(s.owned), s.scratch }
    else if (o == "publish") and { s.phase == 7, s.verdict == 1, not(s.owned), not(s.scratch), s.pages >= 1 }
    else if (o == "retry") and { or { s.phase == 7, s.phase == 8 }, not(and { s.phase == 7, s.verdict == 1 }) }
    else false

  pure def next_of(s: F, o: str, ok: bool, k: int, w: int, h: int, e: int): F =
    if (o == "prepare")
      (if (ok) { ...s, phase: 1, scratch: true } else { ...s, phase: 7, verdict: 3 })
    else if (o == "launch")
      (if (ok) { ...s, phase: 2, owned: true, launches: s.launches + 1 } else { ...s, phase: 5, verdict: 3 })
    else if (o == "exit") {
      val b = { ...s, owned: false, reaps: s.reaps + 1 }
      if (ok) { ...b, phase: 4 }
      else { ...b, phase: 5, verdict: if (k == 1) 3 else 2 }
    }
    else if (o == "abort") { ...s, phase: 3, verdict: if (k == 2) 5 else 3 }
    else if (o == "reap")
      (if (k == 0) { ...s, phase: 5, owned: false, reaps: s.reaps + 1 }
      else { ...s, phase: 5, owned: false, lost: s.lost + 1 })
    else if (o == "page")
      (if (ok and admit(s, w, h, e))
        { ...s, pages: s.pages + 1, pixels: s.pixels + w * h, bytes: s.bytes + e }
      else
        { ...s, bad: true, verdict: if (k == 1) 3 else 4, pages: 0, pixels: 0, bytes: 0 })
    else if (o == "validate")
      (if (not(s.bad) and ok and s.pages >= 1 and e == s.pages) { ...s, phase: 6, verdict: 1, total: e }
      else { ...s, phase: 6, verdict: if (s.bad) s.verdict else 4, pages: 0, pixels: 0, bytes: 0 })
    else if (o == "cleanup")
      (if (ok) { ...s, phase: 7, scratch: false }
      else { ...s, phase: 7, verdict: 3, pages: 0, total: 0, pixels: 0, bytes: 0 })
    else if (o == "publish") { ...s, phase: 8, published: true }
    else if (o == "retry") {
      { ...EMPTY, launches: s.launches, reaps: s.reaps, lost: s.lost, attempts: s.attempts + 1 }
    }
    else s

  action init: bool = all {
    f' = EMPTY, op' = "init", aok' = true, akind' = 0, aw' = 0, ah' = 0, an' = 0
  }

  action take(name: str, ok: bool, kind: int, w: int, h: int, e: int): bool = all {
    permitted(f, name, kind),
    f' = next_of(f, name, ok, kind, w, h, e),
    op' = name, aok' = ok, akind' = kind, aw' = w, ah' = h, an' = e
  }

  action okOp(name: str): bool = {
    nondet ok = Set(true, false).oneOf()
    take(name, ok, 0, 0, 0, 0)
  }

  action exitOp: bool = {
    nondet ok = Set(true, false).oneOf()
    nondet k = Set(0, 1).oneOf()
    take("exit", ok, k, 0, 0, 0)
  }

  action abortOp: bool = {
    nondet k = Set(0, 1, 2).oneOf()
    take("abort", true, k, 0, 0, 0)
  }

  action reapOp: bool = {
    nondet k = Set(0, 1).oneOf()
    take("reap", true, k, 0, 0, 0)
  }

  action pageOp: bool = {
    nondet ok = Set(true, false).oneOf()
    nondet k = Set(0, 1).oneOf()
    nondet w = Set(0, 1, 4000, 8192, 8193).oneOf()
    nondet h = Set(0, 1, 4000, 8192).oneOf()
    nondet e = Set(0, 1, 40000000, 67108864).oneOf()
    take("page", ok, k, w, h, e)
  }

  action validateOp: bool = {
    nondet ok = Set(true, false).oneOf()
    nondet e = Set(0, f.pages, f.pages + 1, 33).oneOf()
    take("validate", ok, 0, 0, 0, e)
  }

  action plainOp(name: str): bool = take(name, true, 0, 0, 0, 0)

  action step: bool = any {
    okOp("prepare"), okOp("launch"), exitOp, abortOp, reapOp, pageOp, validateOp,
    okOp("cleanup"), plainOp("publish"), plainOp("retry")
  }

  // ---- invariants ---------------------------------------------------------------------------------

  val ownership: bool = and {
    f.owned == or { f.phase == 2, f.phase == 3 },
    f.launches - f.reaps - f.lost == (if (f.owned) 1 else 0),
    f.reaps + f.lost <= f.launches,
    f.lost >= 0
  }

  val budgets: bool = and {
    f.pages >= 0, f.pages <= MAX_PAGES,
    f.pixels >= 0, f.pixels <= MAX_PIXELS,
    f.bytes >= 0, f.bytes <= MAX_BYTES,
    or { f.pages > 0, and { f.pixels == 0, f.bytes == 0 } }
  }

  val publication: bool = and {
    f.published == (f.phase == 8),
    not(f.published) or and { f.verdict == 1, f.pages >= 1, not(f.bad), not(f.owned), not(f.scratch) },
    f.verdict != 1 or and { f.pages >= 1, f.total == f.pages, not(f.bad) },
    not(and { f.phase == 7, f.verdict == 1 }) or not(f.scratch)
  }

  val failure: bool = and {
    not(f.bad) or or { f.verdict == 3, f.verdict == 4 },
    or { f.phase <= 4, f.verdict != 0 },
    or { f.phase != 3, or { f.verdict == 3, f.verdict == 5 } }
  }

  val safe: bool = and { ownership, budgets, publication, failure, f.attempts >= 0 }

  // ---- reachability witnesses (each is expected to be violated) -----------------------------------

  val no_published: bool = not(f.published)
  val no_worker_failed: bool = f.verdict != 2
  val no_cancelled: bool = f.verdict != 5
  val no_invalid: bool = f.verdict != 4
  val no_retry: bool = f.attempts == 0
  val no_lost: bool = f.lost == 0
  val no_second_page: bool = f.pages < 2

  // ---- directed runs ------------------------------------------------------------------------------

  run publishTest = init
    .then(take("prepare", true, 0, 0, 0, 0))
    .then(take("launch", true, 0, 0, 0, 0))
    .then(take("exit", true, 0, 0, 0, 0))
    .then(take("page", true, 0, 4000, 4000, 100))
    .then(take("validate", true, 0, 0, 0, 1))
    .then(take("cleanup", true, 0, 0, 0, 0))
    .then(take("publish", true, 0, 0, 0, 0))
    .expect(and { f.published, f.verdict == 1, f.pages == 1, f.pixels == 16000000, f.bytes == 100, safe })

  run prepareFailureTest = init
    .then(take("prepare", false, 0, 0, 0, 0))
    .expect(and { f.phase == 7, f.verdict == 3, f.launches == 0, not(f.scratch), not(permitted(f, "publish", 0)), safe })
    .then(take("retry", true, 0, 0, 0, 0))
    .expect(and { f.phase == 0, f.attempts == 1, safe })

  run launchFailureTest = init
    .then(take("prepare", true, 0, 0, 0, 0))
    .then(take("launch", false, 0, 0, 0, 0))
    .expect(and { f.phase == 5, f.verdict == 3, f.launches == 0, f.scratch, safe })
    .then(take("cleanup", true, 0, 0, 0, 0))
    .expect(and { f.phase == 7, not(f.scratch), not(permitted(f, "publish", 0)), safe })

  run workerFailureTest = init
    .then(take("prepare", true, 0, 0, 0, 0))
    .then(take("launch", true, 0, 0, 0, 0))
    .then(take("exit", false, 0, 0, 0, 0))
    .expect(and { f.phase == 5, f.verdict == 2, f.reaps == 1, not(f.owned), safe })
    .then(take("cleanup", true, 0, 0, 0, 0))
    .then(take("retry", true, 0, 0, 0, 0))
    .expect(and { f.launches == 1, f.reaps == 1, f.attempts == 1, f.verdict == 0, safe })

  run signalDeathTest = init
    .then(take("prepare", true, 0, 0, 0, 0))
    .then(take("launch", true, 0, 0, 0, 0))
    .then(take("exit", false, 1, 0, 0, 0))
    .expect(and { f.verdict == 3, f.reaps == 1, safe })

  run timeoutAbortTest = init
    .then(take("prepare", true, 0, 0, 0, 0))
    .then(take("launch", true, 0, 0, 0, 0))
    .then(take("abort", true, 0, 0, 0, 0))
    .expect(and { f.phase == 3, f.owned, f.verdict == 3, not(permitted(f, "cleanup", 0)), safe })
    .then(take("reap", true, 0, 0, 0, 0))
    .expect(and { f.phase == 5, not(f.owned), f.reaps == 1, safe })
    .then(take("cleanup", true, 0, 0, 0, 0))
    .expect(and { f.phase == 7, f.verdict == 3, not(permitted(f, "publish", 0)), safe })

  run unresolvedAbortTest = init
    .then(take("prepare", true, 0, 0, 0, 0))
    .then(take("launch", true, 0, 0, 0, 0))
    .then(take("abort", true, 1, 0, 0, 0))
    .then(take("reap", true, 1, 0, 0, 0))
    .expect(and { f.phase == 5, not(f.owned), f.reaps == 0, f.lost == 1, safe })
    .then(take("cleanup", true, 0, 0, 0, 0))
    .then(take("retry", true, 0, 0, 0, 0))
    .expect(and { f.launches == 1, f.reaps == 0, f.lost == 1, f.attempts == 1, safe })

  run cancelTest = init
    .then(take("prepare", true, 0, 0, 0, 0))
    .then(take("launch", true, 0, 0, 0, 0))
    .then(take("abort", true, 2, 0, 0, 0))
    .then(take("reap", true, 0, 0, 0, 0))
    .then(take("cleanup", true, 0, 0, 0, 0))
    .expect(and { f.verdict == 5, not(f.published), safe })

  run invalidPageTest = init
    .then(take("prepare", true, 0, 0, 0, 0))
    .then(take("launch", true, 0, 0, 0, 0))
    .then(take("exit", true, 0, 0, 0, 0))
    .then(take("page", true, 0, 100, 100, 50))
    .then(take("page", true, 0, 0, 100, 50))
    .expect(and { f.bad, f.verdict == 4, f.pages == 0, f.bytes == 0, not(permitted(f, "page", 0)), safe })
    .then(take("validate", true, 0, 0, 0, 2))
    .expect(and { f.verdict == 4, f.pages == 0, safe })
    .then(take("cleanup", true, 0, 0, 0, 0))
    .expect(and { not(permitted(f, "publish", 0)), safe })

  run allocationFailureTest = init
    .then(take("prepare", true, 0, 0, 0, 0))
    .then(take("launch", true, 0, 0, 0, 0))
    .then(take("exit", true, 0, 0, 0, 0))
    .then(take("page", false, 1, 10, 10, 10))
    .expect(and { f.bad, f.verdict == 3, safe })
    .then(take("validate", true, 0, 0, 0, 0))
    .expect(and { f.verdict == 3, safe })

  run noPagesTest = init
    .then(take("prepare", true, 0, 0, 0, 0))
    .then(take("launch", true, 0, 0, 0, 0))
    .then(take("exit", true, 0, 0, 0, 0))
    .then(take("validate", true, 0, 0, 0, 0))
    .expect(and { f.verdict == 4, f.pages == 0, safe })
    .then(take("cleanup", true, 0, 0, 0, 0))
    .expect(and { not(permitted(f, "publish", 0)), safe })

  run validationRefusalTest = init
    .then(take("prepare", true, 0, 0, 0, 0))
    .then(take("launch", true, 0, 0, 0, 0))
    .then(take("exit", true, 0, 0, 0, 0))
    .then(take("page", true, 0, 10, 10, 10))
    .then(take("validate", false, 0, 0, 0, 1))
    .expect(and { f.verdict == 4, f.pages == 0, f.pixels == 0, f.bytes == 0, safe })

  run cleanupFailureTest = init
    .then(take("prepare", true, 0, 0, 0, 0))
    .then(take("launch", true, 0, 0, 0, 0))
    .then(take("exit", true, 0, 0, 0, 0))
    .then(take("page", true, 0, 10, 10, 10))
    .then(take("validate", true, 0, 0, 0, 1))
    .expect(and { f.verdict == 1, f.pages == 1, safe })
    .then(take("cleanup", false, 0, 0, 0, 0))
    .expect(and { f.phase == 7, f.verdict == 3, f.pages == 0, f.scratch, not(permitted(f, "publish", 0)), safe })
    .then(take("retry", true, 0, 0, 0, 0))
    .expect(and { f.attempts == 1, f.phase == 0, safe })

  run pageCountCapTest = init
    .then(take("prepare", true, 0, 0, 0, 0))
    .then(take("launch", true, 0, 0, 0, 0))
    .then(take("exit", true, 0, 0, 0, 0))
    .then(32.reps(_ => take("page", true, 0, 1, 1, 1)))
    .expect(and { f.pages == 32, f.pixels == 32, f.bytes == 32, not(no_second_page), not(f.bad), safe })
    .then(take("page", true, 0, 1, 1, 1))
    .expect(and { f.bad, f.pages == 0, f.verdict == 4, safe })

  run aggregatePixelsTest = init
    .then(take("prepare", true, 0, 0, 0, 0))
    .then(take("launch", true, 0, 0, 0, 0))
    .then(take("exit", true, 0, 0, 0, 0))
    .then(take("page", true, 0, 4000, 4000, 1))
    .then(take("page", true, 0, 1, 1, 1))
    .expect(safe)
    .expect(and { f.bad, f.pixels == 0, f.verdict == 4, safe })

  run aggregateBytesTest = init
    .then(take("prepare", true, 0, 0, 0, 0))
    .then(take("launch", true, 0, 0, 0, 0))
    .then(take("exit", true, 0, 0, 0, 0))
    .then(take("page", true, 0, 1, 1, 67108864))
    .expect(and { f.pages == 1, f.bytes == 67108864, not(f.bad), safe })
    .then(take("page", true, 0, 1, 1, 1))
    .expect(and { f.bad, f.bytes == 0, safe })

  run retryAfterPublishTest = init
    .then(take("prepare", true, 0, 0, 0, 0))
    .then(take("launch", true, 0, 0, 0, 0))
    .then(take("exit", true, 0, 0, 0, 0))
    .then(take("page", true, 0, 10, 10, 10))
    .then(take("validate", true, 0, 0, 0, 1))
    .then(take("cleanup", true, 0, 0, 0, 0))
    .expect(and { not(permitted(f, "retry", 0)), permitted(f, "publish", 0), safe })
    .then(take("publish", true, 0, 0, 0, 0))
    .then(take("retry", true, 0, 0, 0, 0))
    .expect(and { not(f.published), f.launches == 1, f.reaps == 1, f.attempts == 1, f.phase == 0, safe })

  run missingLastPageTest = init
    .then(take("prepare", true, 0, 0, 0, 0))
    .then(take("launch", true, 0, 0, 0, 0))
    .then(take("exit", true, 0, 0, 0, 0))
    .then(take("page", true, 0, 10, 10, 10))
    .then(take("page", true, 0, 10, 10, 10))
    .then(take("validate", true, 0, 0, 0, 3))
    .expect(and { f.verdict == 4, f.pages == 0, f.total == 0, safe })
    .then(take("cleanup", true, 0, 0, 0, 0))
    .expect(and { not(permitted(f, "publish", 0)), safe })
}
