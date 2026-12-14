/-
  Catalog.lean: the mathematical contract of `odin/diagram_catalog` (shape.rs `load_jsonl_str`,
  `validate_shape`, `list`; formula.rs `GuideOp` tokens; design.md "Proof obligations").

  Scope. Statements are about decoded rows, never bytes of JSON text:
  * `Bytes := List Nat` stands for a UTF-8 byte string. Strings are compared by bytes; the
    merge and filter proofs use `Nat` keys with the strict order `<` (consistent key ordering is
    an explicit assumption, checked natively by tests with non-ASCII IDs).
  * A load is a fold over decoded rows into a private stage followed by one commit.
  * Guide validation is modelled over abstract name identifiers (`Nat`).
  * Sorting of the incoming stage is abstract: any `srt` satisfying `Sorted (srt l)` for
    distinct keys is accepted (the Odin code inserts by binary search; tests cover it).

  NOT covered here: JSON syntax and Serde typing, allocator behaviour, pointer lifetime,
  numerical geometry (all native tests and differential checks) and the correspondence between
  this model and the Odin code.

  No `sorry`, no `admit`, no `axiom`.
-/

namespace Emaki.DiagramCatalog

/-! ## Guide operator tokens -/

inductive Op where
  | mulDiv | addSub | addDiv | ifElse | abs | at2 | cat2 | cos | max | min | mod | pin
  | sat2 | sin | sqrt | tan | val
  deriving DecidableEq, Repr

/-- The 17 wire tokens, exactly and case sensitively. -/
def encode : Op → String
  | .mulDiv => "*/"
  | .addSub => "+-"
  | .addDiv => "+/"
  | .ifElse => "?:"
  | .abs => "abs"
  | .at2 => "at2"
  | .cat2 => "cat2"
  | .cos => "cos"
  | .max => "max"
  | .min => "min"
  | .mod => "mod"
  | .pin => "pin"
  | .sat2 => "sat2"
  | .sin => "sin"
  | .sqrt => "sqrt"
  | .tan => "tan"
  | .val => "val"

/-- Token parse: no trimming, no case folding, anything else is unknown. -/
def decode (s : String) : Option Op :=
  if s = "*/" then some .mulDiv
  else if s = "+-" then some .addSub
  else if s = "+/" then some .addDiv
  else if s = "?:" then some .ifElse
  else if s = "abs" then some .abs
  else if s = "at2" then some .at2
  else if s = "cat2" then some .cat2
  else if s = "cos" then some .cos
  else if s = "max" then some .max
  else if s = "min" then some .min
  else if s = "mod" then some .mod
  else if s = "pin" then some .pin
  else if s = "sat2" then some .sat2
  else if s = "sin" then some .sin
  else if s = "sqrt" then some .sqrt
  else if s = "tan" then some .tan
  else if s = "val" then some .val
  else none

def allOps : List Op :=
  [.mulDiv, .addSub, .addDiv, .ifElse, .abs, .at2, .cat2, .cos, .max, .min, .mod, .pin,
   .sat2, .sin, .sqrt, .tan, .val]

theorem allOps_length : allOps.length = 17 := rfl

theorem mem_allOps (op : Op) : op ∈ allOps := by
  cases op <;> simp [allOps]

/-- Token decode after encode, for all 17 operations. -/
theorem decode_encode (op : Op) : decode (encode op) = some op := by
  cases op <;> first | decide | rfl | simp [decode, encode]

theorem encode_injective (a b : Op) (h : encode a = encode b) : a = b := by
  have h1 := decode_encode a
  rw [h, decode_encode b] at h1
  exact (Option.some.inj h1).symm

example : decode "*/" = some .mulDiv := by first | decide | rfl | simp [decode]
example : decode "Abs" = none := by first | decide | rfl | simp [decode]
example : decode " abs" = none := by first | decide | rfl | simp [decode]

/-! ## Guide validation (validate_shape, gdLst and ahLst) -/

inductive Arg where
  | lit (n : Int)
  | var (n : Nat)

/-- A decoded guide. `ok` records that the operator token was recognized. -/
structure Guide where
  name : Nat
  ok : Bool
  args : List Arg

