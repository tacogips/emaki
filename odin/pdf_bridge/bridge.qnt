// One reused element id, two distinct book payloads, at most two host mounts.
// Charge units are four bytes. The two raster widths are 1 and 2, height 1.
module bridge {
  type Key = { rev: int, pay: int, idx: int, width: int }
  type State = {
    live: bool, shown: bool, rev: int, pay: int, idx: int,
    mounts: Set[int], cached: Key, bytes: int, failed: Key, reason: str,
    attempts: int, hits: int,
    acquired: int, dropped: int, uploaded: int, freed: int
  }
  type Input = { rev: int, pay: int, idx: int, width: int, fault: str }
  type Output = { post: State, status: str, effects: List[str], drawn: Key }

  pure val emptyKey: Key = { rev: 0, pay: 0, idx: 0, width: 0 }
  pure val initial: State = {
    live: true, shown: true, rev: 1, pay: 1, idx: 0,
    mounts: Set(), cached: emptyKey, bytes: 0, failed: emptyKey, reason: "",
    attempts: 0, hits: 0,
    acquired: 0, dropped: 0, uploaded: 0, freed: 0
  }
  pure val zero: Input = { rev: 0, pay: 0, idx: 0, width: 0, fault: "" }
  var op: str
  var inp: Input
  var out: Output

  pure def result(s: State, code: str, es: List[str]): Output =
    { post: s, status: code, effects: es, drawn: emptyKey }
  pure def quiet(s: State, code: str): Output = result(s, code, [])
  pure def resetFailure(s: State): State =
    { ...s, failed: emptyKey, reason: "" }
  pure def failure(s: State, k: Key, code: str, es: List[str]): Output =
    result({ ...s, failed: k, reason: code }, code, es)
  pure def evict(s: State): State =
    { ...s, failed: emptyKey, reason: "", cached: emptyKey, bytes: 0,
      freed: s.freed + (if (s.bytes == 0) 0 else 1) }
  pure def frees(s: State): List[str] = if (s.bytes == 0) [] else ["free"]
  pure def retire(s: State): State =
    { ...s, mounts: Set(), dropped: s.dropped + s.mounts.size() }
  pure def drops(s: State): List[str] =
    if (s.mounts.size() == 2) ["drop", "drop"]
    else if (s.mounts.size() == 1) ["drop"] else []

  pure def report(s: State, i: Input): Output = {
    val newer = i.rev > s.rev
    val base = if (newer) retire(evict(s)) else evict(s)
    if (i.rev < s.rev) quiet(s, "stale")
    else if (not(newer) and i.pay == s.pay) quiet(s, "ok")
    else if (i.fault == "alloc" and (i.pay != 0 or s.pay != 0)) quiet(s, "oom")
    else result({ ...base, rev: i.rev, pay: i.pay, idx: 0 }, "ok",
                (if (newer) drops(s) else []).concat(frees(s)))
  }

  pure def miss(s: State, k: Key, fault: str): Output = {
    val cold = not(s.mounts.contains(k.pay))
    val base = evict({ ...s, attempts: s.attempts + 1 })
    val pre = frees(s)
    val got = { ...base, acquired: base.acquired + (if (cold) 1 else 0) }
    val start = if (cold) pre.append("acquire") else pre
    val rollback = { ...got, dropped: got.dropped + (if (cold) 1 else 0) }
    val mounted = { ...got, mounts: got.mounts.union(Set(k.pay)) }
    val work = start.append("render")
    val offered = { ...mounted, uploaded: mounted.uploaded + 1 }
    val ready = { ...offered, cached: k, bytes: 4 * k.width }
    val sent = work.append("upload")
    if (cold and fault == "acquire") failure(rollback, k, "unavailable", start.append("drop"))
    else if (fault == "render")
      failure(rollback, k, fault, if (cold) work.append("drop") else work)
    else if (fault == "cancel")
      result(rollback, fault, if (cold) work.append("drop") else work)
    else if (fault == "upload") failure(mounted, k, "gpu", work.append("upload"))
    else if (fault == "cancelUpload")
      result({ ...offered, freed: offered.freed + 1 }, "cancel", sent.append("free"))
    else if (fault == "cancelDraw") result(ready, "cancel", sent)
    else { post: ready, status: "ok", effects: work.concat(["upload", "emit"]), drawn: k }
  }

  pure def paint(s: State, i: Input): Output = {
    val k = { rev: i.rev, pay: i.pay, idx: i.idx, width: i.width }
    if (i.rev != s.rev or i.pay != s.pay or i.idx != s.idx or s.pay == 0) quiet(s, "stale")
    else if (not(s.shown)) quiet(s, "hidden")
    else if (i.fault == "pre") quiet(s, "cancel")
    else if (i.width < 1 or i.width > 2) quiet(s, "limit")
    else if (s.failed == k) quiet(s, s.reason)
    else if (s.cached == k) {
      val reused = { ...s, hits: s.hits + 1 }
      if (i.fault == "cancelDraw") quiet(reused, "cancel")
      else { post: reused, status: "ok", effects: ["emit"], drawn: k }
    }
    else miss(s, k, i.fault)
  }

