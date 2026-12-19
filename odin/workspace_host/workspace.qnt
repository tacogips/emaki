// Two live lifetime keys, stale key 3, two independent leases per pane.
module workspace {
  type Pane = {
    live: bool, tier: int, x: int, y: int, xInc: int, yInc: int,
    issued: int, retired: int, permitted: bool, freed: bool, imePinned: bool, bridgeGone: bool
  }
  // kind: 1 controller up, 2 child and controller up, 3 child cancel.
  type Terminal = { key: int, token: int, interval: int, button: int, kind: int }
  type State = { panes: List[Pane], selected: int, active: bool, stopped: bool, press: int, lastPress: int, terminated: bool, held: int, token: int, offered: int, offerToken: int, lastToken: int, interval: int, queue: List[Terminal] }
  type Effects = {
    mount: int, unmount: int, delivered: int, cancel: int, blur: int, gain: int,
    pair: int, acquired: int, pin: int, limit: bool, pressure: bool, done: int, disposition: int, acknowledge: bool, release: int, controllerUp: int, intervalLimit: bool
  }
  pure val maxSerial = 18446744073709551615
  pure val fresh = {
    live: true, tier: 0, x: 0, y: 0, xInc: 0, yInc: 0, issued: 0, retired: 0, permitted: false, freed: false, imePinned: false, bridgeGone: true
  }
  pure val start = { panes: [fresh, { ...fresh, bridgeGone: false }], selected: 1, active: true, stopped: false, press: 0, lastPress: 0, terminated: false,
    held: 0, token: 0, offered: 0, offerToken: 0, lastToken: 0, interval: 1, queue: [] }
  pure val quiet = {
    mount: 0, unmount: 0, delivered: 0, cancel: 0, blur: 0, gain: 0, pair: 0, acquired: 0, pin: 0,
    limit: false, pressure: false, done: 0, disposition: 0, acknowledge: false, release: 0, controllerUp: 0, intervalLimit: false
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
    { ...a, freed: not(a.live) and a.permitted and a.bridgeGone and debt(a) == 0 }
  }
  // Inputs to down and synthetic are body-hit witnesses from the adapter.
  pure def downOk(s: State, i: int, n: int, token: int, press: int): bool =
    s.active and press > 0 and press == s.press and not(s.terminated) and mounted(s,i) and s.held == 0 and s.offered == 0 and n == 1 and
      token > s.lastToken and token <= maxSerial

  pure def matches(s: State, i: int, token: int): bool =
    i != 0 and i == s.held and token == s.token

  // 0 declined, 1 handled/Keep, 2 Acquire, 3 Release (takes precedence).
  pure def retains(n: int): bool = n == 1 or n == 2

  pure def pairOk(s: State, i: int, n: int, endpoints: int): bool =
    s.active and mounted(s,i) and s.held != i and s.offered == 0 and n == 1 and endpoints == 3

  pure def revoked(s: State, i: int, o: str): bool =
    not(s.active) or not(mounted(s,i)) or o == "resize"

  pure def intervalExhausted(s: State, o: str, n: int): bool =
    not(s.stopped) and s.active and o == "window" and n == 0 and s.interval == maxSerial

  pure def ticketExhausted(s: State, o: str, i: int, n: int, inc: int): bool =
    not(s.stopped) and o == "draw" and known(i) and
      eligible(pane(s,i),n,inc) and pane(s,i).issued == maxSerial

