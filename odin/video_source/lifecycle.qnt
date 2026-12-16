// Two decoder samples, one historical display, one consumer and two GPU tickets.
// A frame key encodes the epoch, request and sample. All seeks target slot 0.
// The lifecycle is bounded to two session epochs and 50 requests per epoch.
module lifecycle {
  type Ticket = { phase: int, gen: int, stamp: int, submitted: int }
  type State = {
    epoch: int, req: int, mail: int, shown: int, valid: int, held: int,
    disposed: int, joined: int, closed: int, emitted: int, acquired: int,
    retains: int, retired: int, rollbacks: int, publications: int,
    a: Ticket, b: Ticket
  }
  type View = {
    refs1: int, refs2: int, originals: int, releases: int, leases: int,
    outstanding: int, poolRefs: int, accepted: int, published: int,
    retainedFirst: int, status: str
  }
  var s: State
  var v: View
  var op: str
  var arg: int

  pure def empty(g: int): Ticket = { phase: 0, gen: g, stamp: 0, submitted: 0 }
  pure def create: State = {
    epoch: 1, req: 1, mail: 0, shown: 0, valid: 0, held: 0, disposed: 0, joined: 0,
    closed: 0, emitted: 0, acquired: 0, retains: 0, retired: 0, rollbacks: 0,
    publications: 0, a: empty(0), b: empty(0)
  }
  pure def num(p: bool): int = if (p) 1 else 0
  pure def key(x: State, sample: int): int = (x.epoch * 100 + x.req) * 10 + sample
  pure def current(x: State, k: int): bool = x.valid == 1 and x.shown == k
  pure def originals(x: State, id: int): int = {
    val detached = x.held != x.shown
    num(x.mail % 10 == id) + num(x.shown % 10 == id) + num(detached and x.held % 10 == id)
  }
  pure def outstanding(x: State): int = num(x.a.phase > 0) + num(x.b.phase > 0)
  pure def view(x: State, result: str): View = {
    val n = originals(x,1) + originals(x,2)
    val runOwner = 1 - x.disposed
    {
      refs1: runOwner + originals(x,1), refs2: runOwner + originals(x,2),
      originals: n, releases: x.emitted - n,
      leases: num(x.mail > 0) + num(x.shown > 0) + num(x.held > 0),
      outstanding: outstanding(x), poolRefs: x.retains - x.retired,
      accepted: num(result == "Show"), published: num(result == "Publish"),
      retainedFirst: num(result == "Bound" or result == "Ready"), status: result
    }
  }
  action transition(name: str, i: int, x: State, result: str): bool = all {
    s' = x, v' = view(x,result), op' = name, arg' = i
  }
  action init = transition("init",0,create,"Ok")
  action seek = all {
    s.disposed == 0, s.req < 50,
    transition("seek",0,{...s, req: s.req+1, valid: 0},"Ok")
  }
  action emit(i: int): bool = all {
    s.disposed == 0, s.mail == 0, s.req > 1, s.valid == 0,
    transition("emit",i,{...s, mail: key(s,i), emitted: s.emitted+1},"Ok")
  }
  action deliver = all {
    s.mail > 0,
    if (s.disposed == 0 and s.mail / 10 == s.epoch*100+s.req)
      transition("deliver",0,{...s, mail: 0, shown: s.mail, valid: 1},"Show")
    else transition("deliver",0,{...s, mail: 0},"Stale")
  }
  action acquire = all {
    s.disposed == 0,
    if (s.valid == 0) transition("acquire",0,s,"Empty")
    else if (s.held > 0) transition("acquire",0,s,"Busy")
    else transition("acquire",0,{...s, held: s.shown, acquired: s.acquired+1},"Ok")
  }
  action invalidRow = all { s.valid == 1, transition("invalidRow",0,s,"Stale") }
  action drop = all { s.held > 0, transition("drop",0,{...s,held: 0},"Ok") }
  pure def ticket(x: State, i: int): Ticket = if (i == 0) x.a else x.b
  pure def setTicket(x: State, i: int, t: Ticket): State =
    if (i == 0) {...x,a: t} else {...x,b: t}

