// One document and one owner, reopened with fresh generations.
// Outstanding counts include prepared frames and submitted work.
module pair {
  var deltaArg: int
  var op: str
  var generation: int
  var live: bool
  var current: int
  var pending: int
  var queued: int
  var requested: int
  action init = all { op' = "init", deltaArg' = 0,
    generation' = 1, live' = true, current' = 0, pending' = 0, queued' = 0, requested' = 0
  }
  action queue(p: int): bool = all { op' = "queue", deltaArg' = 0,
    live, queued' = generation, requested' = p, generation' = generation,
    live' = live, current' = current, pending' = pending
  }
  action dispatch = all { op' = "dispatch", deltaArg' = 0,
    current' = if (live and queued == generation and requested >= 0 and requested < 5) requested else current,
    generation' = generation, live' = live, pending' = pending, queued' = 0, requested' = 0
  }
  action frame(delta: int): bool = all { op' = "frame", deltaArg' = delta,
    live, pending + delta >= 0, pending' = pending + delta, generation' = generation,
    live' = live, current' = current, queued' = queued, requested' = requested
  }
  action closePair = all { op' = "closePair", deltaArg' = 0,
    live' = (live and pending > 0), pending' = pending, generation' = generation,
    current' = current, queued' = queued, requested' = requested
  }
  action reopen = all { op' = "reopen", deltaArg' = 0,
    not(live), live' = true, generation' = generation + 1, current' = 0,
    pending' = pending, queued' = queued, requested' = requested
  }
  action step = any {
    queue(1), queue(4), queue(5), queue(-1), dispatch, frame(1), frame(-1), closePair, reopen
  }
  val safe = current >= 0 and current < 5 and pending >= 0 and (not(live) implies pending == 0)
  run pendingTest = init.then(frame(1)).then(frame(1)).then(closePair).expect(live)
    .then(frame(-1)).then(closePair).expect(live).then(frame(-1)).then(closePair).expect(not(live))
  run reopenTest = init.then(queue(4)).then(closePair).then(reopen).then(dispatch).expect(current == 0)
    .then(queue(4)).then(dispatch).expect(current == 4).then(queue(5)).then(dispatch).expect(current == 4)
}
