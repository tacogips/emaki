// Prepared stops 0,4,7,10,13,16. Payload cap 7, independent of halo.
// A test viewport requests one core. Only op and arg are replay inputs.
module ranges {
  var op: str
  var arg: int
  var rev: int
  var target: int
  var liveRev: int
  var livePage: int
  var lo: int
  var hi: int
  var unitLo: int
  var unitHi: int
  var current: bool
  var error: str
  var prior: List[int]

  pure def starts(i: int): int = if (i == 0) 0 else if (i == 1) 7 else 13
  pure def ends(i: int): int = if (i == 2) 16 else starts(i+1)
  pure def units(b: int): int = if (b == 0) 0 else 2 + (b-4)/3
  val receipt = [liveRev, livePage, lo, hi, unitLo, unitHi]

  action init = all {
    op' = "init", arg' = 0, rev' = 0, target' = 0,
    liveRev' = -1, livePage' = -1, lo' = 0, hi' = 0,
    unitLo' = 0, unitHi' = 0, current' = false, error' = "None",
    prior' = [-1,-1,0,0,0,0]
  }

  action applyEvent(kind: str, input: int): bool = {
    val commit = kind == "build" and input == 0
    val r = if (kind == "edit") rev+1 else rev
    val t = if (kind == "scroll") input else target
    all {
      op' = kind, arg' = input, prior' = receipt,
      rev' = r, target' = t,
      liveRev' = if (commit) r else liveRev,
      livePage' = if (commit) t else livePage,
      lo' = if (commit) starts(t) else lo,
      hi' = if (commit) ends(t) else hi,
      unitLo' = if (commit) units(starts(t)) else unitLo,
      unitHi' = if (commit) units(ends(t)) else unitHi,
      current' = (commit or (current and kind == "scroll" and t == target)),
      error' = if (kind != "build" or commit) "None"
               else if (input == 1) "Native" else "Out_Of_Memory"
    }
  }
  action step = any {
    applyEvent("edit",0),
    applyEvent("scroll",0), applyEvent("scroll",1), applyEvent("scroll",2),
    applyEvent("build",0), applyEvent("build",1), applyEvent("build",2)
  }

  val safe = and {
    target >= 0, target <= 2, liveRev <= rev,
    if (liveRev == -1) receipt == [-1,-1,0,0,0,0] else and {
      liveRev >= 0, livePage >= 0, livePage <= 2,
      lo == starts(livePage), hi == ends(livePage),
      lo < hi, hi-lo <= 7, unitLo == units(lo), unitHi == units(hi),
      if (livePage == 2) hi == 16 and unitHi == 6 else hi == starts(livePage+1)
    },
    current implies (liveRev == rev and livePage == target and error == "None"),
    if (op == "build" and arg == 0) current else receipt == prior,
    (op == "edit" or error != "None") implies not(current),
    if (op != "build" or arg == 0) error == "None"
    else if (arg == 1) error == "Native" else error == "Out_Of_Memory"
  }

  run retryTest = init.then(applyEvent("build",0))
    .then(all { assert(safe and current and hi == 7), applyEvent("scroll",1) })
    .then(all { assert(safe and not(current)), applyEvent("build",0) })
    .then(all { assert(safe and lo == 7), applyEvent("edit",0) })
    .then(all { assert(safe and not(current)), applyEvent("build",1) })
    .then(all { assert(safe and error == "Native"), applyEvent("build",2) })
    .then(all { assert(safe and error == "Out_Of_Memory"), applyEvent("build",0) })
    .then(all { assert(safe and current and liveRev == 1), applyEvent("scroll",2) })
    .then(applyEvent("build",0))
    .then(all { assert(safe and current and hi == 16 and unitHi == 6), applyEvent("edit",0) })
}
