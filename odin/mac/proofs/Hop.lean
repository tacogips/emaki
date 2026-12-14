/-
  Hop.lean: dispatch safety and cancellation of Hop in the macOS editor.

  Scope. A mathematical model of `decide` in odin/mac/hop_route/route.odin over its independent
  Boolean facts and the chord class, and of the abstract effect of that decision on the phase,
  the label count and the selection of the approved odin/hop controller. The controller is
  assumed through its jump contract only: a start or a feed yields one abstract result
  (await, choosing n, jump b or cancel), and the host never moves the selection except by a
  `jump` result of a fresh session.

  Proved over every combination of the facts (exhaustive case analysis over the Booleans and
  the five chord classes):
    * at most one primary owner per delivery, and a Hop-owned input never falls back to the
      editor, Vim or the input method (`owner_ordinary_iff_pass`, `active_input_not_ordinary`);
    * start eligibility (`start_eligible`), refused starts are consumed and never start;
    * held starts and repeats of a consumed key are swallowed (`owned_repeat_consumed`);
    * no feed or jump from a permission-lost (marked or incompatible Vim) or stale state
      (`permission_lost_no_move`, `stale_feed_no_move`);
    * the selection moves only on a jump result of a start or of a fresh feed
      (`selection_moves_only_on_jump`);
    * cancellation is idempotent, ends in Idle with no labels and leaves the selection
      unchanged (`cancel_effect`, `cancel_idempotent`), and the next ordinary key after a
      cancellation is the editor's again (`next_key_is_ordinary`).

  Ownership ordering (round 2): the consumed-key guard changes only for an available delivery
  and never on a passing equivalent probe (`own_unavailable_unchanged`, `own_probe_pass_unchanged`,
  `own_fresh_pass_releases`, `own_repeat_pass_unchanged`, `own_fresh_owned_recorded`).

  Not covered (executable evidence instead): how NSEvent fields become the facts and the
  scalar decoding (including a checked conversion failure on a Command event, which the host
  turns into a consumed cancellation), callback order, allocation failure, GPU lifetimes and pixels. The Odin
  implementation is related to this model by the exhaustive Odin table test
  `test_decide_exhaustive_ownership`, by hop_route.qnt and by the replay in
  odin/mac/hop_replay, which drives the same production procedures.

  No `sorry`, no `admit`, no new axiom.
-/

namespace Emaki.Mac.Hop

inductive Chord where
  | noChord
  | word
  | line
  | char
  | charRow
  deriving DecidableEq, Repr

/-- The owner decision of one delivery. -/
inductive Dec where
  | pass
  | consume
  | start
  | feed
  | cancel
  | cancelCommand
  deriving DecidableEq, Repr

/-- Mirror of `hop_route.decide` after the availability gate. Argument order follows the Odin
`Facts` struct: equivalent, chord, command, escape, scalar, repeat, owned_repeat, active,
start_ok. -/
def inner (equivalent : Bool) (chord : Chord)
    (command escape scalar repeat_ ownedRepeat active startOk : Bool) : Dec :=
  if ownedRepeat = true then Dec.consume
  else if chord ≠ Chord.noChord then
    (if repeat_ = true then Dec.consume
     else if startOk = false then (if active = true then Dec.cancel else Dec.consume)
     else Dec.start)
  else if equivalent = true ∧ command = false then Dec.pass
  else if active = false then Dec.pass
  else if command = true then Dec.cancelCommand
  else if escape = true then Dec.cancel
  else if startOk = false then Dec.cancel
  else if scalar = true then Dec.feed
  else Dec.cancel

/-- has_event, alive, not nested, not busy, focused. -/
def avail (hasEvent alive nested busy focused : Bool) : Bool :=
  hasEvent && alive && !nested && !busy && focused

/-- Mirror of `hop_route.decide`. -/
def route (hasEvent alive nested busy focused equivalent : Bool) (chord : Chord)
    (command escape scalar repeat_ ownedRepeat active startOk : Bool) : Dec :=
  if avail hasEvent alive nested busy focused = true then
    inner equivalent chord command escape scalar repeat_ ownedRepeat active startOk
  else Dec.pass

/-! ## Availability -/

theorem avail_iff (a b c d e : Bool) :
    avail a b c d e = true ↔ (a = true ∧ b = true ∧ c = false ∧ d = false ∧ e = true) := by
  cases a <;> cases b <;> cases c <;> cases d <;> cases e <;> simp [avail]

