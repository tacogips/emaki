/-
  Stream.lean: model of the emaki_stream state machine (crates/emaki-core/src/stream.rs,
  odin/stream/stream.odin) and proofs of byte conservation, history indexing, role
  isolation and id bounds.

  Scope. The model works on `List UInt8` byte lists with `Nat` indices. Whether an
  offset is a UTF-8 scalar boundary is the abstract predicate `bnd` (a parameter of
  every theorem), so no result depends on UTF-8 details. Rejected steps are the
  identity. Not covered here (checked by Odin tests, Quint replay and review):
  UTF-8 validation of inputs, machine integers and overflow checks, allocation
  failure atomicity, lifetimes and aliasing.
-/

namespace Emaki.Stream

inductive Role where
  | system
  | user
  | assistant
  deriving DecidableEq, Repr

inductive Mode where
  | normal
  | insert
  | replace
  | visual
  | visualLine
  | opPending
  deriving DecidableEq, Repr

structure Msg where
  id : Nat
  role : Role
  content : List UInt8
  streaming : Bool

structure St where
  hist : List Msg
  nextId : Nat
  comp : List UInt8
  sel : Nat × Nat
  nav : Option Nat
  mode : Mode

def St.empty : St :=
  { hist := [], nextId := 0, comp := [], sel := (0, 0), nav := none, mode := Mode.insert }

/-- Sum of content bytes over a history. -/
def bytes : List Msg → Nat
  | [] => 0
  | m :: ms => m.content.length + bytes ms

/-- The conserved quantity: composer bytes plus all content bytes. -/
def total (s : St) : Nat := s.comp.length + bytes s.hist

theorem bytes_append (a b : List Msg) : bytes (a ++ b) = bytes a + bytes b := by
  induction a with
  | nil => simp [bytes]
  | cons m ms ih => simp [bytes, ih, Nat.add_assoc]

theorem bytes_map_same (f : Msg → Msg) (hf : ∀ m, (f m).content = m.content) (l : List Msg) :
    bytes (l.map f) = bytes l := by
  induction l with
  | nil => simp [bytes]
  | cons m ms ih => simp [bytes, hf, ih]

/-! ## Transitions -/

def splice (c : List UInt8) (f t : Nat) (ins : List UInt8) : List UInt8 :=
  c.take f ++ ins ++ c.drop t

/-- Ordered, in-bounds endpoints at scalar boundaries (`bnd` abstracts UTF-8). -/
def EditOk (bnd : List UInt8 → Nat → Bool) (c : List UInt8) (f t : Nat) : Prop :=
  f ≤ t ∧ t ≤ c.length ∧ bnd c f = true ∧ bnd c t = true

instance (bnd : List UInt8 → Nat → Bool) (c : List UInt8) (f t : Nat) :
    Decidable (EditOk bnd c f t) := by
  unfold EditOk; infer_instance

def doEdit (bnd : List UInt8 → Nat → Bool) (s : St) (f t : Nat) (ins : List UInt8)
    (ns : Nat × Nat) : St :=
  if EditOk bnd s.comp f t then
    { s with
      comp := splice s.comp f t ins
      sel := (min ns.1 (splice s.comp f t ins).length, min ns.2 (splice s.comp f t ins).length) }
  else s

def doSubmit (s : St) : St :=
  if s.comp.isEmpty then s
  else
    { s with
      hist := s.hist ++ [{ id := s.nextId, role := Role.user, content := s.comp, streaming := false }]
      nextId := s.nextId + 1
      comp := []
      sel := (0, 0) }

def doStart (s : St) : St :=
  { s with
    hist := s.hist ++ [{ id := s.nextId, role := Role.assistant, content := [], streaming := true }]
    nextId := s.nextId + 1 }

def isLive (id : Nat) (m : Msg) : Prop := m.id = id ∧ m.streaming = true

instance (id : Nat) (m : Msg) : Decidable (isLive id m) := by
  unfold isLive; infer_instance

