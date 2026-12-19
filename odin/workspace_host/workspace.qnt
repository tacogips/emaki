// Two live lifetime keys, stale key 3, two independent leases per pane.
module workspace {
  type Pane = {
    live: bool, tier: int, x: int, y: int, xInc: int, yInc: int,
    issued: int, retired: int, permitted: bool, freed: bool
  }
  type State = { panes: List[Pane], selected: int, active: bool, held: int }
  type Effects = {
    mount: int, unmount: int, delivered: int, cancel: int, blur: int, gain: int,
    pin: int, limit: bool, pressure: bool, done: int, disposition: int, acknowledge: bool, release: int
  }
  pure val maxSerial = 18446744073709551615
  pure val fresh = {
    live: true, tier: 0, x: 0, y: 0, xInc: 0, yInc: 0, issued: 0, retired: 0, permitted: false, freed: false
  }
  pure val start = { panes: [fresh, fresh], selected: 1, active: true, held: 0 }
  pure val quiet = {
    mount: 0, unmount: 0, delivered: 0, cancel: 0, blur: 0, gain: 0, pin: 0,
    limit: false, pressure: false, done: 0, disposition: 0, acknowledge: false, release: 0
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
      else if (not(p.live)) p
      else if (o == "close") { ...p, live: false, tier: 0 }
      else if (o == "tier") { ...p, tier: n }
      else if (o == "draw" and eligible(p,n,inc) and p.issued < maxSerial and p.x == 0)
        { ...p, x: p.issued + 1, xInc: inc, issued: p.issued + 1 }
      else if (o == "draw" and eligible(p,n,inc) and p.issued < maxSerial and p.y == 0)
        { ...p, y: p.issued + 1, yInc: inc, issued: p.issued + 1 }
      else p
    { ...a, freed: not(a.live) and a.permitted and debt(a) == 0 }
  }
  pure def advance(s: State, o: str, i: int, n: int, inc: int, w: int): State = {
    val rows = if (known(i)) s.panes.replaceAt(i - 1,change(pane(s,i),o,n,inc,w)) else s.panes
    val pick = if (o == "select" and live(s,i)) i
      else if (o == "close" and i == s.selected and live(s,i)) 0 else s.selected
    val base = { ...s, panes: rows, selected: pick,
      active: if (o == "window") n == 1 else s.active }
    val held = if (o == "down" and s.active and s.held == 0 and mounted(s,i)) i
      else if (not(base.active) or not(mounted(base,s.held)) or o == "resize" or o == "cancel"
        or (o == "up" and i == s.held)) 0 else s.held
    { ...base, held: held }
  }
  pure def effects(s: State, a: State, o: str, i: int, n: int, inc: int, w: int): Effects = {
    val p = pane(s,i)
    val q = pane(a,i)
    val keyOk = known(i) and o == "key" and focus(s) == i
    val dragOk = known(i) and (o == "move" or o == "up") and s.held == i
    val downOk = known(i) and o == "down" and s.held == 0 and a.held == i
    val draw = known(i) and o == "draw" and eligible(p,n,inc)
    val disposition = if (known(i) and o == "retire") classify(expectedInc(p,n),inc,w) else 0
    { mount: if (not(mounted(s,i)) and mounted(a,i)) i else 0,
      unmount: if (mounted(s,i) and not(mounted(a,i))) i else 0,
      delivered: if (keyOk or dragOk or downOk) i else 0,
      cancel: if (s.held != a.held and o != "up") s.held else 0,
      blur: if (focus(s) != focus(a)) focus(s) else 0,
      gain: if (focus(s) != focus(a)) focus(a) else 0,
      pin: if (p.issued != q.issued) q.issued else 0,
      limit: draw and p.issued == maxSerial,
      pressure: draw and p.issued < maxSerial and debt(p) == 2,
      done: q.retired - p.retired, disposition: disposition, acknowledge: disposition == 2,
      release: if (q.freed and not(p.freed)) i else 0 }
  }
  action init = all {
    op' = "init", id' = 0, arg' = 0, incarnation' = 0, witness' = 0, st' = start, prior' = start, fx' = quiet,
  }
  action fire(o: str, i: int, n: int, inc: int, w: int): bool = {
    val a = advance(st,o,i,n,inc,w)
    all { op' = o, id' = i, arg' = n, incarnation' = inc, witness' = w,
      prior' = st, st' = a, fx' = effects(st,a,o,i,n,inc,w) }
  }
  action step = {
    nondet i = 0.to(3).oneOf()
    nondet b = 0.to(1).oneOf()
    nondet t = 0.to(2).oneOf()
    nondet w = 0.to(3).oneOf()
    nondet k = Set("down","move","up","key","select").oneOf()
    val p = pane(st,i)
    val inc = p.issued + 1
    any {
      fire(k,i,0,0,0), fire("tier",i,t,0,0), fire("window",0,b,0,0), fire("resize",0,0,0,0),
      fire("cancel",0,0,0,0), fire("draw",i,b,inc,0), fire("close",i,0,0,0),
      fire("retire",i,p.x,p.xInc,w), fire("retire",i,p.y,p.yInc,w),
      fire("retire",i,p.x,inc,w), fire("retire",i,t,inc,w), fire("permit",i,0,0,0),
      fire("down",i,0,0,0), fire("key",i,0,0,0), fire("draw",i,1,inc,0),
      fire("tier",i,2,0,0), fire("select",i,0,0,0),
    }
  }
  pure def valid(p: Pane): bool = and {
    p.tier >= 0, p.tier <= 2, p.live or p.tier == 0, not(p.permitted) or not(p.live),
    p.issued == p.retired + debt(p), p.retired >= 0, p.issued <= maxSerial,
    p.x >= 0, p.y >= 0, p.x <= p.issued, p.y <= p.issued, p.x == 0 or p.x != p.y,
    p.xInc >= 0, p.yInc >= 0, (p.x == 0) == (p.xInc == 0), (p.y == 0) == (p.yInc == 0),
    p.freed == (not(p.live) and p.permitted and p.issued == p.retired),
  }
  val safe: bool = {
    val p = pane(prior,id)
    val q = pane(st,id)
    val accepted = op == "retire" and known(id) and incarnation > 0 and witness >= 1 and witness <= 3 and
      ((p.x == arg and p.xInc == incarnation) or (p.y == arg and p.yInc == incarnation))
    val drawable = op == "draw" and known(id) and p.live and p.tier != 0 and arg == 1 and incarnation > 0
    and {
      valid(st.panes.nth(0)), valid(st.panes.nth(1)),
      st.selected == 0 or live(st,st.selected),
      st.held == 0 or (st.active and mounted(st,st.held)),
      known(id) or Set("init","window","resize","cancel").contains(op) or (prior == st and fx == quiet),
      fx.delivered == 0 or (mounted(prior,id) and prior.active and fx.delivered == id),
      op != "down" or (fx.delivered > 0) == (prior.active and prior.held == 0 and mounted(prior,id)),
      op != "key" or (fx.delivered > 0) == (prior.active and prior.selected == id and mounted(prior,id)),
      (op != "move" and op != "up") or (fx.delivered > 0) == (id != 0 and prior.held == id),
      (fx.mount > 0) == (known(id) and p.tier == 0 and q.tier > 0),
      (fx.unmount > 0) == (known(id) and p.tier > 0 and q.tier == 0),
      (fx.cancel > 0) == (prior.held > 0 and st.held == 0 and op != "up"),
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
      fx.release == (if (known(id) and not(p.freed) and not(q.live) and q.permitted and q.retired == q.issued) id else 0),
      not(q.freed) or (q.permitted and debt(q) == 0),
      not(p.freed) or p == q,
    }
  }
}
