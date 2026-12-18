namespace PdfBridge

-- One renderer and host per bridge. Exact bytes, never a digest.
structure Key where
  host : Nat
  revision : Nat
  id : Nat
  kind : List UInt8
  payload : List UInt8
  localPage : Nat
  width : Nat
  height : Nat
  deriving DecidableEq

structure Entry where
  key : Key
  texture : Nat
  deriving DecidableEq

-- A miss can yield a texture for a different demand. Check again at use.
def publish (visible cancelled : Bool) (want : Key) (cached : Option Entry) :
    Option Entry :=
  match cached with
  | none => none
  | some e =>
    if visible = true ∧ cancelled = false ∧ e.key = want then some e else none

theorem publication (v c : Bool) (k : Key) (slot : Option Entry) (e : Entry) :
    publish v c k slot = some e ↔
      slot = some e ∧ v = true ∧ c = false ∧ e.key = k := by
  cases slot with
  | none => simp [publish]
  | some x =>
    by_cases h : v = true ∧ c = false ∧ x.key = k
    · constructor
      · intro he
        have eq : x = e := Option.some.inj (by simpa only [publish, ite_eq_left h] using he)
        subst e
        exact ⟨rfl, h⟩
      · rintro ⟨he, _⟩
        have eq := Option.some.inj he
        subst e
        simp only [publish, ite_eq_left h]
    · constructor
      · intro he
        simp [publish, h] at he
      · rintro ⟨he, rest⟩
        have eq := Option.some.inj he
        subst e
        exact False.elim (h rest)

theorem replaced (v c : Bool) (k : Key) (e : Entry)
    (h : e.key.revision ≠ k.revision) : publish v c k (some e) = none := by
  have ne : e.key ≠ k := fun eq => h (congrArg Key.revision eq)
  simp [publish, ne]

theorem moved (v c : Bool) (k : Key) (e : Entry)
    (h : e.key.localPage ≠ k.localPage) : publish v c k (some e) = none := by
  have ne : e.key ≠ k := fun eq => h (congrArg Key.localPage eq)
  simp [publish, ne]

-- After the live, visibility, cancellation and size checks.
def suppress (want : Key) (failed : Option Key) (retry : Bool) : Bool :=
  !retry && decide (failed = some want)

theorem suppression (want : Key) (failed : Option Key) (retry : Bool) :
    suppress want failed retry = true ↔ retry = false ∧ failed = some want := by
  cases retry <;> simp [suppress]

-- Admission reserves the full raster. Only the cropped charge survives.
def admit (cap used full crop : Nat) : Option Nat :=
  if crop ≤ full ∧ used + full ≤ cap then some (used + crop) else none

theorem bounded (cap used full crop next : Nat)
    (h : admit cap used full crop = some next) :
    next = used + crop ∧ next ≤ cap := by
  unfold admit at h
  split at h
  · simp at h
    omega
  · contradiction

-- Project the resource history onto one physical ownership slot.
-- An offered handle is either attached or returned, including on errors.
-- An occupied slot must retire before accepting a replacement.
structure Ledger where
  received : Nat
  released : Nat
  held : Bool

inductive Event where
  | offer (nonNil commit : Bool)
  | retire
  | keep

def settle (s : Ledger) : Event → Ledger
  | .keep => s
  | .retire =>
    if s.held then ⟨s.received, s.released + 1, false⟩ else s
  | .offer nonNil commit =>
    if nonNil then
      if commit && !s.held then ⟨s.received + 1, s.released, true⟩
      else ⟨s.received + 1, s.released + 1, s.held⟩
    else s

def balanced (s : Ledger) : Prop :=
  s.received = s.released + (if s.held then 1 else 0)

theorem preserve (s : Ledger) (a : Event) (h : balanced s) :
    balanced (settle s a) := by
  rcases s with ⟨n, d, b⟩
  cases a with
  | keep => exact h
  | retire => cases b <;> simp [balanced, settle] at * <;> omega
  | offer p q =>
    cases b <;> cases p <;> cases q <;> simp [balanced, settle] at * <;> omega

def execute : List Event → Ledger
  | [] => ⟨0, 0, false⟩
  | a :: earlier => settle (execute earlier) a

theorem conservation (events : List Event) : balanced (execute events) := by
  induction events with
  | nil => rfl
  | cons a xs ih => exact preserve _ a ih

theorem teardown (events : List Event) :
    (settle (execute events) .retire).released = (execute events).received := by
  suffices ∀ s : Ledger, balanced s → (settle s .retire).released = s.received from
    this _ (conservation events)
  rintro ⟨n, d, b⟩ h
  cases b <;> simp [settle, balanced] at * <;> omega

theorem failedHandle (s : Ledger) :
    (settle s (.offer true false)).released = s.released + 1 ∧
    (settle s (.offer true false)).held = s.held := by
  simp [settle]

theorem retireTwice (s : Ledger) :
    settle (settle s .retire) .retire = settle s .retire := by
  rcases s with ⟨n, d, b⟩
  cases b <;> rfl

end PdfBridge