/-- A nil event, a detached or failed host, a nested or busy delivery or an unfocused editor
runs no Hop transition at all: the ordinary path keeps its behavior. -/
theorem unavailable_is_pass (a b c d e : Bool) (h : avail a b c d e = false)
    (equivalent : Bool) (chord : Chord) (command escape scalar repeat_ ownedRepeat active startOk : Bool) :
    route a b c d e equivalent chord command escape scalar repeat_ ownedRepeat active startOk = Dec.pass := by
  simp [route, h]

/-! ## Owners -/

inductive Owner where
  | ordinary -- the editor, Gekko, Vim or the superclass
  | hop
  | command -- the mapped host command, after Hop was cancelled
  deriving DecidableEq, Repr

def owner : Dec → Owner
  | Dec.pass => Owner.ordinary
  | Dec.consume => Owner.hop
  | Dec.start => Owner.hop
  | Dec.feed => Owner.hop
  | Dec.cancel => Owner.hop
  | Dec.cancelCommand => Owner.command

/-- Exactly one primary owner per decision, and the ordinary path owns a delivery only when
Hop passes it. -/
theorem owner_ordinary_iff_pass (d : Dec) : owner d = Owner.ordinary ↔ d = Dec.pass := by
  cases d <;> simp [owner]

/-- A Hop-owned input has no edit, Vim or input-method fallback: with a live session and a
direct key, the decision is never `pass`. -/
theorem active_input_not_ordinary (chord : Chord) (command escape scalar repeat_ ownedRepeat startOk : Bool) :
    inner false chord command escape scalar repeat_ ownedRepeat true startOk ≠ Dec.pass := by
  cases chord <;> cases command <;> cases escape <;> cases scalar <;> cases repeat_ <;>
    cases ownedRepeat <;> cases startOk <;> simp [inner]

/-- A non-Command equivalent probe never feeds or cancels: it is passed on. -/
theorem equivalent_probe_passes (chord : Chord) (escape scalar active startOk : Bool)
    (h : chord = Chord.noChord) :
    inner true chord false escape scalar false false active startOk = Dec.pass := by
  subst h
  simp [inner]

/-- The next ordinary key after a cancellation belongs to the editor again. -/
theorem next_key_is_ordinary (equivalent command escape scalar startOk : Bool) :
    inner equivalent Chord.noChord command escape scalar false false false startOk = Dec.pass := by
  cases equivalent <;> cases command <;> simp [inner]

/-! ## Starts -/

/-- A start needs a chord, permission, no hold and no consumed repeat. -/
theorem start_eligible (equivalent : Bool) (chord : Chord)
    (command escape scalar repeat_ ownedRepeat active startOk : Bool) :
    inner equivalent chord command escape scalar repeat_ ownedRepeat active startOk = Dec.start →
      chord ≠ Chord.noChord ∧ startOk = true ∧ repeat_ = false ∧ ownedRepeat = false := by
  cases chord <;> cases equivalent <;> cases command <;> cases escape <;> cases scalar <;>
    cases repeat_ <;> cases ownedRepeat <;> cases active <;> cases startOk <;> simp [inner]

/-- A refused start (mark, pending native command or incompatible Vim state) is consumed: it
never starts and never reaches the editor. -/
theorem refused_start_consumed (equivalent : Bool) (chord : Chord)
    (command escape scalar repeat_ ownedRepeat active : Bool) (h : chord ≠ Chord.noChord) :
    inner equivalent chord command escape scalar repeat_ ownedRepeat active false = Dec.consume ∨
    inner equivalent chord command escape scalar repeat_ ownedRepeat active false = Dec.cancel := by
  cases chord <;> simp at h <;> cases equivalent <;> cases command <;> cases escape <;> cases scalar <;>
    cases repeat_ <;> cases ownedRepeat <;> cases active <;> simp [inner]

/-- Held starts and repeats of a consumed key are swallowed, whatever the other facts say. -/
theorem owned_repeat_consumed (equivalent : Bool) (chord : Chord)
    (command escape scalar repeat_ active startOk : Bool) :
    inner equivalent chord command escape scalar repeat_ true active startOk = Dec.consume := by
  simp [inner]

theorem held_chord_consumed (equivalent : Bool) (chord : Chord)
    (command escape scalar ownedRepeat active startOk : Bool) (h : chord ≠ Chord.noChord) :
    inner equivalent chord command escape scalar true ownedRepeat active startOk = Dec.consume := by
  cases chord <;> simp at h <;> cases ownedRepeat <;> simp [inner]