def appendOne (id : Nat) (chunk : List UInt8) (m : Msg) : Msg :=
  if isLive id m then { m with content := m.content ++ chunk } else m

def finishOne (id : Nat) (m : Msg) : Msg :=
  if m.id = id then { m with streaming := false } else m

def doAppend (s : St) (id : Nat) (chunk : List UInt8) : St :=
  { s with hist := s.hist.map (appendOne id chunk) }

def doFinish (s : St) (id : Nat) : St :=
  { s with hist := s.hist.map (finishOne id) }

def doNav (s : St) (idx : Nat) : St :=
  if s.hist.length = 0 then s
  else { s with nav := some (min idx (s.hist.length - 1)), mode := Mode.normal }

/-- Number of entries an append with this id would extend. -/
def countLive (id : Nat) : List Msg → Nat
  | [] => 0
  | m :: ms => (if isLive id m then 1 else 0) + countLive id ms

/-! ## Rejected and ignored steps are the identity -/

theorem edit_reject (bnd : List UInt8 → Nat → Bool) (s : St) (f t : Nat) (ins : List UInt8)
    (ns : Nat × Nat) (h : ¬ EditOk bnd s.comp f t) : doEdit bnd s f t ins ns = s := by
  unfold doEdit
  rw [ite_eq_right h]

theorem submit_empty (s : St) (h : s.comp = []) : doSubmit s = s := by
  unfold doSubmit
  simp [h]

theorem nav_empty (s : St) (idx : Nat) (h : s.hist = []) : doNav s idx = s := by
  unfold doNav
  simp [h]

/-- Exact prefix/suffix splice on an accepted edit. -/
theorem edit_comp (bnd : List UInt8 → Nat → Bool) (s : St) (f t : Nat) (ins : List UInt8)
    (ns : Nat × Nat) (h : EditOk bnd s.comp f t) :
    (doEdit bnd s f t ins ns).comp = s.comp.take f ++ ins ++ s.comp.drop t := by
  unfold doEdit
  rw [ite_eq_left h]
  rfl

theorem edit_sel (bnd : List UInt8 → Nat → Bool) (s : St) (f t : Nat) (ins : List UInt8)
    (ns : Nat × Nat) (h : EditOk bnd s.comp f t) :
    (doEdit bnd s f t ins ns).sel =
      (min ns.1 (doEdit bnd s f t ins ns).comp.length, min ns.2 (doEdit bnd s f t ins ns).comp.length) := by
  unfold doEdit
  rw [ite_eq_left h]

/-! ## 1. Conservation of bytes -/

/-- A successful edit changes the total by inserted minus removed bytes. -/
theorem edit_total (bnd : List UInt8 → Nat → Bool) (s : St) (f t : Nat) (ins : List UInt8)
    (ns : Nat × Nat) (h : EditOk bnd s.comp f t) :
    total (doEdit bnd s f t ins ns) + (t - f) = total s + ins.length := by
  have hh := h
  obtain ⟨h1, h2, _, _⟩ := h
  unfold doEdit
  rw [ite_eq_left hh]
  simp [total, splice, List.length_append, List.length_take, List.length_drop]
  omega

theorem edit_total_reject (bnd : List UInt8 → Nat → Bool) (s : St) (f t : Nat) (ins : List UInt8)
    (ns : Nat × Nat) (h : ¬ EditOk bnd s.comp f t) :
    total (doEdit bnd s f t ins ns) = total s := by
  rw [edit_reject bnd s f t ins ns h]

/-- Submit transfers the exact composer, preserving the total. -/
theorem submit_total (s : St) : total (doSubmit s) = total s := by
  unfold doSubmit
  split
  · rfl
  · simp [total, bytes_append, bytes] <;> omega

theorem start_total (s : St) : total (doStart s) = total s := by
  simp [doStart, total, bytes_append, bytes] <;> omega

theorem finish_total (s : St) (id : Nat) : total (doFinish s id) = total s := by
  have hf : ∀ m, (finishOne id m).content = m.content := by
    intro m
    unfold finishOne
    split <;> rfl
  simp [doFinish, total, bytes_map_same (finishOne id) hf]

