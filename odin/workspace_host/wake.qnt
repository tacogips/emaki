module wake {
  var op: str
  var ticket: int
  var busy: bool
  var live: bool
  var armed: int
  var due: bool
  var dispatch: bool
  var deliveries: int

  action init = all {
    op'="init", ticket'=0, busy'=false, live'=true, armed'=0,
    due'=false, dispatch'=false, deliveries'=0
  }
  action send(k: str, n: int, blocked: bool): bool = {
    val arm = live and k=="arm"
    val clear = k=="cancel" or k=="stop"
    val check = k=="fire" or k=="poll"
    val valid = live and armed!=0 and n==armed
    val deliver = check and valid and (k=="fire" or due)
    val runNow = deliver and not(blocked)
    all {
      op'=k, ticket'=n, busy'=blocked, live'=(live and k!="stop"),
      armed'=if (clear or runNow or (check and not(valid))) 0 else if (arm) n else armed,
      due'=(deliver and blocked), dispatch'=runNow,
      deliveries'=if (arm) 0 else if (runNow) deliveries+1 else deliveries
    }
  }
  action step = {
    nondet k = Set("arm","cancel","fire","poll","stop").oneOf()
    nondet n = Set(1,2,3,4).oneOf()
    nondet b = Set(false,true).oneOf()
    send(k,n,b)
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
}
