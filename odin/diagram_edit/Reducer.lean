/-
  Reducer.lean: the mathematical contract of `odin/diagram_edit` identity resolution, display
  prefixes, batch execution and history (reducer.rs `resolve_id`, `short_ids`, `apply_batch`,
  `undo`, `redo`; design.md "Proof and replay obligations").

  Scope. Every statement is about finite lists (`Bytes := List Nat` stands for a UTF-8 byte
  string; the only property of bytes used is equality) and abstract documents. The functions are
  executable and defined by structural recursion; every theorem is proved from those
  definitions, never assumed.

  Modelling choices, stated so they can be audited:
  * IDs form a `Nodup` list (design: "a distinct ID set"). Rust sorts and deduplicates the
    candidates; with distinct IDs deduplication is the identity and sort order is irrelevant to
    which IDs are candidates, so the model keeps candidate lists in document order. Sortedness
    of the Odin output is checked by tests, not here.
  * UTF-8 boundaries enter only through an abstract predicate `bnd`. Every theorem holds for any
    `bnd`; the Odin boundary test is `byte & 0xC0 != 0x80` or end of string and is covered by
    the native tests.
  * The batch is an indexed fallible fold over an abstract work type with an abstract `step`
    (the ten operations are not modelled here; their native behaviour is checked by tests), a
    fallible preparation `freeze` and one publication. Generation overflow is the explicit
    precondition `h.gen < maxGen`; `Nat` itself never overflows.

  NOT covered: ownership, allocator behaviour, geometry, floating point, the correspondence
  between this model and the Odin code (checked by tests, the Quint model and the replay).

  No `sorry`, no `admit`, no `axiom`.
-/

namespace Emaki.DiagramEdit

/-! ## Byte strings -/

abbrev Bytes := List Nat

/-- `pre p s`: `p` is a byte prefix of `s`. -/
def pre : Bytes → Bytes → Bool
  | [], _ => true
  | _ :: _, [] => false
  | a :: p, b :: s => (a == b) && pre p s

theorem pre_refl : ∀ s : Bytes, pre s s = true
  | [] => by simp [pre]
  | a :: s => by simp [pre, pre_refl s]

theorem pre_take : ∀ (s : Bytes) (i : Nat), pre (s.take i) s = true
  | _, 0 => by simp [pre]
  | [], _ + 1 => by simp [pre]
  | a :: s, i + 1 => by simp [pre, pre_take s i]

theorem take_full : ∀ s : Bytes, s.take s.length = s
  | [] => by simp
  | a :: s => by simp [take_full s]

/-! ## Resolution -/

/-- Membership test with the byte equality the implementation uses. -/
def hasId (q : Bytes) : List Bytes → Bool
  | [] => false
  | i :: is => (i == q) || hasId q is

theorem hasId_iff (q : Bytes) : ∀ ids : List Bytes, hasId q ids = true ↔ q ∈ ids
  | [] => by simp [hasId]
  | j :: js => by
      have ih := hasId_iff q js
      unfold hasId
      rw [Bool.or_eq_true, beq_iff_eq, ih, List.mem_cons]
      constructor
      · rintro (h | h)
        · exact Or.inl h.symm
        · exact Or.inr h
      · rintro (h | h)
        · exact Or.inl h.symm
        · exact Or.inr h

/-- A batch ref table: the binding of `q`, if any (the table has unique names). -/
def lookupRef (q : Bytes) : List (Bytes × Bytes) → Option Bytes
  | [] => none
  | (n, v) :: rest => if n == q then some v else lookupRef q rest

/-- `i` is a candidate for query `q`: an exact match at any length, or a prefix match when the
query is at least six bytes long. -/
def isCand (q i : Bytes) : Bool := (i == q) || (decide (6 ≤ q.length) && pre q i)

def candidates (q : Bytes) : List Bytes → List Bytes
  | [] => []
  | i :: is => if isCand q i = true then i :: candidates q is else candidates q is

