/-
  Offsets.lean: line-local UTF-16 unit offsets to document UTF-8 byte offsets.

  Scope. A mathematical statement over `List Char` with unbounded `Nat` offsets. A
  document is `P ++ L ++ S`, where `L` is the projected line (or admissible segment)
  that the text client shows. The theorems cover the arithmetic that
  `sync/offsets.odin` (`byte_of_unit`, `doc_range_of_native`) implements. They do NOT
  cover native string decoding, `text.Index_Table` construction, allocator behaviour
  or finite `int`/`uint` arithmetic; those are covered by the Odin tests and by the
  bounded Quint replay.

  A unit offset is accepted exactly when it falls on a scalar boundary of `L`, so an
  offset between the two halves of a supplementary-plane pair, and any offset past the
  end of `L`, are rejected. The LF that ends the row belongs to `S`, not to `L`.

  No `sorry`, no `admit`, no new axiom.
-/

namespace Emaki.Mac

/-- UTF-8 width of a scalar. -/
def u8w (c : Char) : Nat :=
  if c.val < 0x80 then 1 else if c.val < 0x800 then 2 else if c.val < 0x10000 then 3 else 4

/-- UTF-16 width of a scalar. -/
def u16w (c : Char) : Nat := if c.val < 0x10000 then 1 else 2

theorem u8w_pos (c : Char) : 0 < u8w c := by
  unfold u8w
  repeat (first | split | omega)

theorem u16w_pos (c : Char) : 0 < u16w c := by
  unfold u16w
  repeat (first | split | omega)

/-- Sum of a width function over a scalar list. -/
def S (f : Char → Nat) : List Char → Nat
  | []      => 0
  | c :: cs => f c + S f cs

/-- UTF-8 byte count `B`. -/
def B : List Char → Nat := S u8w

/-- UTF-16 unit count `U`. -/
def U : List Char → Nat := S u16w

theorem S_append (f : Char → Nat) (xs ys : List Char) :
    S f (xs ++ ys) = S f xs + S f ys := by
  induction xs with
  | nil => simp [S]
  | cons c cs ih => simp [S, ih, Nat.add_assoc]

theorem B_append (xs ys : List Char) : B (xs ++ ys) = B xs + B ys := S_append _ _ _
theorem U_append (xs ys : List Char) : U (xs ++ ys) = U xs + U ys := S_append _ _ _

/-- Positive widths: a zero sum only for the empty list. -/
theorem S_eq_zero {f : Char → Nat} (hf : ∀ c, 0 < f c) {xs : List Char}
    (h : S f xs = 0) : xs = [] := by
  cases xs with
  | nil => rfl
  | cons c cs =>
    have h1 := hf c
    have h2 : S f (c :: cs) = f c + S f cs := rfl
    exfalso
    omega

/-- Two decompositions of one list: one prefix extends the other. -/
theorem prefix_cmp : ∀ (X X' Y Y' : List Char), X ++ Y = X' ++ Y' →
    (∃ M, X' = X ++ M ∧ Y = M ++ Y') ∨ (∃ M, X = X' ++ M ∧ Y' = M ++ Y) := by
  intro X
  induction X with
  | nil =>
    intro X' Y Y' h
    left
    exact ⟨X', by simp, by simpa using h⟩
  | cons c cs ih =>
    intro X' Y Y' h
    cases X' with
    | nil =>
      right
      exact ⟨c :: cs, by simp, by simpa using h.symm⟩
    | cons c' cs' =>
      have h' := h
      simp only [List.cons_append, List.cons.injEq] at h'
      obtain ⟨hc, hr⟩ := h'
      rw [← hc]
      rcases ih cs' Y Y' hr with ⟨M, h1, h2⟩ | ⟨M, h1, h2⟩
      · left
        exact ⟨M, by simp [h1], h2⟩
      · right
        exact ⟨M, by simp [h1], h2⟩

