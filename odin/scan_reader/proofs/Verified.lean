/-
  Verified.lean: pure facts behind `odin/scan_reader`.

  Scope. Byte strings are lists of naturals. The definitions mirror, case for case, these
  procedures of `order.odin`: `last_dot`, `is_image_name`, `stem_len` and `rank`. The
  theorems prove, for every list of byte paths:

    * the raw-byte order is irreflexive, transitive and total on distinct paths,
    * a member's page number (the count of strictly smaller paths) is below the list length,
    * strictly smaller members have strictly smaller numbers, so distinct members of any
      list get distinct page numbers,
    * every eligible image name keeps a nonempty stem that is shorter than the name,
    * pairing each path with an optional layer never changes the projection to the paths,
      and a failed attachment for one path leaves every other pair untouched.

  `Oracle.lean` prints rows computed from these definitions. The Odin tests recompute every
  row with the production procedures.

  NOT proved here: filesystem enumeration, directory order guarantees of the kernel, symlink
  and special-file classification, descriptor and allocator behavior, image decoding, JSON
  parsing, OCR attachment results, warning delivery and GPU or window behavior. The Odin
  sort is `slice.sort_by`, which is not modeled here. The Odin tests compare its observed
  result with the page numbers this file defines.

  No `sorry`, no admits, no added axioms, no IO.
-/

namespace Emaki.ScanReader

abbrev Bytes := List Nat

/-! ## The raw-byte order -/

/-- Strict lexicographic order on byte strings: a proper prefix is smaller. -/
def lt : Bytes → Bytes → Bool
  | [], [] => false
  | [], _ :: _ => true
  | _ :: _, [] => false
  | a :: as, b :: bs => if a < b then true else if b < a then false else lt as bs

theorem lt_irrefl : ∀ a : Bytes, lt a a = false
  | [] => rfl
  | x :: xs => by
      have ih := lt_irrefl xs
      simp [lt, ih]

theorem lt_total : ∀ a b : Bytes, a ≠ b → lt a b = true ∨ lt b a = true
  | [], [], h => absurd rfl h
  | [], _ :: _, _ => Or.inl (by simp [lt])
  | _ :: _, [], _ => Or.inr (by simp [lt])
  | x :: xs, y :: ys, h => by
      rcases Nat.lt_trichotomy x y with hxy | hxy | hxy
      · left
        simp [lt, hxy]
      · subst hxy
        have hne : xs ≠ ys := fun e => h (by rw [e])
        rcases lt_total xs ys hne with h1 | h1
        · left
          simp [lt, h1]
        · right
          simp [lt, h1]
      · right
        simp [lt, hxy]

theorem lt_trans : ∀ a b c : Bytes, lt a b = true → lt b c = true → lt a c = true
  | [], [], _, h, _ => by simp [lt] at h
  | [], _ :: _, [], _, h => by simp [lt] at h
  | [], _ :: _, _ :: _, _, _ => by simp [lt]
  | _ :: _, [], _, h, _ => by simp [lt] at h
  | _ :: _, _ :: _, [], _, h => by simp [lt] at h
  | x :: xs, y :: ys, z :: zs, h1, h2 => by
      rcases Nat.lt_trichotomy x y with hxy | hxy | hxy
      · rcases Nat.lt_trichotomy y z with hyz | hyz | hyz
        · have hxz : x < z := Nat.lt_trans hxy hyz
          simp [lt, hxz]
        · subst hyz
          simp [lt, hxy]
        · simp [lt, hyz, Nat.lt_asymm hyz] at h2
      · subst hxy
        have h1' : lt xs ys = true := by simpa [lt] using h1
        rcases Nat.lt_trichotomy x z with hxz | hxz | hxz
        · simp [lt, hxz]
        · subst hxz
          have h2' : lt ys zs = true := by simpa [lt] using h2
          have h3 := lt_trans xs ys zs h1' h2'
          simpa [lt] using h3
        · simp [lt, hxz, Nat.lt_asymm hxz] at h2
      · simp [lt, hxy, Nat.lt_asymm hxy] at h1

/-! ## Page numbers -/