theorem nav_total (s : St) (idx : Nat) : total (doNav s idx) = total s := by
  unfold doNav
  split <;> rfl

theorem bytes_append_map (id : Nat) (chunk : List UInt8) (l : List Msg) :
    bytes (l.map (appendOne id chunk)) = bytes l + chunk.length * countLive id l := by
  induction l with
  | nil => simp [bytes, countLive]
  | cons m ms ih =>
    by_cases h : isLive id m
    · simp [List.map_cons, bytes, countLive, appendOne, h, ih, Nat.mul_add] <;> omega
    · simp [List.map_cons, bytes, countLive, appendOne, h, ih, Nat.add_assoc]

/-- A live append adds exactly the chunk length for every matching entry. -/
theorem append_total (s : St) (id : Nat) (chunk : List UInt8) :
    total (doAppend s id chunk) = total s + chunk.length * countLive id s.hist := by
  simp [doAppend, total, bytes_append_map] <;> omega

/-- A stale, finished or future id changes no entry. -/
theorem append_no_match (s : St) (id : Nat) (chunk : List UInt8)
    (h : ∀ m ∈ s.hist, ¬ isLive id m) : (doAppend s id chunk).hist = s.hist := by
  have key : ∀ l : List Msg, (∀ m ∈ l, ¬ isLive id m) → l.map (appendOne id chunk) = l := by
    intro l
    induction l with
    | nil => intro _; rfl
    | cons m ms ih =>
      intro hl
      have hm : ¬ isLive id m := hl m (by simp)
      have hms : ∀ x ∈ ms, ¬ isLive id x := fun x hx => hl x (by simp [hx])
      simp [List.map_cons, appendOne, hm, ih hms]
  exact key s.hist h

/-! ## Invariants -/

/-- Dense indexing: ids are exactly the indices and `nextId` is the length. -/
structure Dense (s : St) : Prop where
  ids : s.hist.map (fun m => m.id) = List.range s.hist.length
  next : s.nextId = s.hist.length

/-- The reachable invariant. -/
structure Inv (s : St) : Prop where
  dense : Dense s
  sel1 : s.sel.1 ≤ s.comp.length
  sel2 : s.sel.2 ≤ s.comp.length
  nav : ∀ n, s.nav = some n → n < s.hist.length ∧ s.mode = Mode.normal
  asst : ∀ m ∈ s.hist, m.streaming = true → m.role = Role.assistant

/-- Rust `is_well_formed`: selection endpoints within the composer, ids below
    `nextId` and pairwise distinct. -/
def Wf (s : St) : Prop :=
  s.sel.1 ≤ s.comp.length ∧ s.sel.2 ≤ s.comp.length ∧
  (∀ m ∈ s.hist, m.id < s.nextId) ∧ (s.hist.map (fun m => m.id)).Nodup

theorem empty_inv : Inv St.empty := by
  refine ⟨⟨rfl, rfl⟩, Nat.le_refl _, Nat.le_refl _, ?_, ?_⟩
  · intro n hn
    simp [St.empty] at hn
  · intro m hm
    simp [St.empty] at hm

/-! ### Id bounds -/

theorem dense_ids_lt (s : St) (h : Dense s) (m : Msg) (hm : m ∈ s.hist) : m.id < s.nextId := by
  have h1 : m.id ∈ s.hist.map (fun m => m.id) := List.mem_map.mpr ⟨m, hm, rfl⟩
  rw [h.ids] at h1
  have h2 := List.mem_range.mp h1
  have h3 := h.next
  omega

theorem dense_wf (s : St) (h : Inv s) : Wf s := by
  refine ⟨h.sel1, h.sel2, dense_ids_lt s h.dense, ?_⟩
  rw [h.dense.ids]
  simp [List.nodup_range]

/-- The checked successor: below the last id, the successor stays below 2^64. -/
theorem next_id_checked (s : St) (hlt : s.nextId < 18446744073709551615) :
    (doStart s).nextId ≤ 18446744073709551615 := by
  show s.nextId + 1 ≤ 18446744073709551615
  omega

