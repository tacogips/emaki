/- Full demand withdrawal on a single owner's cache. Key codes identify entire
   (source, page, LOD, width) tuples. Generations identify retained tokens. -/
namespace Emaki.PdfCache.Withdraw

structure Consumer where
  id : Nat
  source : Nat
  visible : Bool
  demand : List Nat

structure Job where
  key : Nat
  generation : Nat

-- Frame contains every untouched field, including entries, ages and queues.
structure Core (Frame : Type) where
  consumers : List Consumer
  jobs : List Job
  deferred : List Nat
  frame : Frame

def clearFor (id : Nat) (c : Consumer) : Consumer :=
  if c.id = id then { c with demand := [] } else c

-- find_consumer stops at the first matching registration. register_consumer
-- issues distinct IDs, so no further record can require a change.
def clearFirst (id : Nat) : List Consumer → List Consumer
  | [] => []
  | c :: cs => if c.id = id then clearFor id c :: cs else c :: clearFirst id cs

theorem first_match (cs : List Consumer) (id : Nat) (h : (cs.map Consumer.id).Nodup) :
    clearFirst id cs = cs.map (clearFor id) := by
  induction cs with
  | nil => rfl
  | cons c cs ih =>
    simp only [List.map_cons, List.nodup_cons] at h
    by_cases e : c.id = id
    · have tail : cs.map (clearFor id) = cs := by
        conv => rhs; rw [← List.map_id cs]
        apply List.map_congr_left
        intro d hd
        have ne : d.id ≠ id := fun eq => h.1 (List.mem_map.mpr ⟨d, hd, eq.trans e.symm⟩)
        simp [clearFor, ne]
      simp [clearFirst, e, tail]
    · simp [clearFirst, e, ih h.2, clearFor]

def wanted (cs : List Consumer) (k : Nat) : Bool :=
  cs.any fun c => c.visible && c.demand.contains k

def Peer (cs : List Consumer) (id k : Nat) : Prop :=
  ∃ c ∈ cs, c.id ≠ id ∧ c.visible = true ∧ k ∈ c.demand

theorem registration (id : Nat) (c : Consumer) :
    (clearFor id c).id = c.id ∧ (clearFor id c).source = c.source ∧
    (clearFor id c).visible = c.visible ∧
    (clearFor id c).demand = (if c.id = id then [] else c.demand) := by
  by_cases h : c.id = id <;> simp [clearFor, h]

theorem union_iff (cs : List Consumer) (id k : Nat) :
    wanted (cs.map (clearFor id)) k = true ↔ Peer cs id k := by
  simp only [wanted, List.any_eq_true, List.mem_map, Bool.and_eq_true,
    List.contains_iff_mem, Peer]
  constructor
  · rintro ⟨_, ⟨c, hc, rfl⟩, hv, hk⟩
    by_cases h : c.id = id
    · simp [clearFor, h] at hk
    · exact ⟨c, hc, h, by simpa [clearFor, h] using hv, by simpa [clearFor, h] using hk⟩
  · rintro ⟨c, hc, h, hv, hk⟩
    exact ⟨c, ⟨c, hc, by simp [clearFor, h]⟩, hv, hk⟩

theorem union_shrinks (cs : List Consumer) (id k : Nat)
    (h : wanted (cs.map (clearFor id)) k = true) : wanted cs k = true := by
  obtain ⟨c, hc, _, hv, hk⟩ := (union_iff cs id k).mp h
  exact List.any_eq_true.mpr ⟨c, hc, by simp [hv, hk]⟩

variable {F : Type}

-- The second component records this call's cancellations in reverse scan order.
def withdraw (s : Core F) (id : Nat) : Core F × List Job :=
  let cs := s.consumers.map (clearFor id)
  let keep := fun j : Job => wanted cs j.key
  ({ s with consumers := cs, jobs := s.jobs.filter keep,
            deferred := s.deferred.filter (wanted cs) },
   (s.jobs.filter fun j => !keep j).reverse)

theorem frame_eq (s : Core F) (id : Nat) :
    (withdraw s id).1.frame = s.frame ∧
    (withdraw s id).1.consumers = s.consumers.map (clearFor id) := ⟨rfl, rfl⟩

def identityFields (c : Consumer) := (c.id, c.source, c.visible)

theorem registration_order (s : Core F) (id : Nat) :
    (withdraw s id).1.consumers.length = s.consumers.length ∧
    (withdraw s id).1.consumers.map identityFields = s.consumers.map identityFields := by
  rw [(frame_eq s id).2, List.length_map, List.map_map]
  refine ⟨rfl, List.map_congr_left ?_⟩
  intro c _
  obtain ⟨a, b, v, _⟩ := registration id c
  simp [identityFields, a, b, v]

theorem stable_deferred (s : Core F) (id : Nat) :
    (withdraw s id).1.deferred.Sublist s.deferred := List.filter_sublist

theorem deferred_iff (s : Core F) (id k : Nat) :
    k ∈ (withdraw s id).1.deferred ↔ k ∈ s.deferred ∧ Peer s.consumers id k := by
  simp [withdraw, union_iff]

theorem retained_iff (s : Core F) (id : Nat) (j : Job) :
    j ∈ (withdraw s id).1.jobs ↔ j ∈ s.jobs ∧ Peer s.consumers id j.key := by
  simp [withdraw, union_iff]

