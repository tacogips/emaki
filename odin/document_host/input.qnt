// Independent model of the read-only Vim key reducer of odin/document_host (vim.odin).
// Written from design.md "read-only Vim", not from the Odin source.
//
// State: phase 0 Idle, 1 Pending_G, 2 Reject_Motion, 3 Reject_G, 4 Reject_Argument;
// count (Normal count, 0 when absent, capped at 10000); digits (a nonzero digit was swallowed after
// d, c or y). Effects: act 0 Consumed, 1 Denied, 2 Move with motion and mcount.
//
// Motions: 0 none, 1 Left, 2 Right, 3 Down, 4 Up, 5 Line_Start, 6 Line_End, 7 Word_Forward,
// 8 Word_Back, 9 Word_End, 10 Doc_Start, 11 Doc_End, 12 Toggle_Visual.
//
// Keys are Unicode scalars of unmodified printables. `ctrl` marks Ctrl+key; only Ctrl+R is an edit
// (Redo, denied). Every post-state records the key and ctrl inputs, the previous phase, and the
// effect, so replay checks the projected state and the effect after every step.
module input {
  type R = { phase: int, count: int, digits: bool, act: int, motion: int, mcount: int }

  pure val CMAX: int = 10000

  var op: str
  var key: int
  var ctrl: bool
  var pre: int
  var phase: int
  var count: int
  var digits: bool
  var act: int
  var motion: int
  var mcount: int

  pure def mk(p: int, c: int, d: bool, a: int, m: int, n: int): R =
    { phase: p, count: c, digits: d, act: a, motion: m, mcount: n }

  pure def imin(a: int, b: int): int = if (a < b) a else b
  pure def imax(a: int, b: int): int = if (a > b) a else b

  pure def is_edit(k: int): bool =
    Set(105, 73, 97, 65, 111, 79, 114, 82, 115, 83, 120, 88, 112, 80, 117, 85, 68, 67, 74, 58, 126).contains(k)

  pure def is_arg(k: int): bool = Set(102, 70, 116, 84, 105, 97).contains(k)

  pure def mv(m: int, n: int): R = mk(0, 0, false, 2, m, n)

  pure def idle(c: int, k: int): R = {
    val n = imax(c, 1)
    if (k >= 49 and k <= 57) mk(0, imin(c * 10 + k - 48, CMAX), false, 0, 0, 0)
    else if (k == 48) { if (c > 0) mk(0, imin(c * 10, CMAX), false, 0, 0, 0) else mv(5, 1) }
    else if (k == 100 or k == 99 or k == 121) mk(2, 0, false, 1, 0, 0)
    else if (k == 103) mk(1, c, false, 0, 0, 0)
    else if (k == 104) mv(1, n)
    else if (k == 108) mv(2, n)
    else if (k == 106) mv(3, n)
    else if (k == 107) mv(4, n)
    else if (k == 36) mv(6, 1)
    else if (k == 119) mv(7, n)
    else if (k == 98) mv(8, n)
    else if (k == 101) mv(9, n)
    else if (k == 71) mv(11, 1)
    else if (k == 118) mv(12, 1)
    else if (is_edit(k)) mk(0, 0, false, 1, 0, 0)
    else mk(0, 0, false, 0, 0, 0)
  }

  pure def reject_motion(c: int, d: bool, k: int): R =
    if (k >= 49 and k <= 57) mk(2, 0, true, 1, 0, 0)
    else if (k == 48) { if (d) mk(2, c, d, 1, 0, 0) else mk(0, 0, false, 1, 0, 0) }
    else if (k == 103) mk(3, 0, false, 1, 0, 0)
    else if (is_arg(k)) mk(4, 0, false, 1, 0, 0)
    else mk(0, 0, false, 1, 0, 0)

  pure def reduce(p: int, c: int, d: bool, k: int, ct: bool): R =
    if (ct) mk(0, 0, false, if (k == 114) 1 else 0, 0, 0)
    else if (p == 3 or p == 4) mk(0, 0, false, 1, 0, 0)
    else if (p == 2) reject_motion(c, d, k)
    else if (p == 1) { if (k == 103) mk(0, 0, false, 2, 10, 1) else mk(0, 0, false, 0, 0, 0) }
    else idle(c, k)

  pure val KEYS: Set[int] = Set(104, 108, 106, 107, 48, 49, 53, 57, 100, 99, 121, 103, 102, 105, 120, 71, 36, 119, 98, 101, 118, 122, 114, 112, 58)

  action init = all {
    op' = "init", key' = 0, ctrl' = false, pre' = 0,
    phase' = 0, count' = 0, digits' = false, act' = 0, motion' = 0, mcount' = 0,
  }

  action press(k: int, ct: bool): bool = {
    val r = reduce(phase, count, digits, k, ct)
    all {
      op' = "key", key' = k, ctrl' = ct, pre' = phase,
      phase' = r.phase, count' = r.count, digits' = r.digits,
      act' = r.act, motion' = r.motion, mcount' = r.mcount,
    }
  }

  action step = {
    // Half of the steps draw from digits only so that random runs reach the count cap.
    nondet pool = Set(Set(49, 53, 57, 48), KEYS).oneOf()
    nondet k = pool.oneOf()
    nondet ct = Set(false, false, false, true).oneOf()
    press(k, ct)
  }

  val safe: bool = and {
    count >= 0, count <= CMAX,
    act == 2 implies and { mcount >= 1, mcount <= CMAX, motion >= 1, motion <= 12, phase == 0 },
    act != 2 implies and { motion == 0, mcount == 0 },
    phase >= 2 implies count == 0,
    phase != 2 implies not(digits),
    (phase == 2 or phase == 3 or phase == 4) implies act == 1,
    (ctrl and key == 114) implies and { act == 1, phase == 0 },
    // an edit key never yields a Move, and Reject_G / Reject_Argument always deny
    (op == "key" and not(ctrl) and pre == 0 and is_edit(key)) implies act == 1,
    // Ctrl chords other than Ctrl+R are consumed and reset the prefix, so they are excluded here
    (op == "key" and not(ctrl) and pre >= 3) implies and { act == 1, phase == 0 },
  }

  // Cases that random runs must reach (each is expected to be violated).
  val never_cap: bool = not(count == CMAX)
  val never_deny_g: bool = not(pre == 3 and act == 1)
  val never_pending_gg: bool = not(pre == 1 and act == 2 and motion == 10)
  val never_ctrl_redo: bool = not(ctrl and key == 114)

  run countedMoveTest =
    init.then(press(53, false)).then(press(53, false)).then(press(108, false))
      .expect(safe and act == 2 and motion == 2 and mcount == 55 and phase == 0 and count == 0)

  run ggTest =
    init.then(press(103, false)).then(press(103, false))
      .expect(safe and pre == 1 and act == 2 and motion == 10 and mcount == 1)

  run operatorDeniedTest =
    init.then(press(121, false)).then(press(53, false)).then(press(48, false)).then(press(104, false))
      .expect(safe and pre == 2 and act == 1 and phase == 0)

  run operatorArgumentTest =
    init.then(press(100, false)).then(press(102, false)).then(press(120, false))
      .expect(safe and pre == 4 and act == 1 and phase == 0)

  run ctrlRedoTest =
    init.then(press(114, true))
      .expect(safe and act == 1 and phase == 0)

  run countCapTest =
    init.then(press(57, false)).then(press(57, false)).then(press(57, false)).then(press(57, false)).then(press(57, false))
      .then(press(104, false))
      .expect(safe and act == 2 and motion == 1 and mcount == 10000)
}