/-! ### History indexing -/

/-- With dense ids, an entry matches an id exactly when its index equals the id. -/
theorem match_iff_index (s : St) (h : Dense s) (i : Nat) (m : Msg) (id : Nat)
    (hi : s.hist[i]? = some m) : m.id = id ↔ i = id := by
  have hlt : i < s.hist.length := by
    obtain ⟨hl, _⟩ := List.getElem?_eq_some_iff.mp hi
    exact hl
  have hmap := congrArg (fun l => l[i]?) h.ids
  simp [List.getElem?_map, hi, List.getElem?_range hlt] at hmap
  constructor
  · intro e; omega
  · intro e; omega

/-- An id at or beyond the length matches no entry. -/
theorem no_match_beyond (s : St) (h : Dense s) (id : Nat) (hid : s.hist.length ≤ id) :
    ∀ m ∈ s.hist, m.id ≠ id := by
  intro m hm e
  have h1 := dense_ids_lt s h m hm
  have h2 := h.next
  omega

theorem lookup_beyond (s : St) (i : Nat) (h : s.hist.length ≤ i) : s.hist[i]? = none :=
  List.getElem?_eq_none h

/-- Appending at the tail keeps every old index and adds the new entry last. -/
theorem snoc_old (l : List Msg) (m : Msg) (i : Nat) (h : i < l.length) :
    (l ++ [m])[i]? = l[i]? :=
  List.getElem?_append_left h

theorem snoc_new (l : List Msg) (m : Msg) : (l ++ [m])[l.length]? = some m := by
  simp

theorem dense_snoc (s : St) (h : Dense s) (m : Msg) (hm : m.id = s.nextId) :
    Dense { s with hist := s.hist ++ [m], nextId := s.nextId + 1 } := by
  constructor
  · show (s.hist ++ [m]).map (fun m => m.id) = List.range (s.hist ++ [m]).length
    rw [List.map_append, h.ids, List.length_append, List.length_singleton, List.range_succ]
    simp [hm, h.next]
  · show s.nextId + 1 = (s.hist ++ [m]).length
    simp [h.next]

theorem inv_snoc (s : St) (h : Inv s) (m : Msg) (hm : m.id = s.nextId)
    (hr : m.streaming = true → m.role = Role.assistant) :
    Inv { s with hist := s.hist ++ [m], nextId := s.nextId + 1 } := by
  refine ⟨dense_snoc s h.dense m hm, h.sel1, h.sel2, ?_, ?_⟩
  · intro n hn
    obtain ⟨a, b⟩ := h.nav n hn
    refine ⟨?_, b⟩
    show n < (s.hist ++ [m]).length
    simp only [List.length_append, List.length_singleton]
    omega
  · intro x hx hs
    rcases List.mem_append.mp hx with h1 | h1
    · exact h.asst x h1 hs
    · have : x = m := List.mem_singleton.mp h1
      subst this
      exact hr hs

theorem inv_map (s : St) (h : Inv s) (f : Msg → Msg)
    (hid : ∀ m, (f m).id = m.id) (hrole : ∀ m, (f m).role = m.role)
    (hstr : ∀ m, (f m).streaming = true → m.streaming = true) :
    Inv { s with hist := s.hist.map f } := by
  have hids : ∀ l : List Msg, (l.map f).map (fun m => m.id) = l.map (fun m => m.id) := by
    intro l
    induction l with
    | nil => rfl
    | cons m ms ih => simp [List.map_cons, hid, ih]
  refine ⟨⟨?_, ?_⟩, h.sel1, h.sel2, ?_, ?_⟩
  · show (s.hist.map f).map (fun m => m.id) = List.range (s.hist.map f).length
    rw [hids, List.length_map]
    exact h.dense.ids
  · show s.nextId = (s.hist.map f).length
    rw [List.length_map]
    exact h.dense.next
  · intro n hn
    obtain ⟨a, b⟩ := h.nav n hn
    refine ⟨?_, b⟩
    show n < (s.hist.map f).length
    rw [List.length_map]
    exact a
  · intro x hx hs
    obtain ⟨m, hm, rfl⟩ := List.mem_map.mp hx
    rw [hrole m]
    exact h.asst m hm (hstr m hs)