def argOk (s : List Nat) : Arg → Bool
  | .lit _ => true
  | .var n => decide (n ∈ s)

/-- Operator first, then EVERY variable argument against the current name set. -/
def guideOk (s : List Nat) (g : Guide) : Bool := g.ok && g.args.all (argOk s)

theorem guideOk_iff (s : List Nat) (g : Guide) :
    guideOk s g = true ↔ (g.ok = true ∧ ∀ n, Arg.var n ∈ g.args → n ∈ s) := by
  unfold guideOk
  rw [Bool.and_eq_true, List.all_eq_true]
  constructor
  · rintro ⟨h1, h2⟩
    refine ⟨h1, fun n hn => ?_⟩
    have h3 := h2 _ hn
    simpa [argOk] using h3
  · rintro ⟨h1, h2⟩
    refine ⟨h1, fun a ha => ?_⟩
    cases a with
    | lit m => rfl
    | var n => simpa [argOk] using h2 n ha

/-- Validation: each accepted guide extends the name set by its own name. `none` is the first
failure (operator or reference). -/
def validate : List Nat → List Guide → Option (List Nat)
  | s, [] => some s
  | s, g :: gs => if guideOk s g = true then validate (s ++ [g.name]) gs else none

/-- Declarative validity: operator recognized and every variable operand belongs to the initial
set or a strictly earlier guide name. -/
def Valid : List Nat → List Guide → Prop
  | _, [] => True
  | s, g :: gs => (g.ok = true ∧ ∀ n, Arg.var n ∈ g.args → n ∈ s) ∧ Valid (s ++ [g.name]) gs

/-- Validation succeeds exactly when the guides are valid; arbitrary lengths and repeated
names are covered by the induction. -/
theorem validate_isSome_iff :
    ∀ (gs : List Guide) (s : List Nat), (validate s gs).isSome = true ↔ Valid s gs
  | [], s => by simp [validate, Valid]
  | g :: gs, s => by
      have ih := validate_isSome_iff gs (s ++ [g.name])
      by_cases h : guideOk s g = true
      · have e : validate s (g :: gs) = validate (s ++ [g.name]) gs := by simp [validate, h]
        rw [e, ih]
        simp only [Valid]
        constructor
        · intro hv
          exact ⟨(guideOk_iff s g).mp h, hv⟩
        · intro hv
          exact hv.2
      · have e : validate s (g :: gs) = none := by simp [validate, h]
        rw [e]
        simp only [Valid]
        constructor
        · intro hv
          simp at hv
        · intro hv
          exact absurd ((guideOk_iff s g).mpr hv.1) h

/-- The resulting set is the initial set followed by every guide name. -/
theorem validate_names :
    ∀ (gs : List Guide) (s t : List Nat), validate s gs = some t → t = s ++ gs.map Guide.name
  | [], s, t, h => by
      simp [validate] at h
      simp [h]
  | g :: gs, s, t, h => by
      by_cases hg : guideOk s g = true
      · have e : validate s (g :: gs) = validate (s ++ [g.name]) gs := by simp [validate, hg]
        rw [e] at h
        have h2 := validate_names gs (s ++ [g.name]) t h
        rw [h2]
        simp
      · have e : validate s (g :: gs) = none := by simp [validate, hg]
        rw [e] at h
        simp at h

/-- Sufficiency for the handle check: membership in the final set is exactly membership in the
initial set or being some guide name. -/
theorem final_mem (gs : List Guide) (s t : List Nat) (h : validate s gs = some t) (n : Nat) :
    n ∈ t ↔ n ∈ s ∨ ∃ g ∈ gs, g.name = n := by
  rw [validate_names gs s t h]
  simp

/-- A variable naming a later (or the same) guide, or an unknown name, is rejected. -/
theorem forward_rejected (s : List Nat) (g : Guide) (gs : List Guide) (n : Nat)
    (hn : Arg.var n ∈ g.args) (hs : n ∉ s) : validate s (g :: gs) = none := by
  have h : ¬ guideOk s g = true := fun h => hs (((guideOk_iff s g).mp h).2 n hn)
  simp [validate, h]

