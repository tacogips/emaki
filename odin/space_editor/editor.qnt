// Root 1 stays mounted. The right panel can be removed and replaced.
// Text is a single character, "a" or "x". Mark replaces it with "m".
module editor {
  type State = { epoch: int, issued: int, child: int, focus: int,
                 owner: int, pointer: int, marked: int, left: str, right: str }
  var st: State
  var op: str
  var id: int
  var arg: int
  var status: str

  pure val seed = { epoch: 1, issued: 2, child: 2, focus: 0,
                    owner: 0, pointer: 0, marked: 0, left: "a", right: "a" }
  pure def live(s: State, i: int): bool = i == 1 or (i > 1 and i == s.child)
  pure def release(s: State): State = s.with("owner",0).with("pointer",0)
  pure def clear(s: State): State = release(s).with("focus",0).with("marked",0)
  pure def result(s: State, k: str, i: int, p: int): str =
    if (k == "restore" or k == "blur" or k == "cancel") "ok"
    else if (k == "badRestore") "invalid"
    else if (k == "add") (if (s.child == 0) "ok" else "full")
    else if (k == "up") (if (p == s.pointer) "ok" else "wrongPointer")
    else if (k == "down")
      (if (s.pointer != 0) "busy" else if (i == 2 and s.child == 0) "miss" else "ok")
    else if (not(live(s,i))) "stale"
    else if (k == "focus" or k == "remove") "ok"
    else if (s.focus != i) "unfocused"
    else "ok"

  pure def advance(s: State, k: str, i: int, p: int): State = {
    val target = if (i == 1) 1 else s.child
    val t = if (i == s.focus) clear(s) else s
    if (k == "restore") seed.with("epoch",s.epoch + 1)
    else if (k == "add") s.with("issued",s.issued+1).with("child",s.issued+1).with("right","a")
    else if (k == "remove") t.with("child",0).with("right","")
    else if (k == "blur") clear(s)
    else if (k == "focus") (if (i == s.focus) s else clear(s).with("focus",i))
    else if (k == "down") clear(s).with("focus",target).with("owner",target).with("pointer",p)
    else if (k == "up" or k == "cancel") release(s)
    else if (k == "mark") s.with("marked",i)
    else if (i == 1) s.with("marked",0).with("left","x")
    else s.with("marked",0).with("right","x")
  }
  action init = all { st' = seed, op' = "init", id' = 0, arg' = 0, status' = "ok" }
  action act(k: str, i: int, p: int): bool = {
    val r = result(st,k,i,p)
    all {
      st' = if (r == "ok") advance(st,k,i,p) else st,
      op' = k, id' = i, arg' = p, status' = r
    }
  }
  action step = {
    nondet i = Set(1,2,st.issued,st.issued+1).oneOf()
    nondet p = Set(1,2).oneOf()
    nondet j = Set(2,st.issued).oneOf()
    any {
      act("add",0,0), act("remove",j,0), act("focus",i,0), act("blur",0,0),
      act("down",1,p), act("down",2,p), act("up",0,p), act("cancel",0,0),
      act("mark",i,0), act("commit",i,0), act("restore",0,0), act("badRestore",0,0)
    }
  }
  val safe = all {
    st.epoch >= 1, st.issued >= 2, st.child == 0 or st.child == st.issued,
    st.focus == 0 or live(st,st.focus),
    st.owner == 0 or (st.owner == st.focus and live(st,st.owner)),
    (st.owner == 0) == (st.pointer == 0), Set(0,1,2).contains(st.pointer),
    st.marked == 0 or (st.marked == st.focus and live(st,st.marked)),
    Set("a","x").contains(st.left),
    if (st.child == 0) st.right == "" else Set("a","x").contains(st.right)
  }

  run reuseTest = init.then(act("add",0,0)).expect(status == "full")
    .then(act("down",2,1)).then(act("mark",2,0)).then(act("remove",2,0))
    .expect(st.focus == 0 and st.marked == 0 and st.owner == 0 and safe)
    .then(act("down",2,2)).expect(status == "miss")
    .then(act("add",0,0)).then(act("focus",2,0)).expect(status == "stale" and st.child == 3)
    .then(act("up",0,1)).expect(status == "wrongPointer" and safe)

  run focusTest = init.then(act("down",1,2)).then(act("down",2,1)).expect(status == "busy")
    .then(act("up",0,1)).expect(status == "wrongPointer" and st.owner == 1)
    .then(act("mark",1,0)).then(act("focus",2,0))
    .expect(st.owner == 0 and st.marked == 0 and st.left == "a")
    .then(act("commit",1,0)).expect(status == "unfocused")
    .then(act("mark",2,0)).then(act("commit",2,0)).expect(st.right == "x" and safe)

  run restoreTest = init.then(act("down",2,2)).then(act("commit",2,0))
    .then(act("mark",2,0)).then(act("badRestore",0,0))
    .expect(status == "invalid" and st.epoch == 1 and st.marked == 2 and st.pointer == 2 and st.right == "x")
    .then(act("restore",0,0)).expect(st.epoch == 2 and st.marked == 0 and st.focus == 0 and st.right == "a" and safe)
    .then(act("up",0,2)).expect(status == "wrongPointer")
}
