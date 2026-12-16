// Command state is shared by every ticket attached to its ID.
// 0 unused, 1 recording, 2 submitted, 3 complete, 4 GPU error, 5 abandoned.
module commands {
  type Slot = { phase: int, gen: int, stamp: int, route: int, cmd: int }
  type State = { owner: int, cap: int, serial: int, display: int, disposed: bool,
    a: Slot, b: Slot, x: int, y: int, acquires: int, drops: int,
    imports: int, retires: int, binds: int, releases: int, publishes: int }
  var s: State
  var op: str
  var i: int
  var j: int
  var k: int
  var status: str
  var cleanup: str
  var publish: bool

  pure def num(v: bool): int = if (v) 1 else 0
  pure def empty(g: int): Slot = {phase: 0, gen: g, stamp: 0, route: 0, cmd: 0}
  pure def initial: State = {owner: 0, cap: 0, serial: 0, display: 0, disposed: false,
    a: empty(0), b: empty(0), x: 0, y: 0, acquires: 0, drops: 0,
    imports: 0, retires: 0, binds: 0, releases: 0, publishes: 0}
  pure def used(t: State): int = num(t.a.phase > 0) + num(t.b.phase > 0)
  pure def at(t: State, n: int): Slot = if (n == 0) t.a else t.b
  pure def setSlot(t: State, n: int, v: Slot): State =
    if (n == 0) {...t, a: v} else {...t, b: v}
  pure def stateOf(t: State, c: int): int = if (c == 1) t.x else t.y
  pure def setCmd(t: State, c: int, v: int): State =
    if (c == 1) {...t, x: v} else {...t, y: v}
  pure def attached(t: State, c: int): bool = t.a.cmd == c or t.b.cmd == c
  pure def fresh(t: State, v: Slot): bool = t.display > 0 and t.display == v.stamp
  pure def canSubmit(t: State,c: int): bool =
    (t.a.cmd != c or fresh(t,t.a)) and (t.b.cmd != c or fresh(t,t.b))
  action record(name: str, a: int, b: int, d: int, t: State, result: str, debt: str, pub: bool): bool = all {
    op' = name, i' = a, j' = b, k' = d, s' = t, status' = result, cleanup' = debt, publish' = pub
  }
  action init = record("init",0,0,0,initial,"Ok","Ok",false)
  action start(capacity: int): bool = all {
    s.cap == 0, s.owner < 50,
    record("open",capacity,0,0,{...s, cap: capacity, owner: s.owner+1, disposed: false,
      a: empty(0), b: empty(0)}, "Ok","Ok",false)
  }
  action close = all {
    s.cap > 0,
    if (used(s) == 0) record("close",0,0,0,{...s, cap: 0, display: 0},"Ok","Ok",false)
    else record("close",0,0,0,s,"Busy","Ok",false)
  }
  action display(name: str): bool = all {
    s.cap > 0, s.serial < 100, not(s.disposed) or name == "replace",
    record(name,0,0,0,{...s, serial: s.serial+1, disposed: name == "dispose",
      display: if (name == "show" or name == "replace") s.serial+1 else 0},"Ok","Ok",false)
  }
  // Result input codes: nil, mapping, visible, skip, dimensions, device, encoder.
  // A signed route identifies Direct/Copy. Negative means cleanup refusal.
  action draw(c: int, result: int, route: int): bool = {
    val n = if (s.a.phase == 0) 0 else 1
    val g = at(s,n).gen + 1
    val visible = result == 2
    val cancel = not(visible) and route > 0
    val acquired = {...s, acquires: s.acquires+1, drops: s.drops+1}
    val ticket = {phase: if (visible) 2 else 1, gen: g, stamp: s.display,
      route: if (route < 0) -route else route, cmd: if (visible) c else 0}
    val nextState = setSlot(acquired,n,if (cancel) empty(g) else ticket)
    val changed = if (visible) setCmd(nextState,c,1) else nextState
    val err = if (result == 4) "Dimensions" else if (result == 5) "Device"
      else if (result == 6) "Encoding" else "Ok"
    all {s.cap > 0, stateOf(s,c) <= 1, g <= 100,
      if (result == 0) record("draw",c,result,route,s,"Input","Ok",false)
      else if (used(s) == s.cap) record("draw",c,result,route,s,"Full","Ok",false)
      else if (s.display == 0) record("draw",c,result,route,s,"Unavailable","Ok",false)
      else if (result == 1) record("draw",c,result,route,acquired,"Mapping","Ok",false)
      else record("draw",c,result,route,{...changed,imports: s.imports+1,
        retires: s.retires+num(cancel),binds: s.binds+num(visible)},err,
        if (visible or cancel) "Ok" else "Phase",false) }
  }
  action command(c: int, stage: int): bool = all {
    if (stage == 2 or stage == 5) stateOf(s,c) == 1 else stateOf(s,c) == 2,
    stage != 2 or canSubmit(s,c),
    record("command",c,stage,0,setCmd(s,c,stage),"Ok","Ok",false)
  }
  // Variants 1..4 query a previous generation, old owner, bad stamp or bad route.
  action observe(name: str, n: int, keyKind: int): bool = {
    val v = at(s,n)
    val stage = stateOf(s,v.cmd)
    val gate = if (keyKind == 2) "Owner" else if (keyKind == 1) "Stale"
      else if (v.phase == 0) "Duplicate" else if (keyKind > 2) "Stale"
      else if (name != "discard" and v.phase == 1) "Phase" else "Ok"
    val result = if (gate != "Ok") gate
      else if (name == "current") (if (fresh(s,v)) "Current" else "Expired")
      else if (name == "discard") (if (v.phase == 1 or stage == 5) "Ok" else "Phase")
      else if (stage == 3) "Ok" else if (stage == 4) "GPU_Error" else "Pending"
    val done = result == "Ok" or result == "GPU_Error"
    val pub = name == "poll" and result == "Ok" and fresh(s,v)
    val cleared = setSlot(s,n,empty(v.gen))
    val freed = if (v.cmd > 0 and not(attached(cleared,v.cmd))) setCmd(cleared,v.cmd,0) else cleared
    all { s.cap > 0, n < s.cap, v.gen > 0,
      record(name,n,keyKind,0,if (done) {...freed, retires: s.retires+1,
        releases: s.releases+num(v.phase == 2), publishes: s.publishes+num(pub)}
        else s,result,"Ok",pub) }
  }
  action step = any {
    start(1), start(2), close, display("show"), display("seek"), display("dispose"), display("replace"),
    nondet c = oneOf(1.to(2))
    nondet mode = oneOf(0.to(6))
    nondet route = oneOf(Set(-2,-1,1,2))
    draw(c,mode,route),
    draw(1,2,1), draw(2,2,2), draw(1,3,-1),
    nondet c = oneOf(1.to(2))
    nondet stage = oneOf(2.to(5))
    command(c,stage),
    nondet n = oneOf(0.to(1))
    nondet name = oneOf(Set("current","discard","poll"))
    nondet keyKind = oneOf(0.to(4))
    observe(name,n,keyKind),
    observe("discard",0,0), observe("discard",1,0), observe("poll",0,0), observe("poll",1,0)
  }
  pure def legal(v: Slot): bool = and {
    v.phase >= 0, v.phase <= 2, v.gen >= 0, v.gen <= 100,
    v.route >= 0, v.route <= 2, v.cmd >= 0, v.cmd <= 2,
    v.phase == 0 or (v.gen > 0 and v.stamp > 0),
    (v.phase == 0) == (v.stamp == 0), (v.phase == 0) == (v.route == 0),
    (v.phase == 2) == (v.cmd != 0)
  }
  val safe = and {
    legal(s.a), legal(s.b), used(s) <= s.cap, s.acquires == s.drops,
    s.cap >= 0, s.cap <= 2, s.cap == 2 or s.b.phase == 0,
    s.cap > 0 or (s.display == 0 and s.x == 0 and s.y == 0),
    s.owner >= 0, s.owner <= 50, s.serial >= 0, s.serial <= 100,
    s.display == 0 or (not(s.disposed) and s.display == s.serial),
    s.a.stamp <= s.serial, s.b.stamp <= s.serial,
    s.x >= 0, s.x <= 5, s.y >= 0, s.y <= 5,
    s.binds <= s.imports, s.imports <= s.acquires, s.releases <= s.retires,
    s.a.gen + s.b.gen <= s.imports,
    s.imports-s.retires == used(s), s.binds-s.releases == num(s.a.phase == 2)+num(s.b.phase == 2),
    attached(s,1) == (s.x != 0), attached(s,2) == (s.y != 0),
    s.publishes <= s.releases, not(publish) or (op == "poll" and status == "Ok" and s.display > 0)
  }
  run skipReuseTest = init.then(start(1)).then(display("show"))
    .then(draw(1,3,1)).expect(safe and used(s) == 0 and s.binds == 0)
    .then(draw(1,3,-1)).expect(safe and cleanup == "Phase")
    .then(observe("current",0,0)).expect(status == "Phase")
    .then(observe("poll",0,0)).expect(status == "Phase")
    .then(observe("discard",0,0)).then(observe("discard",0,0)).expect(status == "Duplicate")
    .then(draw(1,2,1)).then(observe("poll",0,1)).expect(status == "Stale")
    .then(draw(2,0,1)).expect(status == "Input").then(draw(2,2,1)).expect(status == "Full")
    .then(command(1,5)).then(observe("discard",0,0)).then(close).expect(safe and s.cap == 0)
  run sharedTest = init.then(start(2)).then(display("show"))
    .then(draw(1,2,1)).then(draw(1,3,2)).expect(safe and s.a.phase == 2 and used(s) == 1)
    .then(draw(1,2,2)).then(observe("current",0,0)).expect(status == "Current")
    .then(observe("poll",1,0)).expect(status == "Pending")
    .then(command(1,2)).then(observe("discard",1,0)).expect(status == "Phase")
    .then(observe("poll",0,0)).then(observe("poll",0,0)).expect(status == "Pending")
    .then(command(1,3)).then(observe("poll",1,0)).expect(publish and s.x == 3)
    .then(observe("poll",0,0)).expect(publish and s.x == 0)
    .then(close).expect(safe and s.cap == 0 and s.publishes == 2)
  run refusalTest = init.then(start(2)).then(display("show"))
    .then(draw(1,1,1)).expect(status == "Mapping").then(draw(1,2,1))
    .then(draw(1,4,2)).then(draw(1,4,-2)).expect(status == "Dimensions" and cleanup == "Phase")
    .then(observe("discard",1,0)).then(draw(1,5,1)).then(draw(1,5,-1)).expect(status == "Device")
    .then(observe("discard",1,0)).then(draw(1,6,1)).then(draw(1,6,-1)).expect(status == "Encoding")
    .then(observe("poll",0,0)).then(command(1,5)).then(observe("discard",0,0))
    .then(observe("discard",1,0)).then(close).expect(safe and s.cap == 0)
  run staleTest = init.then(start(2)).then(display("show"))
    .then(draw(1,2,1)).then(command(1,2)).then(display("seek")).then(display("show"))
    .then(draw(2,2,2)).then(command(2,2)).then(close).expect(status == "Busy")
    .then(command(1,3)).then(observe("poll",0,0)).expect(not(publish))
    .then(display("dispose")).then(command(2,4)).then(observe("poll",1,0)).expect(status == "GPU_Error")
    .then(close).then(start(1)).then(display("show")).then(draw(1,2,1))
    .then(observe("current",0,2)).expect(status == "Owner")
    .then(observe("current",0,3)).expect(status == "Stale")
    .then(observe("current",0,4)).expect(status == "Stale")
    .then(command(1,2)).then(display("replace")).then(command(1,3))
    .then(observe("poll",0,0)).expect(not(publish)).then(close).expect(safe and s.cap == 0)
  run abandonTest = init.then(start(2)).then(display("show"))
    .then(draw(2,2,1)).then(draw(2,2,2)).then(observe("poll",0,0))
    .then(command(2,5)).then(observe("discard",1,0)).expect(safe and s.y == 5)
    .then(observe("discard",0,0)).expect(safe and s.y == 0)
    .then(close).expect(safe and s.cap == 0)
  run disposedTest = init.then(start(2)).then(display("show"))
    .then(draw(1,2,2)).then(draw(1,2,1)).then(command(1,2)).then(display("dispose"))
    .then(command(1,3)).then(observe("poll",1,0)).expect(not(publish))
    .then(observe("poll",0,0)).expect(not(publish)).then(close).expect(safe and s.cap == 0)
  run pendingLifecycleTest = init.then(start(2)).then(display("show"))
    .then(draw(1,2,1)).then(draw(1,2,2))
    .then(observe("current",0,0)).expect(status == "Current")
    .then(observe("current",0,0)).expect(status == "Current" and s.binds == 2)
    .then(command(1,2)).then(observe("poll",0,0)).expect(status == "Pending" and used(s) == 2)
    .then(display("seek")).then(observe("current",0,0)).expect(status == "Expired")
    .then(observe("poll",1,0)).expect(status == "Pending" and used(s) == 2)
    .then(display("dispose")).then(observe("poll",0,0)).expect(status == "Pending" and used(s) == 2)
    .then(command(1,3)).then(observe("poll",1,0)).expect(not(publish) and s.x == 3 and used(s) == 1)
    .then(observe("poll",0,0)).expect(not(publish) and s.x == 0 and used(s) == 0)
    .then(close).expect(safe and s.cap == 0 and s.publishes == 0 and s.retires == 2)
  // A failed later layer leaves the earlier bound ticket untouched. Its
  // refused cleanup is a separate Ready debt, resolved before discarding
  // the command and retiring the original ticket.
  run failedLayerTest = init.then(start(2)).then(display("show"))
    .then(draw(1,2,1)).then(draw(1,6,-2))
    .expect(safe and status == "Encoding" and cleanup == "Phase" and s.a.phase == 2 and s.b.phase == 1)
    .then(observe("discard",1,0)).expect(safe and s.a.phase == 2 and s.x == 1 and used(s) == 1)
    .then(command(1,5)).then(observe("discard",0,0))
    .expect(safe and used(s) == 0 and s.x == 0 and s.retires == 2 and s.publishes == 0)
    .then(close).expect(safe and s.cap == 0)
  run pendingAbandonTest = init.then(start(2)).then(display("show"))
    .then(draw(1,2,1)).then(draw(1,2,2))
    .then(observe("poll",0,0)).expect(status == "Pending" and used(s) == 2 and s.x == 1)
    .then(observe("discard",0,0)).expect(status == "Phase" and used(s) == 2)
    .then(command(1,5)).then(observe("discard",1,0))
    .expect(safe and used(s) == 1 and s.x == 5 and s.retires == 1)
    .then(observe("discard",0,0))
    .expect(safe and used(s) == 0 and s.x == 0 and s.retires == 2 and s.publishes == 0)
    .then(close).expect(safe and s.cap == 0)
}
