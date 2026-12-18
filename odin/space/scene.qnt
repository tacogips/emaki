// Two reusable slots. A positive serial names exactly one lifetime.
// One possible link, always slot A to B. Pointer zero means idle.
module scene {
  type State = { issued: int, a: int, b: int, va: bool, vb: bool,
                 focus: int, owner: int, pointer: int, link: bool }
  var st: State
  var op: str
  var id: int
  var arg: int
  var status: str

  pure val empty = { issued: 0, a: 0, b: 0, va: false, vb: false,
                     focus: 0, owner: 0, pointer: 0, link: false }
  pure def live(s: State, i: int): bool =
    i > 0 and (s.a == i or s.b == i)
  pure def visible(s: State, i: int): bool =
    i > 0 and ((s.a == i and s.va) or (s.b == i and s.vb))
  pure def release(s: State): State = s.with("owner",0).with("pointer",0)
  pure def clear(s: State, i: int): State = {
    val t = if (s.owner == i) release(s) else s
    if (t.focus == i) t.with("focus",0) else t
  }
  pure def result(s: State, k: str, i: int, p: int): str =
    if (k == "add") (if (s.a != 0 and s.b != 0) "full" else "ok")
    else if (k == "cancel" or k == "blur" or k == "unlink") "ok"
    else if (k == "up") (if (s.pointer == p) "ok" else "wrongPointer")
    else if (not(live(s,i))) "stale"
    else if (k == "link") (if (i == s.a and p == s.b and p > 0) "ok" else "stale")
    else if (k == "hide" or k == "show" or k == "remove") "ok"
    else if (not(visible(s,i))) "hidden"
    else if (k == "down" and s.pointer != 0) "busy"
    else "ok"

  pure def applyOk(s: State, k: str, i: int, p: int): State = {
    val n = s.issued + 1
    val t = clear(s,i)
    if (k == "add")
      (if (s.a == 0) s.with("a",n).with("va",true).with("issued",n)
       else s.with("b",n).with("vb",true).with("issued",n))
    else if (k == "remove")
      (if (s.a == i) t.with("a",0).with("va",false).with("link",false)
       else t.with("b",0).with("vb",false).with("link",false))
    else if (k == "hide")
      (if (s.a == i) t.with("va",false) else t.with("vb",false))
    else if (k == "show")
      (if (s.a == i) s.with("va",true) else s.with("vb",true))
    else if (k == "link" or k == "unlink") s.with("link",k == "link")
    else if (k == "focus") s.with("focus",i)
    else if (k == "blur") s.with("focus",0)
    else if (k == "down") s.with("owner",i).with("pointer",p).with("focus",i)
    else release(s)
  }
  action init = all {
    st' = empty, op' = "init", id' = 0, arg' = 0, status' = "ok"
  }
  action act(k: str, i: int, p: int): bool = {
    val r = result(st,k,i,p)
    all {
      st' = if (r == "ok") applyOk(st,k,i,p) else st,
      op' = k, id' = i, arg' = p, status' = r
    }
  }
  action step = {
    nondet i = Set(st.a,st.b,1,st.issued,st.issued + 1).oneOf()
    nondet p = Set(1,2).oneOf()
    any {
      act("add",0,0), act("remove",i,0), act("hide",i,0), act("show",i,0),
      act("focus",i,0), act("blur",0,0), act("down",i,p), act("up",0,p),
      act("cancel",0,0), act("link",st.a,st.b), act("unlink",0,0)
    }
  }
  val safe = all {
    st.issued >= 0, st.a >= 0, st.b >= 0, st.a <= st.issued, st.b <= st.issued,
    st.a == 0 or st.a != st.b,
    not(st.va) or st.a > 0, not(st.vb) or st.b > 0,
    st.focus == 0 or visible(st,st.focus),
    st.owner == 0 or visible(st,st.owner),
    (st.owner == 0) == (st.pointer == 0), Set(0,1,2).contains(st.pointer),
    not(st.link) or (st.a > 0 and st.b > 0)
  }

  run visibilityTest = init.then(act("add",0,0)).then(act("add",0,0))
    .then(act("link",1,2)).then(act("down",1,2)).then(act("hide",1,0))
    .expect(st.link and st.owner == 0 and st.focus == 0 and safe)
    .then(act("focus",1,0)).expect(status == "hidden")
    .then(act("show",1,0)).then(act("focus",1,0)).expect(st.focus == 1 and safe)
    .then(act("blur",0,0)).then(act("unlink",0,0)).expect(not(st.link) and safe)

  run reuseTest = init.then(act("add",0,0)).then(act("add",0,0))
    .then(act("add",0,0)).expect(status == "full")
    .then(act("link",1,2)).then(act("down",1,1)).then(act("remove",1,0))
    .expect(not(st.link) and st.pointer == 0 and st.focus == 0 and safe)
    .then(act("add",0,0)).then(act("remove",1,0)).expect(status == "stale" and st.a == 3)
    .then(act("link",3,2)).then(act("remove",2,0)).expect(not(st.link) and safe)

  run captureTest = init.then(act("add",0,0)).then(act("add",0,0))
    .then(act("down",2,1)).then(act("down",1,2)).expect(status == "busy" and st.owner == 2)
    .then(act("up",0,2)).expect(status == "wrongPointer" and st.pointer == 1)
    .then(act("focus",1,0)).then(act("hide",1,0)).expect(st.owner == 2 and safe)
    .then(act("cancel",0,0)).expect(st.pointer == 0)
    .then(act("down",2,2)).then(act("up",0,2)).expect(st.owner == 0 and st.focus == 2 and safe)
}