/-- `rank l p`: the number of members of `l` strictly smaller than `p` (`rank` in order.odin). -/
def rank : List Bytes → Bytes → Nat
  | [], _ => 0
  | q :: qs, p => (if lt q p then 1 else 0) + rank qs p

theorem rank_le_length : ∀ (l : List Bytes) (p : Bytes), rank l p ≤ l.length
  | [], _ => by simp [rank]
  | q :: qs, p => by
      have ih := rank_le_length qs p
      simp only [rank, List.length_cons]
      split <;> omega

/-- A member's page number is in bounds. -/
theorem rank_lt_length : ∀ (l : List Bytes) (p : Bytes), p ∈ l → rank l p < l.length
  | [], _, h => by simp at h
  | q :: qs, p, h => by
      rcases List.mem_cons.mp h with hp | hp
      · have hl : lt q p = false := by
          rw [hp]
          exact lt_irrefl q
        have h1 := rank_le_length qs p
        have h2 : rank (q :: qs) p = rank qs p := by simp [rank, hl]
        rw [h2]
        simp only [List.length_cons]
        omega
      · have ih := rank_lt_length qs p hp
        have h3 : rank (q :: qs) p ≤ 1 + rank qs p := by
          simp only [rank]
          split <;> omega
        simp only [List.length_cons]
        omega

theorem rank_mono : ∀ (l : List Bytes) (a b : Bytes), lt a b = true → rank l a ≤ rank l b
  | [], _, _, _ => by simp [rank]
  | q :: qs, a, b, h => by
      have ih := rank_mono qs a b h
      simp only [rank]
      by_cases hq : lt q a = true
      · have hb : lt q b = true := lt_trans q a b hq h
        simp [hq, hb] <;> omega
      · by_cases hb : lt q b = true
        · simp [hq, hb] <;> omega
        · simp [hq, hb] <;> omega

/-- Strictly smaller members get strictly smaller page numbers. -/
theorem rank_strict : ∀ (l : List Bytes) (a b : Bytes), a ∈ l → lt a b = true → rank l a < rank l b
  | [], _, _, h, _ => by simp at h
  | q :: qs, a, b, h, hab => by
      rcases List.mem_cons.mp h with ha | ha
      · have hqa : lt q a = false := by
          rw [ha]
          exact lt_irrefl q
        have hqb : lt q b = true := by
          rw [← ha]
          exact hab
        have hm := rank_mono qs a b hab
        simp [rank, hqa, hqb] <;> omega
      · have ih := rank_strict qs a b ha hab
        simp only [rank]
        by_cases hq : lt q a = true
        · have hb : lt q b = true := lt_trans q a b hq hab
          simp [hq, hb] <;> omega
        · by_cases hb : lt q b = true
          · simp [hq, hb] <;> omega
          · simp [hq, hb] <;> omega

/-- Distinct members of any list never share a page number. -/
theorem rank_injective (l : List Bytes) (a b : Bytes) (ha : a ∈ l) (hb : b ∈ l) (hne : a ≠ b) :
    rank l a ≠ rank l b := by
  rcases lt_total a b hne with h | h
  · have := rank_strict l a b ha h
    omega
  · have := rank_strict l b a hb h
    omega

/-! ## Image names -/

def lower (c : Nat) : Nat := if 65 ≤ c ∧ c ≤ 90 then c + 32 else c

/-- The bytes after the last dot, as read backwards from the end. -/
def tailExt (l : Bytes) : Bytes := (l.reverse.takeWhile (fun c => c != 46)).reverse

/-- `last_dot`: a leading dot and a trailing dot never start an extension. -/
def extOf (l : Bytes) : Option Bytes :=
  if tailExt l ≠ [] ∧ (tailExt l).length + 1 < l.length then some (tailExt l) else none

def isImage (l : Bytes) : Bool :=
  match extOf l with
  | none => false
  | some e =>
      let m := e.map lower
      m == [112, 110, 103] || m == [106, 112, 103] || m == [106, 112, 101, 103] || m == [119, 101, 98, 112]

def stemLen (l : Bytes) : Nat :=
  match extOf l with
  | none => l.length
  | some e => l.length - e.length - 1

