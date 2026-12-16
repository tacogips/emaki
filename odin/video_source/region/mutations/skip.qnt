// Isolate the successful, invisible Direct import and its cleanup obligation.
module skip {
  var op: str
  var allowed: bool
  var bound: bool
  var cancel: bool
  var retired: bool
  var phase: int
  var commands: int
  var cancellations: int
  action init = all {
    op' = "init", allowed' = false, bound' = false, cancel' = false,
    retired' = false, phase' = 0, commands' = 0, cancellations' = 0
  }
  action advance(src: str, dst: str): bool = all {
    op == src, op' = dst, allowed' = allowed, bound' = bound,
    cancel' = cancel, retired' = retired, phase' = phase,
    commands' = commands, cancellations' = cancellations
  }
  action invisible(permit: bool): bool = all {
    op == "show", op' = "encode", allowed' = permit, bound' = false,
    cancel' = true, retired' = permit, phase' = if (permit) 0 else 1,
    commands' = 0, cancellations' = 1
  }
  run skipTest = init.then(advance("init", "open1")).then(advance("open1", "show"))
    .then(invisible(true)).expect(retired and phase == 0 and not(bound) and cancel)
  run refusalTest = init.then(advance("init", "open1")).then(advance("open1", "show"))
    .then(invisible(false)).expect(not(retired) and phase == 1 and not(bound) and cancel)
}
