module video_ownership {
  // One command. Entries are in paint order, not indexed by host slot.
  // Ticket tags: vacant, ready, bound, cancelled, completed, GPU error, discarded.
  // Pass tags: collecting, open, encoded, poisoned. Disposition follows
  // disposition.qnt. A retained painter token is separate from a ticket.
  type Life = {
    first: int, second: int, a: int, b: int, cursor: int, stage: int,
    sticky: bool, cmd: int, hold: int, token: bool, retired: bool, rejectRelease: bool,
    terminal: int, damage: int, layout: int, authority: bool, exhausted: bool,
    imports: int, releases: int, retains: int, drops: int, published: bool
  }
  pure val empty = {
    first: -1, second: -1, a: 0, b: 0, cursor: 0, stage: 0,
    sticky: false, cmd: 0, hold: 0, token: false, retired: false, rejectRelease: false,
    terminal: 0, damage: 1, layout: 1, authority: true, exhausted: false,
    imports: 0, releases: 0, retains: 0, drops: 0, published: false
  }
  var pre: Life
  var post: Life
  var op: str
  var arg: int
  var allowCommit: bool
  var abortFrame: bool
  var completeFrame: bool
  var writeAllowed: bool
  var publish: bool

  pure def bit(b: bool): int = if (b) 1 else 0
  pure def live(t: int): bool = t == 1 or t == 2
  pure def update(s: Life, i: int, t: int): Life =
    if (i == 0) { ...s, a: t } else { ...s, b: t }
  pure def choose(s: Life, i: int): int = if (i == 0) s.a else s.b
  pure def current(s: Life): bool = s.layout == 1 and s.authority and s.damage == 1
  pure def advance(s: Life, o: str, i: int): Life = {
    val t = choose(s, i)
    val recording = s.cmd == 0
    val submitted = s.cmd == 2 or s.cmd == 3
    if (o == "show" and not(s.published)) { ...s, damage: s.damage+1 }
    else if (o == "replace" and not(s.published)) { ...s, layout: s.layout+1 }
    else if (o == "revoke" and not(s.published)) { ...s, authority: false }
    else if (o == "exhaust" and s.stage == 0 and recording) { ...s, exhausted: true }
    else if (o == "import" and recording and s.stage == 0 and not(s.exhausted)
             and i != s.first and s.imports < 2 and current(s))
      if (s.imports == 0) { ...s, a: 1, first: i, imports: 1 }
      else { ...s, b: 1, second: i, imports: 2 }
    else if (o == "open" and recording and s.stage == 0)
      { ...s, stage: if (i == 0) 1 else 3 }
    else if (o == "draw" and recording and s.stage == 1 and s.cursor < s.imports)
      if (i == 2) { ...s, stage: 3 }
      else {
        val drawn = update(s, s.cursor, if (i == 0) 1 else 2)
        { ...drawn, cursor: s.cursor+1, retains: s.retains+bit(i == 1) }
      }
    else if (o == "close" and recording and s.stage == 1)
      { ...s, stage: if (i == 0 and s.cursor == s.imports) 2 else 3 }
    else if (o == "cancel" and recording and s.stage >= 2 and t == 1)
      if (i == 2) { ...s, stage: 3 }
      else { val u = update(s, i, 3) { ...u, releases: s.releases+1 } }
    else if (o == "authorize" and recording and s.stage == 2 and s.a != 1 and s.b != 1 and i == 1)
      if (current(s)) { ...s, cmd: 1, hold: 1 } else { ...s, stage: 3 }
    else if (o == "submit" and s.cmd == 1)
      if (i == 0) { ...s, cmd: 2, hold: 0, token: true }
      else { ...s, cmd: 3, hold: 2, sticky: true }
    else if (o == "discard" and s.cmd <= 1 and s.stage >= 2)
      { ...s, cmd: 5, hold: 0, retired: true }
    else if (o == "drop" and s.cmd == 5 and live(t) and i < 2) {
      val u = update(s, i, if (t == 1) 3 else 6)
      { ...u, releases: s.releases+1, drops: s.drops+bit(t == 2) }
    }
    else if ((o == "poll" or o == "gpuError") and t == 2 and (submitted or s.cmd == 4) and i < 2) {
      val u = update(s, i, if (o == "poll") 4 else 5)
      { ...u, releases: s.releases+1, drops: s.drops+1 }
    }
    else if (o == "terminal" and submitted and s.terminal == 0)
      if (i == 2 and s.cmd == 3) { ...s, terminal: 1, rejectRelease: true }
      else { ...s, terminal: if (i == 0) 1 else 2, cmd: 4, retired: true, token: false, hold: 0 }
    else if (o == "publish" and s.cmd == 4 and s.terminal == 1 and s.stage == 2
             and not(live(s.a)) and not(live(s.b)) and s.a != 5 and s.b != 5
             and s.authority and s.damage == 1 and s.layout == 1 and not(s.published)
             and not(s.sticky) and s.hold == 0 and s.retired and not(s.rejectRelease))
      { ...s, published: true }
    else s
  }

