/-
  Adapter arithmetic of odin/drawing_window/layout.odin over the Gekko layout package
  (tests/drawing-layout/design.md, "Arithmetic and proof correspondence").

  Scope. Exact natural-number decisions only. A binary64 dimension is the dyadic rational N/D
  (D > 0). The adapter floors the dimension to S = max 1 (floor (N/D)) before Gekko quantizes
  to ticks of 1/256 point, so S is integral and its tick value 256 S is exact. A control joins
  a line when the saturated inner tick fit 256 L <= 256 S - 4096 holds, which is exactly
  (L + 16) D <= N. Visibility and residual positivity use the raw N/D.

  NOT covered: IEEE rounding of residuals, the Odin code, Gekko internals, the host. Those are
  native comparison obligations of tests/drawing-layout/check.py, which joins the keyed vectors
  printed by `main` below against actual Odin output.
-/
set_option linter.unusedVariables false

namespace Adapter

/-- Control widths in enum order: six 56, three 74, four 68, three 54. -/
def widths : List Nat := [56, 56, 56, 56, 56, 56, 74, 74, 74, 68, 68, 68, 68, 54, 54, 54]

/-- The integral fit extent: floor first, at least one point. -/
def surrogate (N D : Nat) : Nat := max 1 (N / D)

/-- Ticks of an integral point extent. Nearest-tick quantization of an integer is exact. -/
def ticksOf (S : Nat) : Nat := 256 * S

/-- Height of `r` wrapped rows of height 30 with gap 6. -/
def rowExtent (r : Nat) : Nat := 30 * r + 6 * (r - 1)

/-- Status top: inset 8 above, the rows, then one gap. -/
def statusTop (r : Nat) : Nat := 8 + rowExtent r + 6

/-- Bottom of the inset column: status top, status height 24 and bottom inset 8. -/
def barBottom (r : Nat) : Nat := statusTop r + 24 + 8

/-- Division sandwich q D <= N < (q + 1) D for q = N / D. -/
theorem div_sandwich : ∀ N D : Nat, 0 < D → N / D * D ≤ N ∧ N < (N / D + 1) * D := by
  intro N D hD
  have e := Nat.div_add_mod N D
  have hr := Nat.mod_lt N hD
  have e1 : N / D * D = D * (N / D) := Nat.mul_comm _ _
  have e2 : (N / D + 1) * D = N / D * D + D := by rw [Nat.add_mul, Nat.one_mul]
  omega

theorem floor_bounds : ∀ N D : Nat, 0 < D → 0 < N → N ≤ 10000000 * D →
    N / D * D ≤ N ∧ N < (N / D + 1) * D ∧ 1 ≤ surrogate N D ∧
      surrogate N D ≤ 10000000 ∧ (N < D → surrogate N D = 1) := by
  intro N D hD hN hM
  have hq : N / D ≤ 10000000 * D / D := Nat.div_le_div_right hM
  have hc : 10000000 * D / D = 10000000 := Nat.mul_div_cancel 10000000 hD
  have hs := div_sandwich N D hD
  refine ⟨hs.1, hs.2, ?_, ?_, ?_⟩
  · unfold surrogate; omega
  · unfold surrogate; omega
  · intro h
    have h0 : N / D = 0 := Nat.div_eq_of_lt h
    unfold surrogate; omega

theorem threshold_iff : ∀ N D T : Nat, 0 < D → 0 < N → N ≤ 10000000 * D → 2 ≤ T →
    (T ≤ surrogate N D ↔ T * D ≤ N) := by
  intro N D T hD hN hM hT
  have hs := div_sandwich N D hD
  have e2 : (N / D + 1) * D = N / D * D + D := by rw [Nat.add_mul, Nat.one_mul]
  unfold surrogate
  constructor
  · intro h
    have h1 : T ≤ N / D := by omega
    have h2 : T * D ≤ N / D * D := Nat.mul_le_mul_right D h1
    omega
  · intro h
    refine Classical.byContradiction (fun hc => ?_)
    have h1 : N / D + 1 ≤ T := by omega
    have h2 : (N / D + 1) * D ≤ T * D := Nat.mul_le_mul_right D h1
    omega

/-- Strict failure strictly below the threshold. -/
theorem threshold_below : ∀ N D T : Nat, 0 < D → 0 < N → N ≤ 10000000 * D → 2 ≤ T →
    N < T * D → ¬ T ≤ surrogate N D := by
  intro N D T hD hN hM hT h hle
  have := (threshold_iff N D T hD hN hM hT).mp hle
  omega

/-- Success at equality. -/
theorem threshold_equal : ∀ N D T : Nat, 0 < D → 0 < N → N ≤ 10000000 * D → 2 ≤ T →
    N = T * D → T ≤ surrogate N D := by
  intro N D T hD hN hM hT h
  exact (threshold_iff N D T hD hN hM hT).mpr (by omega)

