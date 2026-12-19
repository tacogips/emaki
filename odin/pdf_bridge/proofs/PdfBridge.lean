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

theorem foreignHost (v c : Bool) (k : Key) (e : Entry)
    (h : e.key.host ≠ k.host) : publish v c k (some e) = none := by
  have ne : e.key ≠ k := fun eq => h (congrArg Key.host eq)
  simp [publish, ne]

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

-- One acquisition generation per reference, even when native addresses repeat.
-- Released is terminal. Its identity records the unique release effect.
inductive Life where
  | absent
  | provisional (e : Entry)
  | committed (e : Entry)
  | released (id : Nat)

def receive (e : Entry) (nonNil : Bool) : Life :=
  if nonNil then .provisional e else .absent

def releaseOwned : Life → Life × Option Nat
  | .provisional e | .committed e => (.released e.texture, some e.texture)
  | other => (other, none)

def finishUpload (success cancelled : Bool) : Life → Life × Option Nat
  | .provisional e =>
    if !success || cancelled then releaseOwned (.provisional e) else (.committed e, none)
  | other => (other, none)

def commitUpload (success cancelled : Bool) (s : Life) : Life := (finishUpload success cancelled s).1

def lifetime (e : Entry) (nonNil success cancelled retired : Bool) : Life :=
  let s := commitUpload success cancelled (receive e nonNil)
  if retired then (releaseOwned s).1 else s

def draw (v c : Bool) (want : Key) : Life → Option Entry
  | .committed e => publish v c want (some e)
  | _ => none

theorem liveDraw (e got : Entry) (present ok stop retired v c : Bool) (k : Key)
    (h : draw v c k (lifetime e present ok stop retired) = some got) :
    present = true ∧ ok = true ∧ stop = false ∧ retired = false ∧
    lifetime e present ok stop retired = .committed got ∧
    e = got ∧ v = true ∧ c = false ∧ got.key = k := by
  cases present
  · cases retired <;> cases ok <;> cases stop <;> change none = some got at h <;> contradiction
  cases ok
  · cases retired <;> cases stop <;> change none = some got at h <;> contradiction
  cases stop
  · cases retired
    · have facts := (publication v c k (some e) got).mp h
      have eq : e = got := Option.some.inj facts.1
      subst got
      exact ⟨rfl, rfl, rfl, rfl, rfl, rfl, facts.2⟩
    · change none = some got at h
      contradiction
  · cases retired <;> change none = some got at h <;> contradiction

theorem releaseOnce (e : Entry) (s : Life)
    (h : s = .provisional e ∨ s = .committed e) :
    releaseOwned s = (.released e.texture, some e.texture) ∧
    releaseOwned (releaseOwned s).1 = (.released e.texture, none) ∧
    commitUpload true false (releaseOwned s).1 = .released e.texture := by
  rcases h with rfl | rfl <;> exact ⟨rfl, rfl, rfl⟩

theorem cancelOffer (e : Entry) :
    finishUpload true true (receive e true) = (.released e.texture, some e.texture) ∧
    releaseOwned (commitUpload true true (receive e true)) = (.released e.texture, none) := by
  exact ⟨rfl, rfl⟩

-- For a lease, texture denotes the lease generation and commit means attachment.
theorem failedOffer (e : Entry) (stop v c : Bool) (k : Key) :
    finishUpload false stop (receive e true) = (.released e.texture, some e.texture) ∧
    draw v c k (commitUpload false stop (receive e true)) = none ∧
    releaseOwned (commitUpload false stop (receive e true)) = (.released e.texture, none) := by
  cases stop <;> exact ⟨rfl, rfl, rfl⟩

theorem noOffer (e : Entry) (ok stop : Bool) :
    finishUpload ok stop (receive e false) = (.absent, none) := by
  rfl

end PdfBridge