  action init = all {
    pre' = empty, post' = empty, op' = "init", arg' = 0, allowCommit' = false,
    abortFrame' = false, completeFrame' = false, writeAllowed' = false, publish' = false
  }
  action act(o: str, i: int): bool = {
    val n = advance(post, o, i)
    all {
      pre' = post, post' = n, op' = o, arg' = i,
      allowCommit' = (post.cmd == 0 and n.cmd == 1),
      abortFrame' = (n.cmd == 5 and post.cmd != 5),
      completeFrame' = (post.token and n.retired),
      writeAllowed' = (o == "write" and post.hold == 0),
      publish' = (n.published and not(post.published)),
    }
  }
  action step = {
    nondet i = Set(0, 1, 2).oneOf()
    nondet event = Set("import","exhaust","open","draw","close","cancel","authorize","submit",
                        "discard","drop","poll","gpuError","terminal","publish","write","timeout",
                        "show","replace","revoke").oneOf()
    nondet forward = Set(0,1,2,3).oneOf()
    val s = post
    if (forward == 0) act(event, i)
    else if (s.cmd == 5) act("drop", i)
    else if (s.cmd == 1) act("submit", i)
    else if (s.cmd > 1 and s.cmd < 4 and forward == 1) act("terminal", i)
    else if (s.cmd >= 2 and s.a == 2) act("poll", 0)
    else if (s.cmd >= 2 and s.b == 2) act("poll", 1)
    else if (s.cmd == 4) act("publish", 0)
    else if (s.stage == 0 and s.imports < 2 and forward > 1) act("import", i)
    else if (s.stage == 0) act("open", 0)
    else if (s.stage == 1 and s.cursor < s.imports) act("draw", i)
    else if (s.stage == 1) act("close", 0)
    else if (s.a == 1) act("cancel", 0)
    else if (s.b == 1) act("cancel", 1)
    else if (s.stage == 3) act("discard", 0)
    else act("authorize", 1)
  }
  val safe = and {
    post.imports <= 2, post.cursor <= post.imports,
    post.imports == bit(post.a != 0)+bit(post.b != 0),
    post.b != 0 implies (post.first != post.second and post.a != 0),
    post.imports - post.releases == bit(live(post.a))+bit(live(post.b)),
    post.retains - post.drops == bit(post.a == 2)+bit(post.b == 2),
    post.retains <= post.cursor, post.cursor <= pre.cursor + 1,
    (post.cursor > pre.cursor) implies (op == "draw" and choose(pre, pre.cursor) == 1),
    (pre.a >= 2) implies post.a >= pre.a, (pre.b >= 2) implies post.b >= pre.b,
    (pre.cmd > 0 and op == "cancel") implies post == pre,
    (pre.cmd != 0 and op == "import") implies post == pre,
    (post.cmd >= 1 and post.cmd <= 3) implies (post.token or post.hold != 0),
    (post.cmd == 3) implies (post.sticky and post.hold == 2 and not(post.retired)),
    completeFrame implies pre.token, abortFrame implies pre.cmd <= 1,
    writeAllowed implies pre.hold == 0,
    allowCommit implies (arg == 1 and current(pre) and pre.stage == 2),
    post.published implies (current(post) and post.terminal == 1 and post.retired
      and not(post.sticky) and post.imports == post.releases and post.a != 5 and post.b != 5),
    (op == "show") implies post.layout == pre.layout,
  }
  run ready_skip_run = init
    .then(act("import", 0))
    .then(act("open", 0))
    .then(act("draw", 0))
    .then(act("close", 0))
    .then(act("cancel", 0))
    .then(act("authorize", 1))
    .then(act("discard", 0))
    .expect(safe)
  run show_after_submit_run = init
    .then(act("open", 0))
    .then(act("close", 0))
    .then(act("authorize", 1))
    .then(act("submit", 0))
    .then(act("show", 0))
    .then(act("terminal", 0))
    .then(act("publish", 0))
    .expect(safe)
  run transfer_failed_pending_run = init
    .then(act("import", 1))
    .then(act("open", 0))
    .then(act("draw", 1))
    .then(act("close", 0))
    .then(act("authorize", 1))
    .then(act("submit", 1))
    .then(act("write", 0))
    .then(act("timeout", 0))
    .then(act("submit", 0))
    .then(act("poll", 0))
    .then(act("terminal", 0))
    .then(act("publish", 0))
    .expect(safe)
  run substitute_command_run = init
    .then(act("open", 0))
    .then(act("close", 0))
    .then(act("authorize", 2))
    .then(act("authorize", 1))
    .then(act("discard", 0))
    .expect(safe)
  run reverse_run = init
    .then(act("import", 0))
    .then(act("import", 2))
    .then(act("import", 1))
    .then(act("open", 0))
    .then(act("draw", 1))
    .then(act("draw", 1))
    .then(act("close", 0))
    .then(act("authorize", 1))
    .then(act("submit", 0))
    .then(act("poll", 1))
    .then(act("poll", 0))
    .then(act("terminal", 0))
    .then(act("publish", 0))
    .then(act("publish", 0))
    .expect(safe)
  run cancel_failed_run = init
    .then(act("import", 1))
    .then(act("import", 2))
    .then(act("open", 0))
    .then(act("draw", 1))
    .then(act("draw", 2))
    .then(act("cancel", 2))
    .then(act("discard", 0))
    .then(act("drop", 1))
    .then(act("drop", 0))
    .expect(safe)
  run quarantine_failed_run = init
    .then(act("open", 0))
    .then(act("close", 0))
    .then(act("authorize", 1))
    .then(act("submit", 1))
    .then(act("terminal", 2))
    .then(act("terminal", 0))
    .then(act("write", 0))
    .expect(safe)
  run before_run = init
    .then(act("import", 0))
    .then(act("open", 0))
    .then(act("draw", 1))
    .then(act("close", 0))
    .then(act("replace", 0))
    .then(act("authorize", 1))
    .then(act("discard", 0))
    .then(act("drop", 0))
    .expect(safe)
  run after_run = init
    .then(act("import", 1))
    .then(act("open", 0))
    .then(act("draw", 1))
    .then(act("close", 0))
    .then(act("authorize", 1))
    .then(act("submit", 0))
    .then(act("replace", 0))
    .then(act("terminal", 0))
    .then(act("poll", 0))
    .then(act("publish", 0))
    .expect(safe)
  run gpu_error_run = init
    .then(act("import", 2))
    .then(act("open", 0))
    .then(act("draw", 1))
    .then(act("close", 0))
    .then(act("authorize", 1))
    .then(act("submit", 0))
    .then(act("gpuError", 0))
    .then(act("terminal", 0))
    .then(act("publish", 0))
    .expect(safe)
  run terminal_error_run = init
    .then(act("open", 0))
    .then(act("close", 0))
    .then(act("authorize", 1))
    .then(act("submit", 0))
    .then(act("terminal", 1))
    .then(act("publish", 0))
    .expect(safe)
  run close_failed_run = init
    .then(act("import", 1))
    .then(act("open", 0))
    .then(act("draw", 1))
    .then(act("close", 1))
    .then(act("discard", 0))
    .then(act("drop", 0))
    .expect(safe)
  run open_failed_run = init
    .then(act("import", 1))
    .then(act("import", 1))
    .then(act("open", 1))
    .then(act("cancel", 0))
    .then(act("discard", 0))
    .expect(safe)
  run revoked_run = init
    .then(act("open", 0))
    .then(act("close", 0))
    .then(act("authorize", 1))
    .then(act("submit", 0))
    .then(act("revoke", 0))
    .then(act("terminal", 0))
    .then(act("publish", 0))
    .expect(safe)
  run exhausted_run = init
    .then(act("exhaust", 0))
    .then(act("import", 1))
    .then(act("open", 0))
    .then(act("close", 0))
    .then(act("discard", 0))
    .expect(safe)
  run zero_run = init
    .then(act("open", 0))
    .then(act("close", 0))
    .then(act("authorize", 1))
    .then(act("submit", 0))
    .then(act("terminal", 0))
    .then(act("publish", 0))
    .expect(safe)
  run one_run = init
    .then(act("import", 2))
    .then(act("open", 0))
    .then(act("draw", 1))
    .then(act("close", 0))
    .then(act("authorize", 1))
    .then(act("submit", 0))
    .then(act("terminal", 0))
    .then(act("poll", 0))
    .then(act("publish", 0))
    .expect(safe)
}
