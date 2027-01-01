// The session memory of stopped sources (odin/typeset/guard.odin, docs/migration/emaki-typst-guard.md).
// A key names one source with one compiler. An entry holds the milliseconds that the stopped run was
// allowed, or FOREVER when a limit stopped it that does not depend on time. A source with an entry
// runs again only with more than twice the time, or when the user asks. A cancelled, finished or
// otherwise failed run leaves no entry. The table is a FIFO of CAP keys.
module guard {
  pure val KEYS: Set[int] = Set(1, 2, 3)
  pure val CAP: int = 2
  pure val MOST: int = 10000
  pure val FOREVER: int = 4294967295

  type Entry = { key: int, allowed: int }

  var entries: List[Entry]
  var running: int          // key of the run, 0 none
  var allowed: int          // milliseconds of that run
  var stops: int -> int     // stopped runs per key since its entry was last cleared or evicted
  var op: str
  var akey: int
  var aallowed: int
  var aasked: bool
  var admitted: bool        // the answer of the last request

  pure def find(es: List[Entry], k: int): int =
    es.foldl(0, (r, e) => if (e.key == k) e.allowed else r)

  pure def without(es: List[Entry], k: int): List[Entry] = es.select(e => e.key != k)

  pure def admits(es: List[Entry], k: int, ms: int, asked: bool): bool =
    or { asked, find(es, k) == 0, find(es, k) * 2 < ms }

  pure def remember(es: List[Entry], k: int, ms: int): List[Entry] = {
    val rest = without(es, k)
    (if (rest.length() >= CAP) rest.tail() else rest).append({ key: k, allowed: ms })
  }

  action init: bool = all {
    entries' = [], running' = 0, allowed' = 0, stops' = KEYS.mapBy(_ => 0),
    op' = "init", akey' = 0, aallowed' = 0, aasked' = false, admitted' = false
  }

  action request(k: int, ms: int, asked: bool): bool = all {
    running == 0,
    val ok = admits(entries, k, ms, asked)
    all {
      // The user's request clears the entry before the run.
      entries' = if (asked) without(entries, k) else entries,
      running' = if (ok) k else 0,
      allowed' = if (ok) ms else 0,
      stops' = stops,
      admitted' = ok
    },
    op' = "request", akey' = k, aallowed' = ms, aasked' = asked
  }

  // how: "stopped" by time, "limit" by memory or output, "done", "cancelled" or "failed"
  action finish(how: str): bool = all {
    running != 0,
    entries' =
      if (how == "stopped") remember(entries, running, allowed)
      else if (how == "limit") remember(entries, running, FOREVER)
      else if (how == "done") without(entries, running)
      else entries,
    running' = 0, allowed' = 0, admitted' = admitted,
    stops' = if (how == "stopped" or how == "limit")
        stops.set(running, (if (find(entries, running) == 0) 0 else stops.get(running)) + 1)
      else stops,
    op' = how, akey' = running, aallowed' = allowed, aasked' = false
  }

  action step: bool = any {
    {
      nondet k = KEYS.oneOf()
      nondet ms = Set(1, 100, 200, 201, 9990, 10000).oneOf()
      nondet asked = Set(true, false).oneOf()
      request(k, ms, asked)
    },
    {
      nondet how = Set("stopped", "limit", "done", "cancelled", "failed").oneOf()
      finish(how)
    }
  }

  val bounded: bool = entries.length() <= CAP
  val unique: bool = KEYS.forall(k => entries.select(e => e.key == k).length() <= 1)
  val sane: bool = entries.select(e => e.allowed < 1).length() == 0
  // No run without permission: what was refused did not start.
  val refusal: bool = op != "request" or (admitted == (running != 0))
  // A remembered source starts only when asked for or with more than twice the time.
  val obeyed: bool = running == 0 or op != "request" or find(entries, running) == 0 or find(entries, running) * 2 < allowed
  // A cancelled run never makes an entry for a source that had none.
  val limit_is_final: bool = op != "limit" or not(admits(entries, akey, MOST, false))
  // 1, 100, 201, 9990: more than doubling allows four stopped runs with these times.
  val few_stops: bool = KEYS.forall(k => stops.get(k) <= 4 or find(entries, k) == 0)
  val safe: bool = and { bounded, unique, sane, refusal, obeyed, limit_is_final, few_stops }

  val no_refusal: bool = op != "request" or admitted
  val no_eviction: bool = entries.length() < CAP
  val no_longer_run: bool = running == 0 or find(entries, running) == 0
  val no_final: bool = find(entries, 1) != FOREVER

  run repeatIsRefusedTest = init
    .then(request(1, 9990, false)).then(finish("stopped"))
    .then(request(1, 10000, false)).expect(and { not(no_refusal), not(admitted), running == 0, safe })
    .then(request(2, 10000, false)).expect(and { admitted, safe })
  run moreTimeRunsAgainTest = init
    .then(request(1, 100, false)).then(finish("stopped"))
    .then(request(1, 200, false)).expect(and { not(admitted), safe })
    .then(request(1, 201, false)).expect(and { not(no_longer_run), admitted, safe })
  run limitIsFinalUntilAskedTest = init
    .then(request(1, 1, false)).then(finish("limit")).expect(and { not(no_final), safe })
    .then(request(1, 10000, false)).expect(and { not(admitted), safe })
    .then(request(1, 1, true)).expect(and { admitted, find(entries, 1) == 0, safe })
  run cancelIsRepeatableTest = init
    .then(request(1, 10000, false)).then(finish("cancelled"))
    .then(request(1, 10000, false)).expect(and { admitted, entries.length() == 0, safe })
  run oldestIsForgottenTest = init
    .then(request(1, 10000, false)).then(finish("stopped"))
    .then(request(2, 10000, false)).then(finish("stopped"))
    .then(request(3, 10000, false)).then(finish("stopped"))
    .expect(and { not(no_eviction), find(entries, 1) == 0, find(entries, 2) == 10000, find(entries, 3) == 10000, safe })
}
