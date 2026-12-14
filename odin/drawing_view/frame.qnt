// Bounded, implementation-independent model of the odin/drawing_view slot lifecycle
// (lifecycle/lifecycle.odin, driven by frame.odin).
//
// Two caller-owned slots. Each is Empty, Ready or Held. The transition function `tx` below
// is written from the table in design.md "Ownership, failure and replay", not from the
// Odin reducer; the replay in replay/main.odin feeds the same decoded inputs to the
// production reducer and compares every field after every step. Payloads are symbolic:
// the identity of a payload is the ordinal of the acquisition that produced it.
//
// Injected outcomes stand for what real Metal and Gekko work decides: the staging result of
// a preparation, the preflight result of an encode, whether the payload has any work and
// the error found after the first encoder setter. The serial ceiling CEIL is small so
// exhaustion is reachable. Replay covers transitions only, never actual GPU completion.
//
// Each row records the operation, every input (slot, ticket, empty work, failure stages),
// the result, both slots and a witness copy of the pre-state.
module frame {
  type Slot = { phase: str, payload: int, serial: int, ticket: int, acquired: int, released: int }
  type Res = { err: str, ticket: int, release_old: bool, adopt: bool }
  type Step = { s: Slot, r: Res }

  pure val CEIL: int = 3
  pure val S0: Slot = { phase: "empty", payload: 0, serial: 0, ticket: 0, acquired: 0, released: 0 }
  pure val OPS: Set[str] = Set("prepare", "encode", "done", "destroy")
  // Lists with repeats weight the random choice toward success.
  pure val OUTCOMES: List[str] = List("none", "none", "none", "none", "none", "none", "bad_input", "not_ready", "stale", "limit", "allocation", "paths", "text", "metal")
  pure val LATES: List[str] = List("none", "none", "none", "metal", "paths", "text")
  pure val EMPTIES: List[bool] = List(false, false, false, true)
  pure val TICKETS: Set[int] = Set(0, 1, 2, 3, 4)

  var op: str
  var a_slot: int
  var a_outcome: str
  var a_late: str
  var a_empty: bool
  var a_ticket: int
  var r_err: str
  var r_ticket: int
  var r_release: bool
  var r_adopt: bool
  var slots: List[Slot]
  var pre: List[Slot]

  pure def rej(s: Slot, e: str): Step =
    { s: s, r: { err: e, ticket: 0, release_old: false, adopt: false } }

  pure def one(b: bool): int = if (b) 1 else 0

  // The table of design.md, one case per row.
  pure def tx(s: Slot, o: str, outcome: str, late: str, empty: bool, tk: int): Step =
    if (o == "prepare") {
      if (s.phase == "held") rej(s, "busy")
      else if (outcome != "none") rej(s, outcome)
      else {
        s: { ...s, phase: "ready", payload: s.acquired + 1, acquired: s.acquired + 1,
             released: s.released + one(s.payload != 0) },
        r: { err: "none", ticket: 0, release_old: s.payload != 0, adopt: true }
      }
    } else if (o == "encode") {
      if (s.phase == "empty") rej(s, "not_ready")
      else if (s.phase == "held") rej(s, "busy")
      else if (outcome != "none") rej(s, outcome)
      else if (empty) rej(s, "none")
      else if (s.serial >= CEIL) rej(s, "limit")
      else {
        s: { ...s, phase: "held", serial: s.serial + 1, ticket: s.serial + 1 },
        r: { err: late, ticket: s.serial + 1, release_old: false, adopt: false }
      }
    } else if (o == "done") {
      if (s.phase == "held" and tk != 0 and tk == s.ticket)
        { s: { ...s, phase: "ready", ticket: 0 }, r: { err: "none", ticket: 0, release_old: false, adopt: false } }
      else rej(s, "stale")
    } else {
      if (s.phase == "held") rej(s, "busy")
      else {
        s: { ...s, phase: "empty", payload: 0, released: s.released + one(s.payload != 0) },
        r: { err: "none", ticket: 0, release_old: s.payload != 0, adopt: false }
      }
    }

  action init: bool = all {
    op' = "init",
    a_slot' = 0,
    a_outcome' = "none",
    a_late' = "none",
    a_empty' = false,
    a_ticket' = 0,
    r_err' = "none",
    r_ticket' = 0,
    r_release' = false,
    r_adopt' = false,
    slots' = List(S0, S0),
    pre' = List(S0, S0),
  }

