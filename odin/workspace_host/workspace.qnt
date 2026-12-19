// Two live lifetime keys, stale key 3, two independent leases per pane.
module workspace {
  type Pane = {
    live: bool, tier: int, x: int, y: int, xInc: int, yInc: int,
    issued: int, retired: int, permitted: bool, freed: bool, imePinned: bool, bridgeGone: bool
  }
  // kind: 1 controller up, 2 child and controller up, 3 child cancel.
  // button holds raw identity; Cancel has no Up payload.
  type Terminal = { key: int, token: int, interval: int, button: int, kind: int }
  // Authorization kinds: 2 Up, 3 Cancel, 5 revoked Down, 6 live Down,
  // 7 first confirmed lifecycle revocation, awaiting strip lifecycle Cancel.
  type Authorization = { key: int, token: int, interval: int, kind: int, blocked: bool }
  type State = { panes: List[Pane], selected: int, active: bool, stopped: bool, press: int, lastPress: int, terminated: bool, held: int, token: int, offered: int, offerToken: int, lastToken: int, interval: int, queue: List[Terminal], authorization: Authorization, callbackBorrow: Authorization }
  type Effects = {
    mount: int, unmount: int, delivered: int, cancel: int, blur: int, gain: int,
    pair: int, acquired: int, pin: int, limit: bool, pressure: bool, done: int, disposition: int, acknowledge: bool, release: int, controllerUp: int, controllerCategory: int, intervalLimit: bool, terminalDelivery: int, terminalMissing: bool, offerCleanup: int
  }
  pure val rawButtons = 0.to(63)
  // Effect codes: 0 none, 1 Left, 2 Right, 3 Middle, 4 Other.
  pure def controllerCategory(raw: int): int =
    if (rawButtons.contains(raw)) (if (raw < 3) raw + 1 else 4) else 0

  pure val maxSerial = 18446744073709551615
  pure val fresh = {
    live: true, tier: 0, x: 0, y: 0, xInc: 0, yInc: 0, issued: 0, retired: 0, permitted: false, freed: false, imePinned: false, bridgeGone: true
  }
  pure val noAuthorization = { key: 0, token: 0, interval: 0, kind: 0, blocked: false }
  pure val start = { panes: [fresh, { ...fresh, bridgeGone: false }], selected: 1, active: true, stopped: false, press: 0, lastPress: 0, terminated: false,
    held: 0, token: 0, offered: 0, offerToken: 0, lastToken: 0, interval: 1, queue: [], authorization: noAuthorization, callbackBorrow: noAuthorization }
  pure val quiet = {
    mount: 0, unmount: 0, delivered: 0, cancel: 0, blur: 0, gain: 0, pair: 0, acquired: 0, pin: 0,
    limit: false, pressure: false, done: 0, disposition: 0, acknowledge: false, release: 0, controllerUp: 0, controllerCategory: 0, intervalLimit: false, terminalDelivery: 0, terminalMissing: false, offerCleanup: 0
  }
  var op: str
  var id: int
  var arg: int
  var incarnation: int
  var witness: int
  var st: State
  var prior: State
  var fx: Effects

  pure def known(i: int): bool = i == 1 or i == 2
  pure def pane(s: State, i: int): Pane = s.panes.nth(if (i == 1) 0 else 1)
  pure def live(s: State, i: int): bool = known(i) and pane(s,i).live
  pure def mounted(s: State, i: int): bool = live(s,i) and pane(s,i).tier > 0
  pure def focus(s: State): int = if (s.active and mounted(s,s.selected)) s.selected else 0
  pure def downScope(a: Authorization): bool = a.kind == 5 or a.kind == 6
  pure def inputBlocked(s: State): bool =
    s.authorization.kind != 0 or s.callbackBorrow.kind != 0
  pure def pinned(s: State, i: int): bool = s.authorization.key == i or s.callbackBorrow.key == i
  pure def countTicket(t: int): int = if (t > 0) 1 else 0
  pure def debt(p: Pane): int = countTicket(p.x) + countTicket(p.y)
  pure def expectedInc(p: Pane, n: int): int =
    if (n == 0) 0 else if (p.x == n) p.xInc else if (p.y == n) p.yInc else 0
  // 0 = pending, 1 = confirmed discard, 2 = terminal success, 3 = terminal failure.
  pure def classify(expected: int, inc: int, w: int): int =
    if (inc > 0 and expected == inc and w >= 1 and w <= 3) w else 0
  pure def eligible(p: Pane, n: int, inc: int): bool = p.live and p.tier > 0 and n == 1 and inc > 0

  pure def change(p: Pane, o: str, n: int, inc: int, w: int): Pane = {
    val disposition = if (o == "retire") classify(expectedInc(p,n),inc,w) else 0
    val a = if (disposition > 0 and n == p.x) { ...p, x: 0, xInc: 0, retired: p.retired + 1 }
      else if (disposition > 0 and n == p.y) { ...p, y: 0, yInc: 0, retired: p.retired + 1 }
      else if (o == "permit" and not(p.live)) { ...p, permitted: true }
      else if (o == "imeEnd") { ...p, imePinned: false }
      else if (o == "bridgeGone" and not(p.live) and not(p.imePinned) and n == 1)
        { ...p, bridgeGone: true }
      else if (not(p.live)) p
      else if (o == "imeBegin" and n == 1 and not(p.bridgeGone)) { ...p, imePinned: true }
      else if (o == "close") { ...p, live: false, tier: 0 }
      else if (o == "tier") { ...p, tier: n }
      else if (o == "draw" and eligible(p,n,inc) and p.issued < maxSerial and p.x == 0)
        { ...p, x: p.issued + 1, xInc: inc, issued: p.issued + 1 }
      else if (o == "draw" and eligible(p,n,inc) and p.issued < maxSerial and p.y == 0)
        { ...p, y: p.issued + 1, yInc: inc, issued: p.issued + 1 }
      else p
    a
  }
  // Inputs to down and synthetic are body-hit witnesses from the adapter.
  pure def downOk(s: State, i: int, n: int, token: int, press: int): bool =
    not(inputBlocked(s)) and s.active and press > 0 and press == s.press and not(s.terminated) and mounted(s,i) and s.held == 0 and s.offered == 0 and n == 1 and
      token > s.lastToken and token <= maxSerial

  pure def matches(s: State, i: int, token: int): bool =
    i != 0 and i == s.held and token == s.token

  // 0 declined, 1 handled/Keep, 2 Acquire, 3 Release (takes precedence).
  pure def retains(n: int): bool = n == 1 or n == 2

  pure def pairOk(s: State, i: int, n: int, endpoints: int): bool =
    s.active and mounted(s,i) and s.held != i and s.offered == 0 and not(inputBlocked(s)) and n == 1 and endpoints == 3

  pure def revoked(s: State, i: int, o: str): bool =
    not(s.active) or not(mounted(s,i)) or o == "resize"

  pure def intervalExhausted(s: State, o: str, n: int): bool =
    not(s.stopped) and s.active and o == "window" and n == 0 and s.interval == maxSerial

  pure def ticketExhausted(s: State, o: str, i: int, n: int, inc: int): bool =
    not(s.stopped) and o == "draw" and known(i) and
      eligible(pane(s,i),n,inc) and pane(s,i).issued == maxSerial

  pure def advanceCore(s: State, o: str, i: int, n: int, inc: int, w: int): State = {
    val rows = if (known(i) and (not(s.stopped) or Set("close","permit","retire","imeEnd","bridgeGone").contains(o))) s.panes.replaceAt(i - 1,change(pane(s,i),o,if (o == "imeBegin" and (focus(s) != i or inputBlocked(s))) 0 else n,inc,w)) else s.panes
    val pick = if (o == "select" and not(s.stopped) and live(s,i)) i
      else if (o == "close" and i == s.selected and live(s,i)) 0 else s.selected
    val stop = s.stopped or o == "shutdown" or intervalExhausted(s,o,n) or ticketExhausted(s,o,i,n,inc)
    val base = { ...s, panes: rows, selected: pick,
      stopped: stop,
      active: if (stop) false else if (o == "window") n == 1 else s.active }
    val reply = o == "downReply" and i != 0 and i == s.offered and inc == s.offerToken and
      s.authorization.kind == 6 and w == s.authorization.interval
    val acquire = reply and retains(n) and not(revoked(base,i,o))
    val end = not(inputBlocked(s)) and matches(s,i,inc) and (o == "up" or o == "cancel" or (o == "moveReply" and n == 3))
    val drop = revoked(base,s.held,o) or end
    val discardOffer = reply or revoked(base,s.offered,o) or
      (i == s.offered and inc == s.offerToken and o == "cancel")
    val admit = o == "down" and downOk(s,i,n,inc,w)
    { ...base,
      held: if (acquire) i else if (drop) 0 else s.held,
      token: if (acquire) inc else if (drop) 0 else s.token,
      offered: if (admit) i else if (discardOffer) 0 else s.offered,
      offerToken: if (admit) inc else if (discardOffer) 0 else s.offerToken,
      lastToken: if (admit) inc else s.lastToken }
  }

  pure def coreEffects(s: State, a: State, o: str, i: int, n: int, inc: int, w: int): Effects = {
    val p = pane(s,i)
    val q = pane(a,i)
    val keyOk = known(i) and o == "key" and not(inputBlocked(s)) and focus(s) == i
    val dragOk = not(inputBlocked(s)) and known(i) and (o == "move" or o == "up") and matches(s,i,inc)
    val deliverDown = o == "down" and downOk(s,i,n,inc,w)
    val draw = not(s.stopped) and known(i) and o == "draw" and eligible(p,n,inc)
    val disposition = if (known(i) and o == "retire") classify(expectedInc(p,n),inc,w) else 0
    { mount: if (not(mounted(s,i)) and mounted(a,i)) i else 0,
      unmount: if (mounted(s,i) and not(mounted(a,i))) i else 0,
      delivered: if (keyOk or dragOk or deliverDown) i else 0,
      cancel: if (s.held != 0 and a.held == 0 and (revoked(a,s.held,o) or o == "cancel")) s.held else 0,
      blur: if (focus(s) != focus(a)) focus(s) else 0,
      gain: if (focus(s) != focus(a)) focus(a) else 0,
      pair: if (o == "synthetic" and pairOk(s,i,n,w)) i else 0,
      acquired: if (s.held == 0 and a.held != 0) a.held else 0,
      pin: if (p.issued != q.issued) q.issued else 0,
      limit: ticketExhausted(s,o,i,n,inc),
      pressure: draw and p.issued < maxSerial and debt(p) == 2,
      done: q.retired - p.retired, disposition: disposition, acknowledge: disposition == 2,
      release: if (q.freed and not(p.freed)) i else 0, controllerUp: 0, controllerCategory: 0, intervalLimit: false, terminalDelivery: 0, terminalMissing: false, offerCleanup: 0 }
  }
  pure def offeredOrHeld(s: State, i: int, t: int): bool =
    t > 0 and (matches(s,i,t) or (i != 0 and s.offered == i and s.offerToken == t))

