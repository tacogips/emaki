/-
  Typography.lean: proofs for the stateless parts of `odin/typography`.

  Reviewed against Emaki 6937479572a8e8fa83aecd514469fa73a44d409d
  (crates/emaki-core/src/typography.rs). Adapted from Anomaly's Rune
  (https://github.com/anomalyco/rune, MIT, Copyright Anomaly), rune-text and
  rune-core::tok, via Emaki.

  Scope. Executable models over `List α` / `Nat` with explicit hypotheses.
  Lean core only: no Mathlib, no `sorry`, no `admit`, no new axioms, no runtime
  bindings. Proved here:

    1. Whitespace normalization (`go` mirrors `collapse_emit`): pending runs
       keep only the base flag of their LAST scalar (`go_ws_step`); the
       noncollapsible subsequence is preserved (`go_filter`); the encoded
       length never grows (`go_enc`, `go_enc_le`); the leading-mark exception
       and the lost-prefix case (`leading_mark_kept`, `leading_base_lost`,
       `leading_nonmark_dropped`); a pending run is discarded at EOF
       (`pending_dropped_at_eof`); texts with no collapsible scalar are fixed
       (`go_no_ws`).
    2. Direction (`scan` mirrors `first_strong_direction` over classified
       events): first-event rules at depth 0, hiding at positive depth
       (`scan_skip`), saturating close, depth bounded by consumed events
       (`depthAfter_le`), and a balanced isolate inserted before a visible
       suffix hides its contents even with nested breaks (`isolate_hidden`).
    3. Progress: a successful step with width >= 1 inside the remaining span
       strictly decreases the remaining bytes (`step_decreases`) and the number
       of steps of a scan is at most the encoded length (`len_le_total`).

  Round 2 additions (resolving the two blocking review findings):

    4. Independent maximal-run specification `NormSpec` (split the maximal
       collapsible run with `takeRun`/`dropRun`, summarize it by its last
       scalar's base flag via `summ`, emit the `gap`, recurse past the first
       noncollapsible scalar). `go_spec` shows `go` satisfies it,
       `normSpec_unique` that it is functional, `normSpec_iff` that
       `NormSpec .. out <-> out = go ..`. `summ_snoc` pins "last base wins",
       `takeRun_dropRun`/`takeRun_ws`/`dropRun_head` pin maximality.
    5. `canonical` mirrors `canonical_valid` (leading `' '` + mark exception,
       single interior ASCII spaces, no trailing space). Proved: canonical
       output (`canon_out`), identity on canonical input (`canon_id`), the
       borrow predicate in both directions (`canonical_iff`: canonical iff
       `go .. = l`), idempotence (`go_idem`), and the spec-level corollary
       (`canonical_iff_spec`).
    6. Direction: `visibleOf` is the independent projection of events whose
       PREFIX depth (`pdepths`, characterized by `pdepths_get` as the fold of
       `depthStep` over the first k events) is 0 and which are plain
       (saturating close). `scan_eq_firstVisible` proves `scan d l` equals the
       first visible strong event before a visible paragraph end (or none).
    7. Progress: `ScanRun` models a byte-indexed loop over an abstract decoder
       `dec`. Under `DecContract` (the decoder returns failure or a width in
       1..4-style `1 <= w`, `i + w <= n`): `run_exists` (termination),
       `run_bounds` (no overshoot, steps <= remaining bytes, success ends at n),
       `run_invalid_immediate` (decode failure exits at once) and
       `step_in_range`. The loop state (pending run, depth, output offset) never
       influences the index, so delimiter-only, neutral and pending-run paths
       are covered by the same theorem.

  NOT proved here (covered only by tests and the differential oracle): UTF-8
  decoding itself, scalar classification (the ASCII byte fast path and the
  Unicode path of `canonical_valid` are related to the model by tests), Unicode
  tables, binary32 arithmetic, allocation and memory behavior (all assumed
  correct by these theorems and tested separately).

  STATUS: written without access to `lean` (the shell refused every toolchain
  command in this turn); nothing here has been checked by Lean. Run
  `mise run test:typography` first. See implementation.md.
-/

namespace Typography

/-! ### Normalization model -/

section Norm

variable {α : Type}

/-- Emit a separating space before the next noncollapsible scalar: output
    exists (`st`) or the last pending scalar is a base and the next is a mark. -/
def emitSp (st b mc : Bool) : Bool := st || (b && mc)

/-- `go ws base mark sp pend st l`: `pend` is `none` or the base flag of the
    LAST scalar of the pending collapsible run, `st` says the output is
    nonempty, `sp` is the inserted ASCII space. -/
def go (ws base mark : α → Bool) (sp : α) : Option Bool → Bool → List α → List α
  | _, _, [] => []
  | pend, st, c :: cs =>
    if ws c = true then go ws base mark sp (some (base c)) st cs
    else
      match pend with
      | none => c :: go ws base mark sp none true cs
      | some b =>
        if emitSp st b (mark c) = true then sp :: c :: go ws base mark sp none true cs
        else c :: go ws base mark sp none true cs

/-- Encoded length with per-scalar widths. -/
def enc (w : α → Nat) : List α → Nat
  | [] => 0
  | c :: cs => w c + enc w cs

/-- Bytes a pending run may still contribute (one inserted space). -/
def pb : Option Bool → Nat
  | none => 0
  | some _ => 1

/-- A collapsible scalar overwrites the pending summary with its own base flag. -/
theorem go_ws_step (ws base mark : α → Bool) (sp : α) (pend : Option Bool) (st : Bool)
    (c : α) (cs : List α) (hc : ws c = true) :
    go ws base mark sp pend st (c :: cs) = go ws base mark sp (some (base c)) st cs := by
  simp [go, hc]

/-- A pending run at EOF is discarded. -/
theorem pending_dropped_at_eof (ws base mark : α → Bool) (sp : α) (pend : Option Bool)
    (st : Bool) (c : α) (hc : ws c = true) :
    go ws base mark sp pend st [c] = [] := by
  simp [go, hc]

/-- The noncollapsible subsequence is preserved (inserted spaces are collapsible). -/
theorem go_filter (ws base mark : α → Bool) (sp : α) (hsp : ws sp = true) :
    ∀ (l : List α) (pend : Option Bool) (st : Bool),
      (go ws base mark sp pend st l).filter (fun c => !ws c) = l.filter (fun c => !ws c) := by
  intro l
  induction l with
  | nil => intro pend st; simp [go]
  | cons c cs ih =>
    intro pend st
    by_cases hc : ws c = true
    · simp [go, hc, ih]
    · have hc' : ws c = false := by simpa using hc
      cases pend with
      | none => simp [go, hc', ih]
      | some b =>
        by_cases hi : emitSp st b (mark c) = true
        · simp [go, hc', hi, hsp, ih]
        · simp [go, hc', hi, ih]

/-- Output bytes never exceed input bytes plus the pending allowance. -/
theorem go_enc (ws base mark : α → Bool) (sp : α) (w : α → Nat)
    (hw : ∀ c, 1 ≤ w c) (hsp : w sp = 1) :
    ∀ (l : List α) (pend : Option Bool) (st : Bool),
      enc w (go ws base mark sp pend st l) ≤ pb pend + enc w l := by
  have pb0 : pb none = 0 := rfl
  have pbs : ∀ b, pb (some b) = 1 := fun _ => rfl
  intro l
  induction l with
  | nil => intro pend st; simp [go, enc]
  | cons c cs ih =>
    intro pend st
    have h2 := hw c
    have h4 : enc w (c :: cs) = w c + enc w cs := by simp [enc]
    rw [h4]
    by_cases hc : ws c = true
    · have h1 := ih (some (base c)) st
      have e1 := pbs (base c)
      have h3 : go ws base mark sp pend st (c :: cs)
          = go ws base mark sp (some (base c)) st cs := by
        simp [go, hc]
      rw [h3]
      cases pend with
      | none => omega
      | some b =>
        have e2 := pbs b
        omega
    · have hc' : ws c = false := by simpa using hc
      have h1 := ih none true
      cases pend with
      | none =>
        have h3 : go ws base mark sp none st (c :: cs)
            = c :: go ws base mark sp none true cs := by
          simp [go, hc']
        have h5 : enc w (c :: go ws base mark sp none true cs)
            = w c + enc w (go ws base mark sp none true cs) := by simp [enc]
        rw [h3, h5]
        omega
      | some b =>
        have e2 := pbs b
        by_cases hi : emitSp st b (mark c) = true
        · have h3 : go ws base mark sp (some b) st (c :: cs)
              = sp :: c :: go ws base mark sp none true cs := by
            simp [go, hc', hi]
          have h5 : enc w (sp :: c :: go ws base mark sp none true cs)
              = w sp + (w c + enc w (go ws base mark sp none true cs)) := by simp [enc]
          rw [h3, h5]
          omega
        · have h3 : go ws base mark sp (some b) st (c :: cs)
              = c :: go ws base mark sp none true cs := by
            simp [go, hc', hi]
          have h5 : enc w (c :: go ws base mark sp none true cs)
              = w c + enc w (go ws base mark sp none true cs) := by simp [enc]
          rw [h3, h5]
          omega

/-- Starting with no pending run and empty output, encoded length never grows. -/
theorem go_enc_le (ws base mark : α → Bool) (sp : α) (w : α → Nat)
    (hw : ∀ c, 1 ≤ w c) (hsp : w sp = 1) (l : List α) :
    enc w (go ws base mark sp none false l) ≤ enc w l := by
  have h := go_enc ws base mark sp w hw hsp l none false
  have e : pb none = 0 := rfl
  omega

/-- A leading collapsible base before a mark keeps one space. -/
theorem leading_mark_kept (ws base mark : α → Bool) (sp c d : α)
    (hc : ws c = true) (hb : base c = true) (hd : ws d = false) (hm : mark d = true) :
    go ws base mark sp none false [c, d] = [sp, d] := by
  simp [go, hc, hb, hd, hm, emitSp]

/-- A leading collapsible non-base (control, LS, PS) before a mark is lost. -/
theorem leading_base_lost (ws base mark : α → Bool) (sp c d : α)
    (hc : ws c = true) (hb : base c = false) (hd : ws d = false) (hm : mark d = true) :
    go ws base mark sp none false [c, d] = [d] := by
  simp [go, hc, hb, hd, hm, emitSp]

/-- A leading collapsible base before a non-mark is dropped. -/
theorem leading_nonmark_dropped (ws base mark : α → Bool) (sp c d : α)
    (hc : ws c = true) (hd : ws d = false) (hm : mark d = false) :
    go ws base mark sp none false [c, d] = [d] := by
  simp [go, hc, hd, hm, emitSp]

/-- Text without collapsible scalars is a fixed point. -/
theorem go_no_ws (ws base mark : α → Bool) (sp : α) :
    ∀ (l : List α) (st : Bool), (∀ c ∈ l, ws c = false) →
      go ws base mark sp none st l = l := by
  intro l
  induction l with
  | nil => intro st _; simp [go]
  | cons c cs ih =>
    intro st h
    have hc : ws c = false := h c (by simp)
    have ih' := ih true (fun x hx => h x (by simp [hx]))
    simp [go, hc, ih']

/-! #### Independent maximal-run specification -/

/-- Maximal collapsible prefix of `l`. -/
def takeRun (ws : α → Bool) : List α → List α
  | [] => []
  | c :: cs => if ws c = true then c :: takeRun ws cs else []

/-- `l` without its maximal collapsible prefix. -/
def dropRun (ws : α → Bool) : List α → List α
  | [] => []
  | c :: cs => if ws c = true then dropRun ws cs else c :: cs

/-- Base flag of the LAST scalar of a run (`pend` for an empty run). -/
def summ (base : α → Bool) : Option Bool → List α → Option Bool
  | pend, [] => pend
  | _, c :: cs => summ base (some (base c)) cs

theorem summ_nil (base : α → Bool) (pend : Option Bool) :
    summ base pend ([] : List α) = pend := by
  simp [summ]

theorem summ_cons (base : α → Bool) (pend : Option Bool) (c : α) (r : List α) :
    summ base pend (c :: r) = summ base (some (base c)) r := by
  simp [summ]

/-- Last base wins: the summary of a nonempty run is its last scalar's flag. -/
theorem summ_snoc (base : α → Bool) :
    ∀ (r : List α) (pend : Option Bool) (x : α), summ base pend (r ++ [x]) = some (base x) := by
  intro r
  induction r with
  | nil => intro pend x; simp [summ]
  | cons c cs ih => intro pend x; simp [summ, ih]

/-- The maximal run and the rest reassemble the input. -/
theorem takeRun_dropRun (ws : α → Bool) :
    ∀ l : List α, takeRun ws l ++ dropRun ws l = l := by
  intro l
  induction l with
  | nil => simp [takeRun, dropRun]
  | cons c cs ih =>
    by_cases hc : ws c = true
    · simp [takeRun, dropRun, hc, ih]
    · simp [takeRun, dropRun, hc]

/-- Every scalar of the maximal run is collapsible. -/
theorem takeRun_ws (ws : α → Bool) :
    ∀ (l : List α) (x : α), x ∈ takeRun ws l → ws x = true := by
  intro l
  induction l with
  | nil => intro x hx; simp [takeRun] at hx
  | cons c cs ih =>
    intro x hx
    by_cases hc : ws c = true
    · simp [takeRun, hc] at hx
      rcases hx with h | h
      · rw [h]; exact hc
      · exact ih x h
    · simp [takeRun, hc] at hx

/-- The run is maximal: the first scalar after it is not collapsible. -/
theorem dropRun_head (ws : α → Bool) :
    ∀ (l : List α) (c : α) (cs : List α), dropRun ws l = c :: cs → ws c = false := by
  intro l
  induction l with
  | nil => intro c cs h; simp [dropRun] at h
  | cons a as ih =>
    intro c cs h
    by_cases ha : ws a = true
    · simp [dropRun, ha] at h
      exact ih c cs h
    · simp [dropRun, ha] at h
      rcases h with ⟨h1, h2⟩
      rw [← h1]
      simpa using ha

/-- Separator contributed before the next noncollapsible `c` by the run summary `s`. -/
def gap (mark : α → Bool) (sp : α) (st : Bool) (s : Option Bool) (c : α) : List α :=
  match s with
  | none => []
  | some b => if emitSp st b (mark c) = true then [sp] else []

/-- Specification by maximal runs: split off the maximal collapsible run, add
    the gap decided by its LAST scalar's base flag (or the carried summary),
    keep the next noncollapsible scalar, and continue after it with output
    nonempty and no carried run. A trailing run produces nothing. -/
inductive NormSpec (ws base mark : α → Bool) (sp : α) :
    Option Bool → Bool → List α → List α → Prop
  | nil {pend : Option Bool} {st : Bool} {l : List α} :
      dropRun ws l = [] → NormSpec ws base mark sp pend st l []
  | cons {pend : Option Bool} {st : Bool} {l : List α} (c : α) (cs out : List α) :
      dropRun ws l = c :: cs → NormSpec ws base mark sp none true cs out →
      NormSpec ws base mark sp pend st l
        (gap mark sp st (summ base pend (takeRun ws l)) c ++ c :: out)

/-- Unfolding `go` at a noncollapsible scalar. -/
theorem go_nonws (ws base mark : α → Bool) (sp : α) (pend : Option Bool) (st : Bool)
    (c : α) (cs : List α) (hc : ws c = false) :
    go ws base mark sp pend st (c :: cs)
      = gap mark sp st pend c ++ c :: go ws base mark sp none true cs := by
  cases pend with
  | none => simp [go, gap, hc]
  | some b =>
    by_cases hi : emitSp st b (mark c) = true
    · simp [go, gap, hc, hi]
    · simp [go, gap, hc, hi]

/-- A collapsible scalar extends the pending run in the specification. -/
theorem normSpec_ws_step (ws base mark : α → Bool) (sp : α) (pend : Option Bool) (st : Bool)
    (c : α) (cs out : List α) (hc : ws c = true)
    (h : NormSpec ws base mark sp (some (base c)) st cs out) :
    NormSpec ws base mark sp pend st (c :: cs) out := by
  cases h with
  | nil hd => exact NormSpec.nil (by simp [dropRun, hc, hd])
  | cons c' cs' out' hd hs =>
    have e : summ base pend (takeRun ws (c :: cs))
        = summ base (some (base c)) (takeRun ws cs) := by
      simp [takeRun, hc, summ_cons]
    have h' := NormSpec.cons (pend := pend) (st := st) (l := c :: cs) c' cs' out'
      (by simp [dropRun, hc, hd]) hs
    rw [e] at h'
    exact h'

/-- The pending-run fold satisfies the maximal-run specification. -/
theorem go_spec (ws base mark : α → Bool) (sp : α) :
    ∀ (l : List α) (pend : Option Bool) (st : Bool),
      NormSpec ws base mark sp pend st l (go ws base mark sp pend st l) := by
  intro l
  induction l with
  | nil =>
    intro pend st
    have e : go ws base mark sp pend st ([] : List α) = [] := by simp [go]
    rw [e]
    exact NormSpec.nil (by simp [dropRun])
  | cons c cs ih =>
    intro pend st
    by_cases hc : ws c = true
    · rw [go_ws_step ws base mark sp pend st c cs hc]
      exact normSpec_ws_step ws base mark sp pend st c cs _ hc (ih (some (base c)) st)
    · have hc' : ws c = false := by simpa using hc
      have e : summ base pend (takeRun ws (c :: cs)) = pend := by
        simp [takeRun, hc', summ]
      have h' := NormSpec.cons (pend := pend) (st := st) (l := c :: cs) c cs
        (go ws base mark sp none true cs) (by simp [dropRun, hc']) (ih none true)
      rw [e] at h'
      rw [go_nonws ws base mark sp pend st c cs hc']
      exact h'

/-- The specification is functional. -/
theorem normSpec_unique (ws base mark : α → Bool) (sp : α)
    {pend : Option Bool} {st : Bool} {l o1 : List α}
    (h1 : NormSpec ws base mark sp pend st l o1) :
    ∀ o2 : List α, NormSpec ws base mark sp pend st l o2 → o1 = o2 := by
  induction h1 with
  | nil hd =>
    intro o2 h2
    cases h2 with
    | nil _ => rfl
    | cons c2 cs2 out2 hd2 hs2 =>
      rw [hd] at hd2
      exact absurd hd2 (by simp)
  | cons c cs out hd hs ih =>
    intro o2 h2
    cases h2 with
    | nil hd2 =>
      rw [hd] at hd2
      exact absurd hd2 (by simp)
    | cons c2 cs2 out2 hd2 hs2 =>
      rw [hd] at hd2
      injection hd2 with e1 e2
      subst e1
      subst e2
      have e3 := ih out2 hs2
      rw [e3]

/-- `go` is exactly the maximal-run specification. -/
theorem normSpec_iff (ws base mark : α → Bool) (sp : α) (pend : Option Bool) (st : Bool)
    (l out : List α) :
    NormSpec ws base mark sp pend st l out ↔ out = go ws base mark sp pend st l := by
  constructor
  · intro h
    exact normSpec_unique ws base mark sp h _ (go_spec ws base mark sp l pend st)
  · intro h
    rw [h]
    exact go_spec ws base mark sp l pend st

/-! #### Canonical text, identity, idempotence and the borrow predicate -/

/-- Interior canonical check (`prev` = previous scalar was the inserted space):
    only the separator `isSp` may be collapsible, never twice in a row, and the
    text must not end with it. -/
def canonMid (ws isSp : α → Bool) : Bool → List α → Bool
  | prev, [] => !prev
  | prev, c :: cs =>
    if ws c = true then
      (if isSp c = true then
        (if prev = true then false else canonMid ws isSp true cs)
       else false)
    else canonMid ws isSp false cs

/-- Mirrors `canonical_valid`: a leading collapsible scalar is allowed only as
    the single separator directly before a non-collapsible mark. -/
def canonical (ws mark isSp : α → Bool) : List α → Bool
  | [] => true
  | c :: cs =>
    if ws c = true then
      (if isSp c = true then
        (match cs with
         | [] => false
         | d :: ds =>
           if ws d = true then false
           else if mark d = true then canonMid ws isSp false ds else false)
       else false)
    else canonMid ws isSp false cs

/-- With output already nonempty, the result is canonical in the interior. -/
theorem mid_out (ws base mark isSp : α → Bool) (sp : α)
    (hsp : ws sp = true) (hs1 : isSp sp = true) :
    ∀ (l : List α) (pend : Option Bool),
      canonMid ws isSp false (go ws base mark sp pend true l) = true := by
  intro l
  induction l with
  | nil => intro pend; simp [go, canonMid]
  | cons c cs ih =>
    intro pend
    by_cases hc : ws c = true
    · rw [go_ws_step ws base mark sp pend true c cs hc]
      exact ih _
    · have hc' : ws c = false := by simpa using hc
      rw [go_nonws ws base mark sp pend true c cs hc']
      cases pend with
      | none => simp [gap, canonMid, hc', ih none]
      | some b => simp [gap, emitSp, canonMid, hc', hsp, hs1, ih none]

/-- Normalization output is canonical (including the leading-mark exception). -/
theorem canon_out (ws base mark isSp : α → Bool) (sp : α)
    (hsp : ws sp = true) (hs1 : isSp sp = true) :
    ∀ (l : List α) (pend : Option Bool),
      canonical ws mark isSp (go ws base mark sp pend false l) = true := by
  intro l
  induction l with
  | nil => intro pend; simp [go, canonical]
  | cons c cs ih =>
    intro pend
    by_cases hc : ws c = true
    · rw [go_ws_step ws base mark sp pend false c cs hc]
      exact ih _
    · have hc' : ws c = false := by simpa using hc
      rw [go_nonws ws base mark sp pend false c cs hc']
      cases pend with
      | none =>
        simp [gap, canonical, hc', mid_out ws base mark isSp sp hsp hs1 cs none]
      | some b =>
        by_cases hi : emitSp false b (mark c) = true
        · have hm : mark c = true := by
            simp [emitSp] at hi
            exact hi.2
          simp only [gap, hi, ↓reduceIte, List.singleton_append]
          simp [canonical, hc', hm, hsp, hs1,
            mid_out ws base mark isSp sp hsp hs1 cs none]
        · simp [gap, hi, canonical, hc', mid_out ws base mark isSp sp hsp hs1 cs none]

/-- Interior identity: canonical interiors are fixed with output nonempty, and a
    canonical interior following the separator is reproduced after it. -/
theorem mid_id (ws base mark isSp : α → Bool) (sp : α)
    (hs2 : ∀ c, isSp c = true → c = sp) :
    ∀ l : List α,
      (canonMid ws isSp false l = true → go ws base mark sp none true l = l) ∧
      (∀ b, canonMid ws isSp true l = true → go ws base mark sp (some b) true l = sp :: l) := by
  intro l
  induction l with
  | nil =>
    refine ⟨?_, ?_⟩
    · intro _
      simp [go]
    · intro b h
      simp [canonMid] at h
  | cons c cs ih =>
    obtain ⟨ihA, ihB⟩ := ih
    by_cases hc : ws c = true
    · refine ⟨?_, ?_⟩
      · intro h
        have h1 : isSp c = true := by
          apply Classical.byContradiction; intro hn
          simp [canonMid, hc, hn] at h
        have h2 : canonMid ws isSp true cs = true := by
          simpa [canonMid, hc, h1] using h
        have e : c = sp := hs2 c h1
        rw [go_ws_step ws base mark sp none true c cs hc, ihB (base c) h2, e]
      · intro b h
        by_cases h1 : isSp c = true
        · simp [canonMid, hc, h1] at h
        · simp [canonMid, hc, h1] at h
    · have hc' : ws c = false := by simpa using hc
      refine ⟨?_, ?_⟩
      · intro h
        have h1 : canonMid ws isSp false cs = true := by
          simpa [canonMid, hc'] using h
        rw [go_nonws ws base mark sp none true c cs hc', ihA h1]
        simp [gap]
      · intro b h
        have h1 : canonMid ws isSp false cs = true := by
          simpa [canonMid, hc'] using h
        rw [go_nonws ws base mark sp (some b) true c cs hc', ihA h1]
        simp [gap, emitSp]

/-- Canonical input is a fixed point of normalization (borrow soundness). -/
theorem canon_id (ws base mark isSp : α → Bool) (sp : α)
    (hbs : base sp = true) (hs2 : ∀ c, isSp c = true → c = sp) :
    ∀ l : List α, canonical ws mark isSp l = true → go ws base mark sp none false l = l := by
  intro l
  cases l with
  | nil => intro _; simp [go]
  | cons c cs =>
    intro h
    by_cases hc : ws c = true
    · have h1 : isSp c = true := by
        apply Classical.byContradiction; intro hn
        simp [canonical, hc, hn] at h
      cases cs with
      | nil => simp [canonical, hc, h1] at h
      | cons d ds =>
        have hd : ws d = false := by
          apply Classical.byContradiction; intro hn
          have hn' : ws d = true := by simpa using hn
          simp [canonical, hc, h1, hn'] at h
        have hm : mark d = true := by
          apply Classical.byContradiction; intro hn
          simp [canonical, hc, h1, hd, hn] at h
        have h3 : canonMid ws isSp false ds = true := by
          simpa [canonical, hc, h1, hd, hm] using h
        have e : c = sp := hs2 c h1
        rw [go_ws_step ws base mark sp none false c (d :: ds) hc,
          go_nonws ws base mark sp (some (base c)) false d ds hd,
          (mid_id ws base mark isSp sp hs2 ds).1 h3]
        simp [gap, emitSp, hbs, hm, e]
    · have hc' : ws c = false := by simpa using hc
      have h1 : canonMid ws isSp false cs = true := by
        simpa [canonical, hc'] using h
      rw [go_nonws ws base mark sp none false c cs hc',
        (mid_id ws base mark isSp sp hs2 cs).1 h1]
      simp [gap]

/-- The borrow predicate is exactly the fixed points of normalization, in both
    directions: `canonical l` iff normalizing `l` returns `l` unchanged. -/
theorem canonical_iff (ws base mark isSp : α → Bool) (sp : α)
    (hsp : ws sp = true) (hs1 : isSp sp = true) (hbs : base sp = true)
    (hs2 : ∀ c, isSp c = true → c = sp) (l : List α) :
    canonical ws mark isSp l = true ↔ go ws base mark sp none false l = l := by
  constructor
  · exact canon_id ws base mark isSp sp hbs hs2 l
  · intro h
    have h2 := canon_out ws base mark isSp sp hsp hs1 l none
    rw [h] at h2
    exact h2

/-- Normalization is idempotent. -/
theorem go_idem (ws base mark isSp : α → Bool) (sp : α)
    (hsp : ws sp = true) (hs1 : isSp sp = true) (hbs : base sp = true)
    (hs2 : ∀ c, isSp c = true → c = sp) (l : List α) :
    go ws base mark sp none false (go ws base mark sp none false l)
      = go ws base mark sp none false l :=
  canon_id ws base mark isSp sp hbs hs2 _ (canon_out ws base mark isSp sp hsp hs1 l none)

/-- Specification-level borrow characterization: the maximal-run output equals
    the input exactly when the input is canonical. -/
theorem canonical_iff_spec (ws base mark isSp : α → Bool) (sp : α)
    (hsp : ws sp = true) (hs1 : isSp sp = true) (hbs : base sp = true)
    (hs2 : ∀ c, isSp c = true → c = sp) (l out : List α)
    (h : NormSpec ws base mark sp none false l out) :
    canonical ws mark isSp l = true ↔ out = l := by
  have e : out = go ws base mark sp none false l := (normSpec_iff ws base mark sp none false l out).1 h
  rw [e]
  exact canonical_iff ws base mark isSp sp hsp hs1 hbs hs2 l

end Norm

/-! ### Direction model -/

inductive Ev where
  | openI | closeI | parEnd | strongR | strongL | neutral

inductive Dir where
  | ltr | rtl

/-- `scan d l` is `first_strong_direction` over classified scalars with `d`
    unmatched isolate openers (saturating close). -/
def scan : Nat → List Ev → Option Dir
  | _, [] => none
  | d, Ev.openI :: cs => scan (d + 1) cs
  | d, Ev.closeI :: cs => scan (d - 1) cs
  | d, Ev.parEnd :: cs => if d = 0 then none else scan d cs
  | d, Ev.strongR :: cs => if d = 0 then some Dir.rtl else scan d cs
  | d, Ev.strongL :: cs => if d = 0 then some Dir.ltr else scan d cs
  | d, Ev.neutral :: cs => scan d cs

def depthAfter : Nat → List Ev → Nat
  | d, [] => d
  | d, Ev.openI :: cs => depthAfter (d + 1) cs
  | d, Ev.closeI :: cs => depthAfter (d - 1) cs
  | d, Ev.parEnd :: cs => depthAfter d cs
  | d, Ev.strongR :: cs => depthAfter d cs
  | d, Ev.strongL :: cs => depthAfter d cs
  | d, Ev.neutral :: cs => depthAfter d cs

def isPlain : Ev → Bool
  | Ev.openI => false
  | Ev.closeI => false
  | Ev.parEnd => true
  | Ev.strongR => true
  | Ev.strongL => true
  | Ev.neutral => true

theorem scan_nil (d : Nat) : scan d [] = none := by simp [scan]

theorem scan_rtl_first (cs : List Ev) : scan 0 (Ev.strongR :: cs) = some Dir.rtl := by
  simp [scan]

theorem scan_ltr_first (cs : List Ev) : scan 0 (Ev.strongL :: cs) = some Dir.ltr := by
  simp [scan]

/-- A visible paragraph end stops the scan with no answer. -/
theorem scan_para_first (cs : List Ev) : scan 0 (Ev.parEnd :: cs) = none := by
  simp [scan]

theorem scan_neutral (d : Nat) (cs : List Ev) : scan d (Ev.neutral :: cs) = scan d cs := by
  simp [scan]

theorem scan_open (d : Nat) (cs : List Ev) : scan d (Ev.openI :: cs) = scan (d + 1) cs := by
  simp [scan]

theorem scan_close (d : Nat) (cs : List Ev) : scan (d + 1) (Ev.closeI :: cs) = scan d cs := by
  simp [scan]

/-- Excess closers saturate at zero. -/
theorem scan_close_floor (cs : List Ev) : scan 0 (Ev.closeI :: cs) = scan 0 cs := by
  simp [scan]

/-- At positive depth every non-isolate event, including paragraph ends, is ignored. -/
theorem scan_skip (d : Nat) (hd : 0 < d) (e : Ev) (he : isPlain e = true) (cs : List Ev) :
    scan d (e :: cs) = scan d cs := by
  have hd' : d ≠ 0 := by omega
  cases e <;> simp_all [isPlain, scan]

/-- The depth never exceeds its start plus the consumed events. -/
theorem depthAfter_le : ∀ (l : List Ev) (d : Nat), depthAfter d l ≤ d + l.length := by
  intro l
  induction l with
  | nil => intro d; simp [depthAfter]
  | cons e cs ih =>
    intro d
    cases e with
    | openI =>
      have := ih (d + 1)
      simp only [depthAfter, List.length_cons]
      omega
    | closeI =>
      have := ih (d - 1)
      simp only [depthAfter, List.length_cons]
      omega
    | parEnd =>
      have := ih d
      simp only [depthAfter, List.length_cons]
      omega
    | strongR =>
      have := ih d
      simp only [depthAfter, List.length_cons]
      omega
    | strongL =>
      have := ih d
      simp only [depthAfter, List.length_cons]
      omega
    | neutral =>
      have := ih d
      simp only [depthAfter, List.length_cons]
      omega

/-- Balanced event lists: plain events and properly nested isolates. -/
inductive Bal : List Ev → Prop where
  | nil : Bal []
  | plain (e : Ev) (cs : List Ev) : isPlain e = true → Bal cs → Bal (e :: cs)
  | nest (a b : List Ev) : Bal a → Bal b → Bal (Ev.openI :: (a ++ Ev.closeI :: b))

/-- At positive depth a balanced block is invisible to the scan. -/
theorem scan_hides {l : List Ev} (h : Bal l) :
    ∀ (rest : List Ev) (d : Nat), 0 < d → scan d (l ++ rest) = scan d rest := by
  induction h with
  | nil => intro rest d hd; simp
  | plain e cs he _ ih =>
    intro rest d hd
    rw [List.cons_append, scan_skip d hd e he, ih rest d hd]
  | nest a b _ _ iha ihb =>
    intro rest d hd
    have h1 : (Ev.openI :: (a ++ Ev.closeI :: b)) ++ rest
        = Ev.openI :: (a ++ Ev.closeI :: (b ++ rest)) := by simp
    have e1 : scan d (Ev.openI :: (a ++ Ev.closeI :: (b ++ rest)))
        = scan (d + 1) (a ++ Ev.closeI :: (b ++ rest)) := by simp [scan]
    have e2 : scan (d + 1) (Ev.closeI :: (b ++ rest)) = scan d (b ++ rest) := by
      simp [scan]
    rw [h1, e1, iha (Ev.closeI :: (b ++ rest)) (d + 1) (by omega), e2, ihb rest d hd]

/-- Inserting a balanced isolate before a visible suffix hides its contents,
    including nested paragraph breaks. -/
theorem isolate_hidden {inner : List Ev} (h : Bal inner) (rest : List Ev) :
    scan 0 (Ev.openI :: (inner ++ Ev.closeI :: rest)) = scan 0 rest := by
  have e1 : scan 0 (Ev.openI :: (inner ++ Ev.closeI :: rest))
      = scan 1 (inner ++ Ev.closeI :: rest) := by simp [scan]
  rw [e1, scan_hides h (Ev.closeI :: rest) 1 (by omega)]
  simp [scan]

/-! #### Independent prefix-depth projection -/

/-- Depth transition of one event (saturating close). -/
def depthStep : Nat → Ev → Nat
  | d, Ev.openI => d + 1
  | d, Ev.closeI => d - 1
  | d, Ev.parEnd => d
  | d, Ev.strongR => d
  | d, Ev.strongL => d
  | d, Ev.neutral => d

theorem depthAfter_eq_foldl : ∀ (l : List Ev) (d : Nat),
    depthAfter d l = l.foldl depthStep d := by
  intro l
  induction l with
  | nil => intro d; simp [depthAfter]
  | cons e cs ih =>
    intro d
    cases e <;> simp [depthAfter, depthStep, ih]

/-- Depth before each event of `l`, starting from `d`. -/
def pdepths : Nat → List Ev → List Nat
  | _, [] => []
  | d, e :: cs => d :: pdepths (depthStep d e) cs

/-- The depth before event `k` is the fold of `depthStep` over the first `k`
    events: the prefix depth. -/
theorem pdepths_get : ∀ (l : List Ev) (d k : Nat), k < l.length →
    (pdepths d l)[k]? = some ((l.take k).foldl depthStep d) := by
  intro l
  induction l with
  | nil => intro d k hk; simp at hk
  | cons e cs ih =>
    intro d k hk
    cases k with
    | zero => simp [pdepths]
    | succ k =>
      have hk' : k < cs.length := by simpa using hk
      simpa [pdepths] using ih (depthStep d e) k hk'

/-- Events paired with their prefix depth; keep plain events at depth 0. -/
def selectVis : List Ev → List Nat → List Ev
  | [], _ => []
  | _ :: _, [] => []
  | e :: es, k :: ks => (if isPlain e = true ∧ k = 0 then [e] else []) ++ selectVis es ks

/-- Visible events: plain events whose prefix depth is 0. -/
def visibleOf (d : Nat) (l : List Ev) : List Ev := selectVis l (pdepths d l)

/-- First strong event before a paragraph end in a list of visible events. -/
def firstVisible : List Ev → Option Dir
  | [] => none
  | Ev.openI :: cs => firstVisible cs
  | Ev.closeI :: cs => firstVisible cs
  | Ev.parEnd :: _ => none
  | Ev.strongR :: _ => some Dir.rtl
  | Ev.strongL :: _ => some Dir.ltr
  | Ev.neutral :: cs => firstVisible cs

theorem visibleOf_cons (d : Nat) (e : Ev) (cs : List Ev) :
    visibleOf d (e :: cs)
      = (if isPlain e = true ∧ d = 0 then [e] else []) ++ visibleOf (depthStep d e) cs := by
  simp [visibleOf, pdepths, selectVis]

/-- The depth scan returns the first visible strong event before a visible
    paragraph end, or none, for the independent prefix-depth projection. -/
theorem scan_eq_firstVisible : ∀ (l : List Ev) (d : Nat),
    scan d l = firstVisible (visibleOf d l) := by
  intro l
  induction l with
  | nil => intro d; simp [visibleOf, selectVis, scan, firstVisible]
  | cons e cs ih =>
    intro d
    rw [visibleOf_cons]
    cases e <;> by_cases hd : d = 0 <;> simp [isPlain, depthStep, scan, firstVisible, hd, ih]

theorem scan_zero_eq_firstVisible (l : List Ev) :
    scan 0 l = firstVisible (visibleOf 0 l) :=
  scan_eq_firstVisible l 0

/-- `firstVisible` over neutrals followed by a strong event, a paragraph end or
    nothing. -/
theorem firstVisible_neutrals : ∀ (pre rest : List Ev), (∀ e ∈ pre, e = Ev.neutral) →
    firstVisible (pre ++ Ev.strongR :: rest) = some Dir.rtl ∧
    firstVisible (pre ++ Ev.strongL :: rest) = some Dir.ltr ∧
    firstVisible (pre ++ Ev.parEnd :: rest) = none ∧
    firstVisible pre = none := by
  intro pre rest
  induction pre with
  | nil => intro _; simp [firstVisible]
  | cons e es ih =>
    intro h
    have he : e = Ev.neutral := h e (by simp)
    have ih' := ih (fun x hx => h x (by simp [hx]))
    subst he
    simpa [firstVisible] using ih'

/-! ### Progress -/

/-- A successful decode step of width `w >= 1` that fits strictly decreases the
    remaining bytes and never overshoots. -/
theorem step_decreases (n i w : Nat) (hw : 1 ≤ w) (hfit : i + w ≤ n) :
    n - (i + w) < n - i := by
  omega

/-- Decoder contract: at every position inside the input the decoder fails
    (width 0 in Odin) or returns a width `1 <= w` that fits the remaining span. -/
abbrev DecContract (n : Nat) (dec : Nat → Option Nat) : Prop :=
  ∀ i, i < n → dec i = none ∨ ∃ w, dec i = some w ∧ 1 ≤ w ∧ i + w ≤ n

/-- `ScanRun n dec i k ok j`: a byte-indexed loop started at `i` takes `k`
    iterations, exits normally (`ok`) or on a decode failure, and stops at `j`.
    The loop state (pending run, isolate depth, output offset, flush results)
    does not appear: it never changes how the index advances. -/
inductive ScanRun (n : Nat) (dec : Nat → Option Nat) : Nat → Nat → Bool → Nat → Prop
  | done (i : Nat) : n ≤ i → ScanRun n dec i 0 true i
  | bad (i : Nat) : i < n → dec i = none → ScanRun n dec i 0 false i
  | step (i w k j : Nat) (ok : Bool) :
      i < n → dec i = some w → ScanRun n dec (i + w) k ok j → ScanRun n dec i (k + 1) ok j

/-- Under the contract a step is positive and stays inside the input. -/
theorem step_in_range (n : Nat) (dec : Nat → Option Nat) (hd : DecContract n dec)
    (i w : Nat) (hi : i < n) (hw : dec i = some w) : 1 ≤ w ∧ i + w ≤ n := by
  rcases hd i hi with h | ⟨w', hw', h1, h2⟩
  · rw [hw] at h
    simp at h
  · rw [hw] at hw'
    injection hw' with e
    subst e
    exact ⟨h1, h2⟩

/-- Every scan from a position inside the input terminates. -/
theorem run_exists (n : Nat) (dec : Nat → Option Nat) (hd : DecContract n dec) :
    ∀ (m i : Nat), n - i ≤ m → i ≤ n → ∃ k ok j, ScanRun n dec i k ok j := by
  intro m
  induction m with
  | zero =>
    intro i h _
    exact ⟨0, true, i, ScanRun.done i (by omega)⟩
  | succ m ih =>
    intro i h hi
    by_cases hlt : i < n
    · rcases hd i hlt with hn | ⟨w, hw, h1, h2⟩
      · exact ⟨0, false, i, ScanRun.bad i hlt hn⟩
      · obtain ⟨k, ok, j, hr⟩ := ih (i + w) (by omega) h2
        exact ⟨k + 1, ok, j, ScanRun.step i w k j ok hlt hw hr⟩
    · exact ⟨0, true, i, ScanRun.done i (by omega)⟩

/-- No overshoot, at most one iteration per remaining byte, and normal exit
    ends exactly at the end of the input. -/
theorem run_bounds (n : Nat) (dec : Nat → Option Nat) (hd : DecContract n dec)
    {i k : Nat} {ok : Bool} {j : Nat} (r : ScanRun n dec i k ok j) :
    i ≤ n → (i + k ≤ n ∧ j ≤ n ∧ (ok = true → j = n)) := by
  induction r with
  | done i h =>
    intro hi
    exact ⟨by omega, by omega, fun _ => by omega⟩
  | bad i hlt hn =>
    intro hi
    exact ⟨by omega, by omega, fun h => by simp at h⟩
  | step i w k j ok hlt hw r' ih =>
    intro hi
    have hr := step_in_range n dec hd i w hlt hw
    obtain ⟨a, b, c⟩ := ih (by omega)
    exact ⟨by omega, b, c⟩

/-- Invalid decoding terminates immediately without consuming anything. -/
theorem run_invalid_immediate (n : Nat) (dec : Nat → Option Nat)
    {i k : Nat} {ok : Bool} {j : Nat} (r : ScanRun n dec i k ok j)
    (hlt : i < n) (hn : dec i = none) : k = 0 ∧ ok = false ∧ j = i := by
  cases r with
  | done i' h => exact absurd h (by omega)
  | bad i' _ _ => exact ⟨rfl, rfl, rfl⟩
  | step i' w k' j' ok' _ hw _ =>
    rw [hn] at hw
    exact absurd hw (by simp)

/-- A whole scan from byte 0 terminates in at most `n` iterations and never
    reads past the input. -/
theorem run_terminates_bounded (n : Nat) (dec : Nat → Option Nat) (hd : DecContract n dec) :
    ∃ k ok j, ScanRun n dec 0 k ok j ∧ k ≤ n ∧ j ≤ n := by
  obtain ⟨k, ok, j, r⟩ := run_exists n dec hd n 0 (by omega) (by omega)
  obtain ⟨a, b, c⟩ := run_bounds n dec hd r (by omega)
  exact ⟨k, ok, j, r, by omega, b⟩

/-- Total encoded size of a list of positive widths. -/
def total : List Nat → Nat
  | [] => 0
  | w :: ws => w + total ws

/-- The number of scan steps (one per scalar) is at most the encoded length. -/
theorem len_le_total : ∀ (ws : List Nat), (∀ w ∈ ws, 1 ≤ w) → ws.length ≤ total ws := by
  intro ws
  induction ws with
  | nil => intro _; simp [total]
  | cons a rest ih =>
    intro h
    have ha : 1 ≤ a := h a (by simp)
    have ih' := ih (fun x hx => h x (by simp [hx]))
    simp only [total, List.length_cons]
    omega

end Typography
