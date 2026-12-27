/-
  Model of `odin/stream_history`: the cut of a growing text into chunks (`chunks.odin`), the
  copy of a selection with its cuts (`selection.odin`) and the running height sums of the
  index (`index.odin`).

  A text is a list of symbols. `B` is `CHUNK_BYTES` and `L` is `CHUNK_LINES`. The place of a cut
  inside a hard line is `cutAt`, an arbitrary function of the symbols already read, so nothing
  here depends on the space or cluster search of `cut_line`.

  Not proved: that `cut_line` reads only those bytes, tab columns, f64 rounding (the sums are
  over `Int`) and the grapheme rules. The Odin tests cover those.
-/

namespace Emaki.History

inductive Sym where
  | cr
  | lf
  | tab
  | space
  | wide (bytes : Nat)

def width : Sym → Nat
  | .wide n => n
  | _ => 1

/-- The walk over one chunk. `lines` hard lines are closed, they take `closed` symbols, `cur` is
    the line being read and `size` the bytes from the chunk start. -/
structure Walk where
  lines : Nat
  closed : Nat
  cur : List Sym
  size : Nat

def Walk.start : Walk := ⟨0, 0, [], 0⟩

/-- The symbols taken by a cut inside the first line: at least one, at most what was read before
    the symbol that did not fit. -/
def cutTake (cutAt : List Sym → Nat) (cur : List Sym) (x : Sym) : Nat :=
  max 1 (min (cutAt (cur ++ [x])) cur.length)

/-- A break of `n` symbols and bytes after the current line. -/
def Walk.brk (w : Walk) (n : Nat) : Walk :=
  ⟨w.lines + 1, w.closed + w.cur.length + n, [], w.size + n⟩

/-- The symbols of the closed chunk, up to the start of the next one, or `none` for a chunk that
    may still grow. -/
def scan (B L : Nat) (cutAt : List Sym → Nat) (w : Walk) : List Sym → Option Nat
  | [] => if B < w.size ∧ 0 < w.lines then some w.closed else none
  | .lf :: rest =>
    if B < w.size ∧ 0 < w.lines then some w.closed
    else if L ≤ w.lines + 1 then some (w.closed + w.cur.length + 1)
    else scan B L cutAt (w.brk 1) rest
  | .cr :: rest =>
    if B < w.size ∧ 0 < w.lines then some w.closed
    else match rest with
      -- A CR at the end may still get its LF.
      | [] => none
      | .lf :: after =>
        if L ≤ w.lines + 1 then some (w.closed + w.cur.length + 2)
        else scan B L cutAt (w.brk 2) after
      | other :: after =>
        if L ≤ w.lines + 1 then some (w.closed + w.cur.length + 1)
        else scan B L cutAt (w.brk 1) (other :: after)
  | x :: rest =>
    if B < w.size + width x then
      if 0 < w.lines then some w.closed else some (cutTake cutAt w.cur x)
    else scan B L cutAt ⟨w.lines, w.closed, w.cur ++ [x], w.size + width x⟩ rest
termination_by xs => xs.length

/- One equation for each kind of first symbol. -/

/-- A symbol that belongs to a line: neither a CR nor an LF. -/
def IsContent : Sym → Prop
  | .cr => False
  | .lf => False
  | _ => True

theorem scan_nil (B L : Nat) (cutAt : List Sym → Nat) (w : Walk) :
    scan B L cutAt w [] = if B < w.size ∧ 0 < w.lines then some w.closed else none := by
  simp only [scan]

theorem scan_lf (B L : Nat) (cutAt : List Sym → Nat) (w : Walk) (rest : List Sym) :
    scan B L cutAt w (.lf :: rest) =
      if B < w.size ∧ 0 < w.lines then some w.closed
      else if L ≤ w.lines + 1 then some (w.closed + w.cur.length + 1)
      else scan B L cutAt (w.brk 1) rest := by
  simp only [scan]

theorem scan_cr_nil (B L : Nat) (cutAt : List Sym → Nat) (w : Walk) :
    scan B L cutAt w [.cr] = if B < w.size ∧ 0 < w.lines then some w.closed else none := by
  simp only [scan]

theorem scan_cr_lf (B L : Nat) (cutAt : List Sym → Nat) (w : Walk) (after : List Sym) :
    scan B L cutAt w (.cr :: .lf :: after) =
      if B < w.size ∧ 0 < w.lines then some w.closed
      else if L ≤ w.lines + 1 then some (w.closed + w.cur.length + 2)
      else scan B L cutAt (w.brk 2) after := by
  simp only [scan]

