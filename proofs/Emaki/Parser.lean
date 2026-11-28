/-
Escape-sequence parser model (after Paul Williams' DEC-compatible state machine).

This file is the source of truth for `src/term/parser.ts`:
* `transition` is exported as the table `src/term/generated/parser-table.ts`.
* `step` is mirrored line for line by `VtParser.feed`.
-/
namespace Emaki.Parser

inductive State where
  | ground | escape | escapeIntermediate
  | csiEntry | csiParam | csiIntermediate | csiIgnore
  | dcsEntry | dcsParam | dcsIntermediate | dcsPassthrough | dcsIgnore
  | oscString | sosPmApcString
  deriving DecidableEq, Repr, Inhabited

def State.toNat : State → Nat
  | .ground => 0 | .escape => 1 | .escapeIntermediate => 2
  | .csiEntry => 3 | .csiParam => 4 | .csiIntermediate => 5 | .csiIgnore => 6
  | .dcsEntry => 7 | .dcsParam => 8 | .dcsIntermediate => 9 | .dcsPassthrough => 10 | .dcsIgnore => 11
  | .oscString => 12 | .sosPmApcString => 13

def State.all : List State :=
  [.ground, .escape, .escapeIntermediate, .csiEntry, .csiParam, .csiIntermediate, .csiIgnore,
   .dcsEntry, .dcsParam, .dcsIntermediate, .dcsPassthrough, .dcsIgnore, .oscString, .sosPmApcString]

inductive Action where
  | ignore | print | execute | collect | param | escDispatch | csiDispatch | oscPut
  deriving DecidableEq, Repr, Inhabited

def Action.toNat : Action → Nat
  | .ignore => 0 | .print => 1 | .execute => 2 | .collect => 3 | .param => 4
  | .escDispatch => 5 | .csiDispatch => 6 | .oscPut => 7

/-- Number of input classes: code points below `0xA0` map to themselves, everything else to `0xA0`. -/
def classes : Nat := 161

def classOf (c : Nat) : Nat := if c < 0xA0 then c else 0xA0

/-- `lo ≤ c ≤ hi`. -/
@[inline] def within (c lo hi : Nat) : Bool := lo ≤ c && c ≤ hi

/-- C0 controls that are executed in most states (everything below 0x20 except CAN, SUB and ESC). -/
def isC0 (c : Nat) : Bool := c < 0x20 && c != 0x18 && c != 0x1A && c != 0x1B

/-- The transition for class `c` in state `s`: the action and, when the state changes
    (or is re-entered), the next state. `none` means "stay without entry actions". -/
def transition (s : State) (c : Nat) : Action × Option State :=
  -- Transitions that apply in every state.
  if c == 0x18 || c == 0x1A then (.execute, some .ground)
  else if c == 0x1B then (.ignore, some .escape)
  else if within c 0x80 0x9F then (.ignore, none)
  else match s with
  | .ground =>
    if isC0 c then (.execute, none)
    else if c == 0x7F then (.ignore, none)
    else (.print, none)
  | .escape =>
    if isC0 c then (.execute, none)
    else if within c 0x20 0x2F then (.collect, some .escapeIntermediate)
    else if c == 0x5B then (.ignore, some .csiEntry)
    else if c == 0x5D then (.ignore, some .oscString)
    else if c == 0x50 then (.ignore, some .dcsEntry)
    else if c == 0x58 || c == 0x5E || c == 0x5F then (.ignore, some .sosPmApcString)
    else if within c 0x30 0x7E then (.escDispatch, some .ground)
    else if c == 0x7F then (.ignore, none)
    else (.ignore, some .ground)
  | .escapeIntermediate =>
    if isC0 c then (.execute, none)
    else if within c 0x20 0x2F then (.collect, none)
    else if within c 0x30 0x7E then (.escDispatch, some .ground)
    else if c == 0x7F then (.ignore, none)
    else (.ignore, some .ground)
  | .csiEntry =>
    if isC0 c then (.execute, none)
    else if within c 0x20 0x2F then (.collect, some .csiIntermediate)
    else if within c 0x30 0x3B then (.param, some .csiParam)
    else if within c 0x3C 0x3F then (.collect, some .csiParam)
    else if within c 0x40 0x7E then (.csiDispatch, some .ground)
    else (.ignore, none)
  | .csiParam =>
    if isC0 c then (.execute, none)
    else if within c 0x20 0x2F then (.collect, some .csiIntermediate)
    else if within c 0x30 0x3B then (.param, none)
    else if within c 0x3C 0x3F then (.ignore, some .csiIgnore)
    else if within c 0x40 0x7E then (.csiDispatch, some .ground)
    else (.ignore, none)
  | .csiIntermediate =>
    if isC0 c then (.execute, none)
    else if within c 0x20 0x2F then (.collect, none)
    else if within c 0x30 0x3F then (.ignore, some .csiIgnore)
    else if within c 0x40 0x7E then (.csiDispatch, some .ground)
    else (.ignore, none)
  | .csiIgnore =>
    if isC0 c then (.execute, none)
    else if within c 0x40 0x7E then (.ignore, some .ground)
    else (.ignore, none)
  | .dcsEntry =>
    if within c 0x20 0x2F then (.collect, some .dcsIntermediate)
    else if c == 0x3A then (.ignore, some .dcsIgnore)
    else if within c 0x30 0x3B then (.param, some .dcsParam)
    else if within c 0x3C 0x3F then (.collect, some .dcsParam)
    else if within c 0x40 0x7E then (.ignore, some .dcsPassthrough)
    else (.ignore, none)
  | .dcsParam =>
    if within c 0x20 0x2F then (.collect, some .dcsIntermediate)
    else if c == 0x3A || within c 0x3C 0x3F then (.ignore, some .dcsIgnore)
    else if within c 0x30 0x3B then (.param, none)
    else if within c 0x40 0x7E then (.ignore, some .dcsPassthrough)
    else (.ignore, none)
  | .dcsIntermediate =>
    if within c 0x20 0x2F then (.collect, none)
    else if within c 0x30 0x3F then (.ignore, some .dcsIgnore)
    else if within c 0x40 0x7E then (.ignore, some .dcsPassthrough)
    else (.ignore, none)
  | .dcsPassthrough => (.ignore, none)
  | .dcsIgnore => (.ignore, none)
  | .oscString =>
    if c == 0x07 then (.ignore, some .ground)
    else if c < 0x20 || c == 0x7F then (.ignore, none)
    else (.oscPut, none)
  | .sosPmApcString => (.ignore, none)

/-- Table cell: `action * 16 + next`, where `next = 15` means "stay". -/
def encode (t : Action × Option State) : Nat :=
  t.1.toNat * 16 + (match t.2 with | some s => s.toNat | none => 15)

/-- The whole table, row-major by state, as exported to TypeScript. -/
def table : List Nat :=
  State.all.flatMap fun s => (List.range classes).map fun c => encode (transition s c)

def maxParams : Nat := 32
def maxParamValue : Nat := 65535
def maxCollect : Nat := 2
def maxOsc : Nat := 4096

inductive Event where
  | print (c : Nat)
  | execute (c : Nat)
  /-- `params` are in order; the flag marks a sub-parameter (introduced by `:`). -/
  | csi (final : Nat) (collect : List Nat) (params : List (Nat × Bool))
  | esc (final : Nat) (collect : List Nat)
  | osc (data : List Nat)
  deriving DecidableEq, Repr

structure Parser where
  state : State := .ground
  /-- Most recent parameter first. -/
  params : List (Nat × Bool) := []
  /-- Most recent collected byte first. -/
  collect : List Nat := []
  ignore : Bool := false
  /-- Most recent code point first. -/
  osc : List Nat := []
  deriving DecidableEq, Repr, Inhabited

def Parser.clear (p : Parser) : Parser := { p with params := [], collect := [], ignore := false }

/-- Fold one parameter byte (a digit, `;` or `:`) into the parameter list. -/
def Parser.param (p : Parser) (c : Nat) : Parser :=
  let params := if p.params.isEmpty then [(0, false)] else p.params
  if c == 0x3A || c == 0x3B then
    if params.length < maxParams then { p with params := (0, c == 0x3A) :: params }
    else { p with params := params, ignore := true }
  else
    match params with
    | (v, sub) :: rest => { p with params := (min maxParamValue (v * 10 + (c - 0x30)), sub) :: rest }
    | [] => p

def Parser.collectByte (p : Parser) (c : Nat) : Parser :=
  if p.collect.length < maxCollect then { p with collect := c :: p.collect } else { p with ignore := true }

/-- Leaving the OSC state delivers the string. -/
def Parser.exitOsc (p : Parser) (leaving : Bool) : Parser × List Event :=
  if leaving && p.state == .oscString then ({ p with osc := [] }, [Event.osc p.osc.reverse]) else (p, [])

def Parser.act (p : Parser) (a : Action) (c : Nat) : Parser × List Event :=
  match a with
  | .ignore => (p, [])
  | .print => (p, [Event.print c])
  | .execute => (p, [Event.execute c])
  | .collect => (p.collectByte c, [])
  | .param => (p.param c, [])
  | .escDispatch => (p, if p.ignore then [] else [Event.esc c p.collect.reverse])
  | .csiDispatch => (p, if p.ignore then [] else [Event.csi c p.collect.reverse p.params.reverse])
  | .oscPut => (if p.osc.length < maxOsc then { p with osc := c :: p.osc } else p, [])

/-- Entering a sequence introducer, or returning to ground, resets the collected parameters. -/
def Parser.enter (p : Parser) : Option State → Parser
  | none => p
  | some next =>
    let p := { p with state := next }
    if next == .ground || next == .escape || next == .csiEntry || next == .dcsEntry then p.clear else p

/-- Consume one code point: exit action, transition action, entry action. -/
def step (p : Parser) (c : Nat) : Parser × List Event :=
  let t := transition p.state (classOf c)
  let r1 := p.exitOsc t.2.isSome
  let r2 := r1.1.act t.1 c
  (r2.1.enter t.2, r1.2 ++ r2.2)

def feed (p : Parser) : List Nat → Parser × List Event
  | [] => (p, [])
  | c :: cs =>
    let (p1, e1) := step p c
    let (p2, e2) := feed p1 cs
    (p2, e1 ++ e2)

/-! ## Properties -/

set_option maxRecDepth 1000000

/-- Feeding a stream in two chunks is the same as feeding it at once: chunk boundaries are invisible. -/
theorem feed_append (p : Parser) (a b : List Nat) :
    feed p (a ++ b) = ((feed (feed p a).1 b).1, (feed p a).2 ++ (feed (feed p a).1 b).2) := by
  induction a generalizing p with
  | nil => simp [feed]
  | cons c cs ih => simp [feed, ih, List.append_assoc]

/-- The table has one cell per state and class, and every cell fits a byte. -/
theorem table_length : table.length = 14 * classes := by decide
theorem table_bytes : ∀ v ∈ table, v < 256 := by decide

/-- The interpreter's fast path: in the ground state exactly the code points that are not
    C0, DEL or C1 print and stay. `VtParser.feed` uses this test to scan printable runs. -/
def groundPrintable (c : Nat) : Bool := c ≥ 0x20 && c != 0x7F && !(within c 0x80 0x9F)

theorem ground_fast_path : ∀ c, c < classes →
    (transition .ground c = (.print, none)) = (groundPrintable c = true) := by decide

theorem classOf_printable (c : Nat) : groundPrintable (classOf c) = groundPrintable c := by
  unfold classOf groundPrintable within
  split <;> simp <;> omega

theorem classOf_lt (c : Nat) : classOf c < classes := by
  unfold classOf classes; split <;> omega

/-- Printing happens only in the ground state. -/
theorem print_only_ground : ∀ s ∈ State.all, ∀ c, c < classes →
    (transition s c).1 = .print → s = .ground := by decide

theorem State.mem_all (s : State) : s ∈ State.all := by cases s <;> decide

theorem print_printable : ∀ s ∈ State.all, ∀ c, c < classes →
    (transition s c).1 = .print → groundPrintable c = true := by decide

/-- A printed code point is never a C0 control, DEL or a C1 control. -/
theorem step_print_printable (p : Parser) (c d : Nat) (h : Event.print d ∈ (step p c).2) :
    groundPrintable d = true := by
  have key := print_printable p.state (State.mem_all _) (classOf c) (classOf_lt c)
  rw [classOf_printable] at key
  simp only [step, List.mem_append] at h
  rcases h with h | h
  · unfold Parser.exitOsc at h; split at h <;> simp at h
  · generalize (transition p.state (classOf c)).1 = a at h key
    unfold Parser.act at h
    cases a <;> simp at h key
    subst h; exact key

/-- Size bounds maintained by every step. -/
def Bounded (p : Parser) : Prop :=
  p.params.length ≤ maxParams ∧ (∀ v ∈ p.params, v.1 ≤ maxParamValue) ∧
  p.collect.length ≤ maxCollect ∧ p.osc.length ≤ maxOsc

theorem Bounded.init : Bounded {} := by simp [Bounded]

theorem Bounded.clear {p : Parser} (h : Bounded p) : Bounded p.clear := by
  simp_all [Bounded, Parser.clear]

theorem Bounded.setState {p : Parser} (h : Bounded p) (s : State) : Bounded { p with state := s } := h

theorem Bounded.collectByte {p : Parser} (h : Bounded p) (c : Nat) : Bounded (p.collectByte c) := by
  unfold Parser.collectByte
  split
  · obtain ⟨h1, h2, h3, h4⟩ := h
    refine ⟨h1, h2, ?_, h4⟩
    simp only [List.length_cons]; simp only [maxCollect] at *; omega
  · exact h

theorem Bounded.param {p : Parser} (h : Bounded p) (c : Nat) : Bounded (p.param c) := by
  obtain ⟨h1, h2, h3, h4⟩ := h
  have hq : (if p.params.isEmpty then [(0, false)] else p.params).length ≤ maxParams ∧
      ∀ v ∈ (if p.params.isEmpty then [(0, false)] else p.params), v.1 ≤ maxParamValue := by
    split
    · simp [maxParams, maxParamValue]
    · exact ⟨h1, h2⟩
  unfold Parser.param
  generalize (if p.params.isEmpty then [(0, false)] else p.params) = q at hq
  obtain ⟨q1, q2⟩ := hq
  simp only
  split
  · split
    · refine ⟨?_, ?_, h3, h4⟩
      · simp only [List.length_cons]; omega
      · intro v hv
        cases hv with
        | head => simp
        | tail _ hv => exact q2 v hv
    · exact ⟨q1, q2, h3, h4⟩
  · cases q with
    | nil => exact ⟨h1, h2, h3, h4⟩
    | cons hd rest =>
      refine ⟨q1, ?_, h3, h4⟩
      intro v hv
      cases hv with
      | head => exact Nat.min_le_left _ _
      | tail _ hv => exact q2 v (List.mem_cons_of_mem _ hv)

theorem Bounded.exitOsc {p : Parser} (h : Bounded p) (l : Bool) : Bounded (p.exitOsc l).1 := by
  unfold Parser.exitOsc
  split
  · obtain ⟨h1, h2, h3, _⟩ := h; exact ⟨h1, h2, h3, by simp⟩
  · exact h

theorem Bounded.act {p : Parser} (h : Bounded p) (a : Action) (c : Nat) : Bounded (p.act a c).1 := by
  unfold Parser.act
  cases a <;> simp only
  · exact h
  · exact h
  · exact h
  · exact h.collectByte c
  · exact h.param c
  · exact h
  · exact h
  · split
    · obtain ⟨h1, h2, h3, h4⟩ := h
      exact ⟨h1, h2, h3, by simp only [List.length_cons]; omega⟩
    · exact h

theorem Bounded.enter {p : Parser} (h : Bounded p) (n : Option State) : Bounded (p.enter n) := by
  unfold Parser.enter
  cases n with
  | none => exact h
  | some next =>
    simp only
    split
    · exact (h.setState next).clear
    · exact h.setState next

/-- Parameter count and values, collected bytes and the OSC string stay within their limits,
    so the fixed-size buffers in `VtParser` cannot overflow. -/
theorem step_bounded (p : Parser) (c : Nat) (h : Bounded p) : Bounded (step p c).1 :=
  ((h.exitOsc _).act _ c).enter _

theorem feed_bounded (p : Parser) (cs : List Nat) (h : Bounded p) : Bounded (feed p cs).1 := by
  induction cs generalizing p with
  | nil => exact h
  | cons c cs ih => simp only [feed]; exact ih _ (step_bounded p c h)

/-! ### Between sequences the parser holds nothing

A snapshot stores the screen, not the parser. That is sound because in the ground state the
parser is exactly its initial value. -/

/-- The OSC buffer is empty outside an OSC string, and nothing is collected in the ground state. -/
def Clean (p : Parser) : Prop :=
  (p.state ≠ .oscString → p.osc = []) ∧
  (p.state = .ground → p.params = [] ∧ p.collect = [] ∧ p.ignore = false)

theorem Clean.init : Clean {} := by simp [Clean]

theorem oscPut_only_osc : ∀ s ∈ State.all, ∀ c, c < classes →
    (transition s c).1 = .oscPut → s = .oscString ∧ (transition s c).2 = none := by decide

theorem ground_stay_inert : ∀ c, c < classes → (transition .ground c).2 = none →
    (transition .ground c).1 = .ignore ∨ (transition .ground c).1 = .print ∨ (transition .ground c).1 = .execute := by
  decide

theorem act_state (p : Parser) (a : Action) (c : Nat) : (p.act a c).1.state = p.state := by
  unfold Parser.act
  cases a <;> simp only
  · unfold Parser.collectByte; split <;> rfl
  · unfold Parser.param; simp only; repeat' split
    all_goals rfl
  · split <;> rfl

theorem act_osc (p : Parser) (a : Action) (c : Nat) (h : a ≠ .oscPut) : (p.act a c).1.osc = p.osc := by
  unfold Parser.act
  cases a <;> simp only
  · unfold Parser.collectByte; split <;> rfl
  · unfold Parser.param; simp only; repeat' split
    all_goals rfl
  · exact absurd rfl h

theorem act_inert (p : Parser) (a : Action) (c : Nat) (h : a = .ignore ∨ a = .print ∨ a = .execute) :
    (p.act a c).1 = p := by
  rcases h with h | h | h <;> subst h <;> rfl

theorem exitOsc_state (p : Parser) (l : Bool) : (p.exitOsc l).1.state = p.state := by
  unfold Parser.exitOsc; split <;> rfl

theorem step_clean (p : Parser) (c : Nat) (h : Clean p) : Clean (step p c).1 := by
  have hlt := classOf_lt c
  have hput := oscPut_only_osc p.state (State.mem_all _) (classOf c) hlt
  simp only [step]
  generalize ht : transition p.state (classOf c) = t at hput
  obtain ⟨a, n⟩ := t
  simp only at hput ⊢
  cases n with
  | none =>
    -- The state stays.
    have hexit : (p.exitOsc (none : Option State).isSome).1 = p := by simp [Parser.exitOsc]
    rw [hexit]
    simp only [Parser.enter]
    refine ⟨?_, ?_⟩
    · intro hs
      rw [act_state] at hs
      rw [act_osc p a c (fun ha => hs (hput ha).1)]
      exact h.1 hs
    · intro hs
      rw [act_state] at hs
      have hin := ground_stay_inert (classOf c) hlt (by rw [← hs, ht])
      rw [← hs, ht] at hin
      rw [act_inert p a c hin]
      exact h.2 hs
  | some next =>
    have hne : a ≠ .oscPut := fun ha => by simpa using (hput ha).2
    have hosc : ((p.exitOsc (some next).isSome).1.act a c).1.osc = [] := by
      rw [act_osc _ a c hne]
      unfold Parser.exitOsc
      split
      · rfl
      · rename_i hcond
        simp only [Option.isSome_some, Bool.true_and, beq_iff_eq] at hcond
        exact h.1 hcond
    generalize ((p.exitOsc (some next).isSome).1.act a c).1 = q at hosc
    simp only [Parser.enter]
    split
    · exact ⟨fun _ => hosc, fun _ => ⟨rfl, rfl, rfl⟩⟩
    · rename_i hcond
      refine ⟨fun _ => hosc, fun hs => ?_⟩
      simp only at hs
      simp [hs] at hcond

theorem feed_clean (p : Parser) (cs : List Nat) (h : Clean p) : Clean (feed p cs).1 := by
  induction cs generalizing p with
  | nil => exact h
  | cons c cs ih => simp only [feed]; exact ih _ (step_clean p c h)

/-- In the ground state a clean parser is the initial parser. -/
theorem Clean.ground {p : Parser} (h : Clean p) (hg : p.state = .ground) : p = {} := by
  obtain ⟨state, params, collect, ignore, osc⟩ := p
  simp only at hg
  subst hg
  have h1 := h.1 (by simp)
  have h2 := h.2 rfl
  simp only at h1 h2
  obtain ⟨rfl, rfl, rfl⟩ := h2
  subst h1
  rfl

end Emaki.Parser