/-- Completeness and soundness: the candidates are exactly the candidate IDs. -/
theorem mem_candidates (q i : Bytes) : ∀ ids : List Bytes,
    i ∈ candidates q ids ↔ i ∈ ids ∧ isCand q i = true
  | [] => by simp [candidates]
  | j :: js => by
      have ih := mem_candidates q i js
      by_cases h : isCand q j = true
      · have e : candidates q (j :: js) = j :: candidates q js := by simp [candidates, h]
        rw [e, List.mem_cons, List.mem_cons]
        constructor
        · rintro (hm | hm)
          · exact ⟨Or.inl hm, by rw [hm]; exact h⟩
          · exact ⟨Or.inr (ih.mp hm).1, (ih.mp hm).2⟩
        · rintro ⟨hm | hm, hc⟩
          · exact Or.inl hm
          · exact Or.inr (ih.mpr ⟨hm, hc⟩)
      · have e : candidates q (j :: js) = candidates q js := by simp [candidates, h]
        rw [e, List.mem_cons]
        constructor
        · intro hm
          exact ⟨Or.inr (ih.mp hm).1, (ih.mp hm).2⟩
        · rintro ⟨hm | hm, hc⟩
          · exfalso
            apply h
            rw [← hm]
            exact hc
          · exact ih.mpr ⟨hm, hc⟩

/-- The six-byte condition: a short query matches only exactly. -/
theorem isCand_short (q i : Bytes) (h : q.length < 6) : isCand q i = (i == q) := by
  have hn : ¬ (6 ≤ q.length) := by omega
  simp [isCand, hn]

/-- A long query matches exactly or by prefix. -/
theorem isCand_long (q i : Bytes) (h : 6 ≤ q.length) : isCand q i = ((i == q) || pre q i) := by
  simp [isCand, h]

inductive Res where
  | found (id : Bytes)
  | notFound
  | ambiguous (cands : List Bytes)

def pick : List Bytes → Res
  | [] => Res.notFound
  | [x] => Res.found x
  | a :: b :: t => Res.ambiguous (a :: b :: t)

/-- Batch ref first, then exact ID, then the unique candidate. -/
def resolve (refs : List (Bytes × Bytes)) (ids : List Bytes) (q : Bytes) : Res :=
  match lookupRef q refs with
  | some v => Res.found v
  | none => if hasId q ids = true then Res.found q else pick (candidates q ids)

theorem resolve_ref (refs : List (Bytes × Bytes)) (ids : List Bytes) (q v : Bytes)
    (h : lookupRef q refs = some v) : resolve refs ids q = Res.found v := by
  simp [resolve, h]

theorem resolve_exact (refs : List (Bytes × Bytes)) (ids : List Bytes) (q : Bytes)
    (hn : lookupRef q refs = none) (hm : q ∈ ids) : resolve refs ids q = Res.found q := by
  have h1 : hasId q ids = true := (hasId_iff q ids).mpr hm
  simp [resolve, hn, h1]

theorem resolve_miss (refs : List (Bytes × Bytes)) (ids : List Bytes) (q : Bytes)
    (hn : lookupRef q refs = none) (hq : q ∉ ids) :
    resolve refs ids q = pick (candidates q ids) := by
  have h1 : hasId q ids = false := by
    cases hh : hasId q ids
    · rfl
    · exact absurd ((hasId_iff q ids).mp hh) hq
  simp [resolve, hn, h1]

theorem pick_found (c : List Bytes) (x : Bytes) (h : pick c = Res.found x) : c = [x] := by
  match c, h with
  | [], h => simp [pick] at h
  | [y], h =>
      simp [pick] at h
      simp [h]
  | a :: b :: t, h => simp [pick] at h

theorem pick_ambiguous (c l : List Bytes) (h : pick l = Res.ambiguous c) :
    c = l ∧ 2 ≤ l.length := by
  match l, h with
  | [], h => simp [pick] at h
  | [y], h => simp [pick] at h
  | a :: b :: t, h =>
      simp [pick] at h
      subst h
      simp only [List.length_cons]
      exact ⟨trivial, by omega⟩

theorem pick_notFound (l : List Bytes) (h : pick l = Res.notFound) : l = [] := by
  match l, h with
  | [], _ => rfl
  | [y], h => simp [pick] at h
  | a :: b :: t, h => simp [pick] at h

/-- A unique result is a candidate, and every candidate ID is that result. -/
theorem resolve_found_unique (refs : List (Bytes × Bytes)) (ids : List Bytes) (q x : Bytes)
    (hn : lookupRef q refs = none) (hq : q ∉ ids)
    (h : resolve refs ids q = Res.found x) :
    x ∈ ids ∧ isCand q x = true ∧ ∀ y, y ∈ ids → isCand q y = true → y = x := by
  rw [resolve_miss refs ids q hn hq] at h
  have hc : candidates q ids = [x] := pick_found _ _ h
  have hx : x ∈ candidates q ids := by rw [hc]; simp
  refine ⟨((mem_candidates q x ids).mp hx).1, ((mem_candidates q x ids).mp hx).2, ?_⟩
  intro y hy hcand
  have hy2 : y ∈ candidates q ids := (mem_candidates q y ids).mpr ⟨hy, hcand⟩
  rw [hc] at hy2
  simpa using hy2