theorem scan_cr_other (B L : Nat) (cutAt : List Sym → Nat) (w : Walk) (other : Sym)
    (after : List Sym) (h : other ≠ .lf) :
    scan B L cutAt w (.cr :: other :: after) =
      if B < w.size ∧ 0 < w.lines then some w.closed
      else if L ≤ w.lines + 1 then some (w.closed + w.cur.length + 1)
      else scan B L cutAt (w.brk 1) (other :: after) := by
  conv => lhs; unfold scan
  cases other <;> first | exact absurd rfl h | rfl

theorem scan_content (B L : Nat) (cutAt : List Sym → Nat) (w : Walk) (x : Sym)
    (rest : List Sym) (h : IsContent x) :
    scan B L cutAt w (x :: rest) =
      if B < w.size + width x then
        if 0 < w.lines then some w.closed else some (cutTake cutAt w.cur x)
      else scan B L cutAt ⟨w.lines, w.closed, w.cur ++ [x], w.size + width x⟩ rest := by
  conv => lhs; unfold scan
  cases x <;> first | exact False.elim h | rfl

theorem kinds (x : Sym) : x = .lf ∨ x = .cr ∨ IsContent x := by
  cases x <;> simp [IsContent]

/-- A closed chunk stays closed, with the same length, whatever is appended. -/
theorem scan_append (B L : Nat) (cutAt : List Sym → Nat) (ys : List Sym) (r : Nat) :
    ∀ (n : Nat) (xs : List Sym), xs.length ≤ n → ∀ w : Walk,
      scan B L cutAt w xs = some r → scan B L cutAt w (xs ++ ys) = some r := by
  intro n
  induction n with
  | zero =>
    intro xs len w h
    have : xs = [] := List.eq_nil_of_length_eq_zero (by omega)
    subst this
    rw [scan_nil] at h
    split at h
    · rename_i c
      cases ys with
      | nil => simpa [scan_nil, c] using h
      | cons y rest =>
        have big : ∀ x, B < w.size + width x := fun x => Nat.lt_of_lt_of_le c.1 (Nat.le_add_right _ _)
        rw [List.nil_append]
        rcases kinds y with rfl | rfl | content
        · rw [scan_lf, ite_eq_left c]; exact h
        · cases rest with
          | nil => rw [scan_cr_nil, ite_eq_left c]; exact h
          | cons z more =>
            by_cases z_lf : z = .lf
            · subst z_lf; rw [scan_cr_lf, ite_eq_left c]; exact h
            · rw [scan_cr_other B L cutAt w z more z_lf, ite_eq_left c]; exact h
        · rw [scan_content B L cutAt w y rest content, ite_eq_left (big y), ite_eq_left c.2]; exact h
    · cases h
  | succ n ih =>
    intro xs len w h
    cases xs with
    | nil => exact ih [] (by simp) w h
    | cons x rest =>
      have short : rest.length ≤ n := by simpa using len
      rcases kinds x with rfl | rfl | content
      · rw [List.cons_append, scan_lf]; rw [scan_lf] at h
        split at h
        · rename_i c; rw [ite_eq_left c]; exact h
        · rename_i c; rw [ite_eq_right c]
          split at h
          · rename_i l; rw [ite_eq_left l]; exact h
          · rename_i l; rw [ite_eq_right l]; exact ih rest short _ h
      · cases rest with
        | nil =>
          rw [scan_cr_nil] at h
          split at h
          · rename_i c
            cases ys with
            | nil => simpa [scan_cr_nil, c] using h
            | cons z more =>
              rw [List.cons_append, List.nil_append]
              by_cases z_lf : z = .lf
              · subst z_lf; rw [scan_cr_lf, ite_eq_left c]; exact h
              · rw [scan_cr_other B L cutAt w z more z_lf, ite_eq_left c]; exact h
          · cases h
        | cons z after =>
          rw [List.cons_append, List.cons_append]
          by_cases z_lf : z = .lf
          · subst z_lf
            rw [scan_cr_lf]; rw [scan_cr_lf] at h
            split at h
            · rename_i c; rw [ite_eq_left c]; exact h
            · rename_i c; rw [ite_eq_right c]
              split at h
              · rename_i l; rw [ite_eq_left l]; exact h
              · rename_i l; rw [ite_eq_right l]
                exact ih after (by simp at short; omega) _ h
          · rw [scan_cr_other B L cutAt w z _ z_lf]; rw [scan_cr_other B L cutAt w z _ z_lf] at h
            split at h
            · rename_i c; rw [ite_eq_left c]; exact h
            · rename_i c; rw [ite_eq_right c]
              split at h
              · rename_i l; rw [ite_eq_left l]; exact h
              · rename_i l; rw [ite_eq_right l]
                rw [← List.cons_append]; exact ih (z :: after) short _ h
      · rw [List.cons_append, scan_content B L cutAt w x _ content]
        rw [scan_content B L cutAt w x _ content] at h
        split at h
        · rename_i c; rw [ite_eq_left c]; exact h
        · rename_i c; rw [ite_eq_right c]; exact ih rest short _ h