/-- Success above. -/
theorem threshold_above : ∀ N D T : Nat, 0 < D → 0 < N → N ≤ 10000000 * D → 2 ≤ T →
    T * D < N → T ≤ surrogate N D := by
  intro N D T hD hN hM hT h
  exact (threshold_iff N D T hD hN hM hT).mpr (by omega)

/-- The surrogate 1 for a tiny positive size can never create a fit (every fit needs T >= 2). -/
theorem surrogate_no_fit : ∀ N D T : Nat, 0 < D → 0 < N → N < D → 2 ≤ T →
    ¬ T ≤ surrogate N D := by
  intro N D T hD hN hlt hT hle
  have h0 : N / D = 0 := Nat.div_eq_of_lt hlt
  unfold surrogate at hle
  omega

theorem ticks_exact : ∀ S : Nat, 1 ≤ S → S ≤ 10000000 →
    ticksOf S = 256 * S ∧ ticksOf S / 256 = S ∧ ticksOf S ≤ 2560000000 ∧
      ticksOf S < 9223372036854775808 := by
  intro S h1 h2
  unfold ticksOf
  omega

theorem fit_iff : ∀ N D L : Nat, 0 < D → 0 < N → N ≤ 10000000 * D → 0 < L →
    (256 * L ≤ 256 * surrogate N D - 4096 ↔ (L + 16) * D ≤ N) := by
  intro N D L hD hN hM hL
  have h := threshold_iff N D (L + 16) hD hN hM (by omega)
  rw [← h]
  omega

theorem flow_edges : ∀ r : Nat, 1 ≤ r → r ≤ 16 →
    rowExtent r = 36 * r - 6 ∧ statusTop r = 8 + 36 * r ∧ barBottom r = 40 + 36 * r ∧
      barBottom r ≤ 616 := by
  intro r h1 h2
  simp only [rowExtent, statusTop, barBottom]
  omega

theorem edge_bounds : ∀ r L Sw Sh : Nat, 1 ≤ r → r ≤ 16 → L ≤ 1082 →
    1 ≤ Sw → Sw ≤ 10000000 → 1 ≤ Sh → Sh ≤ 10000000 →
    8 + L ≤ 1090 ∧ barBottom r ≤ 616 ∧ max Sh (barBottom r) ≤ 10000000 ∧
      256 * max Sh (barBottom r) ≤ 2560000000 ∧ 256 * max Sh (barBottom r) < 4294967296 ∧
      max Sh (barBottom r) < 16777216 ∧ Sw < 16777216 ∧ 256 * Sw < 4294967296 := by
  intro r L Sw Sh h1 h2 hL hw1 hw2 hh1 hh2
  simp only [barBottom, statusTop, rowExtent]
  omega

theorem visible_iff : ∀ E N D : Nat, 0 < D → (256 * E * D ≤ 256 * N ↔ E * D ≤ N) := by
  intro E N D hD
  have h : 256 * E * D = 256 * (E * D) := Nat.mul_assoc 256 E D
  omega

theorem residual_iff : ∀ H B D : Nat,
    (H - B * D = 0 ↔ H ≤ B * D) ∧ (0 < H - B * D ↔ B * D < H) := by
  intro H B D
  omega

/-- The status clamp at width 16 is a residual cutoff with B = 16. -/
theorem status_clamp : ∀ N D : Nat, (0 < N - 16 * D ↔ 16 * D < N) := by
  intro N D
  exact (residual_iff N 16 D).2

/-- The canvas start for r rows is a residual cutoff with B = 40 + 36 r. -/
theorem canvas_clamp : ∀ H D r : Nat, (0 < H - (40 + 36 * r) * D ↔ (40 + 36 * r) * D < H) := by
  intro H D r
  exact (residual_iff H (40 + 36 * r) D).2

/-- The total run of all 16 controls is 1082 (992 of cells plus 15 gaps of 6). -/
theorem total_run : widths.foldl (· + ·) 0 + 6 * (widths.length - 1) = 1082 := by
  decide

/-! ## Executable placement (the same decisions, run by `main`) -/

def fitsB (N D L : Nat) : Bool := decide (256 * L ≤ 256 * surrogate N D - 4096)

theorem fitsB_iff : ∀ N D L : Nat, 0 < D → 0 < N → N ≤ 10000000 * D → 0 < L →
    (fitsB N D L = true ↔ (L + 16) * D ≤ N) := by
  intro N D L hD hN hM hL
  constructor
  · intro h
    exact (fit_iff N D L hD hN hM hL).mp (of_decide_eq_true h)
  · intro h
    exact decide_eq_true ((fit_iff N D L hD hN hM hL).mpr h)

def visibleB (N D E : Nat) : Bool := decide (256 * E * D ≤ 256 * N)

theorem visibleB_iff : ∀ N D E : Nat, 0 < D → (visibleB N D E = true ↔ E * D ≤ N) := by
  intro N D E hD
  constructor
  · intro h
    exact (visible_iff E N D hD).mp (of_decide_eq_true h)
  · intro h
    exact decide_eq_true ((visible_iff E N D hD).mpr h)

structure St where
  row : Nat
  cnt : Nat
  used : Nat
  out : List (Nat × Nat)

