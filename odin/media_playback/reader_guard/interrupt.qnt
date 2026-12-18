module interrupt {
  type State = {
    phase: str, token: str, latched: bool, handle: str,
    signals: int, drops: int, cancels: int, frees: int,
    active: bool, effect: str
  }
  var s: State
  var op: str
  var owner: bool
  var running: bool

  pure val fresh: State = {
    phase: "ready", token: "new", latched: false, handle: "live",
    signals: 0, drops: 0, cancels: 0, frees: 0, active: false, effect: "none"
  }

  action init = all { s' = fresh, op' = "init", owner' = false, running' = false }

  action recordStep(name: str, actor: bool, status: bool, x: State): bool = all {
    op' = name, owner' = actor, running' = status, s' = x
  }

  action registerHandle = all {
    s.token == "new",
    recordStep("register", false, false, { ...s,
      token: if (s.latched) "claimed" else "registered",
      effect: if (s.latched) "cancelled" else "ok" })
  }

  action latch = all {
    s.phase != "dead",
    recordStep("latch", false, false, { ...s, latched: true,
      token: if (s.token == "registered") "claimed" else s.token, effect: "none" })
  }

  // Service can pause inside the callback before releasing its reference.
  action signalHandle = all {
    s.token == "claimed",
    recordStep("signal", false, false, { ...s, token: "busy",
      signals: s.signals + 1, handle: "signalled", effect: "none" })
  }

  action dropHandle = all {
    s.token == "busy" or (s.phase == "closing" and s.token == "registered"),
    recordStep("drop", false, false, { ...s, token: "drained",
      drops: s.drops + 1, handle: "released", effect: "drop" })
  }

  pure def decision(x: State, name: str, actor: bool, status: bool): State =
    if (not(actor)) { ...x, effect: "reject" }
    else if (name == "enter" and x.phase == "ready")
      if (x.latched) { ...x, effect: "discard" }
      else { ...x, phase: "reading", active: true, effect: "read" }
    else if (name == "leave" and x.phase == "reading")
      { ...x, phase: "ready", active: false, effect: if (x.latched) "discard" else "accept" }
    else if (name == "emit" and x.phase == "ready")
      { ...x, effect: if (x.latched) "discard" else "publish" }
    else if (name == "close" and x.phase == "ready")
      { ...x, phase: "closing", effect: "drain" }
    else if (name == "destroy" and x.phase == "closing" and x.token == "drained")
      { ...x, phase: "dead", frees: x.frees + 1,
        cancels: x.cancels + (if (status) 1 else 0),
        effect: if (status) "cancelRelease" else "release" }
    else { ...x, effect: "reject" }

  action attempt(name: str, actor: bool, status: bool): bool = all {
    s.token != "new",
    recordStep(name, actor, status, decision(s, name, actor, status))
  }

  action step = any {
    registerHandle, latch, signalHandle, dropHandle,
    attempt("enter", true, false), attempt("leave", true, false),
    attempt("emit", true, false), attempt("close", true, false),
    attempt("destroy", true, true), attempt("destroy", true, false),
    attempt("enter", false, false), attempt("destroy", false, true),
    all { s.phase == "dead", recordStep("fresh", false, false, fresh) }
  }

  val safe = and {
    s.active == (s.phase == "reading"),
    s.drops >= 0, s.drops <= 1, s.signals >= 0, s.signals <= 1,
    (s.handle == "released") == (s.drops == 1),
    (s.token == "drained") == (s.drops == 1),
    (s.token == "busy") == (s.handle == "signalled"),
    (s.token == "claimed" or s.signals == 1) implies s.latched,
    (s.token == "registered") implies not(s.latched),
    (s.token == "busy") implies (s.signals == 1),
    (s.token == "new" or s.token == "registered" or s.token == "claimed") implies
      (s.handle == "live" and s.signals == 0),
    (s.latched and s.drops == 1) implies (s.signals == 1 or s.phase == "closing" or s.phase == "dead"),
    s.cancels >= 0, s.cancels <= s.frees,
    s.frees == (if (s.phase == "dead") 1 else 0),
    (s.frees == 1) implies (s.drops == 1 and not(s.active)),
    (s.effect == "read") implies
      (op == "enter" and owner and s.active and s.token == "registered" and not(s.latched)),
    (s.effect == "publish" or s.effect == "accept") implies
      (owner and not(s.latched) and s.phase == "ready"),
    (s.effect == "drain") implies (owner and not(s.active)),
    (s.effect == "release") implies (not(running) and s.cancels == 0),
    (s.effect == "cancelRelease") implies (owner and running and s.cancels == 1),
    (s.effect == "release" or s.effect == "cancelRelease") implies
      (op == "destroy" and owner and s.token == "drained" and s.frees == 1 and not(s.active))
  }
}
