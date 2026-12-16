// One fixed generation per host. Tail codes denote "", "x", "日", "😺",
// "cd a", and "x語". Positions are UTF-8 byte offsets from the prompt.
// Key argument = 4 * timestamp + identity (0 nil, 1..3 A/B/C, timestamp 3 invalid).
module host {
  type Frame = {
    phase:int, kind:int, serial:int, tail:int, pos:int, rev:int, depth:int,
    stamp:int, disp:int, deliveries:int, dispatch:int, refused:int, released:int,
    retries:int, applied:int, retired:int, a:bool, b:bool, c:bool, focus:bool,
    normal:bool, marked:bool, dirty:bool, held:bool
  }
  var fixture:int
  var op:str
  var arg:int
  var prev:Frame
  var frame:Frame
  pure def bytes(t:int):int = if (t == 0) 0 else if (t == 1) 1 else if (t == 2) 3 else 4
  pure def base(t:int):Frame = {
    phase:0,kind:0,serial:0,tail:t,pos:bytes(t),rev:if(t == 0) 0 else 1,depth:0,
    stamp:-1,disp:-1,deliveries:0,dispatch:0,refused:0,released:0,retries:0,
    applied:0,retired:0,a:false,b:false,c:false,focus:true,normal:false,
    marked:false,dirty:false,held:false
  }
  action start(gen:int,t:int):bool = all {
    fixture'=gen,op'="init",arg'=t,prev'=base(t),frame'=base(t)
  }
  action init = any {start(1,1),start(2,2),start(1,3),start(2,4),start(1,0)}
  val s = frame
  val plain = { ...s,disp:-1 }
  val ready = s.phase == 0 and s.depth == 0
  val typing = ready and s.focus and not(s.marked) and not(s.normal) and not(s.dirty)
  action emit(label:str,i:int,f:Frame):bool = all {
    fixture'=fixture,op'=label,arg'=i,prev'=s,frame'=f
  }
  pure def spent(f:Frame,id:int):bool = if(id == 1) f.a else if(id == 2) f.b else f.c
  pure def remember(f:Frame,t:int,id:int):Frame = {
    ...f,stamp:t,a:id == 1 or (t == f.stamp and f.a),
    b:id == 2 or (t == f.stamp and f.b),c:id == 3 or (t == f.stamp and f.c)
  }
  action key(t:int,id:int,refusal:bool):bool = {
    val fresh = t < 3 and id > 0 and (t > s.stamp or (t == s.stamp and not(spent(s,id))))
    val k = if(fresh) remember(s,t,id) else s
    val submit = typing and fresh
    val d = if(not(s.focus)) 2 else if(fresh and s.marked) 1 else 0
    val launched = { ...k,disp:d,phase:1,serial:s.dispatch+1,kind:if(s.tail == 4) 2 else 1,
      dispatch:s.dispatch+1,deliveries:s.deliveries+1,rev:s.rev+1,tail:0,pos:0 }
    all {
      s.phase != 3, s.depth == 0, not(s.dirty),
      not(submit) or (s.tail > 0 and s.dispatch < 3),
      not(refusal) or submit,
      emit(if(refusal) "refuse" else "key",t*4+id,
        if(not(submit)) { ...k,disp:d }
        else if(refusal) { ...launched,phase:0,kind:0,rev:s.rev+2,refused:s.refused+1 } else launched)
    }
  }
  action typeText(t:int):bool = all {
    typing,s.tail == 0,emit("type",t,{ ...plain,tail:t,pos:bytes(t),rev:s.rev+1 })
  }
  action mark = all {typing,emit("mark",0,{ ...plain,marked:true })}
  action reset = all {s.marked,s.depth == 0,emit("reset",0,{ ...plain,marked:false })}
  action commit = all {s.marked,s.depth == 0,s.tail == 1,
    emit("commit",0,{ ...plain,marked:false,tail:5,pos:4,rev:s.rev+1 })}
  action esc = all {typing,s.tail == 1,emit("esc",0,{ ...plain,normal:true,pos:0 })}
  action blur = all {s.phase == 0,s.focus,not(s.normal),not(s.dirty),
    emit("blur",0,{ ...plain,focus:false,marked:false })}
  action focus = all {ready,not(s.focus),emit("focus",0,{ ...plain,focus:true })}
  action enter = all {s.marked,s.depth < 2,emit("enter",0,{ ...plain,depth:s.depth+1 })}
  action leave = all {s.depth > 0,emit("leave",0,{ ...plain,depth:s.depth-1 })}
  action pointer = all {s.marked,s.depth == 0,emit("pointer",0,plain)}
  action wheel = all {ready,not(s.dirty),emit("wheel",0,plain)}
  action deferReset = all {s.marked,s.depth == 0,
    emit("deferReset",0,{ ...plain,marked:false,dirty:true })}
  action flush = all {s.dirty,emit("flush",0,{ ...plain,dirty:false })}
  action hold = all {s.phase == 1,not(s.held),
    emit("hold",0,{ ...plain,held:true,retries:s.retries+1 })}
  action cancel = all {s.phase == 1,s.held,emit("cancel",0,{ ...plain,phase:2 })}
  action service = all {s.phase == 1 or s.phase == 2,
    emit("service",0,{ ...plain,phase:0,kind:0,held:false,rev:s.rev+1,
      released:s.released+1,applied:s.applied+(if(s.phase == 1) 1 else 0),
      retired:s.retired+(if(s.phase == 2) 1 else 0) })}
  action close = all {s.phase == 0,not(s.marked),not(s.dirty),not(s.normal),
    emit("close",0,{ ...plain,phase:3,focus:false })}
  action idle = all {s.phase == 3,s.depth == 0,emit("idle",0,plain)}
  action step = any {
    nondet t = 0.to(3).oneOf()
    nondet id = 0.to(3).oneOf()
    key(t,id,false),
    key(2,3,true),typeText(1),typeText(2),typeText(3),typeText(4),
    mark,reset,commit,esc,blur,focus,enter,leave,pointer,wheel,deferReset,flush,
    hold,cancel,service,all {s.dispatch > 0,close},idle
  }
  val safe = and {
    s.serial == s.dispatch, s.serial <= 3, s.deliveries == s.dispatch,
    s.released == s.applied + s.retired,
    s.dispatch == s.refused + s.released + (if(s.kind == 0) 0 else 1),
    s.pos >= 0, s.pos <= bytes(s.tail), s.depth >= 0, s.depth <= 2,
    not(s.held) or s.kind > 0, not(s.marked) or (s.focus and s.phase == 0),
    prev.phase != 3 or s.phase == 3
  }
  run tiesTest = start(2,2).then(mark).then(key(0,1,false)).then(key(0,2,false))
    .then(key(0,1,false)).expect(s.disp == 0 and s.a and s.b)
  run composingReturnTest = start(1,1).then(mark).then(key(1,1,false)).then(reset)
    .then(key(1,1,false)).expect(s.deliveries == 0)
  run vimReturnTest = start(1,1).then(esc).then(key(2,2,false)).expect(s.normal and s.deliveries == 0)
  run nestedBlurCloseTest = start(2,3).then(mark).then(enter).then(enter).then(blur)
    .then(close).then(leave).then(leave).then(idle).expect(s.phase == 3)
  run markResetTest = start(2,0).then(typeText(3)).then(mark).then(pointer).then(wheel)
    .then(deferReset).then(flush).then(blur).then(focus).expect(not(s.dirty))
  run commitTest = start(1,1).then(mark).then(commit).then(key(3,1,false)).then(key(2,0,false))
    .expect(s.tail == 5 and s.stamp == -1)
  run startRefusalTest = start(2,4).then(key(0,1,true)).then(typeText(4)).then(key(1,2,false))
    .then(service).then(typeText(1)).then(key(2,3,false)).then(service).expect(s.refused == 1 and s.serial == 3)
  run heldCancelTest = start(1,1).then(key(0,1,false)).then(hold).then(cancel).then(service)
    .expect(s.released == 1 and s.retired == 1)
}