/-- A closed chunk is nonempty and lies inside the text read. -/
theorem scan_bounds (B L : Nat) (cutAt : List Sym → Nat) (r : Nat) :
    ∀ (n : Nat) (xs : List Sym), xs.length ≤ n → ∀ w : Walk, (0 < w.lines → 0 < w.closed) →
      scan B L cutAt w xs = some r → 0 < r ∧ r ≤ w.closed + w.cur.length + xs.length := by
  intro n
  induction n with
  | zero =>
    intro xs len w inv h
    have : xs = [] := List.eq_nil_of_length_eq_zero (by omega)
    subst this
    rw [scan_nil] at h
    split at h
    · rename_i c; cases h; have := inv c.2; omega
    · cases h
  | succ n ih =>
    intro xs len w inv h
    cases xs with
    | nil => exact ih [] (by simp) w inv h
    | cons x rest =>
      have short : rest.length ≤ n := by simpa using len
      have brk_inv : ∀ k, 0 < k → 0 < (w.brk k).lines → 0 < (w.brk k).closed := by
        intro k pos _; simp only [Walk.brk]; omega
      rcases kinds x with rfl | rfl | content
      · rw [scan_lf] at h
        split at h
        · rename_i c; cases h; have := inv c.2; omega
        split at h
        · cases h; simp only [List.length_cons]; omega
        have := ih rest short (w.brk 1) (brk_inv 1 (by omega)) h
        simp only [Walk.brk, List.length_cons, List.length_nil] at this ⊢; omega
      · cases rest with
        | nil =>
          rw [scan_cr_nil] at h
          split at h
          · rename_i c; cases h; have := inv c.2; omega
          · cases h
        | cons z after =>
          by_cases z_lf : z = .lf
          · subst z_lf
            rw [scan_cr_lf] at h
            split at h
            · rename_i c; cases h; have := inv c.2; omega
            split at h
            · cases h; simp only [List.length_cons]; omega
            have := ih after (by simp at short; omega) (w.brk 2) (brk_inv 2 (by omega)) h
            simp only [Walk.brk, List.length_cons, List.length_nil] at this ⊢; omega
          · rw [scan_cr_other B L cutAt w z _ z_lf] at h
            split at h
            · rename_i c; cases h; have := inv c.2; omega
            split at h
            · cases h; simp only [List.length_cons]; omega
            have := ih (z :: after) short (w.brk 1) (brk_inv 1 (by omega)) h
            simp only [Walk.brk, List.length_cons, List.length_nil] at this ⊢; omega
      · rw [scan_content B L cutAt w x _ content] at h
        split at h
        · split at h
          · rename_i lines; cases h; have := inv lines; omega
          · cases h; simp only [cutTake, List.length_cons]; omega
        have := ih rest short ⟨w.lines, w.closed, w.cur ++ [x], w.size + width x⟩ inv h
        simp only [List.length_append, List.length_cons, List.length_nil] at this ⊢; omega

theorem closed_bounds (B L : Nat) (cutAt : List Sym → Nat) (xs : List Sym) (r : Nat)
    (h : scan B L cutAt .start xs = some r) : 0 < r ∧ r ≤ xs.length := by
  have := scan_bounds B L cutAt r xs.length xs (Nat.le_refl _) .start (by simp [Walk.start]) h
  simpa [Walk.start] using this

/-- Every chunk of a text, cut from nothing. It terminates because a closed chunk is nonempty. -/
def chunks (B L : Nat) (cutAt : List Sym → Nat) (xs : List Sym) : List (List Sym) :=
  match _h : scan B L cutAt .start xs with
  | none => [xs]
  | some r => xs.take r :: chunks B L cutAt (xs.drop r)