  pure def winner(s: State, i: int, t: int): bool =
    s.queue.foldl(false, (found, e) => found or
      (e.interval == s.interval and e.key == i and e.token == t and e.kind >= 2))

  pure def receipt(s: State, o: str, i: int, button: int, t: int): List[Terminal] = {
    val target = offeredOrHeld(s,i,t)
    val currentQueue = s.queue.select(e => e.interval == s.interval)
    val loss = o == "queueLoss" or (o == "queueUpLoss" and button != 0)
    val afterLoss = if (s.active and target and loss and not(winner(s,i,t)) and
      not(currentQueue.foldl(false, (found, e) => found or e.kind == 3)))
      currentQueue.append({ key: i, token: t, interval: s.interval, button: 0, kind: 3 }) else currentQueue
    val up = o != "queueLoss" and rawButtons.contains(button)
    val duplicate = afterLoss.foldl(false, (found, e) => found or (e.kind != 3 and e.button == button))
    val kind = if (button == 0 and target and not(winner(s,i,t))) 2 else 1
    if (s.active and up and not(duplicate))
      afterLoss.append({ key: i, token: t, interval: s.interval, button: button, kind: kind })
    else if (s.active) afterLoss else s.queue
  }

  pure def terminal(s: State, e: Terminal): { child: bool, controller: bool } = {
    val current = s.active and e.interval == s.interval
    val child = current and e.kind >= 2 and matches(s,e.key,e.token)
    { child: child, controller: current and e.kind != 3 and (e.button != 0 or s.held == 0 or child) }
  }

  action transition(o: str, i: int, n: int, inc: int, w: int): bool = {
    val e = if (st.queue.length() > 0) st.queue.nth(0)
      else { key: 0, token: 0, interval: 0, button: 0, kind: 0 }
    val plan = terminal(st,e)
    val auth = st.authorization
    val drain = o == "drainTerminal" and e.kind != 0 and auth.kind == 0 and st.callbackBorrow.kind == 0 and st.offered == 0
    val child = drain and plan.child
    val exact = auth.kind != 0 and i == auth.key and inc == auth.token and w == auth.interval
    val abandon = o == "endTerminalScope" and exact and st.callbackBorrow.kind == 0
    // Expiry closes admission in this transition, before the local abort.
    val coreOp = if (abandon) "shutdown" else if (child) (if (e.kind == 3) "cancel" else "up") else o
    val key = if (child) e.key else i
    val token = if (child) e.token else inc
    val core = advanceCore(st,coreOp,key,n,token,w)
    val receiptOp = Set("queueUp","queueUpLoss","queueLoss").contains(o)
    val begin = o == "beginPress" and st.active and st.press == 0 and st.held == 0 and st.offered == 0 and
      st.queue.length() == 0 and auth.kind == 0 and st.callbackBorrow.kind == 0 and
      inc > st.lastPress and inc <= maxSerial
    val finish = ((o == "endPress" and inc == st.press) or (o == "down" and known(i) and w == st.press)) and st.press != 0
    val clearPress = finish or not(core.active) or o == "resize"
    val terminate = receiptOp and st.press > 0 and w == st.press and
      (o == "queueLoss" or o == "queueUpLoss" or n == 0)
    val queue = if (core.stopped) [] else if (drain) st.queue.slice(1,st.queue.length())
      else if (receiptOp) receipt(st,o,i,n,inc)
      else st.queue
    val interval = if (o == "window" and n == 0 and st.active and st.interval < maxSerial)
      st.interval + 1 else st.interval
    // Callback kind 4 is an actual strip lifecycle Cancel, including a
    // Cancel substituted by controller processing during an authorized Up.
    val exactUp = exact and n == 2 and auth.kind == 2
    val liveUp = not(auth.blocked) and st.active and st.interval == auth.interval and mounted(st,i)
    val borrow = st.callbackBorrow
    // host_leave can cancel the just-confirmed capture under the same outer Down borrow.
    val nestedCancel = borrow.kind == 6 and auth.kind == 7 and n == 4 and
      borrow.key == auth.key and borrow.token == auth.token and borrow.interval == auth.interval
    val consume = o == "terminalCallback" and exact and (borrow.kind == 0 or nestedCancel) and
      ((n == 4 and Set(2,3,7).contains(auth.kind)) or (n == 3 and auth.kind == 3) or (exactUp and (auth.blocked or liveUp)))
    val cleanup = o == "downReply" and exact and auth.kind == 5
    val revokeOffer = st.offered != 0 and core.offered == 0 and
      (revoked(core,st.offered,o) or (o == "cancel" and i == st.offered and inc == st.offerToken))
    val replied = o == "downReply" and exact and auth.kind == 6
    val admitted = o == "down" and downOk(st,i,n,inc,w)
    val revokeCapture = st.held != 0 and revoked(core,st.held,o)
    val authorization = if (child)
        { key: e.key, token: e.token, interval: e.interval, kind: e.kind, blocked: false }
      else if (consume or cleanup or replied or abandon) noAuthorization
      else if (revokeCapture)
        { key: st.held, token: st.token, interval: st.interval, kind: 7, blocked: true }
      else if (admitted)
        { key: i, token: inc, interval: st.interval, kind: 6, blocked: false }
      else if (revokeOffer) { ...auth, kind: 5, blocked: true }
      else if (auth.kind != 0 and revoked(core,auth.key,o)) { ...auth, blocked: true }
      else auth
    // Settlement spends delivery authority before the component effect. The
    // same registration stays borrowed through the effect and enclosing call.
    val unwind = o == "unwindCallback" and borrow.kind != 0 and
      n == (if (downScope(borrow)) 1 else 0) and
      i == borrow.key and inc == borrow.token and w == borrow.interval
    val callbackBorrow = if (cleanup or replied or abandon or (consume and borrow.kind == 0)) auth
      else if (unwind) noAuthorization else borrow
    // Recheck at exact unwind, or when a remaining prerequisite settles later.
    val row = pane(core,key)
    val ready = not(row.live) and row.permitted and row.bridgeGone and debt(row) == 0 and
      authorization.key != key and callbackBorrow.key != key
    val panes = if (known(key) and ready and not(row.freed))
      core.panes.replaceAt(key - 1, { ...row, freed: true }) else core.panes
    val a = { ...core, panes: panes, queue: queue, interval: interval, authorization: authorization, callbackBorrow: callbackBorrow,
      press: if (clearPress) 0 else if (begin) inc else st.press,
      lastPress: if (begin) inc else st.lastPress,
      terminated: not(clearPress) and (st.terminated or terminate) }
    val f = coreEffects(st,a,coreOp,key,n,token,w)
    all { st' = a, fx' = { ...f, intervalLimit: intervalExhausted(st,o,n),
      controllerUp: if (drain and plan.controller) e.button + 1 else 0,
      controllerCategory: if (drain and plan.controller) controllerCategory(e.button) else 0,
      terminalDelivery: if (consume) (if (exactUp and liveUp) 2 else 3) else 0,
      terminalMissing: abandon, offerCleanup: if (cleanup) i else 0 } }
  }

