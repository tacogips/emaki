module paint {
  // ph: idle, reserved, encoded, discard-only, submitted
  type Slot = { ph: int, gen: int, extent: int }
  type Pin = { serial: int, dim: int }
  pure val emptySlot: Slot = { ph: 0, gen: 0, extent: 0 }
  pure val freePin: Pin = { serial: 0, dim: 0 }
  var slots: List[Slot]
  var pins: List[Pin]
  var live: bool
  var op: str
  var idx: int
  var token: int
  var dimArg: int
  var obs: int
  var status: str
  var legal: bool

  pure def result(s: Slot, k: str, t: int, b: int, opened: bool, idle: bool): str =
    if (not(opened)) "closed"
    else if (k == "drain") (if (idle) "ok" else "busy")
    else if (k == "acquire") {
      if (s.ph != 0) "busy" else if (s.gen == 4) "exhausted"
      else if (b == 0) "unavailable" else "ok"
    }
    else if (t == 0 or t != s.gen) "stale"
    else if (k == "encode") {
      if (s.ph != 1) "busy" else if (b == 0) "discard" else "ok"
    }
    else if (k == "abort") {
      if (s.ph == 0 or s.ph == 4) "busy" else if (b == 0) "pending" else "ok"
    }
    else if (k == "submit") {
      if (s.ph != 2) "busy" else if (b == 0) "pending" else "ok"
    }
    else if (s.ph != 4) "busy" else if (b == 0) "pending"
    else if (b == 2) "gpuError" else "ok"

  pure def advance(s: Slot, k: str, z: int, r: str): Slot =
    if (r == "discard") { ...s, ph: 3 }
    else if (r == "gpuError") { ...s, ph: 0 }
    else if (r != "ok") s
    else if (k == "acquire") { ph: 1, gen: s.gen+1, extent: z }
    else if (k == "encode") { ...s, ph: 2 }
    else if (k == "submit") { ...s, ph: 4 }
    else { ...s, ph: 0 }

  action init = all {
    slots' = [emptySlot,emptySlot], pins' = [freePin,freePin],
    live' = true, legal' = true, op' = "init", idx' = 0,
    token' = 0, dimArg' = 0, obs' = 0, status' = "ok"
  }

  action act(k: str, i: int, t: int, z: int, b: int): bool = {
    val s = slots.nth(i)
    val p = pins.nth(i)
    val idle = Set(0,1).forall(j => slots.nth(j).ph == 0)
    val r = result(s,k,t,b,live,idle)
    val n = advance(s,k,z,r)
    val closing = k == "drain" and r == "ok"
    // Shadow reservation from acquisition until matching discard or terminal evidence.
    val newPin = k == "acquire" and r == "ok"
    val dropPin = p.serial > 0 and t == p.serial and b != 0 and
      ((k == "poll" and s.ph == 4) or (k == "abort" and s.ph >= 1 and s.ph <= 3))
    val nextPin = if (newPin) { serial: s.gen+1, dim: z } else if (dropPin) freePin else p
    all {
      op' = k, idx' = i, token' = t, dimArg' = z, obs' = b, status' = r,
      slots' = if (closing) [emptySlot,emptySlot] else slots.replaceAt(i,n),
      pins' = pins.replaceAt(i,nextPin), live' = (live and not(closing)),
      legal' = and {
        not(newPin) or p == freePin,
        not(closing) or pins == [freePin,freePin],
        s.ph == 0 or (s.gen == n.gen and s.extent == n.extent),
        s.ph != 4 or dropPin or n == s,
        r == "ok" or r == "gpuError" or r == "discard" or n == s,
        k == "drain" or k == "acquire" or t == s.gen or s == n
      }
    }
  }

  action step = {
    nondet i = 0.to(1).oneOf()
    nondet a = 0.to(9).oneOf()
    nondet raw = Set("acquire","encode","abort","submit","poll","drain").oneOf()
    nondet z = 1.to(2).oneOf()
    nondet b = 0.to(5).oneOf()
    val s = slots.nth(i)
    val k = if (a < 6) ["acquire","encode","submit","abort","poll"].nth(s.ph) else raw
    val t = if (k == "acquire" or k == "drain") 0
      else if (a == 9 and s.gen > 0) s.gen - 1 else s.gen
    val evidence = if (b == 0 or k == "drain") 0 else if (k == "poll" and b == 1) 2 else 1
    act(k,i,t,if (k == "acquire") z else 0,evidence)
  }

  val safe = legal and Set(0,1).forall(i => {
    val s = slots.nth(i)
    val p = pins.nth(i)
    and {
      live or s == emptySlot,
      s.gen >= 0, s.gen <= 4, s.ph >= 0, s.ph <= 4,
      if (s.ph == 0) p == freePin else
        (p.serial == s.gen and s.gen > 0 and p.dim == s.extent and Set(1,2).contains(p.dim))
    }
  })

  run reverseTest = init
    .then(act("acquire",0,0,1,1)).then(act("encode",0,1,0,1)).then(act("submit",0,1,0,1))
    .then(act("acquire",1,0,2,1)).then(act("encode",1,1,0,1)).then(act("submit",1,1,0,1))
    .then(act("acquire",0,0,2,1)).expect(status == "busy" and safe)
    .then(act("drain",0,0,0,0)).expect(status == "busy")
    .then(act("poll",1,1,0,2)).expect(status == "gpuError" and slots.nth(0).ph == 4 and safe)
    .then(act("poll",0,1,0,0)).expect(status == "pending")
    .then(act("acquire",1,0,1,1)).then(act("encode",1,2,0,1)).then(act("submit",1,2,0,1))
    .then(act("poll",1,1,0,1)).expect(status == "stale" and slots.nth(1).ph == 4 and safe)
    .then(act("poll",0,1,0,1)).then(act("poll",1,2,0,1))
    .then(act("drain",0,0,0,0)).expect(not(live) and safe)

  run cancelTest = init
    .then(act("acquire",0,0,2,0)).expect(status == "unavailable")
    .then(act("acquire",0,0,2,1)).then(act("encode",0,1,0,0)).expect(status == "discard")
    .then(act("submit",0,1,0,1)).expect(status == "busy")
    .then(act("abort",0,1,0,0)).expect(status == "pending" and safe and
      slots.nth(0).ph == 3 and pins.nth(0) == { serial: 1, dim: 2 })
    .then(act("abort",0,1,0,1)).then(act("acquire",0,0,1,1))
    .then(act("encode",0,2,0,1)).then(act("submit",0,2,0,0)).expect(status == "pending")
    .then(act("abort",0,2,0,1)).expect(status == "ok" and safe)
    .then(act("acquire",0,0,1,1)).then(act("abort",0,3,0,1))
    .then(act("acquire",0,0,2,1)).then(act("abort",0,4,0,1))
    .then(act("acquire",0,0,1,1)).expect(status == "exhausted" and safe)
    .then(act("drain",0,0,0,0)).then(act("poll",0,4,0,1)).expect(status == "closed" and safe)
}