/-- An ambiguous result lists every candidate, at least two. -/
theorem resolve_ambiguous (refs : List (Bytes × Bytes)) (ids : List Bytes) (q : Bytes)
    (c : List Bytes) (hn : lookupRef q refs = none) (hq : q ∉ ids)
    (h : resolve refs ids q = Res.ambiguous c) :
    2 ≤ c.length ∧ ∀ y, y ∈ c ↔ (y ∈ ids ∧ isCand q y = true) := by
  rw [resolve_miss refs ids q hn hq] at h
  have hp := pick_ambiguous c _ h
  refine ⟨?_, ?_⟩
  · rw [hp.1]
    exact hp.2
  · intro y
    rw [hp.1]
    exact mem_candidates q y ids

/-- No result means no candidate ID. -/
theorem resolve_notFound (refs : List (Bytes × Bytes)) (ids : List Bytes) (q : Bytes)
    (hn : lookupRef q refs = none) (hq : q ∉ ids)
    (h : resolve refs ids q = Res.notFound) :
    ∀ y, y ∈ ids → isCand q y = false := by
  rw [resolve_miss refs ids q hn hq] at h
  have hc : candidates q ids = [] := pick_notFound _ h
  intro y hy
  cases hy2 : isCand q y
  · rfl
  · exfalso
    have hm : y ∈ candidates q ids := (mem_candidates q y ids).mpr ⟨hy, hy2⟩
    rw [hc] at hm
    simp at hm

/-- A query shorter than six bytes that is not an ID resolves to nothing. -/
theorem resolve_short_miss (refs : List (Bytes × Bytes)) (ids : List Bytes) (q : Bytes)
    (hn : lookupRef q refs = none) (hq : q ∉ ids) (hlen : q.length < 6) :
    resolve refs ids q = Res.notFound := by
  rw [resolve_miss refs ids q hn hq]
  have hnil : candidates q ids = [] := by
    cases hc : candidates q ids with
    | nil => rfl
    | cons x xs =>
        exfalso
        have hx : x ∈ candidates q ids := by rw [hc]; simp
        have hx2 := (mem_candidates q x ids).mp hx
        rw [isCand_short q x hlen] at hx2
        have heq : x = q := beq_iff_eq.mp hx2.2
        apply hq
        rw [← heq]
        exact hx2.1
  simp [hnil, pick]

/-! ## Display prefixes -/

/-- No other ID has `id.take i` as a prefix. -/
def uniqueAt (ids : List Bytes) (id : Bytes) (i : Nat) : Bool :=
  ids.all (fun o => o == id || !(pre (id.take i) o))

theorem uniqueAt_elim (ids : List Bytes) (id : Bytes) (i : Nat)
    (h : uniqueAt ids id i = true) (o : Bytes) (ho : o ∈ ids) (hne : o ≠ id) :
    pre (id.take i) o = false := by
  unfold uniqueAt at h
  have h2 := (List.all_eq_true.mp h) o ho
  simpa [hne] using h2

def eligible (bnd : Bytes → Nat → Bool) (ids : List Bytes) (id : Bytes) (i : Nat) : Bool :=
  decide (6 ≤ i) && bnd id i && uniqueAt ids id i

/-- First `i` in `[s, s + c)` with `P i`. -/
def firstFrom (P : Nat → Bool) : Nat → Nat → Option Nat
  | _, 0 => none
  | s, c + 1 => if P s = true then some s else firstFrom P (s + 1) c

theorem firstFrom_some (P : Nat → Bool) : ∀ (c s r : Nat), firstFrom P s c = some r →
    s ≤ r ∧ r < s + c ∧ P r = true ∧ ∀ j, s ≤ j → j < r → P j = false
  | 0, s, r, h => by simp [firstFrom] at h
  | c + 1, s, r, h => by
      by_cases hp : P s = true
      · simp [firstFrom, hp] at h
        subst h
        refine ⟨Nat.le_refl _, by omega, hp, ?_⟩
        intro j hj1 hj2
        exfalso
        omega
      · have h2 : firstFrom P (s + 1) c = some r := by simpa [firstFrom, hp] using h
        obtain ⟨a1, a2, a3, a4⟩ := firstFrom_some P c (s + 1) r h2
        refine ⟨by omega, by omega, a3, ?_⟩
        intro j hj1 hj2
        by_cases hjs : j = s
        · subst hjs
          simpa using hp
        · exact a4 j (by omega) hj2