/-- An unrecognized operator is rejected before any operand matters. -/
theorem bad_op_rejected (s : List Nat) (g : Guide) (gs : List Guide) (hg : g.ok = false) :
    validate s (g :: gs) = none := by
  have h : ¬ guideOk s g = true := by
    intro h
    have h1 := ((guideOk_iff s g).mp h).1
    simp [hg] at h1
  simp [validate, h]

/-! ## Distinct keys, entries and the staged load -/

structure Entry (α : Type) where
  key : Nat
  val : α

variable {α : Type}

def Distinct : List Nat → Prop
  | [] => True
  | k :: ks => k ∉ ks ∧ Distinct ks

theorem distinct_append_single (ks : List Nat) (k : Nat) (h : Distinct ks) (hk : k ∉ ks) :
    Distinct (ks ++ [k]) := by
  induction ks with
  | nil => simp [Distinct]
  | cons a as ih =>
      have h' : a ∉ as ∧ Distinct as := h
      obtain ⟨h1, h2⟩ := h'
      have hk' : k ∉ as := fun hm => hk (by simp [hm])
      have hne : a ≠ k := by
        intro he
        apply hk
        simp [he]
      have h3 : a ∉ as ++ [k] := by
        intro hm
        rcases List.mem_append.mp hm with hm | hm
        · exact h1 hm
        · exact hne (List.mem_singleton.mp hm)
      exact ⟨h3, ih h2 hk'⟩

def hasKey (k : Nat) : List (Entry α) → Bool
  | [] => false
  | e :: es => (e.key == k) || hasKey k es

theorem hasKey_iff (k : Nat) :
    ∀ es : List (Entry α), hasKey k es = true ↔ k ∈ es.map Entry.key
  | [] => by simp [hasKey]
  | e :: es => by
      have ih := hasKey_iff k es
      unfold hasKey
      rw [Bool.or_eq_true, beq_iff_eq, ih, List.map_cons, List.mem_cons]
      constructor
      · rintro (h | h)
        · exact Or.inl h.symm
        · exact Or.inr h
      · rintro (h | h)
        · exact Or.inl h.symm
        · exact Or.inr h

/-- A decoded row. `bad` is any row failing typing or validation. -/
inductive Row (α : Type) where
  | lib (h : Nat)
  | shape (e : Entry α)
  | bad

inductive Err where
  | invalid
  | duplicate

structure Stage (α : Type) where
  headers : List Nat
  shapes : List (Entry α)

def Stage.empty : Stage α := ⟨[], []⟩

/-- One row: headers append unconditionally, a shape is rejected when its ID is already staged
in THIS load, a bad row stops the fold. -/
def step (st : Stage α) : Row α → Except Err (Stage α)
  | .lib h => .ok { st with headers := st.headers ++ [h] }
  | .shape e =>
      if hasKey e.key st.shapes = true then .error .duplicate
      else .ok { st with shapes := st.shapes ++ [e] }
  | .bad => .error .invalid

def stageAll : Stage α → List (Row α) → Except Err (Stage α)
  | st, [] => .ok st
  | st, r :: rs =>
      match step st r with
      | .error e => .error e
      | .ok st' => stageAll st' rs

theorem stageAll_ok (st st1 : Stage α) (r : Row α) (rs : List (Row α))
    (h : step st r = .ok st1) : stageAll st (r :: rs) = stageAll st1 rs := by
  simp [stageAll, h]

theorem stageAll_err (st : Stage α) (r : Row α) (rs : List (Row α)) (e : Err)
    (h : step st r = .error e) : stageAll st (r :: rs) = .error e := by
  simp [stageAll, h]

def shapeCount : List (Row α) → Nat
  | [] => 0
  | .lib _ :: rs => shapeCount rs
  | .shape _ :: rs => shapeCount rs + 1
  | .bad :: rs => shapeCount rs

def libs : List (Row α) → List Nat
  | [] => []
  | .lib h :: rs => h :: libs rs
  | .shape _ :: rs => libs rs
  | .bad :: rs => libs rs

