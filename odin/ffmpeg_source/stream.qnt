// Stream lifecycle of odin/ffmpeg_source over a scripted decoder.
//
// The decoder yields complete frames for slots start..total-1, then optionally
// one partial byte, then exits zero or nonzero. A frame's identity is its slot.
// Leases survive close and a later open. Each operation is recorded in `op` and
// `arg` for external replay through the public Source and Stream callbacks.
module stream {
  type St = {
    phase: str,      // Idle Open Done
    start: int,
    total: int,
    partial: int,
    exitCode: int,
    cursor: int,
    cancelled: bool,
    item: str,       // none frame eof cancelled truncated decode
    slot: int,       // slot of the last returned frame, else -1
    held: List[int], // slots of live leases, oldest first
    spawned: int,
    reaped: int
  }

  pure val INITIAL: St = {
    phase: "Idle", start: 0, total: 0, partial: 0, exitCode: 0, cursor: 0, cancelled: false,
    item: "none", slot: -1, held: List(), spawned: 0, reaped: 0
  }

  var op: str
  var arg: int
  var s: St

  pure def quiet(x: St): St = { ...x, item: "none", slot: -1 }
  pure def terminal(x: St, reason: str): St =
    { ...x, phase: "Done", item: reason, slot: -1, reaped: x.reaped + 1 }

  action init = all { op' = "init", arg' = 0, s' = INITIAL }

  // script = start*1000 + total*100 + partial*10 + exitCode
  action openOp(script: int): bool = all {
    s.phase == "Idle",
    s.spawned < 4,
    op' = "open",
    arg' = script,
    s' = { ...quiet(s), phase: "Open", start: script / 1000, total: (script / 100) % 10,
           partial: (script / 10) % 10, exitCode: script % 10, cursor: script / 1000,
           cancelled: false, spawned: s.spawned + 1 }
  }

  action readOp = all {
    s.phase != "Idle",
    op' = "next",
    arg' = 0,
    s' = if (s.phase == "Done") { ...s, item: "eof", slot: -1 }
         else if (s.cancelled) terminal(s, "cancelled")
         else if (s.cursor < s.total)
           { ...s, item: "frame", slot: s.cursor, cursor: s.cursor + 1, held: s.held.append(s.cursor) }
         else if (s.partial == 1) terminal(s, "truncated")
         else if (s.exitCode == 1) terminal(s, "decode")
         else terminal(s, "eof")
  }

  action cancelOp = all {
    s.phase != "Idle",
    op' = "cancel",
    arg' = 0,
    s' = { ...quiet(s), cancelled: true }
  }

  action releaseOp = all {
    s.held.length() > 0,
    op' = "release",
    arg' = 0,
    s' = { ...quiet(s), held: s.held.tail() }
  }

  action closeOp = all {
    s.phase != "Idle",
    op' = "close",
    arg' = 0,
    s' = { ...quiet(s), phase: "Idle", cancelled: false,
           reaped: if (s.phase == "Open") s.reaped + 1 else s.reaped }
  }

  action openAny = {
    nondet first = oneOf(0.to(1))
    nondet frames = oneOf(0.to(3))
    nondet short = oneOf(0.to(1))
    nondet failed = oneOf(0.to(1))
    openOp(first * 1000 + frames * 100 + short * 10 + failed)
  }

  action step = any { openAny, readOp, cancelOp, releaseOp, closeOp }

  val safe = and {
    s.spawned - s.reaped == (if (s.phase == "Open") 1 else 0),
    s.phase == "Idle" or s.cursor >= s.start,
    s.item == "frame" implies and { s.slot == s.cursor - 1, s.slot >= s.start, s.slot < s.total },
    s.item != "frame" implies s.slot == -1,
    s.held.indices().forall(i => s.held[i] >= 0 and s.held[i] < 3)
  }

  run eofTest =
    init.then(openOp(200)).then(readOp).then(readOp).then(readOp).then(readOp)
      .then(closeOp).then(releaseOp).then(releaseOp)
  run truncatedTest =
    init.then(openOp(110)).then(readOp).then(readOp).then(readOp).then(closeOp)
  run decodeTest =
    init.then(openOp(101)).then(readOp).then(readOp).then(readOp).then(closeOp)
  run truncatedBeatsFailureTest =
    init.then(openOp(11)).then(readOp).then(readOp).then(closeOp)
  run cancelTest =
    init.then(openOp(300)).then(readOp).then(cancelOp).then(readOp).then(readOp)
      .then(closeOp).then(releaseOp)
  run closeEarlyTest =
    init.then(openOp(300)).then(readOp).then(closeOp).then(openOp(1300)).then(readOp)
      .then(readOp).then(releaseOp).then(releaseOp).then(releaseOp).then(closeOp)
  run emptySeekTest =
    init.then(openOp(1100)).then(readOp).then(closeOp)
}
