module widgets {
  // Coordinates and dimensions are 1/64 pt. A bounded toolbar occupies
  // [0,64) x [0,64) before scaling. Adjacent entries share a uniform height.
  type Item = { id: int, actionId: int, disabled: bool, selected: bool, advance: int, height: int }
  type Rect = { l: int, t: int, r: int, b: int }
  type Button = { id: int, actionId: int, disabled: bool, selected: bool, rect: Rect, bounds: Rect, visible: bool }
  type Input = { name: str, x: int, y: int, xt: str, yt: str, scale: int, clip: Rect, items: List[Item] }
  type Effect = { kind: str, id: int, positional: bool, x: int, y: int }
  type State = {
    live: List[Button], scratch: List[Button], generation: int, staged: bool,
    active: bool, closed: bool, focus: int, capture: int, armed: int, armedAction: int,
    hasPointer: bool, px: int, py: int, hot: int, pressed: int, intent: bool,
    live_owner: int, staged_open: int, live_buffers: int, acquired: int, released: int,
    issued: int, emitted: int, lastEmission: int, table: int, pending: int
  }
  type Result = { err: str, changed: bool, effects: List[Effect], follow: List[Effect],
    fired: bool, owner: int, value: int, serial: int, generation: int }
  type Transition = { state: State, result: Result }
  var idx: int
  var op: str
  var input: Input
  var s: State
  var out: Result
  var audit: bool