  pure def advanceCore(s: State, o: str, i: int, n: int, inc: int, w: int): State = {
    val rows = if (known(i) and (not(s.stopped) or Set("close","permit","retire","imeEnd","bridgeGone").contains(o))) s.panes.replaceAt(i - 1,change(pane(s,i),o,if (o == "imeBegin" and focus(s) != i) 0 else n,inc,w)) else s.panes
    val pick = if (o == "select" and not(s.stopped) and live(s,i)) i
      else if (o == "close" and i == s.selected and live(s,i)) 0 else s.selected
    val stop = s.stopped or o == "shutdown" or intervalExhausted(s,o,n) or ticketExhausted(s,o,i,n,inc)
    val base = { ...s, panes: rows, selected: pick,
      stopped: stop,
      active: if (stop) false else if (o == "window") n == 1 else s.active }
    val reply = o == "downReply" and i != 0 and i == s.offered and inc == s.offerToken
    val acquire = reply and retains(n) and not(revoked(base,i,o))
    val end = matches(s,i,inc) and (o == "up" or o == "cancel" or (o == "moveReply" and n == 3))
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
    val keyOk = known(i) and o == "key" and focus(s) == i
    val dragOk = known(i) and (o == "move" or o == "up") and matches(s,i,inc)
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
      release: if (q.freed and not(p.freed)) i else 0, controllerUp: 0, intervalLimit: false }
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
    val up = o != "queueLoss" and button >= 0 and button <= 1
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
    val drain = o == "drainTerminal" and e.kind != 0
    val child = drain and plan.child
    val coreOp = if (child) (if (e.kind == 3) "cancel" else "up") else o
    val key = if (child) e.key else i
    val token = if (child) e.token else inc
    val core = advanceCore(st,coreOp,key,n,token,w)
    val receiptOp = Set("queueUp","queueUpLoss","queueLoss").contains(o)
    val begin = o == "beginPress" and st.active and st.press == 0 and st.held == 0 and st.offered == 0 and
      st.queue.length() == 0 and
      inc > st.lastPress and inc <= maxSerial
    val finish = ((o == "endPress" and inc == st.press) or (o == "down" and w == st.press)) and st.press != 0
    val clearPress = finish or not(core.active) or o == "resize"
    val terminate = receiptOp and st.press > 0 and w == st.press and
      (o == "queueLoss" or o == "queueUpLoss" or n == 0)
    val queue = if (core.stopped) [] else if (drain) st.queue.slice(1,st.queue.length())
      else if (receiptOp) receipt(st,o,i,n,inc)
      else st.queue
    val interval = if (o == "window" and n == 0 and st.active and st.interval < maxSerial)
      st.interval + 1 else st.interval
    val a = { ...core, queue: queue, interval: interval,
      press: if (clearPress) 0 else if (begin) inc else st.press,
      lastPress: if (begin) inc else st.lastPress,
      terminated: not(clearPress) and (st.terminated or terminate) }
    val f = coreEffects(st,a,coreOp,key,n,token,w)
    all { st' = a, fx' = { ...f, intervalLimit: intervalExhausted(st,o,n),
      controllerUp: if (drain and plan.controller) e.button + 1 else 0 } }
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
  action step = {
    nondet i = 0.to(3).oneOf()
    nondet b = 0.to(1).oneOf()
    nondet t = 0.to(2).oneOf()
    nondet w = 0.to(3).oneOf()
    nondet k = Set("move","up","cancel","key","select","moveReply").oneOf()
    nondet press = Set(0, st.press, st.lastPress + 1).oneOf()
    nondet reply = 0.to(3).oneOf()
    nondet token = Set(0, st.token, st.offerToken, st.lastToken + 1, (if (st.lastToken > 0) st.lastToken - 1 else 0)).oneOf()
    val p = pane(st,i)
    val inc = p.issued + 1
    any {
      fire("queueUp",i,b,token,press), fire("queueUpLoss",i,1,token,press), fire("queueLoss",i,0,token,press),
      fire("beginPress",0,0,press,0), fire("endPress",0,0,press,0), fire("shutdown",0,0,0,0),
      fire("queueUp",st.held,b,st.token,0), fire("queueLoss",st.offered,0,st.offerToken,0),
      fire("drainTerminal",0,0,0,0), fire(k,i,reply,token,0), fire("tier",i,t,0,0), fire("window",0,b,0,0), fire("resize",0,0,0,0),
      fire("draw",i,b,inc,0), fire("close",i,0,0,0),
      fire("retire",i,p.x,p.xInc,w), fire("retire",i,p.y,p.yInc,w),
      fire("retire",i,p.x,inc,w), fire("retire",i,p.y,inc,w),
      fire("retire",i,t,inc,w), fire("permit",i,0,0,0),
      fire("down",i,b,token,press), fire("down",i,1,st.lastToken + 1,st.press),
      fire("downReply",i,reply,token,0), fire("downReply",st.offered,reply,st.offerToken,0),
      fire("synthetic",i,b,0,w),
      fire("imeBegin",2,1,0,0), fire("imeEnd",2,0,0,0), fire("bridgeGone",2,b,0,0), fire("key",i,0,0,0), fire("draw",i,1,inc,0),
      fire("tier",i,2,0,0), fire("select",i,0,0,0),
    }
  }
  pure def valid(p: Pane): bool = and {
    p.tier >= 0, p.tier <= 2, p.live or p.tier == 0, not(p.permitted) or not(p.live),
    p.issued == p.retired + debt(p), p.retired >= 0, p.issued <= maxSerial,
    p.x >= 0, p.y >= 0, p.x <= p.issued, p.y <= p.issued, p.x == 0 or p.x != p.y,
    p.xInc >= 0, p.yInc >= 0, (p.x == 0) == (p.xInc == 0), (p.y == 0) == (p.yInc == 0),
    p.freed == (not(p.live) and p.permitted and p.bridgeGone and p.issued == p.retired),
  }
  val safe: bool = {
    val p = pane(prior,id)
    val q = pane(st,id)
    val accepted = op == "retire" and known(id) and arg > 0 and incarnation > 0 and
      witness >= 1 and witness <= 3 and
      ((p.x == arg and p.xInc == incarnation) or (p.y == arg and p.yInc == incarnation))
    val front = if (prior.queue.length() > 0) prior.queue.nth(0)
      else { key: 0, token: 0, interval: 0, button: 0, kind: 0 }
    val draining = op == "drainTerminal" and front.kind != 0
    val inInterval = prior.active and front.interval == prior.interval
    val exactOwner = prior.held != 0 and front.key == prior.held and front.token == prior.token
    val childUp = draining and inInterval and exactOwner and front.kind == 2
    val childCancel = draining and inInterval and exactOwner and front.kind == 3
    val controllerUp = draining and inInterval and front.kind != 3 and
      (front.button == 1 or prior.held == 0 or childUp)
    val drawable = not(prior.stopped) and op == "draw" and known(id) and p.live and p.tier != 0 and arg == 1 and incarnation > 0
    and {
      valid(st.panes.nth(0)), valid(st.panes.nth(1)),
      st.selected == 0 or live(st,st.selected),
      st.held == 0 or (st.active and mounted(st,st.held)),
      st.offered == 0 or (st.active and mounted(st,st.offered) and st.held == 0),
      (st.held == 0) == (st.token == 0), (st.offered == 0) == (st.offerToken == 0),
      st.token <= st.lastToken, st.offerToken <= st.lastToken,
      st.lastToken >= prior.lastToken, st.lastToken <= maxSerial,
      known(id) or Set("init","window","resize","shutdown","beginPress","endPress","queueUp","queueUpLoss","queueLoss","drainTerminal").contains(op)
        or (prior == st and fx == quiet),
      fx.controllerUp == (if (controllerUp) front.button + 1 else 0),
      op != "drainTerminal" or and {
        fx.delivered == (if (childUp) front.key else 0),
        fx.cancel == (if (childCancel) front.key else 0),
        st.held == (if (childUp or childCancel) 0 else prior.held),
        st.queue == (if (draining) prior.queue.slice(1,prior.queue.length()) else prior.queue),
      },
      fx.intervalLimit == (not(prior.stopped) and prior.active and op == "window" and
        arg == 0 and prior.interval == maxSerial),
      st.stopped == (prior.stopped or op == "shutdown" or fx.intervalLimit or fx.limit),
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
      st.queue.length() <= 3,
      st.queue.select(e => e.kind == 3).length() <= 1,
      st.queue.select(e => e.kind != 3 and e.button == 0).length() <= 1,
      st.queue.select(e => e.kind != 3 and e.button == 1).length() <= 1,
      st.interval >= 1 and st.interval <= maxSerial,
      st.interval == (if (op == "window" and arg == 0 and prior.active and prior.interval < maxSerial)
        prior.interval + 1 else prior.interval),
      fx.delivered == 0 or (mounted(prior,fx.delivered) and prior.active and
        (fx.delivered == id or childUp)),
      op != "down" or ((fx.delivered > 0) == (prior.active and prior.held == 0 and
        prior.offered == 0 and mounted(prior,id) and arg == 1 and
        prior.press != 0 and witness == prior.press and not(prior.terminated) and
        incarnation > prior.lastToken and incarnation <= maxSerial) and st.held == prior.held),
      op != "key" or (fx.delivered > 0) == (prior.active and prior.selected == id and mounted(prior,id)),
      (op != "move" and op != "up") or
        (fx.delivered > 0) == (id != 0 and prior.held == id and prior.token == incarnation),
      Set("up","cancel","moveReply").contains(op) == false or prior.held == 0 or
        ((st.held == 0) == (prior.held == id and prior.token == incarnation and
          (op != "moveReply" or arg == 3))),
      fx.acquired == (if (op == "downReply" and id != 0 and id == prior.offered and
        incarnation == prior.offerToken and (arg == 1 or arg == 2)) id else 0),
      fx.pair == (if (op == "synthetic" and prior.active and mounted(prior,id) and
        prior.held != id and prior.offered == 0 and arg == 1 and witness == 3) id else 0),
      op != "synthetic" or (st == prior and fx.delivered == 0),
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
      fx.release == (if (known(id) and not(p.freed) and not(q.live) and q.permitted and q.bridgeGone and q.retired == q.issued) id else 0),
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
    .then(fire("downReply",1,0,1,0))
    .expect(safe and st.held == 0 and st.offered == 0)
    .then(fire("beginPress",0,0,2,0)).then(fire("down",1,1,2,2))
    .then(fire("downReply",1,2,2,0))
    .then(fire("move",1,0,2,0))
    .expect(safe and fx.delivered == 1)
    .then(fire("moveReply",1,3,2,0))
    .expect(safe and st.held == 0 and fx.cancel == 0)
    .then(fire("beginPress",0,0,3,0)).then(fire("down",1,1,3,3))
    .then(fire("downReply",1,1,3,0))
    .then(fire("up",1,0,2,0))
    .expect(safe and st.token == 3 and fx.delivered == 0)
    .then(fire("up",1,0,3,0))
    .expect(safe and st.held == 0 and fx.delivered == 1)

  run syntheticEndpointsTest = init
    .then(fire("tier",1,2,0,0))
    .then(fire("tier",2,2,0,0))
    .then(fire("synthetic",2,1,0,3))
    .expect(safe and fx.pair == 2 and st.held == 0)
    .then(fire("beginPress",0,0,1,0)).then(fire("down",1,1,1,1))
    .then(fire("downReply",1,1,1,0))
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

  run upBeforeForeignLossTest = init
    .then(fire("tier",1,2,0,0)).then(fire("beginPress",0,0,1,0)).then(fire("down",1,1,1,1)).then(fire("downReply",1,1,1,0))
    .then(fire("queueUp",1,0,1,0))
    .then(fire("queueUpLoss",1,1,1,0))
    .then(drainOne).expect(safe and fx.delivered == 1 and fx.cancel == 0 and fx.controllerUp == 1)
    .then(drainOne).expect(safe and fx.delivered == 0 and fx.cancel == 0 and fx.controllerUp == 2)

  run lossBeforeUpTest = init
    .then(fire("tier",1,2,0,0)).then(fire("beginPress",0,0,1,0)).then(fire("down",1,1,1,1)).then(fire("downReply",1,1,1,0))
    .then(fire("queueUpLoss",1,1,1,0))
    .then(fire("queueUp",1,0,1,0))
    .then(drainOne).expect(safe and fx.cancel == 1 and fx.delivered == 0 and fx.controllerUp == 0)
    .then(drainOne).expect(safe and fx.delivered == 0 and fx.cancel == 0 and fx.controllerUp == 2)
    .then(drainOne).expect(safe and fx.delivered == 0 and fx.cancel == 0 and fx.controllerUp == 1)

  run blurBeforeDrainTest = init
    .then(fire("tier",1,2,0,0)).then(fire("beginPress",0,0,1,0)).then(fire("down",1,1,1,1)).then(fire("downReply",1,1,1,0))
    .then(fire("queueUp",1,0,1,0))
    .then(fire("window",0,0,0,0)).expect(safe and fx.cancel == 1)
    .then(fire("window",0,1,0,0))
    .then(drainOne).expect(safe and fx.delivered == 0 and fx.cancel == 0 and fx.controllerUp == 0)

  // Inject recapture at the portable boundary to test the stale-record defense.
  run replacementBeforeDrainTest = init
    .then(fire("tier",1,2,0,0)).then(fire("beginPress",0,0,1,0))
    .then(fire("down",1,1,1,1)).then(fire("downReply",1,1,1,0))
    .then(fire("resize",0,0,0,0)).expect(safe and fx.cancel == 1)
    .then(fire("beginPress",0,0,2,0))
    .then(fire("queueUp",1,0,1,1))
    .then(fire("down",1,1,2,2)).then(fire("downReply",1,1,2,0))
    .then(drainOne).expect(safe and st.token == 2 and fx.delivered == 0 and fx.cancel == 0 and fx.controllerUp == 0)

  run resizeBeforeDrainTest = init
    .then(fire("tier",1,2,0,0)).then(fire("beginPress",0,0,1,0)).then(fire("down",1,1,1,1)).then(fire("downReply",1,1,1,0))
    .then(fire("queueUp",1,0,1,0))
    .then(fire("resize",0,0,0,0)).expect(safe and fx.cancel == 1)
    .then(drainOne).expect(safe and fx.delivered == 0 and fx.cancel == 0 and fx.controllerUp == 1)

  run focusOnlyThenFreshPressTest = init
    .then(fire("tier",1,2,0,0)).then(fire("tier",2,2,0,0))
    .then(fire("select",2,0,0,0))
    .then(fire("beginPress",0,0,1,0)).then(fire("down",2,0,1,1))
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
    .then(fire("down",1,1,1,1)).then(fire("downReply",1,1,1,0))
    .then(fire("queueUp",1,0,1,0))
    .then(fire("close",1,0,0,0)).expect(safe and fx.cancel == 1)
    .then(drainOne).expect(safe and fx.delivered == 0 and fx.controllerUp == 1)

  run shutdownBeforeDrainTest = init
    .then(fire("tier",1,2,0,0)).then(fire("draw",1,1,7,0))
    .then(fire("beginPress",0,0,1,0)).then(fire("down",1,1,1,1))
    .then(fire("downReply",1,1,1,0))
    .then(fire("queueLoss",1,0,1,0)).then(fire("queueUp",1,0,1,0))
    .expect(safe and st.queue.length() == 2)
    .then(fire("shutdown",0,0,0,0))
    .expect(safe and fx.cancel == 1 and st.queue.length() == 0 and debt(pane(st,1)) == 1)
    .then(fire("shutdown",0,0,0,0)).expect(safe and fx == quiet)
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
    .then(fire("downReply",1,1,1,0))
    .then(fire("queueLoss",1,0,1,0)).then(fire("queueUp",1,0,1,0))
    .expect(safe and st.queue.length() == 2)
    .then(fire("window",0,0,0,0))
    .expect(safe and st.stopped and fx.intervalLimit and fx.cancel == 1 and
      st.queue.length() == 0 and debt(pane(st,1)) == 1)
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
    .then(fire("downReply",1,1,1,0)).then(fire("queueUp",1,0,1,0))
    .expect(safe and st.held == 1 and st.queue.length() == 1)
    .then(fire("draw",1,1,8,0))
    .expect(safe and fx.limit and not(fx.pressure) and st.stopped and
      fx.cancel == 1 and fx.blur == 1 and st.queue.length() == 0 and st.panes == prior.panes)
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
}