/-! ### Per-transition preservation -/

theorem edit_inv (bnd : List UInt8 → Nat → Bool) (s : St) (f t : Nat) (ins : List UInt8)
    (ns : Nat × Nat) (h : Inv s) : Inv (doEdit bnd s f t ins ns) := by
  unfold doEdit
  split
  · exact ⟨⟨h.dense.ids, h.dense.next⟩, Nat.min_le_right _ _, Nat.min_le_right _ _, h.nav, h.asst⟩
  · exact h

theorem submit_inv (s : St) (h : Inv s) : Inv (doSubmit s) := by
  unfold doSubmit
  split
  · exact h
  · have k := inv_snoc s h
      { id := s.nextId, role := Role.user, content := s.comp, streaming := false } rfl
      (fun hs => by simp at hs)
    exact ⟨⟨k.dense.ids, k.dense.next⟩, Nat.le_refl _, Nat.le_refl _, k.nav, k.asst⟩

theorem start_inv (s : St) (h : Inv s) : Inv (doStart s) := by
  unfold doStart
  exact inv_snoc s h
    { id := s.nextId, role := Role.assistant, content := [], streaming := true } rfl
    (fun _ => rfl)

theorem append_inv (s : St) (id : Nat) (chunk : List UInt8) (h : Inv s) :
    Inv (doAppend s id chunk) := by
  unfold doAppend
  refine inv_map s h (appendOne id chunk) ?_ ?_ ?_
  · intro m; unfold appendOne; split <;> rfl
  · intro m; unfold appendOne; split <;> rfl
  · intro m hs; unfold appendOne at hs; split at hs <;> exact hs

theorem finish_inv (s : St) (id : Nat) (h : Inv s) : Inv (doFinish s id) := by
  unfold doFinish
  refine inv_map s h (finishOne id) ?_ ?_ ?_
  · intro m; unfold finishOne; split <;> rfl
  · intro m; unfold finishOne; split <;> rfl
  · intro m hs
    unfold finishOne at hs
    split at hs
    · simp at hs
    · exact hs

theorem nav_inv (s : St) (idx : Nat) (h : Inv s) : Inv (doNav s idx) := by
  unfold doNav
  by_cases hz : s.hist.length = 0
  · rw [ite_eq_left hz]; exact h
  · rw [ite_eq_right hz]
    refine ⟨⟨h.dense.ids, h.dense.next⟩, h.sel1, h.sel2, ?_, h.asst⟩
    intro n hn
    have hn' : min idx (s.hist.length - 1) = n := Option.some.inj hn
    refine ⟨?_, rfl⟩
    show n < s.hist.length
    omega

/-! ### Reachability -/

inductive Op where
  | edit (f t : Nat) (ins : List UInt8) (a h : Nat)
  | submit
  | start
  | append (id : Nat) (chunk : List UInt8)
  | finish (id : Nat)
  | nav (idx : Nat)

def step (bnd : List UInt8 → Nat → Bool) : Op → St → St
  | Op.edit f t ins a h, s => doEdit bnd s f t ins (a, h)
  | Op.submit, s => doSubmit s
  | Op.start, s => doStart s
  | Op.append id chunk, s => doAppend s id chunk
  | Op.finish id, s => doFinish s id
  | Op.nav idx, s => doNav s idx

/-- The state after running a list of operations from the default state
    (the head of the list is the last operation). -/
def run (bnd : List UInt8 → Nat → Bool) (ops : List Op) : St :=
  ops.foldr (step bnd) St.empty