termination_by xs.length
decreasing_by
  have := closed_bounds B L cutAt xs r _h
  simp only [List.length_drop]; omega

theorem chunks_ne_nil (B L : Nat) (cutAt : List Sym → Nat) (xs : List Sym) :
    chunks B L cutAt xs ≠ [] := by
  unfold chunks; split <;> simp

/-- The chunks and their breaks concatenate to the text. -/
theorem chunks_cover (B L : Nat) (cutAt : List Sym → Nat) (xs : List Sym) :
    (chunks B L cutAt xs).flatten = xs := by
  induction xs using chunks.induct (B := B) (L := L) (cutAt := cutAt) with
  | case1 xs h => unfold chunks; split <;> simp_all
  | case2 xs r h ih =>
    unfold chunks; split
    · simp_all
    · rename_i r' h'
      have : r' = r := by simp_all
      subst this; simp [ih]

/-- Cutting the grown text from the start of the last chunk, after the closed chunks, equals
    cutting it from nothing. -/
theorem resume_eq_cold (B L : Nat) (cutAt : List Sym → Nat) (xs ys : List Sym) :
    chunks B L cutAt (xs ++ ys) =
      (chunks B L cutAt xs).dropLast ++
        chunks B L cutAt ((chunks B L cutAt xs).getLast (chunks_ne_nil B L cutAt xs) ++ ys) := by
  induction xs using chunks.induct (B := B) (L := L) (cutAt := cutAt) with
  | case1 xs h =>
    have one : chunks B L cutAt xs = [xs] := by unfold chunks; split <;> simp_all
    simp [one]
  | case2 xs r h ih =>
    have bounds := closed_bounds B L cutAt xs r h
    have step : ∀ zs, scan B L cutAt .start zs = some r →
        chunks B L cutAt zs = zs.take r :: chunks B L cutAt (zs.drop r) := by
      intro zs hz
      conv => lhs; unfold chunks
      split
      · simp_all
      · rename_i r' h'
        have : r' = r := by simp_all
        subst this; rfl
    have old := step xs h
    have new := step (xs ++ ys) (scan_append B L cutAt ys r xs.length xs (Nat.le_refl _) .start h)
    rw [List.take_append_of_le_length bounds.2, List.drop_append_of_le_length bounds.2] at new
    have ne := chunks_ne_nil B L cutAt (xs.drop r)
    have last : (chunks B L cutAt xs).getLast (chunks_ne_nil B L cutAt xs) =
        (chunks B L cutAt (xs.drop r)).getLast ne := by
      simp only [old, List.getLast_cons ne]
    rw [new, ih, last, old, List.dropLast_cons_of_ne_nil ne, List.cons_append]

/- Copy. -/

structure Pos where
  entry : Nat
  byte : Nat

/-- The selected bytes of entry `i`. Inside a range an entry ends at its cut `c i`. -/
def piece (es : List (List Nat)) (c : Nat → Nat) (lo hi : Pos) (i : Nat) : List Nat :=
  ((es[i]?.getD []).take (if i = hi.entry then hi.byte else c i)).drop
    (if i = lo.entry then lo.byte else 0)