theorem extOf_some {l e : Bytes} (h : extOf l = some e) : e ≠ [] ∧ e.length + 1 < l.length := by
  unfold extOf at h
  split at h
  · rename_i hc
    cases h
    exact hc
  · simp at h

/-- An eligible image keeps a nonempty stem that is shorter than its whole name. -/
theorem stem_bounds (l : Bytes) (h : isImage l = true) : 0 < stemLen l ∧ stemLen l < l.length := by
  cases hx : extOf l with
  | none => simp [isImage, hx] at h
  | some e =>
      have hc := extOf_some hx
      obtain ⟨_, h2⟩ := hc
      simp only [stemLen, hx]
      omega

theorem img_png : isImage [97, 46, 112, 110, 103] = true := by decide
theorem img_upper : isImage [97, 46, 80, 78, 71] = true := by decide
theorem img_jpeg_mixed : isImage [65, 46, 98, 46, 74, 112, 69, 103] = true := by decide
theorem img_webp : isImage [97, 46, 87, 69, 66, 80] = true := by decide
theorem img_hidden : isImage [46, 112, 110, 103] = false := by decide
theorem img_trailing : isImage [97, 46, 112, 110, 103, 46] = false := by decide
theorem img_text : isImage [97, 46, 116, 120, 116] = false := by decide
theorem img_bare : isImage [112, 110, 103] = false := by decide
theorem stem_multi : stemLen [97, 46, 98, 46, 80, 110, 103] = 3 := by decide

/-! ## Optional attachment -/

/-- Pair each path with its optional layer. The pairs keep the path order. -/
def attach {α β : Type} (ps : List α) (f : α → Option β) : List (α × Option β) :=
  ps.map (fun p => (p, f p))

theorem attach_paths {α β : Type} (ps : List α) (f : α → Option β) :
    (attach ps f).map Prod.fst = ps := by
  induction ps with
  | nil => simp [attach]
  | cons p ps ih => simpa [attach] using ih

theorem attach_length {α β : Type} (ps : List α) (f : α → Option β) :
    (attach ps f).length = ps.length := by
  simp [attach]

/-- A failed attachment for one path keeps the projection to the paths. -/
theorem failed_attach_paths {β : Type} (ps : List Bytes) (f : Bytes → Option β) (bad : Bytes) :
    (attach ps (fun p => if p = bad then none else f p)).map Prod.fst = ps :=
  attach_paths ps _

/-- A failed attachment for `bad` leaves the pair at every other index untouched. -/
theorem failed_attach_other {β : Type} (ps : List Bytes) (f : Bytes → Option β) (bad : Bytes)
    (i : Nat) (q : Bytes) (hq : ps[i]? = some q) (hne : q ≠ bad) :
    (attach ps (fun p => if p = bad then none else f p))[i]? = some (q, f q) := by
  simp [attach, hq, hne]

end Emaki.ScanReader

#print axioms Emaki.ScanReader.lt_irrefl
#print axioms Emaki.ScanReader.lt_total
#print axioms Emaki.ScanReader.lt_trans
#print axioms Emaki.ScanReader.rank_le_length
#print axioms Emaki.ScanReader.rank_lt_length
#print axioms Emaki.ScanReader.rank_mono
#print axioms Emaki.ScanReader.rank_strict
#print axioms Emaki.ScanReader.rank_injective
#print axioms Emaki.ScanReader.extOf_some
#print axioms Emaki.ScanReader.stem_bounds
#print axioms Emaki.ScanReader.img_png
#print axioms Emaki.ScanReader.img_upper
#print axioms Emaki.ScanReader.img_jpeg_mixed
#print axioms Emaki.ScanReader.img_webp
#print axioms Emaki.ScanReader.img_hidden
#print axioms Emaki.ScanReader.img_trailing
#print axioms Emaki.ScanReader.img_text
#print axioms Emaki.ScanReader.img_bare
#print axioms Emaki.ScanReader.stem_multi
#print axioms Emaki.ScanReader.attach_paths
#print axioms Emaki.ScanReader.attach_length
#print axioms Emaki.ScanReader.failed_attach_paths
#print axioms Emaki.ScanReader.failed_attach_other
