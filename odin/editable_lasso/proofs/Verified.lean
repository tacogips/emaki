/-
  odin/editable_lasso proofs: the scalar guard behind frame and block-text reads.

  Scope. The exported `guard` mirrors `editable_lasso.guard` in
  editable_lasso.odin. It accepts exactly when both publications are present
  and live and the frame side and the text side carry the same lifetime, epoch
  and surface revision. Every parameter is a UInt64 and the result is 0 or 1.

  `Accepts` is defined independently of `guard` from the design predicate. The
  theorems relate the executable guard to it, derive rejection under any single
  differing component and show that a checked epoch advance can never accept a
  stamp issued before the advance.

  NOT proved here: that the host samples the right live inputs, the Odin
  allocator and ownership rules, projection geometry, painting or timing. The
  Odin tests and the Quint replay cover those. No sorry, no admit, no axioms.
-/

namespace EditableLasso

@[export raven_editable_guard]
def guard (fp tp fl tl fLife fEpoch fSurf tLife tEpoch tSurf : UInt64) : UInt64 :=
  if fp ≠ 0 ∧ tp ≠ 0 ∧ fl ≠ 0 ∧ tl ≠ 0 ∧ fLife = tLife ∧ fEpoch = tEpoch ∧ fSurf = tSurf then 1 else 0

/-- One side of a read: whether a publication exists, whether it is live and its stamp. -/
structure Side where
  present : UInt64
  live : UInt64
  life : UInt64
  epoch : UInt64
  surf : UInt64

/-- Independent contract: both exist and are live and the identities agree. -/
def Accepts (f t : Side) : Prop :=
  (f.present ≠ 0 ∧ f.live ≠ 0) ∧ (t.present ≠ 0 ∧ t.live ≠ 0) ∧
    f.life = t.life ∧ f.epoch = t.epoch ∧ f.surf = t.surf

def guardSide (f t : Side) : UInt64 :=
  guard f.present t.present f.live t.live f.life f.epoch f.surf t.life t.epoch t.surf

theorem u64_zero_ne_one : ¬ ((0 : UInt64) = 1) := by decide

theorem guard_cases (f t : Side) : guardSide f t = 0 ∨ guardSide f t = 1 := by
  unfold guardSide guard
  split
  · exact Or.inr rfl
  · exact Or.inl rfl

theorem guard_iff (f t : Side) : guardSide f t = 1 ↔ Accepts f t := by
  unfold guardSide guard Accepts
  split
  · rename_i h
    constructor
    · intro _
      obtain ⟨a, b, c, d, e, g, i⟩ := h
      exact ⟨⟨a, c⟩, ⟨b, d⟩, e, g, i⟩
    · intro _
      rfl
  · rename_i h
    constructor
    · intro h1
      exact absurd h1 u64_zero_ne_one
    · intro h2
      obtain ⟨⟨a, c⟩, ⟨b, d⟩, e, g, i⟩ := h2
      exact absurd ⟨a, b, c, d, e, g, i⟩ h

theorem reject_of_not (f t : Side) (hn : ¬ Accepts f t) : guardSide f t = 0 := by
  rcases guard_cases f t with h | h
  · exact h
  · exact absurd ((guard_iff f t).mp h) hn

theorem reject_frame_absent (f t : Side) (h : f.present = 0) : guardSide f t = 0 :=
  reject_of_not f t fun a => a.1.1 h

theorem reject_text_absent (f t : Side) (h : t.present = 0) : guardSide f t = 0 :=
  reject_of_not f t fun a => a.2.1.1 h

theorem reject_frame_dead (f t : Side) (h : f.live = 0) : guardSide f t = 0 :=
  reject_of_not f t fun a => a.1.2 h

theorem reject_text_dead (f t : Side) (h : t.live = 0) : guardSide f t = 0 :=
  reject_of_not f t fun a => a.2.1.2 h

theorem reject_life (f t : Side) (h : f.life ≠ t.life) : guardSide f t = 0 :=
  reject_of_not f t fun a => h a.2.2.1

theorem reject_epoch (f t : Side) (h : f.epoch ≠ t.epoch) : guardSide f t = 0 :=
  reject_of_not f t fun a => h a.2.2.2.1

theorem reject_surf (f t : Side) (h : f.surf ≠ t.surf) : guardSide f t = 0 :=
  reject_of_not f t fun a => h a.2.2.2.2

/-- A checked epoch advance (no wrap) always changes the epoch value. -/
theorem advance_changes (e : UInt64) (_hc : e.toNat + 1 < 18446744073709551616) :
    e + 1 ≠ e := by
  intro h
  have h1 := congrArg UInt64.toNat h
  have h2 : (1 : UInt64).toNat = 1 := by decide
  rw [UInt64.toNat_add, h2] at h1
  omega

/-- Non-revival: once the epoch advances by a checked increment, a stamp issued
    before the advance is rejected even when the lifetime and surface revision
    come back unchanged. -/
theorem non_revival (life e surf : UInt64) (hc : e.toNat + 1 < 18446744073709551616)
    (f t : Side)
    (hf : f.epoch = e) (ht : t.epoch = e + 1)
    (_hl : f.life = life ∧ t.life = life) (_hs : f.surf = surf ∧ t.surf = surf) :
    guardSide f t = 0 := by
  apply reject_epoch
  rw [hf, ht]
  exact fun h => advance_changes e hc h.symm

end EditableLasso