  pure val zero = { l: 0, t: 0, r: 0, b: 0 }
  pure val viewport = { l: 0, t: 0, r: 4096, b: 4096 }
  pure def command(name: str): Input = {
    name: name, x: 0, y: 0, xt: "finite", yt: "finite", scale: 1, clip: viewport, items: []
  }
  pure def at(name: str, x: int, y: int): Input = { ...command(name), x: x, y: y }
  pure def stage(items: List[Item]): Input = { ...command("stage"), items: items }
  pure val a = {id: 7, actionId: 9, disabled: false, selected: false, advance: 512, height: 1024}
  pure val b = { ...a, id: 8, actionId: 0, selected: true }
  pure val base: State = {
    live: [], scratch: [], generation: 0, staged: false, active: true, closed: false,
    focus: 0, capture: 0, armed: 0, armedAction: 0, hasPointer: false, px: 0, py: 0,
    hot: 0, pressed: 0, intent: false, live_owner: 1, staged_open: 0, live_buffers: 0,
    acquired: 1, released: 0, issued: 0, emitted: 0, lastEmission: 0, table: 0, pending: 0
  }
  pure val blank: Result = {err: "None", changed: false, effects: [], follow: [],
    fired: false, owner: 0, value: 0, serial: 0, generation: 0}
  pure def smaller(x: int, y: int): int = if (x < y) x else y
  pure def larger(x: int, y: int): int = if (x > y) x else y
  pure def layout(i: Input): List[Button] = {
    val bottom = i.y + 512 + i.items.foldl(0, (h, entry) => larger(h, entry.height))
    i.items.foldl({left:i.x, buttons:[]}, (row, entry) => {
      val right = row.left + entry.advance + 1024
      val r = {l: row.left, t: i.y, r: right, b: bottom}
      val v = {l: larger(0,larger(r.l,i.clip.l)), t: larger(0,larger(r.t,i.clip.t)),
               r: smaller(4096,smaller(r.r,i.clip.r)), b: smaller(4096,smaller(r.b,i.clip.b))}
      val visible = v.l < v.r and v.t < v.b
      val box = {id: entry.id, actionId: entry.actionId, disabled: entry.disabled, selected: entry.selected,
                 rect: r, bounds: if (visible) v else zero, visible: visible}
      {left:right + 256, buttons:row.buttons.append(box)}
    }).buttons
  }
  pure def pick(xs: List[Button], x: int, y: int): int =
    xs.foldl(0, (hit, v) => if (v.visible and not(v.disabled) and
      v.bounds.l <= x and x < v.bounds.r and v.bounds.t <= y and y < v.bounds.b) v.id else hit)
  pure def existsIn(xs: List[Button], owner: int): bool =
    xs.foldl(false,(ok,v) => ok or (v.id == owner and v.visible and not(v.disabled)))
  pure def actionOf(xs: List[Button], owner: int): int =
    xs.foldl(0, (n,v) => if (v.id == owner) v.actionId else n)
  pure def unique(xs: List[Button]): bool =
    xs.foldl(Set(),(ids,v) => ids.union(Set(v.id))).size() == xs.length()
  pure def target(st: State): int = {
    val id = pick(st.live, st.px, st.py)
    if (st.active and st.hasPointer and (st.capture == 0 or id == st.capture)) id else 0
  }
  pure def refresh(st: State): State = {
    val id = target(st)
    { ...st, hot:id, intent:id != 0, pressed: if (id == st.armed) id else 0 }
  }
  pure def effect(kind: str, owner: int): List[Effect] =
    if (owner == 0) [] else [{kind:kind, id:owner, positional:false, x:0, y:0}]
  pure def position(kind: str, owner: int, i: Input): List[Effect] =
    if (owner == 0) [] else [{kind:kind, id:owner, positional:true, x:i.x, y:i.y}]
  pure def rejected(st: State, reason: str): Transition = {state:st, result:{...blank, err:reason}}
  pure def stageRow(st: State, i: Input): Transition = {
    val xs = layout(i)
    if (st.staged) rejected(st,"Already_Staged")
    else if (i.scale != 1 and i.scale != 2) rejected(st,"Invalid_Scale")
    else if (xs.foldl(false,(z,v) => z or v.id == 0)) rejected(st,"Zero_ID")
    else if (not(unique(xs))) rejected(st,"Duplicate_ID")
    else {state:{...st, staged:true, scratch:xs, staged_open:1, live_buffers:st.live_buffers+1,
                 acquired:st.acquired+1, pending:st.acquired+1}, result:blank}
  }
  pure def publishRow(st: State): Transition = {
    val lost = st.capture != 0 and not(existsIn(st.scratch, st.capture))
    val blur = st.focus != 0 and not(existsIn(st.scratch, st.focus))
    val replaced = st.capture != 0 and not(lost) and actionOf(st.scratch, st.capture) != st.armedAction
    val keep = not(lost or replaced)
    val after = refresh({...st, staged:false, live:st.scratch, scratch:[], generation:st.generation+1,
      focus:if (blur) 0 else st.focus, capture:if (keep) st.capture else 0,
      armed:if (keep) st.armed else 0, armedAction:if (keep) st.armedAction else 0,
      staged_open:0, live_buffers:1, released:st.released+(if (st.generation > 0) 1 else 0),
      table:st.pending, pending:0})
    val fx = effect("Cancel",if (lost) st.capture else 0).concat(effect("Blur",if (blur) st.focus else 0))
    {state:after, result:{...blank, changed:true, effects:fx,
       follow:effect("Cancel",if (replaced) st.capture else 0)}}
  }
  pure def pointer(st: State, i: Input): Transition = {
    val finite = i.xt == "finite" and i.yt == "finite"
    val down = i.name == "Down" and finite and st.capture == 0
    val up = i.name == "Up" and st.capture != 0
    val move = i.name == "Move" and finite
    val stop = i.name == "Deactivate" or i.name == "close"
    val cancel = stop or i.name == "Cancel" or (up and not(finite))
    val forget = cancel or i.name == "Leave"
    val pos = down or move or (up and finite)
    val hit = if (finite) pick(st.live,i.x,i.y) else 0
    val focus = if (stop) 0 else if (down) hit else st.focus
    val owner = if (cancel or up) 0 else if (down) hit else st.capture
    val fire = up and finite and hit == st.armed and st.armed != 0
    val closing = i.name == "close"
    val updated = refresh({...st,
      focus:focus, capture:owner, armed:owner, armedAction:actionOf(st.live,owner),
      active:if (stop) false else (st.active or i.name == "Activate"),
      hasPointer:if (forget) false else (pos or st.hasPointer),
      px:if (forget) 0 else if (pos) i.x else st.px,
      py:if (forget) 0 else if (pos) i.y else st.py,
      issued:st.issued+(if (down and hit != 0) 1 else 0),
      emitted:st.emitted+(if (fire) 1 else 0),
      lastEmission:if (fire) st.issued else st.lastEmission})
    val after = if (closing) {...updated, closed:true, live:[], scratch:[], staged:false, live_owner:0,
      live_buffers:0, staged_open:0, table:0, pending:0, released:st.acquired} else updated
    val changes = closing or st.active != after.active or st.focus != focus or st.capture != owner or
      st.hot != after.hot or st.pressed != after.pressed
    val focusFx = if (focus == st.focus) [] else effect("Blur",st.focus).concat(effect("Focus",focus))
    val gesture = if (down) position("Down",hit,i)
      else if (move) position("Move",if (owner == 0) hit else owner,i)
      else if (up and finite) position("Up",st.capture,i) else []
    val fx = effect("Cancel",if (cancel) st.capture else 0).concat(focusFx).concat(gesture)
    {state:after,result:{...blank, changed:changes, effects:fx, fired:fire,
      owner:if (fire) st.armed else 0, value:if (fire) st.armedAction else 0,
      serial:if (fire) st.issued else 0, generation:if (fire) st.generation else 0}}
  }
  pure def transition(st: State, i: Input): Transition =
    if (st.closed) rejected(st,if (i.name == "close") "None" else "Closed")
    else if (i.name == "stage") stageRow(st,i)
    else if (i.name == "publish" or i.name == "discard") {
      if (not(st.staged)) rejected(st,"Not_Staged")
      else if (i.name == "publish") publishRow(st)
      else {state:{...st, staged:false, scratch:[], pending:0, staged_open:0,
             released:st.released+1, live_buffers:st.live_buffers-1}, result:blank}
    }
    else if (st.staged and i.name != "close") rejected(st,"Busy")
    else if (not(st.active) and i.name != "Activate" and i.name != "close") rejected(st,"None")
    else pointer(st,i)

