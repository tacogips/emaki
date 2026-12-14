/-
  Presenter.lean: exact models of the cache decision of `odin/diagram_presenter/presenter.odin`.

  What is proved (bounded u64 arithmetic is modelled with `Nat` and the explicit ceiling
  `18446744073709551615`):

  1. Structural equality of the cache key `(session_epoch, generation, catalog_epoch)` and of
     the `(id, slot)` label pair is componentwise equality. Distinct NUL splits of the same
     bytes stay distinct, while any delimiter join of the two components collides.
  2. Under the explicit host assumption that epochs identify owners injectively, equal keys
     imply the same session owner, the same generation and the same catalog owner.
  3. An exact hit preserves the whole state and the revision, also at the ceiling.
  4. A successful publication that is not a hit advances the revision by exactly one, never
     wraps (the old revision was below the ceiling and the new one is within it), and stores
     the requested key and descriptor.
  5. At the ceiling a required advance is rejected and the state is unchanged.
  6. Every failed call (invalid binding, exhaustion, allocation failure) preserves the whole
     state, so the old publication and revision survive.
  7. The revision never decreases and stays bounded by the ceiling.

  Scope. This file models the decision procedure only. NOT covered here (tested natively
  instead): the row projection and style conversion, allocation and ownership, the host's
  freshness of epochs (assumed in theorem 2), the consumers' own validation and rendering.

  No `sorry`, no `axiom`.
-/

namespace Emaki.DiagramPresenter

/-! ## Keys and label pairs -/

structure Key where
  sess : Nat
  gen : Nat
  cat : Nat
  deriving DecidableEq, Repr

theorem key_eq_iff (a b : Key) :
    a = b ↔ (a.sess = b.sess ∧ a.gen = b.gen ∧ a.cat = b.cat) := by
  cases a
  cases b
  simp

/-- Byte strings are lists of code units; a pair is compared length aware. -/
structure Pair where
  id : List Nat
  slot : List Nat
  deriving DecidableEq, Repr

theorem pair_eq_iff (a b : Pair) : a = b ↔ (a.id = b.id ∧ a.slot = b.slot) := by
  cases a
  cases b
  simp

/-- ("a", "b\0c") -/
def nulPairA : Pair := ⟨[97], [98, 0, 99]⟩
/-- ("a\0b", "c") -/
def nulPairB : Pair := ⟨[97, 0, 98], [99]⟩

theorem nul_pairs_distinct : nulPairA ≠ nulPairB := by decide

/-- A delimiter join of the two components would conflate the pairs. -/
theorem delimiter_join_collides :
    nulPairA.id ++ [0] ++ nulPairA.slot = nulPairB.id ++ [0] ++ nulPairB.slot := by decide

/-- Host contract: epochs identify owners injectively. Equal keys then mean one source. -/
theorem key_eq_same_owner {Owner : Type} (esess ecat : Owner → Nat)
    (hs : ∀ a b, esess a = esess b → a = b) (hc : ∀ a b, ecat a = ecat b → a = b)
    (s1 s2 c1 c2 : Owner) (g1 g2 : Nat)
    (h : (⟨esess s1, g1, ecat c1⟩ : Key) = ⟨esess s2, g2, ecat c2⟩) :
    s1 = s2 ∧ g1 = g2 ∧ c1 = c2 := by
  obtain ⟨a, b, c⟩ := Key.mk.inj h
  exact ⟨hs _ _ a, b, hc _ _ c⟩

/-! ## Checked successor -/

/-- Checked u64 successor: absent at the ceiling. -/
def succ64 (n : Nat) : Option Nat :=
  if n < 18446744073709551615 then some (n + 1) else none

theorem succ64_some_iff (n : Nat) : (succ64 n).isSome = true ↔ n < 18446744073709551615 := by
  unfold succ64
  split <;> simp_all

/-! ## The decision -/

structure St where
  key : Option Key
  scene : List Nat
  fam : List Nat
  rev : Nat

inductive Res where
  | ok
  | invalid
  | exhausted
  | alloc
  deriving DecidableEq, Repr

structure Req where
  k : Key
  scene : List Nat
  fam : List Nat
  valid : Bool
  allocOk : Bool

def isHit (s : St) (r : Req) : Bool :=
  decide (s.key = some r.k ∧ s.scene = r.scene ∧ s.fam = r.fam)

def publish (s : St) (r : Req) : St :=
  { key := some r.k, scene := r.scene, fam := r.fam, rev := s.rev + 1 }

def step (s : St) (r : Req) : St × Res :=
  if r.valid = false then (s, Res.invalid)
  else if isHit s r = true then (s, Res.ok)
  else if s.rev < 18446744073709551615 then
    (if r.allocOk = true then (publish s r, Res.ok) else (s, Res.alloc))
  else (s, Res.exhausted)

/-- Exact reuse preserves the whole state, hence the revision. -/
theorem hit_preserves (s : St) (r : Req) (hv : r.valid = true) (hh : isHit s r = true) :
    step s r = (s, Res.ok) := by
  simp [step, hv, hh]