def copy (es : List (List Nat)) (c : Nat → Nat) (lo hi : Pos) : List (List Nat) :=
  (List.range' lo.entry (hi.entry + 1 - lo.entry)).map (piece es c lo hi)

/-- Appending to entries and starting new ones leaves a copy as it was, when the end lies in the
    old content and every entry inside the range is cut at or before its old length. -/
theorem copy_stable (es es' : List (List Nat)) (c : Nat → Nat) (lo hi : Pos)
    (grown : ∀ i, i < es.length → ∃ more, es'[i]?.getD [] = es[i]?.getD [] ++ more)
    (inside : hi.entry < es.length)
    (ends : hi.byte ≤ (es[hi.entry]?.getD []).length)
    (cut : ∀ i, lo.entry ≤ i → i < hi.entry → c i ≤ (es[i]?.getD []).length) :
    copy es c lo hi = copy es' c lo hi := by
  unfold copy
  apply List.map_congr_left
  intro i hi_mem
  have range := List.mem_range'_1.mp hi_mem
  have le : i ≤ hi.entry := by omega
  obtain ⟨more, grew⟩ := grown i (by omega)
  have short : (if i = hi.entry then hi.byte else c i) ≤ (es[i]?.getD []).length := by
    split
    · rename_i h; subst h; exact ends
    · exact cut i range.1 (by omega)
  unfold piece
  rw [grew, List.take_append_of_le_length short]

/- Height sums. -/

def sum : List Int → Int
  | [] => 0
  | x :: rest => x + sum rest

structure Heights where
  hs : List Int
  view : Nat
  total : Int
  viewTop : Int

def Heights.Holds (s : Heights) : Prop := s.total = sum s.hs ∧ s.viewTop = sum (s.hs.take s.view)

/-- `set_height`. -/
def Heights.set (s : Heights) (i : Nat) (h : Int) : Heights :=
  let delta := h - s.hs[i]?.getD 0
  { s with
    hs := s.hs.set i h
    total := s.total + delta
    viewTop := if i < s.view then s.viewTop + delta else s.viewTop }

/-- `insert_chunk`. -/
def Heights.insert (s : Heights) (p : Nat) (h : Int) : Heights :=
  let view := if p ≤ s.view ∧ s.view < s.hs.length then s.view + 1 else s.view
  Heights.set { s with hs := s.hs.take p ++ 0 :: s.hs.drop p, view := view } p h

theorem sum_append (a b : List Int) : sum (a ++ b) = sum a + sum b := by
  induction a with
  | nil => simp [sum]
  | cons x rest ih => simp only [List.cons_append, sum, ih]; omega

theorem sum_set (l : List Int) (i : Nat) (h : Int) (hi : i < l.length) :
    sum (l.set i h) = sum l + (h - l[i]?.getD 0) := by
  induction l generalizing i with
  | nil => simp at hi
  | cons x rest ih =>
    cases i with
    | zero => simp [sum]; omega
    | succ j =>
      simp only [List.set_cons_succ, sum, List.getElem?_cons_succ]
      rw [ih j (by simpa using hi)]; omega

theorem set_holds (s : Heights) (i : Nat) (h : Int) (hi : i < s.hs.length) (ok : s.Holds) :
    (s.set i h).Holds := by
  obtain ⟨total, top⟩ := ok
  constructor
  · simp only [Heights.set, sum_set s.hs i h hi]; omega
  · simp only [Heights.set, List.take_set]
    split
    · rename_i lt
      rw [sum_set (s.hs.take s.view) i h (by simp; omega)]
      rw [List.getElem?_take_of_lt lt]; omega
    · rename_i ge
      rw [List.set_eq_of_length_le (by simp; omega)]; exact top

/-- After an insertion and its height change the running sums equal the sums over the list. The
    view is a chunk of the list, or zero for an empty one, as `seek_view` leaves it. -/
theorem height_set (s : Heights) (p : Nat) (h : Int) (hp : p ≤ s.hs.length)
    (inview : s.view < s.hs.length ∨ s.view = 0) (ok : s.Holds) : (s.insert p h).Holds := by
  obtain ⟨total, top⟩ := ok
  have whole : sum (s.hs.take p ++ 0 :: s.hs.drop p) = sum s.hs := by
    rw [sum_append]
    simp only [sum]
    have := sum_append (s.hs.take p) (s.hs.drop p)
    rw [List.take_append_drop] at this; omega
  have prefix_len : (s.hs.take p).length = p := by simp; omega
  have shown : ∀ view, view = (if p ≤ s.view ∧ s.view < s.hs.length then s.view + 1 else s.view) →
      s.viewTop = sum ((s.hs.take p ++ 0 :: s.hs.drop p).take view) := by
    intro view hv
    by_cases c : p ≤ s.view ∧ s.view < s.hs.length
    · rw [ite_eq_left c] at hv
      have e : view = (s.hs.take p).length + (s.view - p + 1) := by omega
      rw [e, List.take_length_add_append]
      simp only [List.take_succ_cons, sum_append, sum]
      have split_view : s.hs.take s.view = s.hs.take p ++ (s.hs.drop p).take (s.view - p) := by
        have : s.view = p + (s.view - p) := by omega
        conv => lhs; rw [this, List.take_add]
      rw [split_view, sum_append] at top; omega
    · rw [ite_eq_right c] at hv
      subst hv
      rcases Nat.lt_or_ge p s.view with lt | ge
      · exact absurd (⟨Nat.le_of_lt lt, by omega⟩ : p ≤ s.view ∧ s.view < s.hs.length) c
      · rw [List.take_append_of_le_length (by omega), List.take_take, Nat.min_eq_left ge]
        exact top
  unfold Heights.insert
  apply set_holds
  · simp; omega
  exact ⟨by show s.total = _; rw [whole]; exact total, shown _ rfl⟩

end Emaki.History