  pure def decide(s: State, name: str, i: Input): Output =
    if (not(s.live)) quiet(s, if (name == "close") "ok" else "closed")
    else if (i.fault == "nested") quiet(s, "busy")
    else if (name == "close") {
      val closed = retire(evict(s))
      result({ ...closed, live: false, shown: false, pay: 0, idx: 0 },
             "ok", drops(s).concat(frees(s)))
    }
    else if (name == "toggle") quiet({ ...s, shown: not(s.shown) }, "ok")
    else if (name == "report") report(s, i)
    else if (name == "retry") {
      if (i.rev != s.rev or i.pay != s.pay or s.pay == 0) quiet(s, "stale")
      else quiet(resetFailure(s), "ok")
    }
    else if (name == "page") {
      val cleared = evict(s)
      if (i.rev != s.rev or i.pay != s.pay or s.pay == 0) quiet(s, "stale")
      else if (i.idx == s.idx) quiet(s, "ok")
      else result({ ...cleared, idx: i.idx }, "ok", frees(s))
    }
    else paint(s, i)

  action init = all {
    op' = "init", inp' = zero, out' = quiet(initial, "init")
  }
  action applyInput(name: str, i: Input): bool = all {
    op' = name, inp' = i, out' = decide(out.post, name, i)
  }
  action step = {
    nondet n = 0.to(19).oneOf()
    nondet p = 0.to(2).oneOf()
    nondet w = 1.to(3).oneOf()
    nondet f = 0.to(11).oneOf()
    val s = out.post
    val fault = ["", "", "", "", "pre", "acquire", "cancel", "render", "upload", "nested", "cancelUpload", "cancelDraw"].nth(f)
    val current = { rev: s.rev, pay: s.pay, idx: s.idx, width: w, fault: fault }
    if (n == 0) applyInput("close", zero)
    else if (n <= 2) applyInput("toggle", zero)
    else if (n <= 6) applyInput("report", { ...zero, pay: p,
      rev: if (n == 3) s.rev + 1 else if (f == 9) s.rev - 1 else s.rev,
      fault: if (f == 8) "alloc" else "" })
    else if (n <= 9) applyInput("page", { ...current, idx: 1 - s.idx })
    else if (n == 10) applyInput("paint", { ...current, rev: s.rev - 1 })
    else if (n == 11) applyInput("retry", { ...zero, rev: s.rev, pay: s.pay })
    else applyInput("paint", current)
  }

  val safe = {
    val s = out.post
    val k = s.cached
    and {
      s.attempts >= s.acquired and s.attempts >= s.uploaded and s.hits >= 0,
      s.acquired == s.dropped + s.mounts.size(),
      s.uploaded == s.freed + (if (s.bytes > 0) 1 else 0),
      s.bytes >= 0 and s.bytes <= 8 and s.bytes == 4 * k.width,
      k == emptyKey or (s.live and k.rev == s.rev and k.pay == s.pay and
        k.idx == s.idx and s.mounts.contains(k.pay)),
      (s.failed == emptyKey) == (s.reason == ""),
      s.failed == emptyKey or (s.live and s.pay != 0 and s.bytes == 0 and
        s.failed.rev == s.rev and s.failed.pay == s.pay and s.failed.idx == s.idx and
        Set(1, 2).contains(s.failed.width) and Set("unavailable", "render", "gpu").contains(s.reason)),
      op != "retry" or out.status != "ok" or s.failed == emptyKey,
      s.live or (s.bytes == 0 and s.mounts.size() == 0),
      (out.drawn != emptyKey) == out.effects.foldl(false, (seen, event) => seen or event == "emit"),
      out.status != "busy" or (out.effects == [] and out.drawn == emptyKey),
      out.status != "cancel" or out.drawn == emptyKey,
      // Cold acquisition returns a handle even on error. Suppressed retries
      // have no acquire effect and must not drop a second time.
      inp.fault != "acquire" or out.status != "unavailable" or
        (out.drawn == emptyKey and not(s.mounts.contains(inp.pay)) and
         (out.effects == [] or out.effects == ["acquire", "drop"] or
          out.effects == ["free", "acquire", "drop"])),
      inp.fault != "cancelUpload" or out.status != "cancel" or
        (s.bytes == 0 and s.failed == emptyKey and s.mounts.contains(inp.pay) and
         out.effects.foldl("", (prev, event) => event) == "free"),
      inp.fault != "cancelDraw" or out.status != "cancel" or
        (s.bytes > 0 and k.width == inp.width and k.pay == inp.pay),
      out.drawn == emptyKey or (op == "paint" and out.status == "ok" and
        inp.fault != "nested" and s.shown and s.live and s.bytes > 0 and
        out.drawn == k and k.rev == inp.rev and k.pay == inp.pay and
        k.idx == inp.idx and k.width == inp.width and inp.fault != "pre")
    }
  }

  run warmNestedTest = {
    val hit = { rev: 1, pay: 1, idx: 0, width: 1, fault: "" }
    val key = { rev: 1, pay: 1, idx: 0, width: 1 }
    val warm = { ...initial, mounts: Set(1), cached: key, bytes: 4, attempts: 1, acquired: 1, uploaded: 1 }
    init.expect(safe)
      .then(applyInput("paint", hit))
      .expect(safe and out.post == warm and out.drawn == key)
      .then(applyInput("paint", { ...hit, fault: "nested" }))
      .expect(safe and out == quiet(warm, "busy"))
      .then(applyInput("paint", hit))
      .expect(safe and out.post == { ...warm, hits: 1 } and out.effects == ["emit"] and out.drawn == key)
  }
}