/-! ## Feeding -/

/-- A feed needs a live session, permission and one decoded scalar, and no Command or Escape. -/
theorem feed_needs_session (equivalent : Bool) (chord : Chord)
    (command escape scalar repeat_ ownedRepeat active startOk : Bool) :
    inner equivalent chord command escape scalar repeat_ ownedRepeat active startOk = Dec.feed →
      active = true ∧ scalar = true ∧ startOk = true ∧ command = false ∧ escape = false ∧
        chord = Chord.noChord := by
  cases chord <;> cases equivalent <;> cases command <;> cases escape <;> cases scalar <;>
    cases repeat_ <;> cases ownedRepeat <;> cases active <;> cases startOk <;> simp [inner]

/-- Escape (or Ctrl-[) of a live session cancels only Hop. -/
theorem escape_cancels (scalar repeat_ startOk : Bool) :
    inner false Chord.noChord false true scalar repeat_ false true startOk = Dec.cancel := by
  simp [inner]

/-- Another Command cancels first and then lets the ordinary command mapping run once. -/
theorem command_cancels_then_continues (escape scalar repeat_ startOk : Bool) :
    inner false Chord.noChord true escape scalar repeat_ false true startOk = Dec.cancelCommand := by
  simp [inner]

/-! ## Effects on the phase, the labels and the selection -/

structure St where
  phase : Nat -- 0 Idle, 1 Await_Query, 2 Choosing
  labels : Nat -- live labels, zero unless Choosing
  sel : Nat -- collapsed selection byte
  fresh : Bool -- the session still matches revision, selection and layout

/-- The abstract result of the approved controller's start or feed. -/
inductive Res where
  | await
  | choosing (n : Nat)
  | jump (b : Nat)
  | cancel

def isJump : Res → Bool
  | Res.jump _ => true
  | _ => false

def idle (s : St) : St := { s with phase := 0, labels := 0 }

def enter (s : St) : Res → St
  | Res.await => { s with phase := 1, labels := 0 }
  | Res.choosing n => { s with phase := 2, labels := n }
  | Res.jump b => { idle s with sel := b }
  | Res.cancel => idle s

/-- The abstract effect of one decision. A start replaces any old session. A feed of a stale
session is a cancellation. Pass and consume change nothing. -/
def applyDec : Dec → St → Res → St
  | Dec.pass, s, _ => s
  | Dec.consume, s, _ => s
  | Dec.start, s, r => enter { idle s with fresh := true } r
  | Dec.feed, s, r => if s.fresh = true then enter s r else idle s
  | Dec.cancel, s, _ => idle s
  | Dec.cancelCommand, s, _ => idle s

/-- Cancellation lands in Idle with no labels and leaves the selection untouched. -/
theorem cancel_effect (s : St) (r : Res) :
    (applyDec Dec.cancel s r).phase = 0 ∧ (applyDec Dec.cancel s r).labels = 0 ∧
      (applyDec Dec.cancel s r).sel = s.sel := by
  simp [applyDec, idle]

theorem cancel_command_effect (s : St) (r : Res) :
    (applyDec Dec.cancelCommand s r).phase = 0 ∧ (applyDec Dec.cancelCommand s r).labels = 0 ∧
      (applyDec Dec.cancelCommand s r).sel = s.sel := by
  simp [applyDec, idle]

/-- Cancelling twice is cancelling once. -/
theorem cancel_idempotent (s : St) (r r' : Res) :
    applyDec Dec.cancel (applyDec Dec.cancel s r) r' = applyDec Dec.cancel s r := by
  first
    | (simp only [applyDec]; rfl)
    | simp [applyDec, idle]

/-- The selection moves only on a jump result of a start or of a feed of a fresh session. -/
theorem selection_moves_only_on_jump (d : Dec) (s : St) (r : Res) :
    (applyDec d s r).sel ≠ s.sel →
      isJump r = true ∧ (d = Dec.start ∨ (d = Dec.feed ∧ s.fresh = true)) := by
  rcases s with ⟨p, l, sl, fr⟩
  cases fr <;> cases d <;> cases r <;> simp [applyDec, enter, idle, isJump]

/-- A stale session never jumps: the feed is a cancellation that keeps the selection. -/
theorem stale_feed_no_move (s : St) (r : Res) (h : s.fresh = false) :
    (applyDec Dec.feed s r).sel = s.sel ∧ (applyDec Dec.feed s r).phase = 0 ∧
      (applyDec Dec.feed s r).labels = 0 := by
  simp [applyDec, idle, h]

/-- Permission lost (a live mark, a pending native command or an incompatible Vim state): no
decision for a plain key moves the selection, whatever the controller would say. -/
theorem permission_lost_no_move (equivalent : Bool)
    (command escape scalar repeat_ ownedRepeat active : Bool) (s : St) (r : Res) :
    (applyDec (inner equivalent Chord.noChord command escape scalar repeat_ ownedRepeat active false) s r).sel = s.sel := by
  cases equivalent <;> cases command <;> cases escape <;> cases scalar <;> cases repeat_ <;>
    cases ownedRepeat <;> cases active <;> simp [inner, applyDec, idle]

/-- A refused chord never moves the selection either. -/
theorem refused_start_no_move (equivalent : Bool) (chord : Chord)
    (command escape scalar repeat_ ownedRepeat active : Bool) (h : chord ≠ Chord.noChord)
    (s : St) (r : Res) :
    (applyDec (inner equivalent chord command escape scalar repeat_ ownedRepeat active false) s r).sel = s.sel := by
  cases chord <;> simp at h <;> cases equivalent <;> cases command <;> cases escape <;> cases scalar <;>
    cases repeat_ <;> cases ownedRepeat <;> cases active <;> simp [inner, applyDec, idle]

/-! ## The consumed-key guard

Mirror of `hop_route.own_end`. The guard records the physical key whose first press Hop
consumed so that its auto-repeats are swallowed. It changes only for an available delivery, and
a passing non-Command `performKeyEquivalent:` probe leaves it alone (the same event reaches
`keyDown:` next). `availOk` is the value of `avail`. -/

structure OwnSt where
  code : Nat
  valid : Bool
  deriving DecidableEq

/-- Decisions that record a fresh key: the owned ones, and a consumed press that is not a repeat. -/
def records (d : Dec) (repeat_ : Bool) : Bool :=
  match d with
  | Dec.start => true
  | Dec.feed => true
  | Dec.cancel => true
  | Dec.consume => !repeat_
  | _ => false

def ownEnd (o : OwnSt) (availOk equivalent : Bool) (d : Dec) (code : Nat) (repeat_ : Bool) : OwnSt :=
  if availOk = false then o
  else if equivalent = true ∧ d = Dec.pass then o
  else if records d repeat_ = true then { code := code, valid := true }
  else if repeat_ = false then { o with valid := false }
  else o

/-- A nil, detached, failed, nested, busy or unfocused delivery never mutates the guard. -/
theorem own_unavailable_unchanged (o : OwnSt) (equivalent : Bool) (d : Dec) (code : Nat)
    (repeat_ : Bool) :
    ownEnd o false equivalent d code repeat_ = o := by
  simp [ownEnd]

/-- The same statement through the route's availability facts. -/
theorem own_guard_unchanged_when_route_unavailable (a b c e f : Bool) (h : avail a b c e f = false)
    (o : OwnSt) (equivalent : Bool) (d : Dec) (code : Nat) (repeat_ : Bool) :
    ownEnd o (avail a b c e f) equivalent d code repeat_ = o := by
  simp [ownEnd, h]

/-- A passing equivalent probe leaves the guard for the `keyDown:` that follows. -/
theorem own_probe_pass_unchanged (o : OwnSt) (code : Nat) (repeat_ : Bool) :
    ownEnd o true true Dec.pass code repeat_ = o := by
  simp [ownEnd]

/-- A fresh ordinary press (a pass of an available keyDown) releases the consumed key. -/
theorem own_fresh_pass_releases (o : OwnSt) (code : Nat) :
    (ownEnd o true false Dec.pass code false).valid = false := by
  simp [ownEnd, records]

/-- A repeat that passes neither releases nor records. -/
theorem own_repeat_pass_unchanged (o : OwnSt) (equivalent : Bool) (code : Nat) :
    ownEnd o true equivalent Dec.pass code true = o := by
  cases equivalent <;> simp [ownEnd, records]

/-- A fresh owned decision records its key. -/
theorem own_fresh_owned_recorded (o : OwnSt) (equivalent : Bool) (d : Dec) (code : Nat)
    (h : d = Dec.start ∨ d = Dec.feed ∨ d = Dec.cancel) :
    ownEnd o true equivalent d code false = { code := code, valid := true } := by
  rcases h with h | h | h <;> subst h <;> simp [ownEnd, records]

end Emaki.Mac.Hop
