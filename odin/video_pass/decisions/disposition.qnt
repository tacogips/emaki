// Painter ownership only. Command proof and worker retirement are supplied
// by the host and are tested separately with a real command buffer.
module disposition {
  type State = { phase: int, hold: int, token: bool, sticky: bool, retired: bool, failed: bool }
  pure val fresh = {phase: 0, hold: 0, token: false, sticky: false, retired: false, failed: false}
  var pre: State
  var post: State
  var op: int
  var accepted: bool

  action init = all { pre' = fresh, post' = fresh, op' = -1, accepted' = true }

  // The numbers are the public Disposition_Action and Disposition tags.
  pure def nextState(s: State, a: int): State =
    if (a == 0 and s.phase == 0) { ...s, phase: 1, hold: 1 }
    else if (a == 1 and s.phase <= 1) { ...s, phase: 5 }
    else if (a == 2 and s.phase == 1) { ...s, phase: 2, hold: 0, token: true }
    else if (a == 3 and s.phase == 1) { ...s, phase: 3, hold: 2, sticky: true }
    else if (a == 4 and (s.phase == 2 or s.phase == 3) and not(s.failed))
      { ...s, phase: 4, hold: 0, token: false, retired: true }
    else if (a == 5 and s.phase == 3 and not(s.failed)) { ...s, failed: true }
    else if (a == 6 and s.phase == 5 and not(s.retired)) { ...s, hold: 0, retired: true }
    else s

  action act(a: int): bool = all {
    op' = a, pre' = post, post' = nextState(post, a), accepted' = nextState(post, a) != post
  }
  action step = {
    nondet a = 0.to(6).oneOf()
    act(a)
  }
  val safe = and {
    post.token == (post.phase == 2),
    (post.phase == 1 or post.phase == 2 or post.phase == 3) implies (post.token or post.hold != 0),
    post.retired implies (not(post.token) and post.hold == 0 and (post.phase == 4 or post.phase == 5)),
    post.failed implies (post.sticky and post.hold == 2 and post.phase == 3),
    (pre.sticky and op != -1) implies post.sticky,
    not(accepted) implies post == pre,
    (op == 4 and accepted) implies (pre.token or (pre.hold == 2 and pre.sticky)),
    (op == 1 and accepted) implies (not(pre.token) and not(pre.sticky)),
  }
  run discard_run = init.then(act(0)).then(act(1)).expect(post.hold == 1)
    .then(act(6)).expect(post.retired).then(act(6)).expect(not(accepted))
  run early_run = init.then(act(1)).then(act(6)).expect(post.retired)
  run submit_run = init.then(act(0)).then(act(2)).then(act(1)).expect(not(accepted))
    .then(act(4)).expect(post.retired and not(post.sticky))
  run quarantine_run = init.then(act(0)).then(act(3)).then(act(4)).expect(post.retired and post.sticky)
  run failed_run = init.then(act(0)).then(act(3)).then(act(5)).then(act(4))
    .expect(post.failed and post.hold == 2 and not(accepted))
}