/-- One control: the first of a line always starts it; later ones join when the fit holds. -/
def step (N D : Nat) (s : St) (w : Nat) : St :=
  if s.cnt = 0 then
    { row := s.row, cnt := 1, used := w, out := (s.row, 8) :: s.out }
  else
    let L := s.used + 6 + w
    if fitsB N D L then
      { row := s.row, cnt := s.cnt + 1, used := L, out := (s.row, 8 + s.used + 6) :: s.out }
    else
      { row := s.row + 1, cnt := 1, used := w, out := (s.row + 1, 8) :: s.out }

/-- (row, x) of every control in order. -/
def place (N D : Nat) : List (Nat × Nat) :=
  (widths.foldl (step N D) { row := 0, cnt := 0, used := 0, out := [] }).out.reverse

def rowsOf (N D : Nat) : Nat :=
  match (place N D).getLast? with
  | some p => p.1 + 1
  | none => 0

/-! ## Keyed vectors -/

def DEN : Nat := 2 ^ 70

def valid (N : Nat) : Bool := decide (0 < N ∧ N ≤ 10000000 * DEN)

def sumL (xs : List Nat) : Nat := xs.foldl (· + ·) 0

/-- Widths of all 136 contiguous runs including internal gaps. -/
def runs : List Nat :=
  (List.range 16).flatMap fun i =>
    (List.range 16).filterMap fun j =>
      if i ≤ j then some (sumL ((widths.drop i).take (j - i + 1)) + 6 * (j - i)) else none

def extraThresholds : List Nat := [16, 1098, 61, 62, 63, 64, 71, 72, 75, 76, 81, 82]

/-- Fit thresholds L + 16, visibility thresholds L + 8 and the directed extras. -/
def widthThresholds : List Nat :=
  ((runs.flatMap fun L => [L + 16, L + 8]) ++ extraThresholds).eraseDups

def heightThresholds : List Nat := (List.range 16).map fun i => 40 + 36 * (i + 1)

/-- Offsets in units of 1/512: 0, ±1/256, ±1/512, ±1/2, ±1/4. -/
def deltas : List Int := [0, 2, -2, 1, -1, 256, -256, 128, -128]

def ulpOf (V : Nat) : Nat := 2 ^ (Nat.log2 V - 52)

def predOf (V : Nat) : Nat :=
  if V = 2 ^ Nat.log2 V then V - ulpOf V / 2 else V - ulpOf V

def succOf (V : Nat) : Nat := V + ulpOf V

def centerOf (T : Nat) (k : Int) : Nat := Int.toNat ((T : Int) * 512 + k) * 2 ^ 61

def neighbors (V : Nat) : List (String × Nat) := [("p", predOf V), ("c", V), ("s", succOf V)]

def fmtCells (N : Nat) : String :=
  let pl := place N DEN
  let cs := (widths.zip pl).map fun (w, (r, x)) =>
    s!"{r}:{x}:{if visibleB N DEN (x + w) then 1 else 0}"
  String.intercalate "," cs

/-- One keyed vector line. Invalid sizes carry only the key and the size. -/
def emit (key : String) (N H : Nat) : IO Unit := do
  if valid N && valid H then
    let rows := rowsOf N DEN
    let bar := barBottom rows
    let cv := if decide (bar * DEN < H) then 1 else 0
    let sp := if decide (16 * DEN < N) then 1 else 0
    IO.println s!"V|{key}|{N}|{H}|{rows}|{statusTop rows}|{bar}|{cv}|{sp}|{fmtCells N}"
  else
    IO.println s!"I|{key}|{N}|{H}"

def dom : List (String × Nat) :=
  [("sub512", 2 ^ 61), ("tick256", 2 ^ 62), ("one", 2 ^ 70), ("two", 2 * 2 ^ 70),
   ("p23", 2 ^ 23 * 2 ^ 70), ("p23p1", (2 ^ 23 + 1) * 2 ^ 70), ("max", 10000000 * 2 ^ 70)]

def main : IO Unit := do
  let mut n := 0
  IO.println s!"HEADER|adapter-vectors|1|{DEN}"
  for T in widthThresholds do
    for k in deltas do
      for (tag, V) in neighbors (centerOf T k) do
        emit s!"w:{T}:{k}:{tag}" V (720 * DEN)
        n := n + 1
  for W in [1100, 1098, 700, 500, 360, 280, 240, 200, 180, 166, 160, 150, 138, 132, 64] do
    for T in heightThresholds do
      for k in deltas do
        for (tag, V) in neighbors (centerOf T k) do
          emit s!"h:{W}:{T}:{k}:{tag}" (W * DEN) V
          n := n + 1
  for (name, V0) in dom do
    for (tag, V) in neighbors V0 do
      emit s!"dw:{name}:{tag}" V (720 * DEN)
      emit s!"dh:{name}:{tag}" (1100 * DEN) V
      emit s!"db:{name}:{tag}" V V
      n := n + 3
  IO.println s!"END|{n}"

end Adapter

def main : IO Unit := Adapter.main
