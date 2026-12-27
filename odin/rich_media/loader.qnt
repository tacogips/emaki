// Bounded model of odin/rich_media: two sources, three entries and one worker.
//
// The third entry exists so that a source can be asked for again while its dropped request
// is still loading. The ready limit is one, which the replay reaches through open_manual
// with max_ready = MAX_PICTURE. Every post-state records the operation with its inputs, the
// whole state and the operation's outputs, so the Odin replay feeds only the inputs to the
// public loader and compares every observable.
//
// Entry kinds: "free", "queued", "loading", "ready", "failed". Ids order the queue. A tag
// identifies the produced bitmap, so a result can never be handed to another request.
//
// Scope: a single-writer view of the mutex-guarded state. The wait, the wake and the join
// of the real thread are Odin tests.
module loader {
  type Entry = { kind: str, src: int, cancelled: bool, id: int, reason: str, tag: int }
  pure val NONE: Entry = { kind: "free", src: 0, cancelled: false, id: 0, reason: "", tag: 0 }
  pure val SOURCES: Set[int] = Set(0, 1)
  pure val REASONS: Set[str] = Set("Not_Found", "Too_Large", "Not_An_Image")
  pure val MAXID: int = 6
  pure val LIMIT: int = 1

  var op: str
  var in_src: int
  var in_reason: str
  var entries: List[Entry]
  var next_id: int
  var stopping: bool
  var joined: bool
  var created: int
  var taken: int
  var freed: int
  var dropped: Set[int]
  var handed: Set[int]
  var step_out: str
  var out_state: str
  var out_reason: str
  var out_tag: int

  val slots: Set[int] = Set(0, 1, 2)

  pure def live(es: List[Entry], s: int): Set[int] =
    Set(0, 1, 2).filter(i => es[i].kind != "free" and es[i].src == s and not(es[i].cancelled))

  pure def free_slots(es: List[Entry]): Set[int] = Set(0, 1, 2).filter(i => es[i].kind == "free")

  pure def count(es: List[Entry], k: str): int = Set(0, 1, 2).filter(i => es[i].kind == k).size()

  pure def lowest(xs: Set[int]): int = xs.fold(99, (acc, i) => if (i < acc) i else acc)

  // The oldest queued request, as a slot. 99 when there is none.
  pure def oldest(es: List[Entry]): int =
    Set(0, 1, 2).filter(i => es[i].kind == "queued")
      .fold(99, (acc, i) => if (acc == 99) i else if (es[i].id < es[acc].id) i else acc)

  action unchanged_out = all { step_out' = "", out_state' = "", out_reason' = "", out_tag' = 0 }

  action init = all {
    op' = "init", in_src' = 0, in_reason' = "",
    entries' = [NONE, NONE, NONE], next_id' = 0, stopping' = false, joined' = false,
    created' = 0, taken' = 0, freed' = 0, dropped' = Set(), handed' = Set(),
    unchanged_out,
  }

  // poll of a source that has no finished result: queue it unless it exists already.
  action ask(s: int): bool = {
    val found = live(entries, s)
    val add = found.size() == 0 and not(stopping) and free_slots(entries).size() > 0 and next_id < MAXID
    val at = lowest(free_slots(entries))
    all {
      not(joined),
      found.forall(i => entries[i].kind != "ready" and entries[i].kind != "failed"),
      // Past the id bound a new request is left out of the run instead of being refused.
      found.size() > 0 or stopping or free_slots(entries).size() == 0 or next_id < MAXID,
      entries' = if (add) entries.replaceAt(at, { kind: "queued", src: s, cancelled: false, id: next_id + 1, reason: "", tag: 0 }) else entries,
      next_id' = if (add) next_id + 1 else next_id,
      op' = "ask", in_src' = s, in_reason' = "",
      stopping' = stopping, joined' = joined, created' = created, taken' = taken, freed' = freed,
      dropped' = dropped, handed' = handed,
      step_out' = "", out_state' = "loading", out_reason' = "", out_tag' = 0,
    }
  }

  // poll of a source with a finished result: the request ends.
  action take(s: int): bool = {
    val found = live(entries, s)
    val done = found.filter(i => entries[i].kind == "ready" or entries[i].kind == "failed")
    val at = lowest(done)
    all {
      not(joined),
      done.size() > 0,
      entries' = entries.replaceAt(at, NONE),
      op' = "take", in_src' = s, in_reason' = "",
      next_id' = next_id, stopping' = stopping, joined' = joined, created' = created,
      taken' = if (entries[at].kind == "ready") taken + 1 else taken,
      freed' = freed, dropped' = dropped, handed' = handed.union(Set(entries[at].id)),
      step_out' = "",
      out_state' = entries[at].kind,
      out_reason' = entries[at].reason,
      out_tag' = entries[at].tag,
    }
  }

  action drop(s: int): bool = {
    val found = live(entries, s)
    val at = lowest(found)
    val e = if (found.size() > 0) entries[at] else NONE
    all {
      not(joined),
      entries' = if (found.size() == 0) entries
        else if (e.kind == "loading") entries.replaceAt(at, { ...e, cancelled: true })
        else entries.replaceAt(at, NONE),
      freed' = if (e.kind == "ready") freed + 1 else freed,
      dropped' = if (found.size() > 0) dropped.union(Set(e.id)) else dropped,
      op' = "drop", in_src' = s, in_reason' = "",
      next_id' = next_id, stopping' = stopping, joined' = joined, created' = created,
      taken' = taken, handed' = handed, unchanged_out,
    }
  }