  // Device stimulus: 0 normal, 1 import fails, 2 draw and cleanup fail.
  action encode(mode: int): bool = all {
    s.held > 0, s.disposed == 0, s.closed == 0,
    if (outstanding(s) == 2) transition("encode",mode,s,"Full")
    else if (not(current(s,s.held))) transition("encode",mode,{...s,held: 0},"Stale")
    else if (mode == 1) transition("encode",mode,{...s,held: 0, rollbacks: s.rollbacks+1},"Mapping")
    else {
      val i = num(s.a.phase > 0)
      val t = { phase: if (mode == 2) 1 else 2, gen: ticket(s,i).gen+1, stamp: s.held, submitted: 0 }
      val x = setTicket(s,i,t)
      transition("encode",mode,{...x,held: 0,retains: s.retains+1},if (mode == 2) "Ready" else "Bound")
    }
  }
  action submit(i: int): bool = {
    val t = ticket(s,i)
    all { t.phase == 2, t.submitted == 0, current(s,t.stamp),
      transition("submit",i,setTicket(s,i,{...t,submitted: 1}),"Ok") }
  }
  action observe(name: str, i: int): bool = {
    val t = ticket(s,i)
    all { t.phase == 2,
      transition(name,i,s,if (name == "pending") "Pending" else if (name == "reject") "Refused" else "Stale") }
  }
  action cancel(i: int): bool = {
    val t = ticket(s,i)
    all { t.phase != 0,
      if (t.submitted == 1) transition("cancel",i,s,"Phase")
      else transition("cancel",i,setTicket({...s,retired: s.retired+1},i,empty(t.gen)),"Ok") }
  }
  action finish(i: int, ok: bool): bool = {
    val t = ticket(s,i)
    val publish = ok and current(s,t.stamp)
    val x = {...s, retired: s.retired+1, publications: s.publications+num(publish)}
    all { t.submitted == 1,
      transition(if (ok) "complete" else "error",i,setTicket(x,i,empty(t.gen)),
        if (publish) "Publish" else if (ok) "Ok" else "GPU_Error") }
  }
  action dispose = all { s.disposed == 0,
    transition("dispose",0,{...s,disposed: 1,valid: 0,shown: 0},"Ok") }
  action join = all { s.disposed == 1, s.joined == 0,
    if (s.held != 0 or s.mail != 0) transition("join",0,s,"Busy")
    else transition("join",0,{...s,joined: 1},"Ok") }
  action restart = all { s.joined == 1, s.epoch == 1, s.closed == 0,
    transition("restart",0,{...s,epoch: 2,req: 1,disposed: 0,joined: 0},"Ok") }
  action close = all { s.joined == 1,
    if (outstanding(s) > 0) transition("close",0,s,"Busy")
    else transition("close",0,{...s,closed: 1},"Ok") }

  action step = any {
    invalidRow, seek, emit(1), emit(2), deliver, deliver, acquire, acquire, drop,
    encode(0), encode(0), encode(1), encode(2), submit(0), submit(1),
    observe("pending",0), observe("pending",1), cancel(0), cancel(1),
    finish(0,true), finish(1,true), finish(0,false), finish(1,false),
    all {s.req >= 4, dispose}, join, restart, close
  }
  pure def legal(t: Ticket): bool = and {
    t.phase >= 0, t.phase <= 2, (t.phase == 0) == (t.stamp == 0),
    t.submitted == 0 or t.phase == 2
  }
  val safe = and {
    legal(s.a), legal(s.b), v.poolRefs == v.outstanding, v.outstanding <= 2,
    v.refs1 >= 0, v.refs2 >= 0, v.releases >= 0, v.originals <= 3,
    v.refs1 + v.refs2 == 2*(1-s.disposed) + v.originals,
    v.leases >= v.originals, v.leases <= 3,
    s.valid == 0 or (s.shown > 0 and s.shown / 10 == s.epoch*100+s.req),
    s.disposed == 0 or (s.shown == 0 and s.valid == 0),
    s.joined == 0 or (s.disposed == 1 and v.leases == 0),
    s.closed == 0 or (s.joined == 1 and v.poolRefs == 0),
    v.published == 0 or (s.valid == 1 and op == "complete"),
    s.publications <= s.retired
  }

  run repeatedTest = init.then(seek).then(emit(1)).then(seek).then(deliver)
    .then(emit(1)).then(deliver).then(acquire).then(seek).then(acquire)
    .then(emit(2)).then(deliver).then(encode(0)).then(acquire).then(encode(1))
    .then(dispose).then(join).then(close)
  run discardTest = init.then(seek).then(emit(1)).then(deliver).then(acquire).then(encode(0))
    .then(invalidRow).then(observe("pending",0)).then(observe("reject",0)).then(cancel(0))
    .then(acquire).then(encode(2)).then(cancel(0)).then(dispose).then(join).then(close)
  run reverseTest = init.then(seek).then(emit(1)).then(deliver).then(acquire).then(encode(0))
    .then(submit(0)).then(observe("pending",0)).then(cancel(0)).then(acquire).then(encode(0))
    .then(submit(1)).then(acquire).then(encode(0)).then(drop).then(finish(1,true))
    .then(acquire).then(encode(0)).then(submit(1)).then(seek).then(emit(2)).then(deliver)
    .then(finish(1,false)).then(finish(0,true)).then(dispose).then(join).then(close)
  run reuseTest = init.then(seek).then(emit(1)).then(deliver).then(acquire).then(encode(0))
    .then(submit(0)).then(acquire).then(dispose).then(join).then(drop).then(join).then(close)
    .then(restart).then(seek).then(emit(1)).then(deliver).then(finish(0,true))
    .then(acquire).then(encode(0)).then(observe("forgeStamp",0)).then(observe("forgeRoute",0))
    .then(observe("oldGeneration",0)).then(cancel(0)).then(seek).then(emit(2)).then(dispose)
    .then(join).then(deliver).then(join).then(close)

}
