module wake {
  var op: str
  var ticket: int
  var busy: bool
  var live: bool
  var armed: int
  var due: bool
  var dispatch: bool
  var deliveries: int
  var now: int

  action init = all {
    op'="init", ticket'=0, busy'=false, live'=true, armed'=0,
    due'=false, dispatch'=false, deliveries'=0, now'=0
  }
  // Tickets 1, 3 and 4 share deadline 9. Ticket 2 is due at 10.
  pure def deadline(n: int): int = if (n==2) 10 else 9
  action core(label: str, k: str, n: int, blocked: bool, t: int): bool = {
    val arm = live and k=="arm"
    val clear = k=="cancel" or k=="stop"
    val check = k=="fire" or k=="poll"
    val valid = live and armed!=0 and n==armed
    val deliver = check and valid and (k=="fire" or due)
    val runNow = deliver and not(blocked)
    all {
      op'=label, ticket'=n, busy'=blocked, live'=(live and k!="stop"), now'=t,
      armed'=if (clear or runNow or (check and not(valid))) 0 else if (arm) n else armed,
      due'=(deliver and blocked), dispatch'=runNow,
      deliveries'=if (arm) 0 else if (runNow) deliveries+1 else deliveries
    }
  }
  action send(k: str, n: int, blocked: bool): bool = core(k,k,n,blocked,now)
  // The unattended scheduler polls its clock instead of waiting for a timer.
  // Reaching the armed deadline is one fire. An earlier clock is a plain poll.
  action sweep(n: int, blocked: bool, t: int): bool =
    core("sweep", if (armed!=0 and t>=deadline(armed)) "fire" else "poll", n, blocked, t)
  action step = {
    nondet k = Set("arm","cancel","fire","poll","stop").oneOf()
    nondet n = Set(1,2,3,4).oneOf()
    nondet b = Set(false,true).oneOf()
    nondet t = Set(8,9,10,11).oneOf()
    any {send(k,n,b), sweep(n,b,t)}
  }
  val safe = deliveries<=1 and (not(dispatch) or (live and not(busy) and armed==0)) and
    (not(due) or (live and busy and armed!=0)) and (live or armed==0)
  run deferredTest = init.then(send("arm",1,false)).then(send("fire",1,true))
    .expect(due and not(dispatch)).then(send("poll",1,true)).expect(due)
    .then(send("poll",1,false)).expect(dispatch and not(due))
    .then(send("poll",1,false)).expect(not(dispatch) and deliveries==1)
  run replaceTest = init.then(send("arm",1,false)).then(send("fire",1,true))
    .then(send("arm",2,false)).then(send("poll",2,false)).expect(not(dispatch) and not(due))
    .then(send("fire",2,false)).expect(dispatch)
  run staleTest = init.then(send("arm",1,false)).then(send("fire",1,true))
    .then(send("poll",2,false)).expect(armed==0 and not(dispatch))
    .then(send("arm",1,false)).then(send("fire",3,false)).expect(not(dispatch))
    .then(send("arm",1,false)).then(send("fire",4,false)).expect(not(dispatch))
  run stopTest = init.then(send("arm",1,false)).then(send("fire",1,true))
    .then(send("cancel",1,false)).then(send("poll",1,false)).expect(not(dispatch))
    .then(send("arm",2,false)).then(send("fire",2,true)).then(send("stop",2,false))
    .then(send("poll",2,false)).expect(not(live) and not(dispatch))
  run sweepEarlyTest = init.then(send("arm",1,false)).then(sweep(1,false,8))
    .expect(not(dispatch) and armed==1 and not(due))
    .then(sweep(1,false,9)).expect(dispatch and armed==0 and deliveries==1)
    .then(sweep(1,false,11)).expect(not(dispatch) and deliveries==1)
  run sweepLateTest = init.then(send("arm",2,false)).then(sweep(2,false,9))
    .expect(not(dispatch) and armed==2)
    .then(sweep(2,false,11)).expect(dispatch and deliveries==1)
  run sweepBusyTest = init.then(send("arm",1,false)).then(sweep(1,true,10))
    .expect(due and not(dispatch))
    .then(sweep(1,true,10)).expect(due and not(dispatch))
    .then(sweep(1,false,10)).expect(dispatch and not(due) and deliveries==1)
  run sweepReplaceTest = init.then(send("arm",1,false)).then(sweep(1,true,9)).expect(due)
    .then(send("arm",2,false)).expect(not(due))
    .then(sweep(2,false,9)).expect(not(dispatch) and armed==2)
    .then(sweep(2,false,10)).expect(dispatch)
  run sweepStaleTest = init.then(send("arm",1,false)).then(sweep(3,false,11))
    .expect(not(dispatch) and armed==0)
    .then(send("arm",2,false)).then(send("cancel",2,false)).then(sweep(2,false,11))
    .expect(not(dispatch))
  run sweepStopTest = init.then(send("arm",1,false)).then(sweep(1,true,10)).then(send("stop",1,false))
    .then(sweep(1,false,11)).expect(not(live) and not(dispatch) and armed==0)
}
