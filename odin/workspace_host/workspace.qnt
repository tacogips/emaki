// Two lifetime keys, stale key 3. Each pane owns two independent custom-op leases.
module workspace {
  type Pane = { live: bool, tier: int, x: int, y: int, issued: int, retired: int, freed: bool }
  type State = { panes: List[Pane], selected: int, active: bool, held: int }
  type Effects = { mount: int, unmount: int, delivered: int, cancel: int, blur: int, gain: int, pin: int, done: int, release: int }
  pure val fresh = { live: true, tier: 0, x: 0, y: 0, issued: 0, retired: 0, freed: false }
  pure val start = { panes: [fresh, fresh], selected: 1, active: true, held: 0 }
  pure val quiet = { mount: 0, unmount: 0, delivered: 0, cancel: 0, blur: 0, gain: 0, pin: 0, done: 0, release: 0 }
  var op: str
  var id: int
  var arg: int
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
  pure def change(p: Pane, o: str, n: int): Pane = {
    val a = if (o == "finish" and n > 0 and n == p.x) { ...p, x: 0, retired: p.retired + 1 }
      else if (o == "finish" and n > 0 and n == p.y) { ...p, y: 0, retired: p.retired + 1 }
      else if (not(p.live)) p
      else if (o == "close") { ...p, live: false, tier: 0 }
      else if (o == "tier") { ...p, tier: n }
      else if (o == "draw" and n == 1 and p.tier > 0 and p.x == 0)
        { ...p, x: p.issued + 1, issued: p.issued + 1 }
      else if (o == "draw" and n == 1 and p.tier > 0 and p.y == 0)
        { ...p, y: p.issued + 1, issued: p.issued + 1 }
      else p
    { ...a, freed: not(a.live) and debt(a) == 0 }
  }
  pure def advance(s: State, o: str, i: int, n: int): State = {
    val rows = if (known(i)) s.panes.replaceAt(i - 1,change(pane(s,i),o,n)) else s.panes
    val pick = if (o == "select" and live(s,i)) i
      else if (o == "close" and i == s.selected and live(s,i)) 0 else s.selected
    val base = { ...s, panes: rows, selected: pick,
      active: if (o == "window") n == 1 else s.active }
    val held = if (o == "down" and s.active and s.held == 0 and mounted(s,i)) i
      else if (not(base.active) or not(mounted(base,s.held)) or o == "resize" or o == "cancel"
        or (o == "up" and i == s.held)) 0 else s.held
    { ...base, held: held }
  }
  pure def effects(s: State, a: State, o: str, i: int): Effects = {
    val p = pane(s,i)
    val q = pane(a,i)
    val keyOk = known(i) and o == "key" and focus(s) == i
    val dragOk = known(i) and (o == "move" or o == "up") and s.held == i
    val downOk = known(i) and o == "down" and s.held == 0 and a.held == i
    { mount: if (not(mounted(s,i)) and mounted(a,i)) i else 0,
      unmount: if (mounted(s,i) and not(mounted(a,i))) i else 0,
      delivered: if (keyOk or dragOk or downOk) i else 0,
      cancel: if (s.held != a.held and o != "up") s.held else 0,
      blur: if (focus(s) != focus(a)) focus(s) else 0,
      gain: if (focus(s) != focus(a)) focus(a) else 0,
      pin: if (p.issued != q.issued) q.issued else 0,
      done: q.retired - p.retired,
      release: if (q.freed and not(p.freed)) i else 0 }
  }
  action init = all {
    op' = "init", id' = 0, arg' = 0, st' = start, prior' = start, fx' = quiet,
  }
  action fire(o: str, i: int, n: int): bool = {
    val a = advance(st,o,i,n)
    all { op' = o, id' = i, arg' = n, prior' = st, st' = a, fx' = effects(st,a,o,i) }
  }
  action step = {
    nondet i = 0.to(3).oneOf()
    nondet b = 0.to(1).oneOf()
    nondet t = 0.to(2).oneOf()
    nondet k = Set("down","move","up","key","select").oneOf()
    any {
      fire(k,i,0), fire("tier",i,t), fire("window",0,b), fire("resize",0,0),
      fire("cancel",0,0), fire("draw",i,b), fire("close",i,0),
      fire("finish",i,pane(st,i).x), fire("finish",i,pane(st,i).y),
      fire("finish",i,t), fire("down",i,0), fire("key",i,0), fire("draw",i,1),
      fire("tier",i,2), fire("select",i,0),
    }
  }
  pure def valid(p: Pane): bool = and {
    p.tier >= 0, p.tier <= 2, p.live or p.tier == 0,
    p.issued == p.retired + debt(p), p.retired >= 0,
    p.x >= 0, p.y >= 0, p.x <= p.issued, p.y <= p.issued, p.x == 0 or p.x != p.y,
    p.freed == (not(p.live) and p.issued == p.retired),
  }
  val safe: bool = {
    val p = pane(prior,id)
    val q = pane(st,id)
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
      (fx.pin > 0) == (op == "draw" and known(id) and p.live and p.tier != 0 and arg == 1 and debt(p) < 2),
      (fx.done == 1) == (op == "finish" and known(id) and arg > 0 and (p.x == arg or p.y == arg)),
      fx.release == (if (known(id) and not(p.freed) and not(q.live) and q.retired == q.issued) id else 0),
      not(p.freed) or p == q,
    }
  }
}