  action act(o: str, sl: int, oc: str, lt: str, em: bool, tk: int): bool = {
    val st = tx(slots.nth(sl), o, oc, lt, em, tk)
    all {
      op' = o,
      a_slot' = sl,
      a_outcome' = oc,
      a_late' = lt,
      a_empty' = em,
      a_ticket' = tk,
      r_err' = st.r.err,
      r_ticket' = st.r.ticket,
      r_release' = st.r.release_old,
      r_adopt' = st.r.adopt,
      slots' = slots.replaceAt(sl, st.s),
      pre' = slots,
    }
  }

  action step = {
    nondet o = OPS.oneOf()
    nondet sl = Set(0, 1).oneOf()
    nondet oi = 0.to(length(OUTCOMES) - 1).oneOf()
    nondet li = 0.to(length(LATES) - 1).oneOf()
    nondet ei = 0.to(length(EMPTIES) - 1).oneOf()
    nondet tk = TICKETS.oneOf()
    act(o, sl, OUTCOMES.nth(oi), LATES.nth(li), EMPTIES.nth(ei), tk)
  }

  // ----- independent invariants -----

  pure def slot_ok(s: Slot): bool = and {
    Set("empty", "ready", "held").contains(s.phase),
    (s.phase == "held") == (s.ticket != 0),
    s.ticket <= s.serial,
    s.serial <= CEIL,
    (s.phase == "empty") == (s.payload == 0),
    s.released <= s.acquired,
    s.acquired - s.released == one(s.payload != 0),
    s.payload == 0 or s.payload == s.acquired,
  }

  val other: int = 1 - a_slot
  val before: Slot = pre.nth(a_slot)
  val after: Slot = slots.nth(a_slot)
  val issued: bool = op == "encode" and r_ticket != 0

  val inv_slots: bool = slots.nth(0).slot_ok() and slots.nth(1).slot_ok()

  // Only the addressed slot changes.
  val inv_other: bool = op != "init" implies slots.nth(other) == pre.nth(other)

  // Serials never decrease and advance by one exactly when a ticket is issued.
  val inv_serial: bool = op != "init" implies and {
    after.serial >= before.serial,
    after.serial == before.serial + one(issued),
    after.ticket == (if (issued) after.serial else if (op == "done" and r_err == "none") 0 else before.ticket),
  }

  // A rejection changes nothing, except that a late encode error still owns its ticket.
  val inv_atomic: bool = (op != "init" and r_err != "none" and not(issued)) implies after == before

  // A late error is the only error that comes with a live ticket.
  val inv_ticket: bool = (op != "init") implies and {
    issued implies (after.phase == "held" and r_ticket == after.ticket and r_ticket == before.serial + 1),
    (r_ticket != 0) implies op == "encode",
    (op == "encode" and r_err == "none" and not(issued)) implies after == before,
  }

  // Held payloads never change or release; only a matching done leaves Held.
  val inv_held: bool = (op != "init" and before.phase == "held") implies and {
    after.payload == before.payload,
    after.released == before.released,
    after.acquired == before.acquired,
    (after.phase != "held") iff (op == "done" and r_err == "none"),
  }

  val inv_done: bool = (op == "done" and r_err == "none") implies and {
    before.phase == "held",
    a_ticket != 0,
    a_ticket == before.ticket,
    after.phase == "ready",
    after.payload == before.payload,
  }

  // Replacement releases the old payload exactly once and installs the next identity.
  val inv_prepare: bool = (op == "prepare" and r_err == "none") implies and {
    before.phase != "held",
    after.phase == "ready",
    after.payload == before.acquired + 1,
    r_adopt,
    r_release == (before.payload != 0),
    after.released == before.released + one(before.payload != 0),
  }

  val inv_destroy: bool = (op == "destroy" and r_err == "none") implies and {
    before.phase != "held",
    after.phase == "empty",
    after.payload == 0,
    after.serial == before.serial,
    r_release == (before.payload != 0),
  }

  val safe: bool = and {
    inv_slots,
    inv_other,
    inv_serial,
    inv_atomic,
    inv_ticket,
    inv_held,
    inv_done,
    inv_prepare,
    inv_destroy,
  }

  // ----- deterministic traces (replayable witnesses) -----