theorem cancelled_iff (s : Core F) (id : Nat) (j : Job) :
    j ∈ (withdraw s id).2 ↔ j ∈ s.jobs ∧ ¬ Peer s.consumers id j.key := by
  simp only [withdraw, List.mem_reverse, List.mem_filter, ← union_iff]
  simp

theorem stable_jobs (s : Core F) (id : Nat) :
    (withdraw s id).1.jobs.Sublist s.jobs := List.filter_sublist

theorem job_conservation (s : Core F) (id : Nat) :
    (withdraw s id).1.jobs.length + (withdraw s id).2.length = s.jobs.length := by
  simp only [withdraw, List.length_reverse]
  rw [← List.length_append]
  exact (List.filter_append_perm _ _).length_eq

theorem cancelled_nodup (s : Core F) (id : Nat) (h : s.jobs.Nodup) :
    (withdraw s id).2.Nodup := by
  apply (List.reverse_perm _).symm.nodup
  exact h.sublist List.filter_sublist

theorem cancelled_absent (s : Core F) (id : Nat) (j : Job)
    (h : j ∈ (withdraw s id).2) :
    ∀ other ∈ (withdraw s id).1.jobs, other.key ≠ j.key := by
  intro other ho eq
  exact ((cancelled_iff s id j).mp h).2 (eq ▸ ((retained_iff s id other).mp ho).2)

-- These are the two union invariants of the existing core.
def Valid (s : Core F) : Prop :=
  (∀ j ∈ s.jobs, wanted s.consumers j.key = true) ∧
  (∀ k ∈ s.deferred, wanted s.consumers k = true)

theorem valid_after (s : Core F) (id : Nat) : Valid (withdraw s id).1 := by
  constructor
  · intro j h
    exact (List.mem_filter.mp h).2
  · intro k h
    exact (List.mem_filter.mp h).2

def EmptyAt (cs : List Consumer) (id : Nat) : Prop :=
  ∀ c ∈ cs, c.id = id → c.demand = []

theorem empty_after (s : Core F) (id : Nat) : EmptyAt (withdraw s id).1.consumers id := by
  intro c hc
  obtain ⟨d, _, rfl⟩ := List.mem_map.mp hc
  by_cases h : d.id = id <;> simp [clearFor, h]

-- Showing changes only the visibility bit in the registration list.
def showFor (id : Nat) (c : Consumer) : Consumer :=
  if c.id = id then { c with visible := true } else c

theorem show_after (s : Core F) (id : Nat) :
    wanted ((withdraw s id).1.consumers.map (showFor id)) =
    wanted (withdraw s id).1.consumers := by
  rw [(frame_eq s id).2]
  funext k
  induction s.consumers with
  | nil => rfl
  | cons c cs ih =>
    unfold wanted at *
    simp only [List.map_cons, List.any_cons, ih]
    by_cases e : c.id = id <;> simp [clearFor, showFor, e]

theorem hidden_withdraw (s : Core F) (id : Nat) (v : Valid s)
    (hidden : ∀ c ∈ s.consumers, c.id = id → c.visible = false) :
    EmptyAt (withdraw s id).1.consumers id ∧
    wanted (withdraw s id).1.consumers = wanted s.consumers ∧
    (withdraw s id).1.jobs = s.jobs ∧ (withdraw s id).1.deferred = s.deferred ∧
    (withdraw s id).2 = [] := by
  have same : wanted (s.consumers.map (clearFor id)) = wanted s.consumers := by
    funext k
    apply Bool.eq_iff_iff.mpr
    refine ⟨union_shrinks _ _ _, ?_⟩
    intro h
    obtain ⟨c, hc, hv, hk⟩ := (show ∃ c ∈ s.consumers, c.visible = true ∧ k ∈ c.demand by
      simpa [wanted] using h)
    apply (union_iff _ _ _).mpr
    exact ⟨c, hc, fun e => by simp [hidden c hc e] at hv, hv, hk⟩
  refine ⟨empty_after s id, same, ?_⟩
  simp [withdraw, same, List.filter_eq_self.mpr v.1, List.filter_eq_self.mpr v.2,
    List.filter_eq_nil_iff.mpr (show ∀ j ∈ s.jobs, (!wanted s.consumers j.key) ≠ true by
      intro j hj
      simp [v.1 j hj])]

-- EmptyAt includes an absent id. Valid justifies the native early return.
theorem no_op (s : Core F) (id : Nat) (v : Valid s) (h : EmptyAt s.consumers id) :
    withdraw s id = (s, []) := by
  have same : s.consumers.map (clearFor id) = s.consumers := by
    conv => rhs; rw [← List.map_id s.consumers]
    apply List.map_congr_left
    intro c hc
    by_cases e : c.id = id
    · simp only [clearFor, ite_eq_left e, ← h c hc e, _root_.id]
    · simp [clearFor, e]
  unfold withdraw
  rw [same]
  simp [List.filter_eq_self.mpr v.1, List.filter_eq_self.mpr v.2,
    List.filter_eq_nil_iff.mpr (show ∀ j ∈ s.jobs, (!wanted s.consumers j.key) ≠ true by
      intro j hj
      simp [v.1 j hj])]

theorem idempotent (s : Core F) (id : Nat) :
    withdraw (withdraw s id).1 id = ((withdraw s id).1, []) :=
  no_op _ _ (valid_after s id) (empty_after s id)

end Emaki.PdfCache.Withdraw