theorem firstFrom_none (P : Nat → Bool) : ∀ (c s : Nat), firstFrom P s c = none →
    ∀ j, s ≤ j → j < s + c → P j = false
  | 0, s, _ => by
      intro j hj1 hj2
      exfalso
      omega
  | c + 1, s, h => by
      by_cases hp : P s = true
      · simp [firstFrom, hp] at h
      · have h2 : firstFrom P (s + 1) c = none := by simpa [firstFrom, hp] using h
        intro j hj1 hj2
        by_cases hjs : j = s
        · subst hjs
          simpa using hp
        · exact firstFrom_none P c (s + 1) h2 j (by omega) (by omega)

/-- The displayed prefix length: the first boundary at or beyond six bytes with no other ID
sharing the prefix, else the full length. -/
def prefixEnd (bnd : Bytes → Nat → Bool) (ids : List Bytes) (id : Bytes) : Nat :=
  (firstFrom (eligible bnd ids id) 0 (id.length + 1)).getD id.length

/-- The chosen end is within the ID, is either the full ID or an eligible position (at least six
bytes, a boundary, no other ID shares the prefix), and every shorter position is ineligible. -/
theorem prefixEnd_spec (bnd : Bytes → Nat → Bool) (ids : List Bytes) (id : Bytes) :
    prefixEnd bnd ids id ≤ id.length ∧
    (prefixEnd bnd ids id = id.length ∨ eligible bnd ids id (prefixEnd bnd ids id) = true) ∧
    ∀ j, j < prefixEnd bnd ids id → eligible bnd ids id j = false := by
  unfold prefixEnd
  cases hf : firstFrom (eligible bnd ids id) 0 (id.length + 1) with
  | none =>
      have hn := firstFrom_none (eligible bnd ids id) (id.length + 1) 0 hf
      show id.length ≤ id.length ∧
        (id.length = id.length ∨ eligible bnd ids id id.length = true) ∧
        ∀ j, j < id.length → eligible bnd ids id j = false
      exact ⟨Nat.le_refl _, Or.inl rfl, fun j hj => hn j (by omega) (by omega)⟩
  | some r =>
      obtain ⟨a1, a2, a3, a4⟩ := firstFrom_some (eligible bnd ids id) (id.length + 1) 0 r hf
      have hr : r ≤ id.length := by omega
      show r ≤ id.length ∧ (r = id.length ∨ eligible bnd ids id r = true) ∧
        ∀ j, j < r → eligible bnd ids id j = false
      exact ⟨hr, Or.inr a3, fun j hj => a4 j (by omega) hj⟩

theorem candidates_nil_of_all_false (q : Bytes) :
    ∀ ids : List Bytes, (∀ o, o ∈ ids → isCand q o = false) → candidates q ids = []
  | [], _ => by simp [candidates]
  | j :: js, h => by
      have hj : isCand q j = false := h j (by simp)
      have hn : ¬ (isCand q j = true) := by simp [hj]
      have e : candidates q (j :: js) = candidates q js := by simp [candidates, hn]
      rw [e]
      exact candidates_nil_of_all_false q js (fun o ho => h o (by simp [ho]))