theorem hit_revision (s : St) (r : Req) (hv : r.valid = true) (hh : isHit s r = true) :
    (step s r).1.rev = s.rev := by
  simp [hit_preserves s r hv hh]

/-- A hit is legal even at the ceiling. -/
theorem hit_at_ceiling (s : St) (r : Req) (hv : r.valid = true) (hh : isHit s r = true)
    (_hmax : s.rev = 18446744073709551615) : step s r = (s, Res.ok) :=
  hit_preserves s r hv hh

/-- A hit means the state already holds exactly the requested key and descriptor. -/
theorem hit_coherent (s : St) (r : Req) (hh : isHit s r = true) :
    s.key = some r.k ∧ s.scene = r.scene ∧ s.fam = r.fam := by
  unfold isHit at hh
  exact of_decide_eq_true hh

/-- No published entry and a different key can never hit. -/
theorem no_entry_no_hit (s : St) (r : Req) (h : s.key = none) : isHit s r = false := by
  simp [isHit, h]

theorem other_key_no_hit (s : St) (r : Req) (h : s.key ≠ some r.k) : isHit s r = false := by
  simp [isHit, h]

/-- A successful non-hit publication advances once, without wrap, and stores the request. -/
theorem publish_advances (s s' : St) (r : Req)
    (h : step s r = (s', Res.ok)) (hm : isHit s r = false) :
    s'.rev = s.rev + 1 ∧ s.rev < 18446744073709551615 ∧ s'.key = some r.k := by
  unfold step at h
  split at h
  · exact absurd (Prod.mk.inj h).2 (by decide)
  · split at h
    · rename_i hh
      simp [hm] at hh
    · split at h
      · rename_i hl
        split at h
        · obtain ⟨h1, _⟩ := Prod.mk.inj h
          subst h1
          exact ⟨rfl, hl, rfl⟩
        · exact absurd (Prod.mk.inj h).2 (by decide)
      · exact absurd (Prod.mk.inj h).2 (by decide)

theorem publish_stores_descriptor (s s' : St) (r : Req)
    (h : step s r = (s', Res.ok)) (hm : isHit s r = false) :
    s'.scene = r.scene ∧ s'.fam = r.fam := by
  unfold step at h
  split at h
  · exact absurd (Prod.mk.inj h).2 (by decide)
  · split at h
    · rename_i hh
      simp [hm] at hh
    · split at h
      · split at h
        · obtain ⟨h1, _⟩ := Prod.mk.inj h
          subst h1
          exact ⟨rfl, rfl⟩
        · exact absurd (Prod.mk.inj h).2 (by decide)
      · exact absurd (Prod.mk.inj h).2 (by decide)

/-- After a successful publication the same request is an exact hit. -/
theorem publish_then_hit (s : St) (r : Req) : isHit (publish s r) r = true := by
  simp [isHit, publish]

/-- At the ceiling a required advance is rejected and nothing changes. -/
theorem exhausted_rejects (s : St) (r : Req) (hv : r.valid = true) (hm : isHit s r = false)
    (hmax : s.rev = 18446744073709551615) : step s r = (s, Res.exhausted) := by
  simp [step, hv, hm, hmax]

/-- Every failed call preserves the old state: key, descriptor and revision. -/
theorem failure_preserves (s s' : St) (r : Req) (res : Res)
    (h : step s r = (s', res)) (hr : res ≠ Res.ok) : s' = s := by
  unfold step at h
  split at h
  · exact (Prod.mk.inj h).1.symm
  · split at h
    · exact absurd (Prod.mk.inj h).2.symm hr
    · split at h
      · split at h
        · exact absurd (Prod.mk.inj h).2.symm hr
        · exact (Prod.mk.inj h).1.symm
      · exact (Prod.mk.inj h).1.symm

/-- The revision never decreases and never exceeds the ceiling. -/
theorem revision_bounded (s : St) (r : Req) (hb : s.rev ≤ 18446744073709551615) :
    s.rev ≤ (step s r).1.rev ∧ (step s r).1.rev ≤ 18446744073709551615 := by
  unfold step
  split
  · exact ⟨Nat.le_refl _, hb⟩
  · split
    · exact ⟨Nat.le_refl _, hb⟩
    · split
      · rename_i hl
        split
        · refine ⟨?_, ?_⟩ <;> simp only [publish] <;> omega
        · exact ⟨Nat.le_refl _, hb⟩
      · exact ⟨Nat.le_refl _, hb⟩

/-- A request that changes nothing but frame inputs is a hit (the key and descriptor are all
    the decision reads), so camera, target, clip, overlay and SVG options never move the
    revision. -/
theorem frame_inputs_do_not_move_revision (s : St) (r r' : Req)
    (hk : r'.k = r.k) (hs : r'.scene = r.scene) (hf : r'.fam = r.fam)
    (hv : r'.valid = true) (hh : isHit s r = true) : (step s r').1.rev = s.rev := by
  have heq : isHit s r' = isHit s r := by
    simp [isHit, hk, hs, hf]
  have hh' : isHit s r' = true := by
    rw [heq]
    exact hh
  exact hit_revision s r' hv hh'

end Emaki.DiagramPresenter