theorem step_inv (bnd : List UInt8 → Nat → Bool) (o : Op) (s : St) (h : Inv s) :
    Inv (step bnd o s) := by
  cases o with
  | edit f t ins a b => exact edit_inv bnd s f t ins (a, b) h
  | submit => exact submit_inv s h
  | start => exact start_inv s h
  | append id chunk => exact append_inv s id chunk h
  | finish id => exact finish_inv s id h
  | nav idx => exact nav_inv s idx h

/-- Every reachable state satisfies the invariant, hence Rust well-formedness. -/
theorem run_inv (bnd : List UInt8 → Nat → Bool) (ops : List Op) : Inv (run bnd ops) := by
  induction ops with
  | nil => exact empty_inv
  | cons o os ih => exact step_inv bnd o (run bnd os) ih

theorem run_wf (bnd : List UInt8 → Nat → Bool) (ops : List Op) : Wf (run bnd ops) :=
  dense_wf _ (run_inv bnd ops)

/-! ## Role isolation and finalized entries -/

/-- Under the invariant a user entry is never streaming, so no append touches it. -/
theorem append_user_isolated (s : St) (h : Inv s) (id : Nat) (chunk : List UInt8)
    (m : Msg) (hm : m ∈ s.hist) (hr : m.role = Role.user) : appendOne id chunk m = m := by
  unfold appendOne
  split
  · rename_i hl
    have := h.asst m hm hl.2
    rw [hr] at this
    cases this
  · rfl

/-- Finalized entries never change under append. -/
theorem append_finalized (id : Nat) (chunk : List UInt8) (m : Msg) (hs : m.streaming = false) :
    appendOne id chunk m = m := by
  unfold appendOne
  split
  · rename_i hl
    unfold isLive at hl
    rw [hs] at hl
    exact absurd hl.2 (by simp)
  · rfl

/-- Entries with other ids are untouched by append and by finish. -/
theorem append_other (id : Nat) (chunk : List UInt8) (m : Msg) (hne : m.id ≠ id) :
    appendOne id chunk m = m := by
  unfold appendOne
  split
  · rename_i hl
    exact absurd hl.1 hne
  · rfl

theorem finish_other (id : Nat) (m : Msg) (hne : m.id ≠ id) : finishOne id m = m := by
  unfold finishOne
  rw [ite_eq_right hne]

/-- Finishing is idempotent, so repeated finishes are harmless. -/
theorem finish_idempotent (s : St) (id : Nat) :
    (doFinish (doFinish s id) id).hist = (doFinish s id).hist := by
  have key : ∀ m, finishOne id (finishOne id m) = finishOne id m := by
    intro m
    unfold finishOne
    by_cases h : m.id = id
    · simp [h]
    · simp [h]
  simp [doFinish, List.map_map, Function.comp_def, key]

/-- No finished entry is live, so nothing can append to it afterwards. -/
theorem finishOne_not_live (id : Nat) (m : Msg) : ¬ isLive id (finishOne id m) := by
  intro hl
  by_cases h : m.id = id
  · have h2 : (finishOne id m).streaming = true := hl.2
    simp [finishOne, h] at h2
  · have h2 : (finishOne id m).id = id := hl.1
    simp [finishOne, h] at h2

/-- A late chunk after finish has no effect on any entry. -/
theorem late_chunk_ignored (s : St) (id : Nat) (chunk : List UInt8) :
    (doAppend (doFinish s id) id chunk).hist = (doFinish s id).hist := by
  apply append_no_match
  intro m hm hl
  obtain ⟨x, _, hx⟩ := List.mem_map.mp hm
  rw [← hx] at hl
  exact finishOne_not_live id x hl

/-- Submit and start never change existing entries (they only add a tail). -/
theorem submit_keeps_old (s : St) : ∀ i, i < s.hist.length → (doSubmit s).hist[i]? = s.hist[i]? := by
  intro i hi
  unfold doSubmit
  split
  · rfl
  · exact List.getElem?_append_left hi

theorem start_keeps_old (s : St) (i : Nat) (hi : i < s.hist.length) :
    (doStart s).hist[i]? = s.hist[i]? := by
  unfold doStart
  exact List.getElem?_append_left hi

end Emaki.Stream