theorem candidates_singleton (q id : Bytes) (hc : isCand q id = true) :
    ∀ ids : List Bytes, ids.Nodup → id ∈ ids →
      (∀ o, o ∈ ids → o ≠ id → isCand q o = false) → candidates q ids = [id]
  | [], _, hm, _ => by simp at hm
  | j :: js, hnd, hm, hall => by
      have hnd2 := List.nodup_cons.mp hnd
      by_cases hj : j = id
      · have hc' : isCand q j = true := by
          rw [hj]
          exact hc
        have hrest : candidates q js = [] := by
          apply candidates_nil_of_all_false
          intro o ho
          have hne : o ≠ id := by
            intro hoe
            apply hnd2.1
            rw [hj, ← hoe]
            exact ho
          exact hall o (by simp [ho]) hne
        have e : candidates q (j :: js) = j :: candidates q js := by simp [candidates, hc']
        rw [e, hrest, hj]
      · have hjf : isCand q j = false := hall j (by simp) hj
        have hn : ¬ (isCand q j = true) := by simp [hjf]
        have e : candidates q (j :: js) = candidates q js := by simp [candidates, hn]
        have hm2 : id ∈ js := by
          rcases List.mem_cons.mp hm with h | h
          · exact absurd h.symm hj
          · exact h
        rw [e]
        exact candidates_singleton q id hc js hnd2.2 hm2 (fun o ho hne => hall o (by simp [ho]) hne)

/-- Resolving the displayed prefix of any ID, with no batch refs, returns that ID. This includes
IDs that are prefixes of other IDs: such an ID has no eligible shorter position and displays in
full, which then resolves exactly. -/
theorem display_resolves (bnd : Bytes → Nat → Bool) (ids : List Bytes) (id : Bytes)
    (hnd : ids.Nodup) (hid : id ∈ ids) :
    resolve [] ids (id.take (prefixEnd bnd ids id)) = Res.found id := by
  obtain ⟨hle, hcase, hshort⟩ := prefixEnd_spec bnd ids id
  by_cases he : prefixEnd bnd ids id = id.length
  · rw [he, take_full]
    exact resolve_exact [] ids id (by simp [lookupRef]) hid
  · have helig : eligible bnd ids id (prefixEnd bnd ids id) = true := by
      rcases hcase with h | h
      · exact absurd h he
      · exact h
    have hlt : prefixEnd bnd ids id < id.length := by omega
    have helig2 : (6 ≤ prefixEnd bnd ids id ∧ bnd id (prefixEnd bnd ids id) = true) ∧
        uniqueAt ids id (prefixEnd bnd ids id) = true := by
      unfold eligible at helig
      simpa only [Bool.and_eq_true, decide_eq_true_eq] using helig
    have h6 : 6 ≤ prefixEnd bnd ids id := helig2.1.1
    have hu : uniqueAt ids id (prefixEnd bnd ids id) = true := helig2.2
    have hlen : (id.take (prefixEnd bnd ids id)).length = prefixEnd bnd ids id := by
      simp only [List.length_take]
      omega
    -- The displayed prefix is not an ID: it is shorter than `id`, and no other ID extends it.
    have hnot : id.take (prefixEnd bnd ids id) ∉ ids := by
      intro hmem
      have hne : id.take (prefixEnd bnd ids id) ≠ id := by
        intro heq
        have := congrArg List.length heq
        omega
      have hf := uniqueAt_elim ids id (prefixEnd bnd ids id) hu _ hmem hne
      rw [pre_refl] at hf
      simp at hf
    rw [resolve_miss [] ids _ (by simp [lookupRef]) hnot]
    have h6' : 6 ≤ (id.take (prefixEnd bnd ids id)).length := by omega
    have hcand : isCand (id.take (prefixEnd bnd ids id)) id = true := by
      rw [isCand_long (id.take (prefixEnd bnd ids id)) id h6']
      simp [pre_take]
    have hothers : ∀ o, o ∈ ids → o ≠ id → isCand (id.take (prefixEnd bnd ids id)) o = false := by
      intro o ho hne
      have hp := uniqueAt_elim ids id (prefixEnd bnd ids id) hu o ho hne
      have hoq : (o == id.take (prefixEnd bnd ids id)) = false := by
        cases hh : (o == id.take (prefixEnd bnd ids id))
        · rfl
        · exfalso
          have heq : o = id.take (prefixEnd bnd ids id) := beq_iff_eq.mp hh
          apply hnot
          rw [← heq]
          exact ho
      rw [isCand_long (id.take (prefixEnd bnd ids id)) o h6']
      simp [hoq, hp]
    have hsingle := candidates_singleton _ id hcand ids hnd hid hothers
    simp [hsingle, pick]

/-! ## Batches and history -/

/-- Indexed fallible fold: operation `i` runs on the work state left by operations `< i`. The
first failure stops the fold and reports its own index. -/
def foldOps {Op W E : Type} (step : Nat → Op → W → Except E W) :
    Nat → List Op → W → Except (Nat × E) W
  | _, [], w => Except.ok w
  | i, op :: ops, w =>
      match step i op w with
      | Except.error e => Except.error (i, e)
      | Except.ok w' => foldOps step (i + 1) ops w'

/-- A failure splits the list into a successful prefix, the failing operation and the rest; the
reported index is the prefix length offset by the start index. -/
theorem foldOps_error_decomp {Op W E : Type} (step : Nat → Op → W → Except E W) :
    ∀ (ops : List Op) (i : Nat) (w : W) (j : Nat) (e : E),
      foldOps step i ops w = Except.error (j, e) →
      ∃ (xs : List Op) (op : Op) (ys : List Op) (wp : W),
        ops = xs ++ op :: ys ∧ j = i + xs.length ∧
        foldOps step i xs w = Except.ok wp ∧ step j op wp = Except.error e
  | [], i, w, j, e, h => by simp [foldOps] at h
  | x :: rest, i, w, j, e, h => by
      cases hx : step i x w with
      | error e' =>
          simp [foldOps, hx] at h
          obtain ⟨h1, h2⟩ := h
          subst h1
          subst h2
          refine ⟨[], x, rest, w, by simp, by simp, by simp [foldOps], hx⟩
      | ok w1 =>
          simp [foldOps, hx] at h
          obtain ⟨xs, op, ys, wp, hops, hj, hfold, hstep⟩ :=
            foldOps_error_decomp step rest (i + 1) w1 j e h
          refine ⟨x :: xs, op, ys, wp, by simp [hops], ?_, ?_, hstep⟩
          · simp only [List.length_cons]
            omega
          · simp [foldOps, hx, hfold]

/-- Conversely, a successful prefix followed by a failing operation fails at exactly that index
(operations after it never run). -/
theorem foldOps_ok_then_fail {Op W E : Type} (step : Nat → Op → W → Except E W) :
    ∀ (xs : List Op) (op : Op) (ys : List Op) (i : Nat) (w wp : W) (e : E),
      foldOps step i xs w = Except.ok wp → step (i + xs.length) op wp = Except.error e →
      foldOps step i (xs ++ op :: ys) w = Except.error (i + xs.length, e)
  | [], op, ys, i, w, wp, e, h, hs => by
      simp [foldOps] at h
      subst h
      have hs0 : step i op w = Except.error e := by simpa using hs
      simp [foldOps, hs0]
  | x :: xs, op, ys, i, w, wp, e, h, hs => by
      cases hx : step i x w with
      | error e' => simp [foldOps, hx] at h
      | ok w1 =>
          simp [foldOps, hx] at h
          have e1 : i + 1 + xs.length = i + (x :: xs).length := by
            simp only [List.length_cons]
            omega
          have hs' : step (i + 1 + xs.length) op wp = Except.error e := by
            rw [e1]
            exact hs
          have ih := foldOps_ok_then_fail step xs op ys (i + 1) w1 wp e h hs'
          rw [← e1]
          simp [foldOps, hx, ih]

/-- Retained history, top of each stack first. -/
structure Hist (D : Type) where
  cur : D
  undo : List D
  redo : List D
  gen : Nat

inductive BatchErr (E : Type) where
  | op (index : Nat) (err : E)
  | prep
  | genExhausted

/-- One batch: nothing for an empty list; otherwise private work from `inject`, the fold,
a checked generation increment, fallible preparation (`freeze`), then a single publication
(one undo entry, redo cleared, generation + 1). Every failure returns an error value and no
state. -/
def applyBatch {D W Op E : Type} (maxGen : Nat) (inject : D → W)
    (step : Nat → Op → W → Except E W) (freeze : W → Option D)
    (h : Hist D) (ops : List Op) : Except (BatchErr E) (Hist D) :=
  match ops with
  | [] => Except.ok h
  | o :: os =>
      match foldOps step 0 (o :: os) (inject h.cur) with
      | Except.error (i, e) => Except.error (BatchErr.op i e)
      | Except.ok w =>
          if h.gen < maxGen then
            match freeze w with
            | none => Except.error BatchErr.prep
            | some d => Except.ok { cur := d, undo := h.cur :: h.undo, redo := [], gen := h.gen + 1 }
          else Except.error BatchErr.genExhausted

/-- The state a caller observes: the new state on success, the original on any failure. -/
def publish {D E : Type} (r : Except E (Hist D)) (h : Hist D) : Hist D :=
  match r with
  | Except.ok h' => h'
  | Except.error _ => h

theorem apply_empty {D W Op E : Type} (maxGen : Nat) (inject : D → W)
    (step : Nat → Op → W → Except E W) (freeze : W → Option D) (h : Hist D) :
    applyBatch maxGen inject step freeze h [] = Except.ok h := by
  simp [applyBatch]

/-- Every failure leaves the observed state exactly as it was. -/
theorem apply_failure_atomic {D W Op E : Type} (maxGen : Nat) (inject : D → W)
    (step : Nat → Op → W → Except E W) (freeze : W → Option D) (h : Hist D) (ops : List Op)
    (e : BatchErr E) (hr : applyBatch maxGen inject step freeze h ops = Except.error e) :
    publish (applyBatch maxGen inject step freeze h ops) h = h := by
  simp [publish, hr]

/-- Success of a nonempty batch: the new state has one more undo entry holding the old document,
an empty redo stack and the next generation, and its document is the prepared work. -/
theorem apply_ok_nonempty {D W Op E : Type} (maxGen : Nat) (inject : D → W)
    (step : Nat → Op → W → Except E W) (freeze : W → Option D) (h h' : Hist D)
    (o : Op) (os : List Op)
    (hr : applyBatch maxGen inject step freeze h (o :: os) = Except.ok h') :
    h'.undo = h.cur :: h.undo ∧ h'.redo = [] ∧ h'.gen = h.gen + 1 ∧ h.gen < maxGen ∧
    ∃ w, foldOps step 0 (o :: os) (inject h.cur) = Except.ok w ∧ freeze w = some h'.cur := by
  simp only [applyBatch] at hr
  cases hf : foldOps step 0 (o :: os) (inject h.cur) with
  | error p =>
      obtain ⟨i, e⟩ := p
      simp [hf] at hr
  | ok w =>
      by_cases hg : h.gen < maxGen
      · cases hz : freeze w with
        | none =>
            simp [hf, hg, hz] at hr
        | some d =>
            simp [hf, hg, hz] at hr
            subst hr
            exact ⟨rfl, rfl, rfl, hg, w, rfl, hz⟩
      · simp [hf, hg] at hr

/-- The failing index of a rejected batch is the first failing operation: a prefix of that length
succeeded, and the operation at the index failed with the reported error. No preparation or
publication happened. -/
theorem apply_op_error {D W Op E : Type} (maxGen : Nat) (inject : D → W)
    (step : Nat → Op → W → Except E W) (freeze : W → Option D) (h : Hist D)
    (o : Op) (os : List Op) (i : Nat) (e : E)
    (hr : applyBatch maxGen inject step freeze h (o :: os) = Except.error (BatchErr.op i e)) :
    ∃ (xs : List Op) (op : Op) (ys : List Op) (wp : W),
      o :: os = xs ++ op :: ys ∧ i = xs.length ∧
      foldOps step 0 xs (inject h.cur) = Except.ok wp ∧ step i op wp = Except.error e := by
  simp only [applyBatch] at hr
  cases hf : foldOps step 0 (o :: os) (inject h.cur) with
  | error p =>
      obtain ⟨j, e'⟩ := p
      simp [hf] at hr
      obtain ⟨h1, h2⟩ := hr
      subst h1
      subst h2
      obtain ⟨xs, op, ys, wp, hops, hj, hfold, hstep⟩ :=
        foldOps_error_decomp step (o :: os) 0 (inject h.cur) j e' hf
      exact ⟨xs, op, ys, wp, hops, by omega, hfold, hstep⟩
  | ok w =>
      by_cases hg : h.gen < maxGen
      · cases hz : freeze w with
        | none =>
            simp [hf, hg, hz] at hr
        | some d =>
            simp [hf, hg, hz] at hr
      · simp [hf, hg] at hr

/-- A failed preparation reports no operation index. -/
theorem apply_prep_error {D W Op E : Type} (maxGen : Nat) (inject : D → W)
    (step : Nat → Op → W → Except E W) (freeze : W → Option D) (h : Hist D)
    (o : Op) (os : List Op) (w : W)
    (hf : foldOps step 0 (o :: os) (inject h.cur) = Except.ok w)
    (hg : h.gen < maxGen) (hz : freeze w = none) :
    applyBatch maxGen inject step freeze h (o :: os) = Except.error BatchErr.prep := by
  simp [applyBatch, hf, hg, hz]

/-- At the generation limit a batch is rejected before publication. -/
theorem apply_gen_error {D W Op E : Type} (maxGen : Nat) (inject : D → W)
    (step : Nat → Op → W → Except E W) (freeze : W → Option D) (h : Hist D)
    (o : Op) (os : List Op) (w : W)
    (hf : foldOps step 0 (o :: os) (inject h.cur) = Except.ok w)
    (hg : ¬ h.gen < maxGen) :
    applyBatch maxGen inject step freeze h (o :: os) = Except.error BatchErr.genExhausted := by
  simp [applyBatch, hf, hg]

def undoH {D : Type} (h : Hist D) : Option (Hist D) :=
  match h.undo with
  | [] => none
  | p :: rest => some { cur := p, undo := rest, redo := h.cur :: h.redo, gen := h.gen + 1 }

def redoH {D : Type} (h : Hist D) : Option (Hist D) :=
  match h.redo with
  | [] => none
  | n :: rest => some { cur := n, undo := h.cur :: h.undo, redo := rest, gen := h.gen + 1 }

def clearH {D : Type} (h : Hist D) : Hist D :=
  { cur := h.cur, undo := [], redo := [], gen := h.gen }

/-- Undo restores the prior document and the prior undo tail, and the undone revision becomes the
only redo entry. -/
theorem undo_restores {D : Type} (h h' : Hist D) (hu : h'.undo = h.cur :: h.undo)
    (hr : h'.redo = []) :
    ∃ u, undoH h' = some u ∧ u.cur = h.cur ∧ u.undo = h.undo ∧ u.redo = [h'.cur] ∧
      u.gen = h'.gen + 1 := by
  refine ⟨{ cur := h.cur, undo := h.undo, redo := h'.cur :: h'.redo, gen := h'.gen + 1 }, ?_, rfl, rfl, ?_, rfl⟩
  · simp [undoH, hu]
  · simp [hr]

/-- Redo after undo restores the committed state, modulo the generation token. -/
theorem redo_after_undo {D : Type} (h : Hist D) (p : D) (rest : List D)
    (hu : h.undo = p :: rest) :
    ∃ u r, undoH h = some u ∧ redoH u = some r ∧ r.cur = h.cur ∧ r.undo = h.undo ∧
      r.redo = h.redo ∧ r.gen = h.gen + 2 := by
  refine ⟨{ cur := p, undo := rest, redo := h.cur :: h.redo, gen := h.gen + 1 },
    { cur := h.cur, undo := p :: rest, redo := h.redo, gen := h.gen + 1 + 1 }, ?_, ?_, rfl, ?_, rfl, ?_⟩
  · simp [undoH, hu]
  · simp [redoH]
  · simp [hu]
  · rfl

/-- A changing history step issues a strictly newer generation: tokens are never reused. -/
theorem undo_gen_fresh {D : Type} (h u : Hist D) (hu : undoH h = some u) : h.gen < u.gen := by
  unfold undoH at hu
  cases hh : h.undo with
  | nil => rw [hh] at hu; simp at hu
  | cons p rest =>
      rw [hh] at hu
      simp at hu
      subst hu
      simp

theorem redo_gen_fresh {D : Type} (h r : Hist D) (hr : redoH h = some r) : h.gen < r.gen := by
  unfold redoH at hr
  cases hh : h.redo with
  | nil => rw [hh] at hr; simp at hr
  | cons n rest =>
      rw [hh] at hr
      simp at hr
      subst hr
      simp

/-- Unavailable undo or redo is not a state change. -/
theorem undo_empty {D : Type} (h : Hist D) (he : h.undo = []) : undoH h = none := by
  simp [undoH, he]

theorem redo_empty {D : Type} (h : Hist D) (he : h.redo = []) : redoH h = none := by
  simp [redoH, he]

/-- Clear keeps the current document and the generation and empties both stacks. -/
theorem clear_keeps {D : Type} (h : Hist D) :
    (clearH h).cur = h.cur ∧ (clearH h).gen = h.gen ∧ (clearH h).undo = [] ∧
      (clearH h).redo = [] := by
  simp [clearH]

/-- Each successful nonempty batch adds exactly one undo entry. -/
theorem apply_undo_depth {D W Op E : Type} (maxGen : Nat) (inject : D → W)
    (step : Nat → Op → W → Except E W) (freeze : W → Option D) (h h' : Hist D)
    (o : Op) (os : List Op)
    (hr : applyBatch maxGen inject step freeze h (o :: os) = Except.ok h') :
    h'.undo.length = h.undo.length + 1 := by
  obtain ⟨hu, _, _, _, _⟩ := apply_ok_nonempty maxGen inject step freeze h h' o os hr
  rw [hu]
  simp

end Emaki.DiagramEdit