  // Prepare, encode, replace while Held is Busy, done, replace, destroy, serial survives.
  run lifecycle_run = init
    .then(act("encode", 0, "none", "none", false, 0))
    .expect(r_err == "not_ready" and r_ticket == 0)
    .then(act("prepare", 0, "none", "none", false, 0))
    .expect(r_err == "none" and after.phase == "ready" and after.payload == 1 and r_adopt and not(r_release))
    .then(act("prepare", 0, "metal", "none", false, 0))
    .expect(r_err == "metal" and after.payload == 1 and after.acquired == 1)
    .then(act("encode", 0, "none", "none", false, 0))
    .expect(r_err == "none" and r_ticket == 1 and after.phase == "held")
    .then(act("prepare", 0, "none", "none", false, 0))
    .expect(r_err == "busy" and after.payload == 1)
    .then(act("destroy", 0, "none", "none", false, 0))
    .expect(r_err == "busy" and after.released == 0)
    .then(act("encode", 0, "none", "none", false, 0))
    .expect(r_err == "busy" and after.serial == 1)
    .then(act("done", 0, "none", "none", false, 2))
    .expect(r_err == "stale" and after.phase == "held")
    .then(act("done", 0, "none", "none", false, 0))
    .expect(r_err == "stale" and after.phase == "held")
    .then(act("done", 0, "none", "none", false, 1))
    .expect(r_err == "none" and after.phase == "ready")
    .then(act("done", 0, "none", "none", false, 1))
    .expect(r_err == "stale")
    .then(act("prepare", 0, "none", "none", false, 0))
    .expect(r_err == "none" and r_release and after.payload == 2 and after.released == 1)
    .then(act("destroy", 0, "none", "none", false, 0))
    .expect(r_err == "none" and after.phase == "empty" and after.released == 2 and after.serial == 1)
    .then(act("destroy", 0, "none", "none", false, 0))
    .expect(r_err == "none" and not(r_release) and after.released == 2)
    .then(act("prepare", 0, "none", "none", false, 0))
    .then(act("encode", 0, "none", "none", false, 0))
    .expect(r_ticket == 2 and after.serial == 2)

  // Empty work, preflight failure and late failure; the late ticket must be retired.
  run failure_run = init
    .then(act("prepare", 1, "none", "none", true, 0))
    .then(act("encode", 1, "stale", "none", false, 0))
    .expect(r_err == "stale" and r_ticket == 0 and after.serial == 0 and after.phase == "ready")
    .then(act("encode", 1, "none", "none", true, 0))
    .expect(r_err == "none" and r_ticket == 0 and after.serial == 0)
    .then(act("encode", 1, "none", "metal", false, 0))
    .expect(r_err == "metal" and r_ticket == 1 and after.phase == "held")
    .then(act("prepare", 1, "none", "none", false, 0))
    .expect(r_err == "busy")
    .then(act("done", 1, "none", "none", false, 1))
    .expect(r_err == "none" and after.phase == "ready")
    .then(act("prepare", 1, "allocation", "none", false, 0))
    .expect(r_err == "allocation" and after.payload == 1)
    .then(act("destroy", 1, "none", "none", false, 0))
    .expect(after.phase == "empty" and slots.nth(0) == S0)

  // Two slots held at once, completed out of order, then ticket exhaustion at CEIL.
  run overlap_run = init
    .then(act("prepare", 0, "none", "none", false, 0))
    .then(act("prepare", 1, "none", "none", false, 0))
    .then(act("encode", 0, "none", "none", false, 0))
    .then(act("encode", 1, "none", "none", false, 0))
    .expect(slots.nth(0).phase == "held" and slots.nth(1).phase == "held")
    .then(act("done", 1, "none", "none", false, 1))
    .expect(slots.nth(0).phase == "held" and slots.nth(1).phase == "ready")
    .then(act("done", 0, "none", "none", false, 1))
    .expect(slots.nth(0).phase == "ready")
    .then(act("encode", 0, "none", "none", false, 0))
    .then(act("done", 0, "none", "none", false, 2))
    .then(act("encode", 0, "none", "none", false, 0))
    .then(act("done", 0, "none", "none", false, 3))
    .expect(after.serial == 3 and after.phase == "ready")
    .then(act("encode", 0, "none", "none", false, 0))
    .expect(r_err == "limit" and r_ticket == 0 and after.serial == 3 and after.phase == "ready")
    .then(act("encode", 0, "none", "none", true, 0))
    .expect(r_err == "none" and after.serial == 3)
}