/-- Positive widths make the prefix unique. -/
theorem prefix_unique {f : Char → Nat} (hf : ∀ c, 0 < f c) (X X' Y Y' : List Char)
    (h : X ++ Y = X' ++ Y') (hs : S f X = S f X') : X = X' := by
  rcases prefix_cmp X X' Y Y' h with ⟨M, h1, _⟩ | ⟨M, h1, _⟩
  · have hS := S_append f X M
    rw [← h1] at hS
    have hM : S f M = 0 := by omega
    have hMe : M = [] := S_eq_zero hf hM
    subst hMe
    simpa using h1.symm
  · have hS := S_append f X' M
    rw [← h1] at hS
    have hM : S f M = 0 := by omega
    have hMe : M = [] := S_eq_zero hf hM
    subst hMe
    simpa using h1

/-- Partial decoder: consume whole scalars of the list, measured by `f`, until the
requested amount reaches zero. Overshoot and exhausted input with amount left both
fail. Success returns the `g`-measure of what was consumed. -/
def walk (f g : Char → Nat) : List Char → Nat → Option Nat
  | _,       0     => some 0
  | [],      _ + 1 => none
  | c :: cs, n + 1 =>
    if f c ≤ n + 1 then (walk f g cs (n + 1 - f c)).map (fun d => g c + d) else none

theorem walk_zero (f g : Char → Nat) (L : List Char) : walk f g L 0 = some 0 := by
  cases L <;> simp [walk]

theorem walk_nil_succ (f g : Char → Nat) (k : Nat) : walk f g [] (k + 1) = none := by
  simp [walk]

theorem walk_cons_succ (f g : Char → Nat) (c : Char) (cs : List Char) (k : Nat) :
    walk f g (c :: cs) (k + 1) =
      if f c ≤ k + 1 then (walk f g cs (k + 1 - f c)).map (fun d => g c + d) else none := by
  first
    | rfl
    | simp [walk]

/-- Unit count to byte offset inside the line. -/
def tr : List Char → Nat → Option Nat := walk u16w u8w

/-- Byte offset to unit count inside the line (the inverse direction). -/
def un : List Char → Nat → Option Nat := walk u8w u16w

/-- Translation into the document: add the byte size of the prefix `P`. -/
def docTr (P L : List Char) (n : Nat) : Option Nat := (tr L n).map (fun d => B P + d)

/-- The decoder succeeds exactly on whole-scalar prefixes. -/
theorem walk_iff {f g : Char → Nat} (hf : ∀ c, 0 < f c) :
    ∀ (L : List Char) (n d : Nat),
      walk f g L n = some d ↔ ∃ X Y, L = X ++ Y ∧ n = S f X ∧ d = S g X := by
  intro L
  induction L with
  | nil =>
    intro n d
    cases n with
    | zero =>
      rw [walk_zero]
      constructor
      · intro h
        have hd : (0 : Nat) = d := Option.some.inj h
        exact ⟨[], [], rfl, (by simp [S]), (by simp [S]; omega)⟩
      · rintro ⟨X, Y, hL, hn, hd⟩
        have hX : X = [] := (by simpa using hL.symm : X = [] ∧ Y = []).1
        subst hX
        have hd0 : d = 0 := by simpa [S] using hd
        rw [hd0]
    | succ k =>
      rw [walk_nil_succ]
      constructor
      · intro h
        cases h
      · rintro ⟨X, Y, hL, hn, hd⟩
        have hX : X = [] := (by simpa using hL.symm : X = [] ∧ Y = []).1
        subst hX
        simp [S] at hn
  | cons c cs ih =>
    intro n d
    cases n with
    | zero =>
      rw [walk_zero]
      constructor
      · intro h
        have hd : (0 : Nat) = d := Option.some.inj h
        exact ⟨[], c :: cs, rfl, (by simp [S]), (by simp [S]; omega)⟩
      · rintro ⟨X, Y, hL, hn, hd⟩
        have hX : X = [] := S_eq_zero hf hn.symm
        subst hX
        have hd0 : d = 0 := by simpa [S] using hd
        rw [hd0]
    | succ k =>
      rw [walk_cons_succ]
      by_cases hw : f c ≤ k + 1
      · rw [ite_eq_left hw]
        constructor
        · intro h
          cases h0 : walk f g cs (k + 1 - f c) with
          | none =>
            rw [h0] at h
            simp at h
          | some d0 =>
            rw [h0] at h
            have hd0 : g c + d0 = d := by simpa using h
            obtain ⟨X, Y, hL, hn, hd1⟩ := (ih _ _).mp h0
            refine ⟨c :: X, Y, (by simp [hL]), ?_, ?_⟩
            · show k + 1 = f c + S f X
              omega
            · show d = g c + S g X
              omega
        · rintro ⟨X, Y, hL, hn, hd⟩
          cases X with
          | nil => simp [S] at hn
          | cons c' X' =>
            have hL' : c :: cs = c' :: (X' ++ Y) := hL
            have hcc : c = c' := (List.cons.inj hL').1
            have hcs : cs = X' ++ Y := (List.cons.inj hL').2
            have hn' : k + 1 = f c' + S f X' := hn
            have hd' : d = g c' + S g X' := hd
            rw [← hcc] at hn' hd'
            have h0 : walk f g cs (k + 1 - f c) = some (S g X') :=
              (ih _ _).mpr ⟨X', Y, hcs, (by omega), rfl⟩
            rw [h0]
            show some (g c + S g X') = some d
            rw [hd']
      · rw [ite_eq_right hw]
        constructor
        · intro h
          cases h
        · rintro ⟨X, Y, hL, hn, hd⟩
          cases X with
          | nil => simp [S] at hn
          | cons c' X' =>
            have hL' : c :: cs = c' :: (X' ++ Y) := hL
            have hcc : c = c' := (List.cons.inj hL').1
            have hn' : k + 1 = f c' + S f X' := hn
            rw [← hcc] at hn'
            exfalso
            omega

/-- Main theorem: for every `n`, translation returns `some d` iff there are `X`, `Y`
with `L = X ++ Y`, `n = U X` and `d = B X`. -/
theorem tr_iff (L : List Char) (n d : Nat) :
    tr L n = some d ↔ ∃ X Y, L = X ++ Y ∧ n = U X ∧ d = B X :=
  walk_iff (f := u16w) (g := u8w) u16w_pos L n d

/-- The inverse direction decodes the same prefixes. -/
theorem un_iff (L : List Char) (n d : Nat) :
    un L d = some n ↔ ∃ X Y, L = X ++ Y ∧ d = B X ∧ n = U X :=
  walk_iff (f := u8w) (g := u16w) u8w_pos L d n

/-- The document form: `P ++ L ++ S` with the offset shifted by `B P`. -/
theorem docTr_iff (P L : List Char) (n D : Nat) :
    docTr P L n = some D ↔ ∃ X Y, L = X ++ Y ∧ n = U X ∧ D = B (P ++ X) := by
  unfold docTr
  constructor
  · intro h
    cases h0 : tr L n with
    | none =>
      rw [h0] at h
      simp at h
    | some d =>
      rw [h0] at h
      have hD : B P + d = D := by simpa using h
      obtain ⟨X, Y, hL, hn, hd⟩ := (tr_iff L n d).mp h0
      refine ⟨X, Y, hL, hn, ?_⟩
      rw [B_append]
      omega
  · rintro ⟨X, Y, hL, hn, hD⟩
    have h0 : tr L n = some (B X) := (tr_iff L n _).mpr ⟨X, Y, hL, hn, rfl⟩
    rw [h0]
    show some (B P + B X) = some D
    rw [hD, B_append]

/-- A decoded document offset is a scalar boundary of `P ++ L ++ Sx`. -/
theorem docTr_boundary (P L Sx : List Char) (n D : Nat) (h : docTr P L n = some D) :
    ∃ A R, P ++ L ++ Sx = A ++ R ∧ D = B A := by
  obtain ⟨X, Y, hL, _, hD⟩ := (docTr_iff P L n D).mp h
  exact ⟨P ++ X, Y ++ Sx, by simp [hL], hD⟩

/-- Inclusion in `[B P, B P + B L]`. -/
theorem docTr_bounds (P L : List Char) (n D : Nat) (h : docTr P L n = some D) :
    B P ≤ D ∧ D ≤ B P + B L := by
  obtain ⟨X, Y, hL, _, hD⟩ := (docTr_iff P L n D).mp h
  subst hL
  have h1 := B_append P X
  have h2 := B_append X Y
  omega

/-- Local translation never exceeds the line. -/
theorem tr_le (L : List Char) (n d : Nat) (h : tr L n = some d) : d ≤ B L := by
  obtain ⟨X, Y, hL, _, hd⟩ := (tr_iff L n d).mp h
  subst hL
  have h2 := B_append X Y
  omega

/-- The decoded prefix is determined by the unit count. -/
theorem tr_unique_prefix (L X X' Y Y' : List Char) (hL : L = X ++ Y) (hL' : L = X' ++ Y')
    (hu : U X = U X') : X = X' :=
  prefix_unique u16w_pos X X' Y Y' (hL.symm.trans hL') hu

/-- Strict order on the domain. -/
theorem tr_lt (L : List Char) (n m d e : Nat)
    (h1 : tr L n = some d) (h2 : tr L m = some e) (hlt : n < m) : d < e := by
  obtain ⟨X, Y, hL, hn, hd⟩ := (tr_iff L n d).mp h1
  obtain ⟨X', Y', hL', hm, he⟩ := (tr_iff L m e).mp h2
  rcases prefix_cmp X X' Y Y' (hL.symm.trans hL') with ⟨M, hX', _⟩ | ⟨M, hX, _⟩
  · subst hX'
    have hU := U_append X M
    have hB := B_append X M
    have hUM : 0 < U M := by omega
    have hBM : 0 < B M := by
      cases M with
      | nil => simp [U, S] at hUM
      | cons c cs =>
        have hc := u8w_pos c
        show 0 < u8w c + S u8w cs
        omega
    omega
  · subst hX
    have hU := U_append X' M
    omega

/-- Inverse round trip, in both directions. -/
theorem round_trip (L : List Char) (n d : Nat) : un L d = some n ↔ tr L n = some d := by
  constructor
  · intro h
    obtain ⟨X, Y, hL, hd, hn⟩ := (un_iff L n d).mp h
    exact (tr_iff L n d).mpr ⟨X, Y, hL, hn, hd⟩
  · intro h
    obtain ⟨X, Y, hL, hn, hd⟩ := (tr_iff L n d).mp h
    exact (un_iff L n d).mpr ⟨X, Y, hL, hd, hn⟩

/-- Ordered endpoints translate to an ordered byte pair and a middle slice `M`:
`L = X ++ M ++ Y`, the document splits at `B (P ++ X)` and `B (P ++ X ++ M)`, the byte
length of the slice is `B M` and its unit length is `m - n`. -/
theorem range_slice (P L : List Char) (n m D1 D2 : Nat) (hnm : n ≤ m)
    (h1 : docTr P L n = some D1) (h2 : docTr P L m = some D2) :
    ∃ X M Y, L = X ++ M ++ Y ∧ n = U X ∧ m = U (X ++ M) ∧
      D1 = B (P ++ X) ∧ D2 = B (P ++ X ++ M) ∧ D1 ≤ D2 ∧ D2 - D1 = B M ∧ U M = m - n := by
  obtain ⟨X, Y, hL, hn, hD1⟩ := (docTr_iff P L n D1).mp h1
  obtain ⟨X', Y', hL', hm, hD2⟩ := (docTr_iff P L m D2).mp h2
  rcases prefix_cmp X X' Y Y' (hL.symm.trans hL') with ⟨M, hX', _⟩ | ⟨M, hX, _⟩
  · subst hX'
    have hD2' : D2 = B (P ++ X ++ M) := by rw [hD2, List.append_assoc]
    have hB := B_append (P ++ X) M
    have hU := U_append X M
    exact ⟨X, M, Y', hL', hn, hm, hD1, hD2', (by omega), (by omega), (by omega)⟩
  · subst hX
    have hU := U_append X' M
    have hM : S u16w M = 0 := by
      show U M = 0
      omega
    have hMe : M = [] := S_eq_zero u16w_pos hM
    subst hMe
    have hn' : n = U X' := by simpa using hn
    have hD1' : D1 = B (P ++ X') := by simpa using hD1
    have hD2' : D2 = B (P ++ X' ++ []) := by simpa using hD2
    refine ⟨X', [], Y', (by simpa using hL'), hn', (by simpa using hm), hD1', hD2', ?_, ?_, ?_⟩
    · have e : P ++ X' ++ ([] : List Char) = P ++ X' := List.append_nil _
      rw [e] at hD2'
      omega
    · have e : P ++ X' ++ ([] : List Char) = P ++ X' := List.append_nil _
      rw [e] at hD2'
      have hb : B ([] : List Char) = 0 := rfl
      omega
    · have hu : U ([] : List Char) = 0 := rfl
      omega

/-- Past the end of the line: rejected. -/
theorem tr_beyond_end (L : List Char) (n : Nat) (h : U L < n) : tr L n = none := by
  cases hr : tr L n with
  | none => rfl
  | some d =>
    exfalso
    obtain ⟨X, Y, hL, hn, _⟩ := (tr_iff L n d).mp hr
    subst hL
    have hU := U_append X Y
    omega

/-- The end of the line is in the domain, ahead of the LF that belongs to the document. -/
theorem tr_end (L : List Char) : tr L (U L) = some (B L) :=
  (tr_iff L (U L) (B L)).mpr ⟨L, [], (by simp), rfl, rfl⟩

/-- The start of the line is in the domain. -/
theorem tr_start (L : List Char) : tr L 0 = some 0 := walk_zero u16w u8w L

/-- Empty line: only unit 0 is accepted. -/
theorem tr_empty (n : Nat) : tr [] n = (if n = 0 then some 0 else none) := by
  cases n with
  | zero => simpa using tr_start []
  | succ k =>
    have h : tr [] (k + 1) = none := walk_nil_succ u16w u8w k
    simp [h]

/-- Inside a supplementary-plane pair: rejected. -/
theorem tr_inside_pair (X Y : List Char) (c : Char) (hc : u16w c = 2) :
    tr (X ++ c :: Y) (U X + 1) = none := by
  cases hr : tr (X ++ c :: Y) (U X + 1) with
  | none => rfl
  | some d =>
    exfalso
    obtain ⟨X', Y', hL, hn, _⟩ := (tr_iff _ _ d).mp hr
    rcases prefix_cmp X X' (c :: Y) Y' hL with ⟨M, hX, hY⟩ | ⟨M, hX, hY'⟩
    · subst hX
      have hU := U_append X M
      cases M with
      | nil =>
        have e : X ++ ([] : List Char) = X := List.append_nil _
        rw [e] at hn
        omega
      | cons c' M' =>
        have hY2 : c :: Y = c' :: (M' ++ Y') := hY
        have hcc : c = c' := (List.cons.inj hY2).1
        rw [← hcc] at hU hn
        have h2 : U (c :: M') = u16w c + U M' := rfl
        omega
    · subst hX
      have hU := U_append X' M
      omega

/-- Document-level corollaries used by the host: the same rejections apply with a prefix. -/
theorem docTr_beyond_end (P L : List Char) (n : Nat) (h : U L < n) : docTr P L n = none := by
  simp [docTr, tr_beyond_end L n h]

theorem docTr_inside_pair (P X Y : List Char) (c : Char) (hc : u16w c = 2) :
    docTr P (X ++ c :: Y) (U X + 1) = none := by
  simp [docTr, tr_inside_pair X Y c hc]

end Emaki.Mac