  // Trace inputs seed the interval and an empty key-1 ledger.
  action initAt(interval: int, retiredTickets: int): bool = {
    val seeded = { ...start, interval: interval,
      panes: start.panes.replaceAt(0, { ...fresh, issued: retiredTickets, retired: retiredTickets }) }
    all {
      op' = "init", id' = 0, arg' = interval, incarnation' = retiredTickets, witness' = 0,
      st' = seeded, prior' = seeded, fx' = quiet,
    }
  }
  action init = initAt(1,0)
  action fire(o: str, i: int, n: int, inc: int, w: int): bool = {
    all { op' = o, id' = i, arg' = n, incarnation' = inc, witness' = w,
      prior' = st, transition(o,i,n,inc,w) }
  }
  action unwind(key: int, token: int, interval: int): bool =
    fire("unwindCallback",key,0,token,interval)

  // arg 1 is the adapter's observation that the enclosing strip Down call returned.
  action unwindDown(key: int, token: int, interval: int): bool =
    fire("unwindCallback",key,1,token,interval)

  action step = {
    nondet i = 0.to(3).oneOf()
    nondet b = 0.to(1).oneOf()
    nondet raw = rawButtons.union(Set(-1,64)).oneOf()
    nondet t = 0.to(2).oneOf()
    nondet w = 0.to(3).oneOf()
    nondet k = Set("move","up","cancel","key","select","moveReply").oneOf()
    nondet press = Set(0, st.press, st.lastPress + 1).oneOf()
    nondet reply = 0.to(3).oneOf()
    nondet token = Set(0, st.token, st.offerToken, st.lastToken + 1, (if (st.lastToken > 0) st.lastToken - 1 else 0)).oneOf()
    val p = pane(st,i)
    val inc = p.issued + 1
    any {
      fire("queueUp",i,raw,token,press), fire("queueUpLoss",i,raw,token,press), fire("queueLoss",i,0,token,press),
      fire("beginPress",0,0,press,0), fire("endPress",0,0,press,0), fire("shutdown",0,0,0,0),
      fire("queueUp",st.held,raw,st.token,0), fire("queueLoss",st.offered,0,st.offerToken,0),
      fire("drainTerminal",0,0,0,0),
      fire("terminalCallback",st.authorization.key,if (w >= 2) w else 4,st.authorization.token,st.authorization.interval),
      fire("terminalCallback",i,w,token,st.interval),
      fire("endTerminalScope",st.authorization.key,0,st.authorization.token,st.authorization.interval),
      fire("unwindCallback",st.callbackBorrow.key,b,st.callbackBorrow.token,st.callbackBorrow.interval),
      fire("unwindCallback",i,0,token,st.interval),
      fire(k,i,reply,token,0), fire("tier",i,t,0,0), fire("window",0,b,0,0), fire("resize",0,0,0,0),
      fire("draw",i,b,inc,0), fire("close",i,0,0,0),
      fire("retire",i,p.x,p.xInc,w), fire("retire",i,p.y,p.yInc,w),
      fire("retire",i,p.x,inc,w), fire("retire",i,p.y,inc,w),
      fire("retire",i,t,inc,w), fire("permit",i,0,0,0),
      fire("down",i,b,token,press), fire("down",i,1,st.lastToken + 1,st.press),
      fire("downReply",i,reply,token,st.interval),
      fire("downReply",st.authorization.key,reply,st.authorization.token,st.authorization.interval),
      fire("synthetic",i,b,0,w),
      fire("imeBegin",2,1,0,0), fire("imeEnd",2,0,0,0), fire("bridgeGone",2,b,0,0), fire("key",i,0,0,0), fire("draw",i,1,inc,0),
      fire("tier",i,2,0,0), fire("select",i,0,0,0),
    }
  }
  pure def valid(p: Pane, pinned: bool): bool = and {
    p.tier >= 0, p.tier <= 2, p.live or p.tier == 0, not(p.permitted) or not(p.live),
    p.issued == p.retired + debt(p), p.retired >= 0, p.issued <= maxSerial,
    p.x >= 0, p.y >= 0, p.x <= p.issued, p.y <= p.issued, p.x == 0 or p.x != p.y,
    p.xInc >= 0, p.yInc >= 0, (p.x == 0) == (p.xInc == 0), (p.y == 0) == (p.yInc == 0),
    p.freed == (not(p.live) and p.permitted and p.bridgeGone and p.issued == p.retired and not(pinned)),
  }
  val safe: bool = {
    val p = pane(prior,id)
    val q = pane(st,id)
    val accepted = op == "retire" and known(id) and arg > 0 and incarnation > 0 and
      witness >= 1 and witness <= 3 and
      ((p.x == arg and p.xInc == incarnation) or (p.y == arg and p.yInc == incarnation))
    val front = if (prior.queue.length() > 0) prior.queue.nth(0)
      else { key: 0, token: 0, interval: 0, button: 0, kind: 0 }
    val auth = prior.authorization
    val sameScope = auth.kind != 0 and id == auth.key and incarnation == auth.token and witness == auth.interval
    val upCallback = arg == 2 and auth.kind == 2 and not(auth.blocked) and prior.active and
      auth.interval == prior.interval and mounted(prior,id)
    val cancelCallback = (arg == 4 and Set(2,3,7).contains(auth.kind)) or (arg == 3 and auth.kind == 3) or
      (arg == 2 and auth.kind == 2 and auth.blocked)
    val cleanup = op == "downReply" and sameScope and auth.kind == 5
    val revokedOffer = prior.offered != 0 and
      (not(st.active) or not(mounted(st,prior.offered)) or op == "resize" or
        (op == "cancel" and id == prior.offered and incarnation == prior.offerToken))
    val replied = op == "downReply" and sameScope and auth.kind == 6
    val borrow = prior.callbackBorrow
    val nestedCancel = borrow.kind == 6 and auth.kind == 7 and arg == 4 and
      borrow.key == id and borrow.token == incarnation and borrow.interval == witness
    val consumed = op == "terminalCallback" and sameScope and (borrow.kind == 0 or nestedCancel) and
      (upCallback or cancelCallback)
    val missing = op == "endTerminalScope" and sameScope and borrow.kind == 0
    val unwound = op == "unwindCallback" and borrow.kind != 0 and
      arg == (if (borrow.kind == 5 or borrow.kind == 6) 1 else 0) and
      id == borrow.key and incarnation == borrow.token and witness == borrow.interval
    val openScope = auth.kind == 0 and borrow.kind == 0
    val draining = op == "drainTerminal" and front.kind != 0 and openScope and prior.offered == 0
    val inInterval = prior.active and front.interval == prior.interval
    val exactOwner = prior.held != 0 and front.key == prior.held and front.token == prior.token
    val childUp = draining and inInterval and exactOwner and front.kind == 2
    val childCancel = draining and inInterval and exactOwner and front.kind == 3
    val controllerUp = draining and inInterval and front.kind != 3 and
      (front.button != 0 or prior.held == 0 or childUp)
    val receiptOp = Set("queueUp","queueUpLoss","queueLoss").contains(op)
    val currentReceipts = prior.queue.select(e => e.interval == prior.interval)
    val matchingIdentity = incarnation > 0 and id != 0 and
      ((id == prior.held and incarnation == prior.token) or (id == prior.offered and incarnation == prior.offerToken))
    val hasWinner = currentReceipts.foldl(false, (found,e) =>
      found or (e.kind >= 2 and e.key == id and e.token == incarnation))
    val expectLoss = matchingIdentity and not(hasWinner) and
      (op == "queueLoss" or (op == "queueUpLoss" and arg != 0)) and
      currentReceipts.select(e => e.kind == 3).length() == 0
    val expectUp = op != "queueLoss" and rawButtons.contains(arg) and
      currentReceipts.select(e => e.kind != 3 and e.button == arg).length() == 0
    val lossEntry = { key: id, token: incarnation, interval: prior.interval, button: 0, kind: 3 }
    val upEntry = { key: id, token: incarnation, interval: prior.interval, button: arg,
      kind: if (arg == 0 and matchingIdentity and not(hasWinner)) 2 else 1 }
    val drawable = not(prior.stopped) and op == "draw" and known(id) and p.live and p.tier != 0 and arg == 1 and incarnation > 0
    and {
      valid(st.panes.nth(0),pinned(st,1)), valid(st.panes.nth(1),pinned(st,2)),
      st.selected == 0 or live(st,st.selected),
      st.held == 0 or (st.active and mounted(st,st.held)),
      st.offered == 0 or (st.active and mounted(st,st.offered) and st.held == 0),
      (st.held == 0) == (st.token == 0), (st.offered == 0) == (st.offerToken == 0),
      st.token <= st.lastToken, st.offerToken <= st.lastToken,
      st.lastToken >= prior.lastToken, st.lastToken <= maxSerial,
      known(id) or Set("init","window","resize","shutdown","beginPress","endPress","queueUp","queueUpLoss","queueLoss","drainTerminal","terminalCallback","endTerminalScope","unwindCallback").contains(op)
        or (prior == st and fx == quiet),
      fx.controllerUp == (if (controllerUp) front.button + 1 else 0),
      fx.controllerCategory == (if (not(controllerUp)) 0 else
        if (front.button == 0) 1 else if (front.button == 1) 2 else if (front.button == 2) 3 else 4),
      fx.terminalDelivery == (if (consumed) (if (upCallback) 2 else 3) else 0),
      fx.terminalMissing == missing,
      st.callbackBorrow == (if (cleanup or replied or missing or (consumed and borrow.kind == 0)) auth
        else if (unwound) noAuthorization else borrow),
      st.callbackBorrow.kind == 0 or (st.press == 0 and not(pane(st,st.callbackBorrow.key).freed) and
        (st.held == 0 or (st.callbackBorrow.kind == 6 and
          st.held == st.callbackBorrow.key and st.token == st.callbackBorrow.token)) and
        (st.authorization == noAuthorization or (st.callbackBorrow.kind == 6 and st.authorization.kind == 7 and
          st.authorization.key == st.callbackBorrow.key and st.authorization.token == st.callbackBorrow.token and
          st.authorization.interval == st.callbackBorrow.interval))),
      borrow.kind == 0 or (fx.delivered == 0 and fx.pair == 0 and fx.controllerUp == 0 and
        (fx.terminalDelivery == 0 or nestedCancel) and not(fx.terminalMissing) and fx.acquired == 0 and
        (unwound or fx.release != borrow.key)),
      fx.offerCleanup == (if (cleanup) auth.key else 0),
      not(cleanup) or (st.held == 0 and st.offered == 0 and fx.acquired == 0),
      st.authorization == (if (childUp or childCancel)
        { key: front.key, token: front.token, interval: front.interval, kind: front.kind, blocked: false }
        else if (consumed or cleanup or missing or replied) noAuthorization
        else if (prior.held != 0 and (not(st.active) or not(mounted(st,prior.held)) or op == "resize"))
          { key: prior.held, token: prior.token, interval: prior.interval, kind: 7, blocked: true }
        else if (op == "down" and fx.delivered != 0)
          { key: id, token: incarnation, interval: prior.interval, kind: 6, blocked: false }
        else if (revokedOffer) { ...auth, kind: 5, blocked: true }
        else { ...auth, blocked: auth.blocked or (auth.kind != 0 and
          (not(st.active) or not(mounted(st,auth.key)) or op == "resize")) }),
      (st.offered != 0) == (st.authorization.kind == 6),
      st.authorization.kind != 6 or (st.offered == st.authorization.key and
        st.offerToken == st.authorization.token and st.interval == st.authorization.interval and not(st.authorization.blocked)),
      st.authorization.kind == 0 or (st.held == 0 and
        st.press == 0 and st.authorization.token == st.lastToken),
      not(missing) or (st.authorization == noAuthorization and p.x == q.x and p.y == q.y and
        p.xInc == q.xInc and p.yInc == q.yInc and p.issued == q.issued and p.retired == q.retired and fx.acquired == 0),
      auth.kind != 7 or and {
        fx.delivered == 0, fx.pair == 0, fx.controllerUp == 0, fx.acquired == 0,
        st.press == 0, st.held == 0,
        consumed or missing or st.authorization == auth,
      },
      op != "beginPress" or (prior.held == 0 and auth.kind == 0 and borrow.kind == 0) or st.press == prior.press,
      op != "drainTerminal" or and {
        fx.delivered == (if (childUp) front.key else 0),
        fx.cancel == (if (childCancel) front.key else 0),
        st.held == (if (childUp or childCancel) 0 else prior.held),
        st.queue == (if (draining) prior.queue.slice(1,prior.queue.length()) else prior.queue),
      },
      fx.intervalLimit == (not(prior.stopped) and prior.active and op == "window" and
        arg == 0 and prior.interval == maxSerial),
      st.stopped == (prior.stopped or op == "shutdown" or fx.intervalLimit or fx.limit or missing),
      not(fx.intervalLimit or fx.limit) or (st.interval == prior.interval and st.panes == prior.panes),
      not(st.stopped) or (not(st.active) and st.press == 0 and st.queue.length() == 0 and
        fx.delivered == 0 and fx.pair == 0 and fx.controllerUp == 0 and fx.pin == 0),
      st.press == 0 or (st.active and st.press == st.lastPress),
      not(st.terminated) or st.press != 0,
      st.lastPress >= prior.lastPress and st.lastPress <= maxSerial,
      not(Set("queueUp","queueUpLoss","queueLoss").contains(op)) or
        st.terminated == (prior.terminated or (prior.press > 0 and witness == prior.press and
          (op != "queueUp" or arg == 0))),
      op != "down" or not(prior.terminated and witness == prior.press) or
        (fx.delivered == 0 and st.offered == 0),
      st.queue.length() <= 65,
      st.queue.foldl(Set(), (slots,e) => slots.union(Set(if (e.kind == 3) 64 else e.button))).size() == st.queue.length(),
      st.queue.foldl(true, (ok,e) => ok and
        (e.kind == 3 or (rawButtons.contains(e.button) and (e.kind == 1 or (e.button == 0 and e.kind == 2))))),
      not(receiptOp) or not(prior.active) or
        st.queue == currentReceipts.concat(if (expectLoss) [lossEntry] else [])
          .concat(if (expectUp) [upEntry] else []),
      st.interval >= 1 and st.interval <= maxSerial,
      st.interval == (if (op == "window" and arg == 0 and prior.active and prior.interval < maxSerial)
        prior.interval + 1 else prior.interval),
      fx.delivered == 0 or (mounted(prior,fx.delivered) and prior.active and
        (fx.delivered == id or childUp)),
      op != "down" or ((fx.delivered > 0) == (openScope and prior.active and prior.held == 0 and
        prior.offered == 0 and mounted(prior,id) and arg == 1 and
        prior.press != 0 and witness == prior.press and not(prior.terminated) and
        incarnation > prior.lastToken and incarnation <= maxSerial) and st.held == prior.held),
      op != "key" or (fx.delivered > 0) ==
        (openScope and prior.active and prior.selected == id and mounted(prior,id)),
      (op != "move" and op != "up") or
        (fx.delivered > 0) == (openScope and id != 0 and prior.held == id and prior.token == incarnation),
      Set("up","cancel","moveReply").contains(op) == false or prior.held == 0 or
        ((st.held == 0) == (openScope and prior.held == id and prior.token == incarnation and
          (op != "moveReply" or arg == 3))),
      fx.acquired == (if (op == "downReply" and id != 0 and id == prior.offered and
        incarnation == prior.offerToken and sameScope and auth.kind == 6 and (arg == 1 or arg == 2)) id else 0),
      fx.pair == (if (op == "synthetic" and prior.active and mounted(prior,id) and
        prior.held != id and prior.offered == 0 and openScope and arg == 1 and witness == 3) id else 0),
      op != "synthetic" or (st == prior and fx.delivered == 0),
      op != "imeBegin" or q.imePinned == (p.imePinned or
        (known(id) and openScope and prior.active and prior.selected == id and mounted(prior,id) and
          arg == 1 and not(p.bridgeGone))),
      (fx.mount > 0) == (known(id) and p.tier == 0 and q.tier > 0),
      (fx.unmount > 0) == (known(id) and p.tier > 0 and q.tier == 0),
      (fx.cancel > 0) == (prior.held > 0 and st.held == 0 and
        not(op == "up" or op == "moveReply" or childUp)),
      fx.cancel == 0 or (fx.cancel == prior.held and st.held == 0),
      fx.blur == (if (focus(prior) != focus(st)) focus(prior) else 0),
      fx.gain == (if (focus(prior) != focus(st)) focus(st) else 0),
      (fx.pin > 0) == (drawable and p.issued < maxSerial and debt(p) < 2),
      fx.limit == (drawable and p.issued == maxSerial),
      fx.pressure == (drawable and p.issued < maxSerial and debt(p) == 2),
      (fx.done == 1) == accepted,
      op != "retire" or accepted or p == q,
      fx.disposition == (if (accepted) witness else 0),
      fx.acknowledge == (accepted and witness == 2),
      q.permitted == (p.permitted or (op == "permit" and known(id) and not(p.live))),
      fx.release == (if (known(id) and not(p.freed) and not(q.live) and q.permitted and q.bridgeGone and q.retired == q.issued and not(pinned(st,id))) id else 0),
      not(q.freed) or (q.permitted and q.bridgeGone and not(q.imePinned) and debt(q) == 0),
      not(q.imePinned) or not(q.bridgeGone),
      q.bridgeGone == (p.bridgeGone or (op == "bridgeGone" and known(id) and
        not(p.live) and not(p.imePinned) and arg == 1)),
      not(p.freed) or p == q,
    }
  }

  run captureRepliesTest = init
    .then(fire("tier",1,2,0,0))
    .then(fire("beginPress",0,0,1,0)).then(fire("down",1,1,1,1))
    .expect(safe and fx.delivered == 1 and st.held == 0)
    .then(fire("downReply",1,0,1,st.interval))
    .expect(safe and st.held == 0 and st.offered == 0)
    .then(unwindDown(1,1,st.interval))
    .then(fire("beginPress",0,0,2,0)).then(fire("down",1,1,2,2))
    .then(fire("downReply",1,2,2,st.interval))
    .then(unwindDown(1,2,st.interval))
    .then(fire("move",1,0,2,0))
    .expect(safe and fx.delivered == 1)
    .then(fire("moveReply",1,3,2,0))
    .expect(safe and st.held == 0 and fx.cancel == 0)
    .then(fire("beginPress",0,0,3,0)).then(fire("down",1,1,3,3))
    .then(fire("downReply",1,1,3,st.interval))
    .then(unwindDown(1,3,st.interval))
    .then(fire("up",1,0,2,0))
    .expect(safe and st.token == 3 and fx.delivered == 0)
    .then(fire("up",1,0,3,0))
    .expect(safe and st.held == 0 and fx.delivered == 1)

  // The adapter supplies the current-pair witness in n. Re-activation
  // restores key input but cannot revalidate the previous interval.
  run syntheticActivationTest = init
    .then(fire("tier",2,2,0,0))
    .expect(st.active and st.interval == 1)
    .then(fire("window",0,0,0,0))
    .then(fire("window",0,1,0,0))
    .expect(safe and st.active and st.interval == 2)
    .then(fire("synthetic",2,if (st.interval == 1) 1 else 0,0,3))
    .expect(safe and fx.pair == 0)
    .then(fire("synthetic",2,if (st.interval == 2) 1 else 0,0,3))
    .expect(safe and fx.pair == 2)

  run syntheticEndpointsTest = init
    .then(fire("tier",1,2,0,0))
    .then(fire("tier",2,2,0,0))
    .then(fire("synthetic",2,1,0,3))
    .expect(safe and fx.pair == 2 and st.held == 0)
    .then(fire("beginPress",0,0,1,0)).then(fire("down",1,1,1,1))
    .then(fire("downReply",1,1,1,st.interval))
    .then(unwindDown(1,1,st.interval))
    .then(fire("synthetic",2,1,0,3))
    .expect(safe and fx.pair == 2 and st.token == 1)
    .then(fire("synthetic",1,1,0,3))
    .expect(safe and fx.pair == 0)
    .then(fire("synthetic",2,1,0,1))
    .expect(safe and fx.pair == 0)
    .then(fire("synthetic",2,1,0,2))
    .expect(safe and fx.pair == 0)
    .then(fire("synthetic",2,0,0,3))
    .expect(safe and fx.pair == 0)

  run releaseAfterDetachTest = init
    .then(fire("tier",2,2,0,0))
    .then(fire("select",2,0,0,0))
    .then(fire("imeBegin",2,1,0,0))
    .then(fire("close",2,0,0,0))
    .then(fire("permit",2,0,0,0))
    .then(fire("bridgeGone",2,1,0,0))
    .expect(safe and fx.release == 0 and pane(st,2).imePinned)
    .then(fire("imeEnd",2,0,0,0))
    .then(fire("bridgeGone",2,0,0,0))
    .expect(safe and fx.release == 0 and pane(st,2).permitted)
    .then(fire("bridgeGone",2,1,0,0))
    .expect(safe and fx.release == 2)
    .then(fire("bridgeGone",2,1,0,0))
    .expect(safe and fx.release == 0)

  run releaseAfterLastFrameTest = init
    .then(fire("tier",2,2,0,0))
    .then(fire("select",2,0,0,0))
    .then(fire("imeBegin",2,1,0,0))
    .then(fire("draw",2,1,7,0))
    .then(fire("close",2,0,0,0))
    .then(fire("permit",2,0,0,0))
    .then(fire("bridgeGone",2,1,0,0))
    .expect(safe and fx.release == 0 and pane(st,2).imePinned)
    .then(fire("imeEnd",2,0,0,0))
    .then(fire("bridgeGone",2,0,0,0))
    .expect(safe and fx.release == 0 and pane(st,2).permitted)
    .then(fire("bridgeGone",2,1,0,0))
    .expect(safe and fx.release == 0)
    .then(fire("retire",2,1,7,2))
    .expect(safe and fx.release == 2)
    .then(fire("retire",2,1,7,2))
    .expect(safe and fx.release == 0)

  run lastFrameBeforeDetachTest = init
    .then(fire("tier",2,2,0,0))
    .then(fire("select",2,0,0,0))
    .then(fire("imeBegin",2,1,0,0))
    .then(fire("draw",2,1,7,0))
    .then(fire("close",2,0,0,0))
    .then(fire("permit",2,0,0,0))
    .then(fire("bridgeGone",2,1,0,0))
    .expect(safe and fx.release == 0 and pane(st,2).imePinned)
    .then(fire("imeEnd",2,0,0,0))
    .then(fire("bridgeGone",2,0,0,0))
    .expect(safe and fx.release == 0 and pane(st,2).permitted)
    .then(fire("retire",2,1,7,2))
    .expect(safe and fx.release == 0)
    .then(fire("bridgeGone",2,1,0,0))
    .expect(safe and fx.release == 2)
  action drainOne = fire("drainTerminal",0,0,0,0)

  run busyMiddleUpTest = init
    .then(fire("tier",1,2,0,0)).then(fire("beginPress",0,0,1,0)).then(fire("down",1,1,1,1))
    .then(fire("queueUp",1,2,1,0)).expect(safe and fx == quiet and st.queue.length() == 1)
    .then(fire("queueUp",0,2,0,0)).expect(safe and fx == quiet and st.queue == prior.queue)
    .then(drainOne).expect(safe and fx == quiet and st.queue == prior.queue)
    .then(fire("downReply",1,1,1,1))
    .then(drainOne).expect(safe and fx == quiet and st.queue == prior.queue)
    .then(unwindDown(1,1,1))
    .then(drainOne).expect(safe and fx.controllerUp == 3 and fx.controllerCategory == 3 and st.held == 1)
    .then(drainOne).expect(safe and fx == quiet and st.queue.length() == 0)

  run distinctRawOtherUpTest = init
    .then(fire("queueUp",0,-1,0,0)).expect(safe and fx == quiet and st.queue.length() == 0)
    .then(fire("queueUp",0,64,0,0)).expect(safe and fx == quiet and st.queue.length() == 0)
    .then(fire("queueUp",0,3,0,0))
    .then(fire("queueUp",0,63,0,0))
    .then(fire("queueUp",0,3,0,0)).expect(safe and fx == quiet and st.queue == prior.queue and st.queue.length() == 2)
    .then(drainOne).expect(safe and fx.controllerUp == 4 and fx.controllerCategory == 4)
    .then(drainOne).expect(safe and fx.controllerUp == 64 and fx.controllerCategory == 4)
    .then(drainOne).expect(safe and fx == quiet and st.queue.length() == 0)

  run foreignUpWithPrimaryLossTest = init
    .then(fire("tier",1,2,0,0)).then(fire("beginPress",0,0,1,0)).then(fire("down",1,1,1,1))
    .then(fire("downReply",1,1,1,1)).then(unwindDown(1,1,1))
    .then(fire("queueUpLoss",1,2,1,0)).expect(safe and fx == quiet and st.queue.length() == 2)
    .then(drainOne).expect(safe and fx.cancel == 1 and fx.controllerUp == 0 and st.queue.length() == 1)
    .then(fire("terminalCallback",1,3,1,1)).expect(safe and fx.terminalDelivery == 3)
    .then(drainOne).expect(safe and fx == quiet and st.queue == prior.queue)
    .then(unwind(1,1,1))
    .then(drainOne).expect(safe and fx.controllerUp == 3 and fx.controllerCategory == 3 and fx.terminalDelivery == 0)
    .then(drainOne).expect(safe and fx == quiet and st.queue.length() == 0)
    // A new capture lost without a valid Up has no controller obligation.
    .then(fire("beginPress",0,0,2,0)).then(fire("down",1,1,2,2))
    .then(fire("downReply",1,1,2,1)).then(unwindDown(1,2,1))
    .then(fire("queueLoss",1,0,2,0)).expect(safe and fx == quiet and st.queue.length() == 1)
    .then(drainOne).expect(safe and fx.cancel == 1 and fx.controllerUp == 0 and st.queue.length() == 0)
    .then(fire("terminalCallback",1,3,2,1)).expect(safe and fx.terminalDelivery == 3 and fx.controllerUp == 0)
    .then(unwind(1,2,1)).expect(safe and fx == quiet)
    .then(drainOne).expect(safe and fx == quiet and st.queue.length() == 0)

  run upBeforeForeignLossTest = init
    .then(fire("tier",1,2,0,0)).then(fire("beginPress",0,0,1,0)).then(fire("down",1,1,1,1)).then(fire("downReply",1,1,1,st.interval))
    .then(unwindDown(1,1,st.interval))
    .then(fire("queueUp",1,0,1,0))
    .then(fire("queueUpLoss",1,1,1,0))
    .then(drainOne).expect(safe and fx.delivered == 1 and fx.cancel == 0 and fx.controllerUp == 1 and st.held == 0)
    .then(fire("terminalCallback",1,2,1,1)).expect(safe and fx.terminalDelivery == 2)
    .then(unwind(1,1,1)).expect(safe and fx == quiet)
    .then(fire("terminalCallback",1,2,1,1)).expect(safe and fx == quiet)
    .then(drainOne).expect(safe and fx.delivered == 0 and fx.cancel == 0 and fx.controllerUp == 2)

  run lossBeforeUpTest = init
    .then(fire("tier",1,2,0,0)).then(fire("beginPress",0,0,1,0)).then(fire("down",1,1,1,1)).then(fire("downReply",1,1,1,st.interval))
    .then(unwindDown(1,1,st.interval))
    .then(fire("queueUpLoss",1,1,1,0))
    .then(fire("queueUp",1,0,1,0))
    .then(drainOne).expect(safe and fx.cancel == 1 and fx.delivered == 0 and fx.controllerUp == 0 and st.held == 0)
    .then(fire("terminalCallback",1,2,1,1)).expect(safe and fx == quiet and st.authorization.kind == 3)
    .then(fire("terminalCallback",1,3,1,1)).expect(safe and fx.terminalDelivery == 3)
    .then(unwind(1,1,1)).expect(safe and fx == quiet)
    .then(drainOne).expect(safe and fx.delivered == 0 and fx.cancel == 0 and fx.controllerUp == 2)
    .then(drainOne).expect(safe and fx.delivered == 0 and fx.cancel == 0 and fx.controllerUp == 1)

  run blurBeforeDrainTest = init
    .then(fire("tier",1,2,0,0)).then(fire("beginPress",0,0,1,0)).then(fire("down",1,1,1,1)).then(fire("downReply",1,1,1,st.interval))
    .then(unwindDown(1,1,st.interval))
    .then(fire("queueUp",1,0,1,0))
    .then(fire("window",0,0,0,0)).expect(safe and fx.cancel == 1)
    .then(fire("terminalCallback",1,4,1,1)).expect(safe and fx.terminalDelivery == 3)
    .then(unwind(1,1,1)).expect(safe and fx == quiet)
    .then(fire("window",0,1,0,0))
    .then(drainOne).expect(safe and fx.delivered == 0 and fx.cancel == 0 and fx.controllerUp == 0)

  // Inject recapture at the portable boundary to test the stale-record defense.
  run replacementBeforeDrainTest = init
    .then(fire("tier",1,2,0,0)).then(fire("beginPress",0,0,1,0))
    .then(fire("down",1,1,1,1)).then(fire("downReply",1,1,1,st.interval))
    .then(unwindDown(1,1,st.interval))
    .then(fire("resize",0,0,0,0)).expect(safe and fx.cancel == 1 and fx.terminalDelivery == 0)
    .then(fire("terminalCallback",1,4,1,1)).expect(safe and fx.terminalDelivery == 3)
    .then(unwind(1,1,1)).expect(safe and fx == quiet)
    .then(fire("beginPress",0,0,2,0))
    .then(fire("queueUp",1,0,1,1))
    .then(fire("down",1,1,2,2)).then(fire("downReply",1,1,2,st.interval))
    .then(unwindDown(1,2,st.interval))
    .then(drainOne).expect(safe and st.token == 2 and fx.delivered == 0 and fx.cancel == 0 and fx.controllerUp == 0)

  run resizeBeforeDrainTest = init
    .then(fire("tier",1,2,0,0)).then(fire("beginPress",0,0,1,0)).then(fire("down",1,1,1,1)).then(fire("downReply",1,1,1,st.interval))
    .then(unwindDown(1,1,st.interval))
    .then(fire("queueUp",1,0,1,0))
    .then(fire("resize",0,0,0,0)).expect(safe and fx.cancel == 1 and fx.terminalDelivery == 0)
    .then(fire("terminalCallback",1,4,1,1)).expect(safe and fx.terminalDelivery == 3)
    .then(unwind(1,1,1)).expect(safe and fx == quiet)
    .then(drainOne).expect(safe and fx.delivered == 0 and fx.cancel == 0 and fx.controllerUp == 1)

  run focusOnlyThenFreshPressTest = init
    .then(fire("tier",1,2,0,0)).then(fire("tier",2,2,0,0))
    .then(fire("select",2,0,0,0))
    .then(fire("beginPress",0,0,1,0))
    .then(fire("down",3,1,1,1)).expect(safe and fx == quiet and st.press == 1).then(fire("down",2,0,1,1))
    .expect(safe and st.selected == 2 and st.offered == 0 and fx.delivered == 0)
    .then(fire("beginPress",0,0,2,0)).then(fire("down",2,1,2,2))
    .expect(safe and st.offered == 2 and fx.delivered == 2)

  run controllerPhaseUpTest = init
    .then(fire("tier",1,2,0,0))
    .then(fire("beginPress",0,0,1,0))
    .then(fire("queueUp",0,0,0,1))
    .expect(safe and st.terminated and st.queue.length() == 1)
    .then(fire("down",1,1,1,1))
    .expect(safe and fx.delivered == 0 and st.offered == 0)
    .then(drainOne).expect(safe and fx.delivered == 0 and fx.controllerUp == 1)
    .then(fire("beginPress",0,0,2,0)).then(fire("down",1,1,2,2))
    .expect(safe and fx.delivered == 1 and st.offered == 1)

  run controllerPhaseLossOnlyTest = init
    .then(fire("tier",1,2,0,0))
    .then(fire("beginPress",0,0,1,0))
    .then(fire("queueLoss",0,0,0,1))
    .expect(safe and st.terminated and st.queue.length() == 0)
    .then(fire("down",1,1,1,1))
    .expect(safe and fx.delivered == 0 and st.offered == 0 and st.queue.length() == 0)
    .then(drainOne).expect(safe and fx == quiet)

  run controllerPhaseLossThenUpTest = init
    .then(fire("tier",1,2,0,0))
    .then(fire("beginPress",0,0,1,0))
    .then(fire("queueLoss",0,0,0,1))
    .expect(safe and st.terminated and st.queue.length() == 0)
    .then(fire("queueUp",0,0,0,1))
    .then(fire("down",1,1,1,1))
    .expect(safe and fx.delivered == 0 and st.offered == 0)
    .then(drainOne).expect(safe and fx.delivered == 0 and fx.controllerUp == 1)
    .then(fire("beginPress",0,0,2,0))
    .then(fire("queueLoss",0,0,0,1)).expect(safe and not(st.terminated))
    .then(fire("down",1,1,2,2))
    .expect(safe and fx.delivered == 1 and st.offered == 1)

  run paneRemovalBeforeDrainTest = init
    .then(fire("tier",1,2,0,0)).then(fire("beginPress",0,0,1,0))
    .then(fire("down",1,1,1,1)).then(fire("downReply",1,1,1,st.interval))
    .then(unwindDown(1,1,st.interval))
    .then(fire("queueUp",1,0,1,0))
    .then(fire("close",1,0,0,0)).expect(safe and fx.cancel == 1)
    .then(fire("terminalCallback",1,4,1,1)).expect(safe and fx.terminalDelivery == 3)
    .then(unwind(1,1,1)).expect(safe and fx == quiet)
    .then(drainOne).expect(safe and fx.delivered == 0 and fx.controllerUp == 1)

  run shutdownBeforeDrainTest = init
    .then(fire("tier",1,2,0,0)).then(fire("draw",1,1,7,0))
    .then(fire("beginPress",0,0,1,0)).then(fire("down",1,1,1,1))
    .then(fire("downReply",1,1,1,st.interval))
    .then(unwindDown(1,1,st.interval))
    .then(fire("queueLoss",1,0,1,0)).then(fire("queueUp",1,0,1,0))
    .expect(safe and st.queue.length() == 2)
    .then(fire("shutdown",0,0,0,0))
    .expect(safe and fx.cancel == 1 and st.queue.length() == 0 and debt(pane(st,1)) == 1)
    .then(fire("shutdown",0,0,0,0)).expect(safe and fx == quiet)
    .then(fire("terminalCallback",1,4,1,1)).expect(safe and fx.terminalDelivery == 3)
    .then(unwind(1,1,1)).expect(safe and fx == quiet)
    .then(fire("window",0,1,0,0)).expect(safe and not(st.active))
    .then(fire("queueUp",1,0,1,0)).then(fire("queueLoss",1,0,1,0))
    .then(drainOne).expect(safe and fx == quiet and st.queue.length() == 0)
    .then(fire("beginPress",0,0,2,0)).then(fire("down",1,1,2,2))
    .expect(safe and st.press == 0 and st.offered == 0 and fx == quiet)
    .then(fire("key",1,0,0,0)).expect(safe and fx == quiet)
    .then(fire("synthetic",1,1,0,3)).expect(safe and fx == quiet)
    .then(fire("draw",1,1,8,0)).expect(safe and fx == quiet and debt(pane(st,1)) == 1)
    .then(fire("close",1,0,0,0)).expect(safe and fx.release == 0)
    .then(fire("permit",1,0,0,0)).expect(safe and fx.release == 0)
    .then(fire("retire",1,1,7,2)).expect(safe and fx.done == 1 and fx.release == 1)
    .then(fire("retire",1,1,7,2)).expect(safe and fx == quiet)

  run intervalExhaustionTest = initAt(maxSerial,0)
    .expect(safe and st.active and not(st.stopped) and st.interval == maxSerial)
    .then(fire("tier",1,2,0,0)).then(fire("draw",1,1,7,0))
    .then(fire("beginPress",0,0,1,0)).then(fire("down",1,1,1,1))
    .then(fire("downReply",1,1,1,st.interval))
    .then(unwindDown(1,1,st.interval))
    .then(fire("queueLoss",1,0,1,0)).then(fire("queueUp",1,0,1,0))
    .expect(safe and st.queue.length() == 2)
    .then(fire("window",0,0,0,0))
    .expect(safe and st.stopped and fx.intervalLimit and fx.cancel == 1 and
      st.queue.length() == 0 and debt(pane(st,1)) == 1)
    .then(fire("terminalCallback",1,4,1,maxSerial)).expect(safe and fx.terminalDelivery == 3)
    .then(unwind(1,1,maxSerial)).expect(safe and fx == quiet)
    .then(fire("window",0,1,0,0)).expect(safe and not(st.active) and fx == quiet)
    .then(fire("window",0,0,0,0)).expect(safe and fx == quiet)
    .then(fire("queueUp",1,0,1,0)).then(drainOne)
    .expect(safe and st.queue.length() == 0 and fx == quiet)
    .then(fire("beginPress",0,0,2,0)).then(fire("down",1,1,2,2))
    .expect(safe and st.press == 0 and st.offered == 0 and fx == quiet)
    .then(fire("key",1,0,0,0)).expect(safe and fx == quiet)
    .then(fire("synthetic",1,1,0,3)).expect(safe and fx == quiet)
    .then(fire("draw",1,1,8,0)).expect(safe and fx == quiet and debt(pane(st,1)) == 1)
    .then(fire("close",1,0,0,0)).expect(safe and fx.release == 0)
    .then(fire("permit",1,0,0,0)).expect(safe and fx.release == 0)
    .then(fire("retire",1,1,7,2)).expect(safe and fx.done == 1 and fx.release == 1)
    .then(fire("retire",1,1,7,2)).expect(safe and fx == quiet)

  run ticketExhaustionTest = initAt(1,maxSerial - 1)
    .expect(safe and st.active and fx == quiet and debt(pane(st,1)) == 0)
    .then(fire("tier",1,2,0,0)).then(fire("tier",2,2,0,0))
    .then(fire("draw",2,1,4,0)).then(fire("draw",2,1,5,0))
    .then(fire("draw",2,1,6,0))
    .expect(safe and fx.pressure and not(fx.limit) and st.active and not(st.stopped))
    .then(fire("draw",1,1,7,0))
    .expect(safe and fx.pin == maxSerial and st.active and debt(pane(st,1)) == 1)
    .then(fire("beginPress",0,0,1,0)).then(fire("down",1,1,1,1))
    .then(fire("downReply",1,1,1,st.interval)).then(unwindDown(1,1,st.interval)).then(fire("queueUp",1,0,1,0))
    .expect(safe and st.held == 1 and st.queue.length() == 1)
    .then(fire("draw",1,1,8,0))
    .expect(safe and fx.limit and not(fx.pressure) and st.stopped and
      fx.cancel == 1 and fx.blur == 1 and st.queue.length() == 0 and st.panes == prior.panes)
    .then(fire("terminalCallback",1,4,1,1)).expect(safe and fx.terminalDelivery == 3)
    .then(unwind(1,1,1)).expect(safe and fx == quiet)
    .then(fire("window",0,1,0,0)).expect(safe and not(st.active) and fx == quiet)
    .then(fire("key",1,0,0,0)).expect(safe and fx == quiet)
    .then(fire("retire",2,1,4,2)).expect(safe and fx.done == 1 and fx.release == 0)
    .then(fire("draw",2,1,9,0)).expect(safe and fx == quiet and debt(pane(st,2)) == 1)
    .then(fire("draw",1,1,9,0)).expect(safe and fx == quiet)
    .then(fire("close",1,0,0,0)).expect(safe and fx.release == 0)
    .then(fire("permit",1,0,0,0)).expect(safe and fx.release == 0)
    .then(fire("retire",1,maxSerial,8,2)).expect(safe and fx == quiet and debt(pane(st,1)) == 1)
    .then(fire("retire",1,maxSerial,7,2))
    .expect(safe and fx.done == 1 and fx.acknowledge and fx.release == 1 and
      pane(st,1).retired == maxSerial)
    .then(fire("retire",1,maxSerial,7,2)).expect(safe and fx == quiet)

  run lifecycleDuringTerminalDispatchTest = init
    .then(fire("tier",1,2,0,0)).then(fire("beginPress",0,0,1,0))
    .then(fire("down",1,1,1,1)).then(fire("downReply",1,1,1,st.interval))
    .then(unwindDown(1,1,st.interval))
    .then(fire("queueUp",1,0,1,0)).then(drainOne)
    .expect(safe and st.held == 0 and fx.controllerUp == 1 and st.authorization.kind == 2)
    .then(fire("window",0,0,0,0)).expect(safe and st.authorization.blocked)
    .then(fire("terminalCallback",1,2,2,1)).expect(safe and fx == quiet)
    .then(fire("terminalCallback",1,4,1,2)).expect(safe and fx == quiet)
    .then(fire("terminalCallback",1,4,1,1)).expect(safe and fx.terminalDelivery == 3)
    .then(unwind(1,1,1)).expect(safe and fx == quiet)
    .then(fire("endTerminalScope",1,0,1,1)).expect(safe and fx == quiet)
    .then(fire("window",0,1,0,0)).then(fire("beginPress",0,0,2,0))
    .then(fire("down",1,1,2,2)).then(fire("downReply",1,1,2,st.interval))
    .then(unwindDown(1,2,st.interval))
    .then(fire("terminalCallback",1,2,1,1)).expect(safe and fx == quiet and st.token == 2)
    .then(fire("queueLoss",1,0,2,0)).then(drainOne)
    .then(fire("endTerminalScope",1,0,2,2)).expect(safe and fx.terminalMissing and st.stopped and st.authorization == noAuthorization)
    .then(fire("terminalCallback",1,3,2,2)).expect(safe and fx == quiet)
    .then(unwind(1,2,2)).expect(safe and fx == quiet)

  action authorizeUp(press: int, token: int): bool =
    fire("beginPress",0,0,press,0)
      .then(fire("down",1,1,token,press)).then(fire("downReply",1,1,token,st.interval))
      .then(unwindDown(1,token,st.interval))
      .then(fire("queueUp",1,0,token,0)).then(drainOne)
      .expect(safe and st.held == 0 and fx.controllerUp == 1 and st.authorization.kind == 2)

  action expectRevokedUp(token: int, savedInterval: int): bool =
    fire("terminalCallback",1,2,token,savedInterval)
      .expect(safe and fx.terminalDelivery == 3 and fx.controllerUp == 0 and st.authorization == noAuthorization)
      .then(fire("terminalCallback",1,4,token,savedInterval)).expect(safe and fx == quiet)
      .then(fire("endTerminalScope",1,0,token,savedInterval)).expect(safe and fx == quiet)
      .then(unwind(1,token,savedInterval)).expect(safe and fx == quiet)

  run busyRevocationDuringUpTest = init
    .then(fire("tier",1,2,0,0)).then(authorizeUp(1,1))
    .then(fire("window",0,0,0,0)).expect(safe and st.authorization.blocked and st.interval == 2)
    .then(expectRevokedUp(1,1))
    .then(fire("window",0,1,0,0)).then(authorizeUp(2,2))
    .then(fire("resize",0,0,0,0)).expect(safe and st.authorization.blocked and st.interval == 2)
    .then(expectRevokedUp(2,2))
    .then(authorizeUp(3,3))
    .then(fire("shutdown",0,0,0,0)).expect(safe and st.authorization.blocked and st.stopped)
    .then(expectRevokedUp(3,2))

  action tryScopedInput = fire("key",2,0,0,0)
    .expect(safe and fx == quiet and st == prior)
    .then(fire("synthetic",2,1,0,3)).expect(safe and fx == quiet and st == prior)
    .then(fire("imeBegin",2,1,0,0)).expect(safe and fx == quiet and st == prior and not(pane(st,2).imePinned))

  action pendingTerminalInputGate(loss: bool): bool = init
    .then(fire("tier",1,2,0,0)).then(fire("tier",2,2,0,0))
    .then(fire("select",2,0,0,0))
    .then(fire("beginPress",0,0,1,0))
    .then(fire("down",1,1,1,1)).then(fire("downReply",1,1,1,1)).then(unwindDown(1,1,1))
    .then(if (loss) fire("queueLoss",1,0,1,0) else fire("queueUp",1,0,1,0))
    .then(drainOne).expect(safe and st.authorization.kind == (if (loss) 3 else 2) and
      not(st.authorization.blocked) and fx.controllerUp == (if (loss) 0 else 1))
    .then(tryScopedInput)
    .then(fire("resize",0,0,0,0)).expect(safe and st.active and focus(st) == 2 and
      st.authorization.blocked and st.callbackBorrow == noAuthorization)
    .then(tryScopedInput)
    .then(fire("queueUp",0,1,0,0)).expect(safe and fx == quiet and st.queue.length() == 1)
    .then(drainOne).expect(safe and fx == quiet and st == prior)
    .then(fire("terminalCallback",1,if (loss) 3 else 2,1,1))
    .expect(safe and fx.terminalDelivery == 3 and fx.controllerUp == 0 and
      st.authorization == noAuthorization and st.callbackBorrow == prior.authorization)
    .then(tryScopedInput)
    .then(fire("terminalCallback",1,if (loss) 3 else 2,1,1)).expect(safe and fx == quiet and st == prior)
    .then(drainOne).expect(safe and fx == quiet and st == prior)
    .then(unwind(1,1,2)).expect(safe and fx == quiet and st == prior)
    .then(tryScopedInput)
    .then(unwind(1,1,1)).expect(safe and fx == quiet and st.callbackBorrow == noAuthorization)
    .then(unwind(1,1,1)).expect(safe and fx == quiet and st == prior)
    .then(drainOne).expect(safe and fx.controllerUp == 2 and fx.terminalDelivery == 0 and st.queue.length() == 0)
    .then(fire("key",2,0,0,0)).expect(safe and fx.delivered == 2)
    .then(fire("synthetic",2,1,0,3)).expect(safe and fx.pair == 2)
    .then(fire("imeBegin",2,1,0,0)).expect(safe and pane(st,2).imePinned)
    .then(fire("imeEnd",2,0,0,0)).expect(safe and not(pane(st,2).imePinned))

  run pendingUpInputGateTest = pendingTerminalInputGate(false)
  run pendingLossCancelInputGateTest = pendingTerminalInputGate(true)

  run revokedProvisionalDownTest = init
    .then(fire("tier",1,2,0,0)).then(fire("beginPress",0,0,1,0))
    .then(fire("down",1,1,1,1)).expect(safe and fx.delivered == 1 and st.held == 0)
    .then(fire("window",0,0,0,0))
    .expect(safe and st.offered == 0 and st.authorization.kind == 5 and fx.offerCleanup == 0)
    .then(fire("downReply",1,2,1,2)).expect(safe and fx == quiet and st.authorization.kind == 5)
    .then(fire("downReply",1,2,1,1))
    .expect(safe and fx.offerCleanup == 1 and fx.acquired == 0 and st.authorization == noAuthorization)
    .then(unwindDown(1,1,1))
    .then(fire("endTerminalScope",1,0,1,1)).expect(safe and fx == quiet)
    .then(fire("window",0,1,0,0)).then(fire("beginPress",0,0,2,0))
    .then(fire("down",1,1,2,2)).expect(safe and fx.delivered == 1)
    .then(fire("cancel",1,0,2,0))
    .expect(safe and st.offered == 0 and st.authorization.kind == 5 and fx.offerCleanup == 0)
    .then(fire("window",0,0,0,0))
    .then(fire("terminalCallback",1,4,2,2)).expect(safe and fx == quiet and st.authorization.kind == 5)
    .then(fire("downReply",1,2,2,2))
    .expect(safe and fx.offerCleanup == 1 and fx.acquired == 0 and st.authorization == noAuthorization)
    .then(unwindDown(1,2,2))
    .then(fire("window",0,1,0,0)).then(fire("beginPress",0,0,3,0))
    .then(fire("down",1,1,3,3)).then(fire("downReply",1,2,3,st.interval))
    .expect(safe and st.token == 3 and fx.acquired == 1)
    .then(unwindDown(1,3,st.interval))
    .then(fire("downReply",1,2,2,2)).expect(safe and fx == quiet and st.token == 3)
    .then(fire("terminalCallback",1,4,2,2)).expect(safe and fx == quiet and st.token == 3)

  run sameButtonRecoveryTest = init
    .then(fire("tier",1,2,0,0)).then(fire("beginPress",0,0,1,0))
    .then(fire("down",1,1,1,1)).then(fire("downReply",1,1,1,st.interval))
    .then(unwindDown(1,1,st.interval))
    .then(fire("beginPress",0,0,2,0)).expect(safe and st.press == 0 and st.lastPress == 1)
    .then(fire("cancel",1,0,1,0)).expect(safe and fx.cancel == 1)
    .then(fire("queueUp",0,0,0,0))
    .then(fire("down",1,1,2,0)).expect(safe and fx == quiet and st.offered == 0)
    .then(drainOne).expect(safe and fx.controllerUp == 1 and st.authorization == noAuthorization)
    .then(fire("beginPress",0,0,2,0)).then(fire("down",1,1,3,2))
    .then(fire("downReply",1,1,3,st.interval))
    .then(unwindDown(1,3,st.interval))
    .then(fire("terminalCallback",1,2,1,1)).expect(safe and fx == quiet and st.token == 3)

  run confirmedResizeSettlementTest = init
    .then(fire("tier",1,2,0,0)).then(fire("beginPress",0,0,1,0))
    .then(fire("down",1,1,1,1)).then(fire("downReply",1,2,1,1))
    .then(unwindDown(1,1,1))
    .then(fire("queueUp",1,0,1,0))
    .then(fire("resize",0,0,0,0))
    .expect(safe and st.held == 0 and st.authorization.kind == 7 and fx.cancel == 1 and fx.terminalDelivery == 0)
    .then(fire("resize",0,0,0,0)).expect(safe and fx == quiet and st.authorization.kind == 7)
    .then(drainOne).expect(safe and fx == quiet and st.queue.length() == 1)
    .then(fire("synthetic",1,1,0,3)).expect(safe and fx == quiet)
    .then(fire("terminalCallback",1,4,2,1)).expect(safe and fx == quiet)
    .then(fire("terminalCallback",1,2,1,1)).expect(safe and fx == quiet)
    .then(fire("terminalCallback",1,4,1,1))
    .expect(safe and fx.terminalDelivery == 3 and st.authorization == noAuthorization)
    .then(fire("terminalCallback",1,4,1,1)).expect(safe and fx == quiet)
    .then(fire("key",1,0,0,0)).expect(safe and fx == quiet)
    .then(fire("synthetic",1,1,0,3)).expect(safe and fx == quiet)
    .then(fire("beginPress",0,0,2,0)).expect(safe and st.press == 0 and fx == quiet)
    .then(unwind(1,1,2)).expect(safe and st.callbackBorrow == prior.callbackBorrow and fx == quiet)
    .then(drainOne).expect(safe and fx == quiet and st.queue.length() == 1)
    .then(unwind(1,1,1)).expect(safe and st.callbackBorrow == noAuthorization and fx == quiet)
    .then(drainOne).expect(safe and fx.controllerUp == 1 and fx.terminalDelivery == 0)
    .then(fire("key",1,0,0,0)).expect(safe and fx.delivered == 1)
    .then(fire("beginPress",0,0,2,0)).then(fire("down",1,1,2,2))
    .then(fire("downReply",1,2,2,1)).expect(safe and st.token == 2)
    .then(unwindDown(1,2,1))
    .then(fire("endTerminalScope",1,0,2,1)).expect(safe and fx == quiet and st.token == 2)
    .then(fire("terminalCallback",1,4,1,1)).expect(safe and fx == quiet and st.token == 2)

  action confirmedMoveWithDebt = init
    .then(fire("tier",1,2,0,0)).then(fire("draw",1,1,7,0))
    .then(fire("beginPress",0,0,1,0)).then(fire("down",1,1,1,1))
    .then(fire("downReply",1,2,1,1)).then(unwindDown(1,1,1)).then(fire("move",1,0,1,0))
    .expect(safe and st.held == 1 and fx.delivered == 1)

  val checkLifecycleRequest = st.authorization.kind == 7 and
    st.authorization.key == 1 and st.authorization.token == 1 and st.authorization.interval == 1 and
    st.held == 0 and fx.cancel == 1 and fx.terminalDelivery == 0 and debt(pane(st,1)) == 1

  // Same saved tuple, but the callback comes from the loss-driven path.
  action refuseWrongOrigin = fire("terminalCallback",1,3,1,1)
    .expect(safe and fx == quiet and st.authorization == prior.authorization and
      st.authorization.kind == 7 and st.callbackBorrow == noAuthorization)

  action settleLifecycle = fire("terminalCallback",1,4,1,1)
    .expect(safe and fx.terminalDelivery == 3 and st.authorization == noAuthorization and
      st.callbackBorrow == prior.authorization and debt(pane(st,1)) == 1)
    .then(fire("terminalCallback",1,4,1,1)).expect(safe and fx == quiet)
    .then(unwind(1,1,1)).expect(safe and fx == quiet)

  action releaseAfterLifecycle = fire("close",1,0,0,0)
    .then(fire("permit",1,0,0,0)).expect(safe and fx.release == 0 and debt(pane(st,1)) == 1)
    .then(fire("retire",1,1,7,2)).expect(safe and fx.done == 1 and fx.release == 1)
    .then(fire("retire",1,1,7,2)).expect(safe and fx == quiet)

  run confirmedBusyBlurTest = confirmedMoveWithDebt
    .then(fire("window",0,0,0,0)).expect(safe and checkLifecycleRequest and st.interval == 2)
    .then(fire("moveReply",1,3,1,0)).expect(safe and fx == quiet and st.authorization.kind == 7)
    .then(fire("queueUp",0,0,0,0))
    .then(settleLifecycle).then(releaseAfterLifecycle)

  run confirmedBusyCloseTest = confirmedMoveWithDebt
    .then(fire("shutdown",0,0,0,0)).expect(safe and checkLifecycleRequest and st.stopped)
    .then(settleLifecycle).then(releaseAfterLifecycle)

  action closeWithEarlyPermission = confirmedMoveWithDebt
    .then(fire("close",1,0,0,0)).expect(safe and checkLifecycleRequest)
    .then(fire("permit",1,0,0,0)).expect(safe and fx.release == 0 and pane(st,1).permitted)

  action lastRetirementWhilePinned = fire("retire",1,1,7,2)
    .expect(safe and fx.done == 1 and fx.release == 0 and debt(pane(st,1)) == 0)

  run permissionBeforeCancelTest = closeWithEarlyPermission
    .then(lastRetirementWhilePinned)
    .then(refuseWrongOrigin)
    .then(fire("terminalCallback",1,4,1,1))
    .expect(safe and fx.terminalDelivery == 3 and not(fx.terminalMissing) and fx.release == 0 and
      st.authorization == noAuthorization and st.callbackBorrow == prior.authorization)
    .then(fire("permit",1,0,0,0)).expect(safe and fx == quiet)
    .then(fire("terminalCallback",1,4,1,1)).expect(safe and fx == quiet)
    .then(unwind(1,2,1)).expect(safe and fx == quiet)
    .then(unwind(1,1,1)).expect(safe and fx.release == 1)
    .then(unwind(1,1,1)).expect(safe and fx == quiet)

  action expireLifecycle = fire("endTerminalScope",1,0,1,1)
    .expect(safe and fx.terminalMissing and fx.terminalDelivery == 0 and fx.release == 0 and st.stopped and
      st.authorization == noAuthorization and st.callbackBorrow == prior.authorization)
    .then(fire("endTerminalScope",1,0,1,1)).expect(safe and fx == quiet)
    .then(fire("terminalCallback",1,4,1,1)).expect(safe and fx == quiet)

  run permissionBeforeExpiryTest = closeWithEarlyPermission
    .then(lastRetirementWhilePinned).then(expireLifecycle)
    .then(fire("permit",1,0,0,0)).expect(safe and fx == quiet)
    .then(unwind(1,1,1)).expect(safe and fx.release == 1 and st.stopped)
    .then(unwind(1,1,1)).expect(safe and fx == quiet)

  run expiryBeforeLastRetirementTest = closeWithEarlyPermission
    .then(expireLifecycle)
    .then(unwind(1,1,1)).expect(safe and fx == quiet and debt(pane(st,1)) == 1)
    .then(fire("retire",1,1,7,2)).expect(safe and fx.done == 1 and fx.release == 1)
    .then(fire("retire",1,1,7,2)).expect(safe and fx == quiet)

  run confirmedOffscreenSettlementTest = confirmedMoveWithDebt
    .then(fire("tier",1,0,0,0)).expect(safe and checkLifecycleRequest and fx.unmount == 1)
    .then(fire("queueUp",0,0,0,0))
    .then(drainOne).expect(safe and fx == quiet and st.queue.length() == 1)
    .then(fire("terminalCallback",1,2,1,1)).expect(safe and fx == quiet)
    .then(refuseWrongOrigin)
    .then(drainOne).expect(safe and fx == quiet and st.queue == prior.queue)
    .then(settleLifecycle)
    .then(drainOne).expect(safe and fx.controllerUp == 1 and fx.terminalDelivery == 0)
    .then(releaseAfterLifecycle)

  run confirmedBlurThenResizeTest = confirmedMoveWithDebt
    .then(fire("window",0,0,0,0)).expect(safe and checkLifecycleRequest and st.interval == 2)
    .then(fire("resize",0,0,0,0)).expect(safe and fx == quiet and st.authorization == prior.authorization)
    .then(fire("window",0,1,0,0))
    .then(fire("beginPress",0,0,2,0)).expect(safe and st.press == 0 and fx == quiet)
    .then(fire("key",1,0,0,0)).expect(safe and fx == quiet)
    .then(fire("terminalCallback",1,4,1,2)).expect(safe and fx == quiet and st.authorization.kind == 7)
    .then(settleLifecycle)
    .then(fire("beginPress",0,0,2,0)).then(fire("down",1,1,2,2))
    .then(fire("downReply",1,2,2,2)).expect(safe and st.token == 2)
    .then(unwindDown(1,2,2))
    .then(fire("terminalCallback",1,4,1,1)).expect(safe and fx == quiet and st.token == 2)
    .then(fire("cancel",1,0,2,0)).expect(safe and fx.cancel == 1)
    .then(releaseAfterLifecycle)

  action revokedReplyRelease(withDebt: bool): bool = init
    .then(fire("tier",1,2,0,0))
    .then(if (withDebt) fire("draw",1,1,7,0) else fire("key",1,0,0,0))
    .then(fire("beginPress",0,0,1,0)).then(fire("down",1,1,1,1))
    .then(fire("close",1,0,0,0))
    // Deliberately injected permission. Native detach orders Cancel before permission.
    .then(if (withDebt) fire("key",1,0,0,0) else fire("permit",1,0,0,0))
    .expect(safe and fx == quiet and not(pane(st,1).freed))
    .then(fire("downReply",1,2,1,1))
    .expect(safe and fx.offerCleanup == 1 and fx.release == 0 and st.held == 0 and
      st.authorization == noAuthorization and st.callbackBorrow.kind == 5)
    .then(fire("downReply",1,2,1,1)).expect(safe and fx == quiet)
    .then(if (withDebt) fire("permit",1,0,0,0) else fire("key",1,0,0,0))
    .expect(safe and fx == quiet and pane(st,1).permitted)
    .then(if (withDebt) fire("retire",1,1,7,2) else fire("permit",1,0,0,0))
    .expect(safe and fx.done == (if (withDebt) 1 else 0) and fx.release == 0 and debt(pane(st,1)) == 0)
    .then(unwind(1,1,1)).expect(safe and fx == quiet and st.callbackBorrow == prior.callbackBorrow)
    .then(unwindDown(1,1,2)).expect(safe and fx == quiet and st.callbackBorrow == prior.callbackBorrow)
    .then(unwindDown(1,1,1)).expect(safe and fx.release == 1 and st.callbackBorrow == noAuthorization)
    .then(unwindDown(1,1,1)).expect(safe and fx == quiet and pane(st,1).freed)

  run permissionBeforeDownReplyTest = revokedReplyRelease(false)
  run lastRetirementDuringDownCleanupTest = revokedReplyRelease(true)

  run revokedDownReentryTest = init
    .then(fire("tier",1,2,0,0)).then(fire("beginPress",0,0,1,0))
    .then(fire("down",1,1,1,1)).then(fire("queueUp",1,0,1,0))
    .then(fire("resize",0,0,0,0)).then(fire("downReply",1,2,1,1))
    .expect(safe and fx.offerCleanup == 1 and st.callbackBorrow.kind == 5)
    .then(fire("key",1,0,0,0)).expect(safe and fx == quiet)
    .then(fire("synthetic",1,1,0,3)).expect(safe and fx == quiet)
    .then(drainOne).expect(safe and fx == quiet and st.queue.length() == 1)
    .then(unwindDown(1,1,1)).expect(safe and fx == quiet)
    .then(drainOne).expect(safe and fx.controllerUp == 1 and fx.delivered == 0 and fx.terminalDelivery == 0)
    .then(fire("key",1,0,0,0)).expect(safe and fx.delivered == 1)

  action confirmedDownBorrow = init
    .then(fire("tier",1,2,0,0)).then(fire("beginPress",0,0,1,0))
    .then(fire("down",1,1,1,1)).then(fire("downReply",1,2,1,1))
    .expect(safe and fx.acquired == 1 and st.held == 1 and st.callbackBorrow.kind == 6)

  action closeAndPermitDuringDown = fire("close",1,0,0,0)
    .expect(safe and fx.release == 0 and st.authorization.kind == 7 and not(pane(st,1).live))
    .then(fire("permit",1,0,0,0)).expect(safe and fx.release == 0 and pane(st,1).permitted and
      pane(st,1).bridgeGone and debt(pane(st,1)) == 0)

  action refuseExpiryDuringDown = fire("endTerminalScope",1,0,1,1)
    .expect(safe and fx == quiet and st == prior and not(st.stopped))

  run confirmedDownReentryTest = confirmedDownBorrow
    .then(fire("key",1,0,0,0)).expect(safe and fx == quiet)
    .then(fire("move",1,0,1,0)).expect(safe and fx == quiet and st.held == 1)
    .then(fire("queueUp",1,1,1,0))
    .then(drainOne).expect(safe and fx == quiet and st.queue.length() == 1)
    .then(fire("resize",0,0,0,0)).expect(safe and fx.cancel == 1 and st.authorization.kind == 7)
    .then(closeAndPermitDuringDown).then(refuseExpiryDuringDown)
    .then(fire("terminalCallback",1,3,1,1)).expect(safe and fx == quiet and st == prior)
    .then(fire("terminalCallback",1,4,1,1))
    .expect(safe and fx.terminalDelivery == 3 and fx.release == 0 and st.callbackBorrow == prior.callbackBorrow and st.authorization == noAuthorization)
    .then(unwind(1,1,1)).expect(safe and fx == quiet and st.callbackBorrow == prior.callbackBorrow)
    .then(drainOne).expect(safe and fx == quiet and st.queue.length() == 1)
    .then(unwindDown(1,1,2)).expect(safe and fx == quiet and st == prior)
    .then(unwindDown(1,1,1)).expect(safe and fx.release == 1 and st.callbackBorrow == noAuthorization)
    .then(unwindDown(1,1,1)).expect(safe and fx == quiet)
    .then(drainOne).expect(safe and fx.controllerUp == 2 and fx.terminalDelivery == 0)

  run missingCancelAfterDownReturnTest = confirmedDownBorrow
    .then(fire("resize",0,0,0,0)).expect(safe and fx.cancel == 1 and st.authorization.kind == 7)
    .then(closeAndPermitDuringDown).then(refuseExpiryDuringDown)
    .then(unwind(1,1,1)).expect(safe and fx == quiet and st == prior)
    .then(unwindDown(1,1,2)).expect(safe and fx == quiet and st == prior)
    .then(unwindDown(1,1,1)).expect(safe and fx == quiet and
      st.authorization == prior.authorization and st.callbackBorrow == noAuthorization)
    .then(fire("tier",2,2,0,0)).then(fire("select",2,0,0,0))
    .then(fire("key",2,0,0,0)).expect(safe and fx == quiet)
    .then(expireLifecycle)
    .then(unwindDown(1,1,1)).expect(safe and fx == quiet and st == prior)
    .then(unwind(1,1,1)).expect(safe and fx.release == 1 and st.stopped)
    .then(unwind(1,1,1)).expect(safe and fx == quiet)

  action expireDown(revoke: bool, wrongReply: bool): bool =
    init.then(fire("tier",1,2,0,0)).then(fire("draw",1,1,7,0))
      .then(fire("beginPress",0,0,1,0)).then(fire("down",1,1,1,1))
      .expect(safe and fx.delivered == 1 and st.authorization.kind == 6)
      .then(if (revoke) fire("resize",0,0,0,0) else fire("queueUp",1,0,1,0))
      .then(if (wrongReply) fire("downReply",1,2,1,2) else fire("endTerminalScope",1,0,2,1))
      .expect(safe and fx == quiet and st.authorization.kind == (if (revoke) 5 else 6))
      .then(fire("endTerminalScope",1,0,1,1))
      .expect(safe and fx.terminalMissing and st.stopped and st.offered == 0 and st.authorization == noAuthorization)
      .then(fire("endTerminalScope",1,0,1,1)).expect(safe and fx == quiet)
      .then(fire("downReply",1,2,1,1)).expect(safe and fx == quiet and st.held == 0)
      .then(unwindDown(1,1,1)).expect(safe and fx == quiet)
      .then(fire("window",0,1,0,0)).expect(safe and fx == quiet and st.stopped)
      .then(fire("key",1,0,0,0)).expect(safe and fx == quiet)
      .then(fire("draw",1,1,8,0)).expect(safe and fx == quiet and debt(pane(st,1)) == 1)
      .then(fire("beginPress",0,0,2,0)).then(fire("down",1,1,2,2)).expect(safe and fx == quiet)
      .then(fire("close",1,0,0,0)).then(fire("permit",1,0,0,0)).expect(safe and fx.release == 0)
      .then(fire("retire",1,1,7,2)).expect(safe and fx.done == 1 and fx.release == 1)

  run withheldDownReplyTest = expireDown(false,false)
  run wrongDownReplyTest = expireDown(false,true)
  run revokedMissingDownReplyTest = expireDown(true,false)
}