/-- Prefix induction: accepted shape keys stay distinct. -/
theorem stage_distinct :
    ∀ (rows : List (Row α)) (st st' : Stage α),
      Distinct (st.shapes.map Entry.key) → stageAll st rows = .ok st' →
        Distinct (st'.shapes.map Entry.key)
  | [], st, st', hd, h => by
      simp [stageAll] at h
      rw [← h]
      exact hd
  | r :: rs, st, st', hd, h => by
      cases r with
      | lib hh =>
          have e1 : step st (Row.lib hh) = .ok { st with headers := st.headers ++ [hh] } := rfl
          rw [stageAll_ok st _ _ _ e1] at h
          exact stage_distinct rs { st with headers := st.headers ++ [hh] } st' hd h
      | bad =>
          have e1 : step st Row.bad = .error .invalid := rfl
          rw [stageAll_err st _ _ _ e1] at h
          simp at h
      | shape e =>
          by_cases hk : hasKey e.key st.shapes = true
          · have e1 : step st (Row.shape e) = .error .duplicate := by simp [step, hk]
            rw [stageAll_err st _ _ _ e1] at h
            simp at h
          · have e1 : step st (Row.shape e) = .ok { st with shapes := st.shapes ++ [e] } := by
              simp [step, hk]
            rw [stageAll_ok st _ _ _ e1] at h
            refine stage_distinct rs _ st' ?_ h
            show Distinct ((st.shapes ++ [e]).map Entry.key)
            rw [List.map_append]
            exact distinct_append_single _ _ hd (fun hm => hk ((hasKey_iff _ _).mpr hm))

/-- The count equals the number of accepted shapes. -/
theorem stage_count :
    ∀ (rows : List (Row α)) (st st' : Stage α),
      stageAll st rows = .ok st' → st'.shapes.length = st.shapes.length + shapeCount rows
  | [], st, st', h => by
      simp [stageAll] at h
      rw [← h]
      simp [shapeCount]
  | r :: rs, st, st', h => by
      cases r with
      | lib hh =>
          have e1 : step st (Row.lib hh) = .ok { st with headers := st.headers ++ [hh] } := rfl
          rw [stageAll_ok st _ _ _ e1] at h
          have ih : st'.shapes.length = st.shapes.length + shapeCount rs :=
            stage_count rs { st with headers := st.headers ++ [hh] } st' h
          have hc : shapeCount (Row.lib hh :: rs) = shapeCount rs := by simp [shapeCount]
          rw [hc]
          exact ih
      | bad =>
          have e1 : step st Row.bad = .error .invalid := rfl
          rw [stageAll_err st _ _ _ e1] at h
          simp at h
      | shape e =>
          by_cases hk : hasKey e.key st.shapes = true
          · have e1 : step st (Row.shape e) = .error .duplicate := by simp [step, hk]
            rw [stageAll_err st _ _ _ e1] at h
            simp at h
          · have e1 : step st (Row.shape e) = .ok { st with shapes := st.shapes ++ [e] } := by
              simp [step, hk]
            rw [stageAll_ok st _ _ _ e1] at h
            have ih : st'.shapes.length = (st.shapes ++ [e]).length + shapeCount rs :=
              stage_count rs _ st' h
            have h1 : (st.shapes ++ [e]).length = st.shapes.length + 1 := by simp
            have hc : shapeCount (Row.shape e :: rs) = shapeCount rs + 1 := by simp [shapeCount]
            rw [hc]
            omega

/-- Headers keep encounter order, duplicates and all. -/
theorem stage_headers :
    ∀ (rows : List (Row α)) (st st' : Stage α),
      stageAll st rows = .ok st' → st'.headers = st.headers ++ libs rows
  | [], st, st', h => by
      simp [stageAll] at h
      rw [← h]
      simp [libs]
  | r :: rs, st, st', h => by
      cases r with
      | lib hh =>
          have e1 : step st (Row.lib hh) = .ok { st with headers := st.headers ++ [hh] } := rfl
          rw [stageAll_ok st _ _ _ e1] at h
          have ih : st'.headers = (st.headers ++ [hh]) ++ libs rs := stage_headers rs _ st' h
          have hl : libs (Row.lib hh :: rs) = hh :: libs rs := by simp [libs]
          rw [hl, ih]
          simp
      | bad =>
          have e1 : step st Row.bad = .error .invalid := rfl
          rw [stageAll_err st _ _ _ e1] at h
          simp at h
      | shape e =>
          by_cases hk : hasKey e.key st.shapes = true
          · have e1 : step st (Row.shape e) = .error .duplicate := by simp [step, hk]
            rw [stageAll_err st _ _ _ e1] at h
            simp at h
          · have e1 : step st (Row.shape e) = .ok { st with shapes := st.shapes ++ [e] } := by
              simp [step, hk]
            rw [stageAll_ok st _ _ _ e1] at h
            have ih : st'.headers = st.headers ++ libs rs := stage_headers rs { st with shapes := st.shapes ++ [e] } st' h
            have hl : libs (Row.shape e :: rs) = libs rs := by simp [libs]
            rw [hl]
            exact ih

/-! ## Merge of sorted unique entries -/

/-- Strictly ascending keys (so unique). -/
def Sorted : List (Entry α) → Prop
  | [] => True
  | e :: es => (∀ f ∈ es, e.key < f.key) ∧ Sorted es

theorem sorted_cons (e : Entry α) (es : List (Entry α)) :
    Sorted (e :: es) ↔ (∀ f ∈ es, e.key < f.key) ∧ Sorted es := Iff.rfl

/-- The incoming entry replaces the base entry on equal keys. -/
def merge : List (Entry α) → List (Entry α) → List (Entry α)
  | [], ys => ys
  | x :: xs, [] => x :: xs
  | x :: xs, y :: ys =>
      if x.key < y.key then x :: merge xs (y :: ys)
      else if y.key < x.key then y :: merge (x :: xs) ys
      else y :: merge xs ys

theorem merge_nil_left (ys : List (Entry α)) : merge [] ys = ys := by simp [merge]

theorem merge_nil_right (xs : List (Entry α)) : merge xs [] = xs := by
  cases xs <;> simp [merge]

theorem merge_lt {x y : Entry α} {xs ys : List (Entry α)} (h : x.key < y.key) :
    merge (x :: xs) (y :: ys) = x :: merge xs (y :: ys) := by
  simp [merge, h]

theorem merge_gt {x y : Entry α} {xs ys : List (Entry α)} (h : y.key < x.key) :
    merge (x :: xs) (y :: ys) = y :: merge (x :: xs) ys := by
  have h1 : ¬ x.key < y.key := by omega
  simp [merge, h, h1]

theorem merge_eq {x y : Entry α} {xs ys : List (Entry α)} (h : x.key = y.key) :
    merge (x :: xs) (y :: ys) = y :: merge xs ys := by
  have h1 : ¬ x.key < y.key := by omega
  have h2 : ¬ y.key < x.key := by omega
  simp [merge, h1, h2]

theorem mem_merge :
    ∀ (xs ys : List (Entry α)) (f : Entry α), f ∈ merge xs ys → f ∈ xs ∨ f ∈ ys
  | [], ys, f, h => by
      rw [merge_nil_left] at h
      exact Or.inr h
  | x :: xs, [], f, h => by
      rw [merge_nil_right] at h
      exact Or.inl h
  | x :: xs, y :: ys, f, h => by
      by_cases h1 : x.key < y.key
      · rw [merge_lt h1, List.mem_cons] at h
        rcases h with h | h
        · left
          simp [h]
        · rcases mem_merge xs (y :: ys) f h with h' | h'
          · left
            simp [h']
          · right
            exact h'
      · by_cases h2 : y.key < x.key
        · rw [merge_gt h2, List.mem_cons] at h
          rcases h with h | h
          · right
            simp [h]
          · rcases mem_merge (x :: xs) ys f h with h' | h'
            · left
              exact h'
            · right
              simp [h']
        · have h3 : x.key = y.key := by omega
          rw [merge_eq h3, List.mem_cons] at h
          rcases h with h | h
          · right
            simp [h]
          · rcases mem_merge xs ys f h with h' | h'
            · left
              simp [h']
            · right
              simp [h']

/-- The merge of sorted unique inputs is strictly ascending. -/
theorem merge_sorted :
    ∀ (xs ys : List (Entry α)), Sorted xs → Sorted ys → Sorted (merge xs ys)
  | [], ys, _, hy => by
      rw [merge_nil_left]
      exact hy
  | x :: xs, [], hx, _ => by
      rw [merge_nil_right]
      exact hx
  | x :: xs, y :: ys, hx, hy => by
      obtain ⟨hx1, hx2⟩ := (sorted_cons x xs).mp hx
      obtain ⟨hy1, hy2⟩ := (sorted_cons y ys).mp hy
      by_cases h1 : x.key < y.key
      · rw [merge_lt h1]
        refine (sorted_cons _ _).mpr ⟨?_, merge_sorted xs (y :: ys) hx2 hy⟩
        intro f hf
        rcases mem_merge xs (y :: ys) f hf with hm | hm
        · exact hx1 f hm
        · rcases List.mem_cons.mp hm with hm | hm
          · rw [hm]
            exact h1
          · have h4 := hy1 f hm
            omega
      · by_cases h2 : y.key < x.key
        · rw [merge_gt h2]
          refine (sorted_cons _ _).mpr ⟨?_, merge_sorted (x :: xs) ys hx hy2⟩
          intro f hf
          rcases mem_merge (x :: xs) ys f hf with hm | hm
          · rcases List.mem_cons.mp hm with hm | hm
            · rw [hm]
              exact h2
            · have h4 := hx1 f hm
              omega
          · exact hy1 f hm
        · have h3 : x.key = y.key := by omega
          rw [merge_eq h3]
          refine (sorted_cons _ _).mpr ⟨?_, merge_sorted xs ys hx2 hy2⟩
          intro f hf
          rcases mem_merge xs ys f hf with hm | hm
          · have h4 := hx1 f hm
            omega
          · exact hy1 f hm

/-- First entry with the key. -/
def lookup (k : Nat) : List (Entry α) → Option α
  | [] => none
  | e :: es => if e.key = k then some e.val else lookup k es

/-- The incoming value wins; the base value is used only when the incoming list lacks the key. -/
def pref {β : Type} : Option β → Option β → Option β
  | some a, _ => some a
  | none, b => b

theorem pref_none {β : Type} (o : Option β) : pref o none = o := by
  cases o <;> rfl

theorem lookup_none_of_lt (k : Nat) :
    ∀ (l : List (Entry α)), (∀ f ∈ l, k < f.key) → lookup k l = none
  | [], _ => by simp [lookup]
  | e :: es, h => by
      have h1 : k < e.key := h e (by simp)
      have h2 : e.key ≠ k := by omega
      have ih := lookup_none_of_lt k es (fun f hf => h f (by simp [hf]))
      simp [lookup, h2, ih]

/-- Lookup in the merge selects the incoming entry over the base, including absent keys. -/
theorem lookup_merge (k : Nat) :
    ∀ (xs ys : List (Entry α)), Sorted xs → Sorted ys →
      lookup k (merge xs ys) = pref (lookup k ys) (lookup k xs)
  | [], ys, _, _ => by
      rw [merge_nil_left]
      simp [lookup, pref_none]
  | x :: xs, [], _, _ => by
      rw [merge_nil_right]
      simp [lookup, pref]
  | x :: xs, y :: ys, hx, hy => by
      obtain ⟨hx1, hx2⟩ := (sorted_cons x xs).mp hx
      obtain ⟨hy1, hy2⟩ := (sorted_cons y ys).mp hy
      by_cases h1 : x.key < y.key
      · rw [merge_lt h1]
        by_cases hk : x.key = k
        · have hl : lookup k (x :: merge xs (y :: ys)) = some x.val := by simp [lookup, hk]
          have hr : lookup k (y :: ys) = none := by
            apply lookup_none_of_lt k (y :: ys)
            intro f hf
            rcases List.mem_cons.mp hf with hf | hf
            · rw [hf]
              omega
            · have h4 := hy1 f hf
              omega
          rw [hl, hr]
          simp [pref, lookup, hk]
        · have hl : lookup k (x :: merge xs (y :: ys)) = lookup k (merge xs (y :: ys)) := by
            simp [lookup, hk]
          have hr : lookup k (x :: xs) = lookup k xs := by simp [lookup, hk]
          rw [hl, lookup_merge k xs (y :: ys) hx2 hy, hr]
      · by_cases h2 : y.key < x.key
        · rw [merge_gt h2]
          by_cases hk : y.key = k
          · have hl : lookup k (y :: merge (x :: xs) ys) = some y.val := by simp [lookup, hk]
            have hr : lookup k (y :: ys) = some y.val := by simp [lookup, hk]
            rw [hl, hr]
            simp [pref]
          · have hl : lookup k (y :: merge (x :: xs) ys) = lookup k (merge (x :: xs) ys) := by
              simp [lookup, hk]
            have hr : lookup k (y :: ys) = lookup k ys := by simp [lookup, hk]
            rw [hl, hr, lookup_merge k (x :: xs) ys hx hy2]
        · have h3 : x.key = y.key := by omega
          rw [merge_eq h3]
          by_cases hk : y.key = k
          · have hl : lookup k (y :: merge xs ys) = some y.val := by simp [lookup, hk]
            have hr : lookup k (y :: ys) = some y.val := by simp [lookup, hk]
            rw [hl, hr]
            simp [pref]
          · have hl : lookup k (y :: merge xs ys) = lookup k (merge xs ys) := by
              simp [lookup, hk]
            have hr : lookup k (y :: ys) = lookup k ys := by simp [lookup, hk]
            have hx0 : x.key ≠ k := by omega
            have hr2 : lookup k (x :: xs) = lookup k xs := by simp [lookup, hx0]
            rw [hl, hr, hr2, lookup_merge k xs ys hx2 hy2]

/-- The merge holds exactly the keys of both inputs (the union; total length follows from
`merge_sorted`, which makes keys unique). -/
theorem mem_keys_merge (k : Nat) :
    ∀ (xs ys : List (Entry α)),
      k ∈ (merge xs ys).map Entry.key ↔ k ∈ xs.map Entry.key ∨ k ∈ ys.map Entry.key
  | [], ys => by
      rw [merge_nil_left]
      simp
  | x :: xs, [] => by
      rw [merge_nil_right]
      simp
  | x :: xs, y :: ys => by
      by_cases h1 : x.key < y.key
      · rw [merge_lt h1, List.map_cons, List.mem_cons, mem_keys_merge k xs (y :: ys)]
        simp only [List.map_cons, List.mem_cons] <;> grind
      · by_cases h2 : y.key < x.key
        · rw [merge_gt h2, List.map_cons, List.mem_cons, mem_keys_merge k (x :: xs) ys]
          simp only [List.map_cons, List.mem_cons] <;> grind
        · have h3 : x.key = y.key := by omega
          rw [merge_eq h3, List.map_cons, List.mem_cons, mem_keys_merge k xs ys]
          simp only [List.map_cons, List.mem_cons]
          rw [h3]
          grind

/-! ## Atomic load -/

structure Cat (α : Type) where
  headers : List Nat
  shapes : List (Entry α)

/-- One commit after the whole fold. `srt` orders the staged incoming shapes. -/
def load (srt : List (Entry α) → List (Entry α)) (base : Cat α) (rows : List (Row α)) :
    Except Err (Cat α) :=
  match stageAll Stage.empty rows with
  | .error e => .error e
  | .ok st => .ok { headers := base.headers ++ st.headers, shapes := merge base.shapes (srt st.shapes) }

/-- What the caller keeps: the new catalog on success, the unchanged base on any failure. -/
def loadKeep (srt : List (Entry α) → List (Entry α)) (base : Cat α) (rows : List (Row α)) :
    Cat α :=
  match load srt base rows with
  | .ok c => c
  | .error _ => base

theorem load_error_keeps (srt : List (Entry α) → List (Entry α)) (base : Cat α)
    (rows : List (Row α)) (e : Err) (h : load srt base rows = .error e) :
    loadKeep srt base rows = base := by
  simp [loadKeep, h]

theorem load_headers (srt : List (Entry α) → List (Entry α)) (base c : Cat α)
    (rows : List (Row α)) (h : load srt base rows = .ok c) :
    c.headers = base.headers ++ libs rows := by
  unfold load at h
  cases hs : stageAll Stage.empty rows with
  | error e => simp [hs] at h
  | ok st =>
      simp [hs] at h
      have h2 := stage_headers rows Stage.empty st hs
      rw [← h]
      simp [Stage.empty] at h2
      simp [h2]

theorem load_sorted (srt : List (Entry α) → List (Entry α))
    (hsrt : ∀ l : List (Entry α), Distinct (l.map Entry.key) → Sorted (srt l))
    (base c : Cat α) (rows : List (Row α)) (hb : Sorted base.shapes)
    (h : load srt base rows = .ok c) : Sorted c.shapes := by
  unfold load at h
  cases hs : stageAll Stage.empty rows with
  | error e => simp [hs] at h
  | ok st =>
      simp [hs] at h
      have hd : Distinct (st.shapes.map Entry.key) :=
        stage_distinct rows Stage.empty st (by simp [Stage.empty, Distinct]) hs
      rw [← h]
      exact merge_sorted _ _ hb (hsrt _ hd)

/-! ## Ordered filtered listing -/

theorem sorted_filter (p : Entry α → Bool) :
    ∀ l : List (Entry α), Sorted l → Sorted (l.filter p)
  | [], _ => by simp [Sorted]
  | e :: es, h => by
      obtain ⟨h1, h2⟩ := (sorted_cons e es).mp h
      have ih := sorted_filter p es h2
      by_cases hp : p e = true
      · have e1 : (e :: es).filter p = e :: es.filter p := by simp [List.filter, hp]
        rw [e1]
        refine (sorted_cons _ _).mpr ⟨?_, ih⟩
        intro f hf
        exact h1 f (List.mem_filter.mp hf).1
      · have e1 : (e :: es).filter p = es.filter p := by simp [List.filter, hp]
        rw [e1]
        exact ih

/-- Filters combine with AND. -/
theorem filter_and (p q : Entry α → Bool) (l : List (Entry α)) :
    l.filter (fun e => p e && q e) = (l.filter p).filter q := by
  simp [List.filter_filter, Bool.and_comm]

/-- Namespace: the bytes before the first slash (47); none without a slash. -/
def nsOf : List Nat → Option (List Nat)
  | [] => none
  | b :: bs =>
      if b = 47 then some []
      else
        match nsOf bs with
        | none => none
        | some p => some (b :: p)

theorem nsOf_sound :
    ∀ (id ns : List Nat), nsOf id = some ns → ∃ rest, id = ns ++ 47 :: rest ∧ 47 ∉ ns
  | [], ns, h => by simp [nsOf] at h
  | b :: bs, ns, h => by
      by_cases hb : b = 47
      · simp [nsOf, hb] at h
        subst h
        exact ⟨bs, by simp [hb], by simp⟩
      · cases hq : nsOf bs with
        | none => simp [nsOf, hb, hq] at h
        | some p =>
            simp [nsOf, hb, hq] at h
            subst h
            obtain ⟨rest, hr, hp⟩ := nsOf_sound bs p hq
            refine ⟨rest, by simp [hr], ?_⟩
            intro hm
            rcases List.mem_cons.mp hm with h' | h'
            · exact hb h'.symm
            · exact hp h'

theorem nsOf_complete :
    ∀ (ns rest : List Nat), 47 ∉ ns → nsOf (ns ++ 47 :: rest) = some ns
  | [], rest, _ => by simp [nsOf]
  | b :: bs, rest, h => by
      have hb : b ≠ 47 := fun e => h (by simp [e])
      have hbs : 47 ∉ bs := fun m => h (by simp [m])
      have ih := nsOf_complete bs rest hbs
      simp [nsOf, hb, ih]

/-- A supplied namespace needs a slash and an exact match before the first slash. -/
theorem nsOf_iff (id ns : List Nat) :
    nsOf id = some ns ↔ (∃ rest, id = ns ++ 47 :: rest) ∧ 47 ∉ ns := by
  constructor
  · intro h
    obtain ⟨rest, hr, hn⟩ := nsOf_sound id ns h
    exact ⟨⟨rest, hr⟩, hn⟩
  · rintro ⟨⟨rest, hr⟩, hn⟩
    rw [hr]
    exact nsOf_complete ns rest hn

example : nsOf [102, 47, 97] = some [102] := by decide
example : nsOf [102, 97] = none := by decide
example : nsOf [47, 97] = some [] := by decide
example : nsOf [102, 47, 97, 47, 98] = some [102] := by decide

end Emaki.DiagramCatalog