  action init = all {idx'=0, op'="init", input'=command("init"), s'=base, out'=blank, audit'=true}
  action apply(i: Input): bool = {
    val z = transition(s,i)
    val eligible = i.name == "Up" and s.active and not(s.staged) and s.capture != 0 and
      i.xt == "finite" and i.yt == "finite" and pick(s.live,i.x,i.y) == s.capture
    all {
      idx'=idx+1, op'=i.name, input'=i, s'=z.state, out'=z.result,
      audit'=and {
        z.result.fired == eligible,
        not(z.result.fired) or (z.result.serial > s.lastEmission and z.result.owner == s.capture
          and z.result.value == actionOf(s.live,s.capture)),
        z.result.err == "None" or z.state == s,
        i.name != "discard" or (s.live == z.state.live and s.table == z.state.table and s.armed == z.state.armed)
      }
    }
  }
  val safe = and {
    audit, unique(s.live), unique(s.scratch), s.capture == s.armed,
    s.armed == 0 or (s.active and not(s.closed) and existsIn(s.live,s.armed) and s.armedAction == actionOf(s.live,s.armed)),
    s.hot == target(s), s.intent == (s.hot != 0), s.emitted <= s.issued, s.lastEmission <= s.issued,
    s.focus == 0 or existsIn(s.live,s.focus),
    s.pending == 0 or s.pending != s.table, (s.pending != 0) == s.staged,
    (s.table != 0) == (s.generation != 0 and not(s.closed)),
    s.live_owner == (if (s.closed) 0 else 1), s.staged_open == (if (s.staged) 1 else 0),
    s.live_buffers == s.staged_open + (if (s.table != 0) 1 else 0),
    s.acquired - s.released == s.live_owner + s.live_buffers,
    not(s.closed) or (s.acquired == s.released and s.live == [] and s.scratch == [] and not(s.active))
  }

  pure val down = at("Down",768,768)
  pure val up = at("Up",768,768)
  pure val pub = command("publish")
  pure val pair = stage([a,b])
  pure val solo = stage([a])
  pure val disabled = stage([{...a,disabled:true},b])
  pure val clipped = {...pair,clip:{...viewport,l:1792}}
  pure val swap = stage([b,a])
  pure val changed = stage([{...a,actionId:19},b])
  pure val bad = stage([a,a])
  pure val outsideUp = at("Up",1600,768)
  pure val blur = command("Deactivate")
  pure val abort = command("Cancel")
  pure val shut = command("close")
  pure val releaseB = at("Up",2304,768)
  pure val moveB = at("Move",2304,768)
  pure val invalidUp = {...up,x:0,xt:"nan"}
  pure val fractional = {...stage([{...a, advance:513},b]),x:-31,y:17,scale:2,clip:{...viewport,l:31,b:1499}}
  action step = {
    nondet entry = oneOf(Set(a,b))
    nondet nextRow = oneOf(Set(pair,solo,disabled,swap,clipped,changed,bad,fractional,stage([entry]),stage([])))
    nondet pt = oneOf(Set(0,31,768,1535,1536,1792,2304,4096))
    nondet event = oneOf(Set(down,up,moveB,releaseB,at("Move",pt,768),at("Up",pt,768),invalidUp,
      command("Leave"),abort,blur,command("Activate")))
    nondet roll = oneOf(0.to(19))
    if (roll == 0 and idx > 20) apply(shut)
    else if (s.staged) {
      if (roll < 12) apply(pub) else if (roll < 15) apply(command("discard"))
      else if (roll < 17) apply(nextRow) else apply(event)
    } else if (s.generation == 0 or roll < 5) apply(nextRow)
    else if (roll < 8) apply(if (s.capture == 0) down else up)
    else apply(event)
  }
  action dragBack = {
    val seq = [pair, pub, down, moveB, command("Leave"), at("Move",768,768), up, up]
    all { idx < seq.length(), apply(seq[idx]) }
  }
  run dragBack_run = init.then(dragBack).then(dragBack).then(dragBack).then(dragBack).then(dragBack).then(dragBack).then(dragBack).then(dragBack).expect(safe)

  action outside = {
    val seq = [pair, pub, down, releaseB]
    all { idx < seq.length(), apply(seq[idx]) }
  }
  run outside_run = init.then(outside).then(outside).then(outside).then(outside).expect(safe)

  action clipLoss = {
    val seq = [pair, pub, down, clipped, pub, pair, pub, up]
    all { idx < seq.length(), apply(seq[idx]) }
  }
  run clipLoss_run = init.then(clipLoss).then(clipLoss).then(clipLoss).then(clipLoss).then(clipLoss).then(clipLoss).then(clipLoss).then(clipLoss).expect(safe)

  action reorder = {
    val seq = [pair, pub, down, swap, pub, releaseB]
    all { idx < seq.length(), apply(seq[idx]) }
  }
  run reorder_run = init.then(reorder).then(reorder).then(reorder).then(reorder).then(reorder).then(reorder).expect(safe)

  action disable = {
    val seq = [pair, pub, down, disabled, pub, pair, pub, up]
    all { idx < seq.length(), apply(seq[idx]) }
  }
  run disable_run = init.then(disable).then(disable).then(disable).then(disable).then(disable).then(disable).then(disable).then(disable).expect(safe)

  action remove = {
    val seq = [pair, pub, down, stage([b]), pub, pair, pub, up]
    all { idx < seq.length(), apply(seq[idx]) }
  }
  run remove_run = init.then(remove).then(remove).then(remove).then(remove).then(remove).then(remove).then(remove).then(remove).expect(safe)

  action replaceAction = {
    val seq = [pair, pub, down, changed, pub, pair, pub, up]
    all { idx < seq.length(), apply(seq[idx]) }
  }
  run replaceAction_run = init.then(replaceAction).then(replaceAction).then(replaceAction).then(replaceAction).then(replaceAction).then(replaceAction).then(replaceAction).then(replaceAction).expect(safe)

  action deactivate = {
    val seq = [pair, pub, down, blur, up, command("Activate"), up]
    all { idx < seq.length(), apply(seq[idx]) }
  }
  run deactivate_run = init.then(deactivate).then(deactivate).then(deactivate).then(deactivate).then(deactivate).then(deactivate).then(deactivate).expect(safe)

  action cancel = {
    val seq = [pair, pub, down, abort, up]
    all { idx < seq.length(), apply(seq[idx]) }
  }
  run cancel_run = init.then(cancel).then(cancel).then(cancel).then(cancel).then(cancel).expect(safe)

  action nonfinite = {
    val seq = [pair, pub, down, invalidUp, {...down,x:0,xt:"posInf"}, {...moveB,y:0,yt:"negInf"}, down, {...up,y:0,yt:"nan"}]
    all { idx < seq.length(), apply(seq[idx]) }
  }
  run nonfinite_run = init.then(nonfinite).then(nonfinite).then(nonfinite).then(nonfinite).then(nonfinite).then(nonfinite).then(nonfinite).then(nonfinite).expect(safe)

  action duplicate = {
    val seq = [pair, pub, down, down, up]
    all { idx < seq.length(), apply(seq[idx]) }
  }
  run duplicate_run = init.then(duplicate).then(duplicate).then(duplicate).then(duplicate).then(duplicate).expect(safe)

  action rollback = {
    val seq = [pair, pub, down, bad, up]
    all { idx < seq.length(), apply(seq[idx]) }
  }
  run rollback_run = init.then(rollback).then(rollback).then(rollback).then(rollback).then(rollback).expect(safe)

  action staging = {
    val seq = [pub, command("discard"), pair, solo, up, command("discard"), solo, pub]
    all { idx < seq.length(), apply(seq[idx]) }
  }
  run staging_run = init.then(staging).then(staging).then(staging).then(staging).then(staging).then(staging).then(staging).then(staging).expect(safe)

  action closeArmed = {
    val seq = [pair, pub, down, swap, shut, shut, up, pair, pub, command("discard")]
    all { idx < seq.length(), apply(seq[idx]) }
  }
  run closeArmed_run = init.then(closeArmed).then(closeArmed).then(closeArmed).then(closeArmed).then(closeArmed).then(closeArmed).then(closeArmed).then(closeArmed).then(closeArmed).then(closeArmed).expect(safe)

  action edge = {
    val seq = [solo, pub, at("Move",1536,768)]
    all { idx < seq.length(), apply(seq[idx]) }
  }
  run edge_run = init.then(edge).then(edge).then(edge).expect(safe)

  action staleRelease = {
    val seq = [solo, pub, down, outsideUp]
    all { idx < seq.length(), apply(seq[idx]) }
  }
  run staleRelease_run = init.then(staleRelease).then(staleRelease).then(staleRelease).then(staleRelease).expect(safe)

  action empty = {
    val seq = [pair, pub, down, stage([]), pub, up]
    all { idx < seq.length(), apply(seq[idx]) }
  }
  run empty_run = init.then(empty).then(empty).then(empty).then(empty).then(empty).then(empty).expect(safe)

  action stationary = {
    val seq = [pair, pub, moveB, swap, pub, down, up]
    all { idx < seq.length(), apply(seq[idx]) }
  }
  run stationary_run = init.then(stationary).then(stationary).then(stationary).then(stationary).then(stationary).then(stationary).then(stationary).expect(safe)

  action clipEdge = {
    val seq = [fractional, pub, at("Down",31,17), at("Up",31,1499), at("Down",31,17), at("Up",31,1498)]
    all { idx < seq.length(), apply(seq[idx]) }
  }
  run clipEdge_run = init.then(clipEdge).then(clipEdge).then(clipEdge).then(clipEdge).then(clipEdge).then(clipEdge).expect(safe)

  action transfer = {
    val seq = [pair, pub, down, up, at("Down",2304,768), releaseB, disabled, pub, down, up]
    all { idx < seq.length(), apply(seq[idx]) }
  }
  run transfer_run = init.then(transfer).then(transfer).then(transfer).then(transfer).then(transfer).then(transfer).then(transfer).then(transfer).then(transfer).then(transfer).expect(safe)

  action invalidId = {
    val seq = [stage([{...a,id:0}]), {...pair,scale:0}, pair, pub, at("Down",2304,768), releaseB]
    all { idx < seq.length(), apply(seq[idx]) }
  }
  run invalidId_run = init.then(invalidId).then(invalidId).then(invalidId).then(invalidId).then(invalidId).then(invalidId).expect(safe)
}