  // The one worker asks for work only while it holds no job.
  action beginWork = {
    val at = oldest(entries)
    val can = not(stopping) and count(entries, "ready") < LIMIT and at != 99
    all {
      not(joined),
      count(entries, "loading") == 0,
      entries' = if (can) entries.replaceAt(at, { ...entries[at], kind: "loading" }) else entries,
      step_out' = if (stopping) "stopped" else if (can) "job" else "idle",
      op' = "beginWork", in_src' = 0, in_reason' = "",
      next_id' = next_id, stopping' = stopping, joined' = joined, created' = created,
      taken' = taken, freed' = freed, dropped' = dropped, handed' = handed,
      out_state' = "", out_reason' = "", out_tag' = 0,
    }
  }

  val loading: Set[int] = slots.filter(i => entries[i].kind == "loading")

  action finishGood = {
    val at = lowest(loading)
    val e = if (loading.size() > 0) entries[at] else NONE
    val gone = e.cancelled or stopping
    all {
      not(joined),
      loading.size() > 0,
      entries' = entries.replaceAt(at, if (gone) NONE else { ...e, kind: "ready", tag: e.id }),
      created' = created + 1,
      freed' = if (gone) freed + 1 else freed,
      op' = "finishGood", in_src' = e.src, in_reason' = "",
      next_id' = next_id, stopping' = stopping, joined' = joined, taken' = taken,
      dropped' = dropped, handed' = handed, unchanged_out,
    }
  }

  action finishBad(why: str): bool = {
    val at = lowest(loading)
    val e = if (loading.size() > 0) entries[at] else NONE
    val gone = e.cancelled or stopping
    all {
      not(joined),
      loading.size() > 0,
      entries' = entries.replaceAt(at, if (gone) NONE else { ...e, kind: "failed", reason: why }),
      op' = "finishBad", in_src' = e.src, in_reason' = why,
      next_id' = next_id, stopping' = stopping, joined' = joined, created' = created,
      taken' = taken, freed' = freed, dropped' = dropped, handed' = handed, unchanged_out,
    }
  }

  action stop = all {
    not(joined),
    stopping' = true,
    op' = "stop", in_src' = 0, in_reason' = "",
    entries' = entries, next_id' = next_id, joined' = joined, created' = created,
    taken' = taken, freed' = freed, dropped' = dropped, handed' = handed, unchanged_out,
  }

  action join = all {
    not(joined),
    stopping,
    count(entries, "loading") == 0,
    joined' = true,
    freed' = freed + count(entries, "ready"),
    entries' = [NONE, NONE, NONE],
    op' = "join", in_src' = 0, in_reason' = "",
    next_id' = next_id, stopping' = stopping, created' = created, taken' = taken,
    dropped' = dropped, handed' = handed, unchanged_out,
  }

  action step = any {
    nondet s = oneOf(SOURCES) ask(s),
    nondet s = oneOf(SOURCES) take(s),
    nondet s = oneOf(SOURCES) drop(s),
    beginWork,
    finishGood,
    nondet why = oneOf(REASONS) finishBad(why),
    stop,
    join,
  }

  val safe: bool = and {
    count(entries, "loading") <= 1,
    count(entries, "ready") <= LIMIT,
    created == taken + freed + count(entries, "ready"),
    handed.intersect(dropped) == Set(),
    joined implies (slots.forall(i => entries[i] == NONE) and created == taken + freed),
  }

  run lateResultAfterDropTest =
    init.then(ask(0)).then(beginWork).then(drop(0)).then(finishGood)
      .then(all { assert(freed == 1 and count(entries, "ready") == 0), stop })
      .then(join)

  run askAgainAfterDropTest =
    init.then(ask(0)).then(beginWork).then(drop(0)).then(ask(0))
      .then(finishGood)
      .then(beginWork).then(finishGood).then(take(0))
      .then(all { assert(out_tag == 2 and freed == 1 and taken == 1), stop })
      .then(join)

  run readyLimitReleasesTest =
    init.then(ask(0)).then(ask(1)).then(beginWork).then(finishGood).then(beginWork)
      .then(all { assert(step_out == "idle"), drop(0) })
      .then(beginWork)
      .then(all { assert(step_out == "job"), finishGood })
      .then(take(1))
      .then(stop).then(beginWork)
      .then(all { assert(step_out == "stopped"), join })

  run closeWhileLoadingTest =
    init.then(ask(0)).then(beginWork).then(stop).then(finishGood)
      .then(all { assert(freed == 1 and count(entries, "ready") == 0), join })

  run failureKeepsReasonTest =
    init.then(ask(1)).then(beginWork).then(finishBad("Too_Large")).then(take(1))
      .then(all { assert(out_state == "failed" and out_reason == "Too_Large"), ask(1) })
      .then(beginWork).then(finishGood).then(stop).then(join)
}
