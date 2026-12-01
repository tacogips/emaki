/- Integer guide geometry for diagram documents. -/
namespace Emaki.DiagramFormula

def isqrt (n : Nat) : Nat := Nat.sqrt n

theorem isqrt_bounds (n : Nat) :
    isqrt n * isqrt n ≤ n ∧ n < (isqrt n + 1) * (isqrt n + 1) := by
  exact ⟨Nat.sqrt_le n, Nat.lt_succ_sqrt n⟩

def radius (y z : Int) : Nat := isqrt (y * y + z * z).toNat

def cat2 (x y z : Int) : Int :=
  let r := radius y z
  if r = 0 then x else Int.tdiv (x * y) r

def sat2 (x y z : Int) : Int :=
  let r := radius y z
  if r = 0 then 0 else Int.tdiv (x * z) r

theorem cat2_zero_radius (x y z : Int) (h : radius y z = 0) : cat2 x y z = x := by
  simp [cat2, h]

theorem sat2_zero_radius (x y z : Int) (h : radius y z = 0) : sat2 x y z = 0 := by
  simp [sat2, h]

def evalPin (lo value hi : Int) : Int :=
  if value < lo then lo else if value > hi then hi else value

theorem pin_clamped (lo value hi : Int) (h : lo ≤ hi) :
    lo ≤ evalPin lo value hi ∧ evalPin lo value hi ≤ hi := by
  unfold evalPin
  split <;> (try split) <;> omega

def ANGLE_UNIT : Nat := 60000
def FULL_CIRCLE : Nat := 21600000
def TRIG_SCALE : Nat := 1000000
def COORD_SCALE : Nat := 100

/-- Rounded values of sin(0°) through sin(90°), scaled by one million. -/
def sinValues : Array Nat := #[0, 17452, 34899, 52336, 69756, 87156, 104528, 121869, 139173, 156434, 173648, 190809, 207912, 224951, 241922, 258819, 275637, 292372, 309017, 325568, 342020, 358368, 374607, 390731, 406737, 422618, 438371, 453990, 469472, 484810, 500000, 515038, 529919, 544639, 559193, 573576, 587785, 601815, 615661, 629320, 642788, 656059, 669131, 681998, 694658, 707107, 719340, 731354, 743145, 754710, 766044, 777146, 788011, 798636, 809017, 819152, 829038, 838671, 848048, 857167, 866025, 874620, 882948, 891007, 898794, 906308, 913545, 920505, 927184, 933580, 939693, 945519, 951057, 956305, 961262, 965926, 970296, 974370, 978148, 981627, 984808, 987688, 990268, 992546, 994522, 996195, 997564, 998630, 999391, 999848, 1000000]
def sinQuarter (deg : Nat) : Nat := sinValues[deg]?.getD 1000000

/-- Rounded atan(k/64), k = 0..64, in 60000ths of a degree. -/
def atanValues : Array Nat := #[0, 53710, 107395, 161027, 214580, 268030, 321350, 374515, 427501, 480284, 532840, 585145, 637179, 688919, 740345, 791437, 842175, 892541, 942518, 992090, 1041241, 1089957, 1138224, 1186030, 1233363, 1280212, 1326567, 1372420, 1417763, 1462588, 1506890, 1550663, 1593903, 1636606, 1678768, 1720389, 1761465, 1801997, 1841983, 1881425, 1920323, 1958678, 1996493, 2033770, 2070511, 2106721, 2142401, 2177558, 2212194, 2246314, 2279924, 2313028, 2345632, 2377740, 2409360, 2440496, 2471156, 2501344, 2531067, 2560331, 2589143, 2617510, 2645437, 2672932, 2700000]
def atanTable (k : Nat) : Nat := atanValues[k]?.getD 2700000

def quarterInterpolated (a : Nat) : Nat :=
  let d := a / ANGLE_UNIT
  let rem := a % ANGLE_UNIT
  (sinQuarter d * (ANGLE_UNIT - rem) + sinQuarter (d + 1) * rem) / ANGLE_UNIT

def sinFixed (a : Int) : Int :=
  let phase := (a % Int.ofNat FULL_CIRCLE).toNat
  if phase ≤ 5400000 then quarterInterpolated phase
  else if phase ≤ 10800000 then quarterInterpolated (10800000 - phase)
  else if phase ≤ 16200000 then -(Int.ofNat (quarterInterpolated (phase - 10800000)))
  else -(Int.ofNat (quarterInterpolated (21600000 - phase)))

def cosFixed (a : Int) : Int := sinFixed (a + 5400000)

theorem sinFixed_cardinals :
    sinFixed 0 = 0 ∧ sinFixed 5400000 = 1000000 ∧
    sinFixed 10800000 = 0 ∧ sinFixed 16200000 = -1000000 := by
  decide

theorem sinFixed_period (a : Int) : sinFixed (a + 21600000) = sinFixed a := by
  simp [sinFixed, FULL_CIRCLE]

set_option maxRecDepth 4096 in
theorem sinQuarter_le (d : Nat) : sinQuarter d ≤ 1000000 := by
  have ht : ∀ i : Fin 91, sinQuarter i.val ≤ 1000000 := by decide
  by_cases h : d < 91
  · exact ht ⟨d, h⟩
  · have hn : sinValues[d]? = none := Array.getElem?_eq_none (by simp [sinValues]; omega)
    simp [sinQuarter, hn]

theorem quarterInterpolated_le (p : Nat) : quarterInterpolated p ≤ 1000000 := by
  have ha := sinQuarter_le (p / ANGLE_UNIT)
  have hb := sinQuarter_le (p / ANGLE_UNIT + 1)
  have hr : p % ANGLE_UNIT < 60000 := Nat.mod_lt _ (by decide)
  have h1 := Nat.mul_le_mul_right (60000 - p % ANGLE_UNIT) ha
  have h2 := Nat.mul_le_mul_right (p % ANGLE_UNIT) hb
  unfold quarterInterpolated ANGLE_UNIT at *
  apply Nat.div_le_of_le_mul
  omega

theorem sinFixed_bounds (a : Int) : -1000000 ≤ sinFixed a ∧ sinFixed a ≤ 1000000 := by
  let p := (a % Int.ofNat FULL_CIRCLE).toNat
  by_cases h1 : p ≤ 5400000
  · have h := quarterInterpolated_le p
    simp only [sinFixed, show (a % Int.ofNat FULL_CIRCLE).toNat = p by rfl, h1, ite_true]
    omega
  · by_cases h2 : p ≤ 10800000
    · have h := quarterInterpolated_le (10800000 - p)
      simp only [sinFixed, show (a % Int.ofNat FULL_CIRCLE).toNat = p by rfl, h1, h2, ite_false, ite_true]
      omega
    · by_cases h3 : p ≤ 16200000
      · have h := quarterInterpolated_le (p - 10800000)
        simp only [sinFixed, show (a % Int.ofNat FULL_CIRCLE).toNat = p by rfl, h1, h2, h3, ite_false, ite_true]
        simp only [Int.ofNat_eq_natCast]
        omega
      · have h := quarterInterpolated_le (21600000 - p)
        simp only [sinFixed, show (a % Int.ofNat FULL_CIRCLE).toNat = p by rfl, h1, h2, h3, ite_false]
        simp only [Int.ofNat_eq_natCast]
        omega

/-- Interpolate the octant table using an exact rational ratio. -/
def atanOctant (small large : Nat) : Nat :=
  if large = 0 then 0 else
    let scaled := small * 64
    let k := scaled / large
    let rem := scaled % large
    (atanTable k * (large - rem) + atanTable (k + 1) * rem) / large

def atan2Fixed (x y : Int) : Int :=
  let ax := x.natAbs
  let ay := y.natAbs
  let base : Int := if ax ≥ ay then atanOctant ay ax else 5400000 - Int.ofNat (atanOctant ax ay)
  if x ≥ 0 then (if y ≥ 0 then base else -base)
  else if y ≥ 0 then 10800000 - base else base - 10800000

inductive GuideOp where
  | mulDiv | addSub | addDiv | ifElse | abs | at2 | cat2 | cos | max | min
  | mod | pin | sat2 | sin | sqrt | tan | val
  deriving Repr, DecidableEq

inductive GuideArg where
  | lit (v : Int) | var (id : Nat)
  deriving Repr, DecidableEq

structure Guide where
  name : Nat
  op : GuideOp
  a0 : GuideArg
  a1 : GuideArg
  a2 : GuideArg
  deriving Repr, DecidableEq

def evalOp (op : GuideOp) (x y z : Int) : Int :=
  match op with
  | .mulDiv => Int.tdiv (x * y) z
  | .addSub => x + y - z
  | .addDiv => Int.tdiv (x + y) z
  | .ifElse => if x > 0 then y else z
  | .abs => Int.ofNat x.natAbs
  | .at2 => atan2Fixed x y
  | .cat2 => cat2 x y z
  | .cos => Int.tdiv (x * cosFixed y) TRIG_SCALE
  | .max => max x y
  | .min => min x y
  | .mod => isqrt (x*x + y*y + z*z).toNat
  | .pin => evalPin x y z
  | .sat2 => sat2 x y z
  | .sin => Int.tdiv (x * sinFixed y) TRIG_SCALE
  | .sqrt => if x ≤ 0 then 0 else isqrt x.toNat
  | .tan => Int.tdiv (x * sinFixed y) (cosFixed y)
  | .val => x

def builtinVal (id : Nat) (w h : Int) : Option Int :=
  let ss := min w h
  let ls := max w h
  match id with
  | 0 | 1 => some 0
  | 2 | 4 => some w
  | 3 | 5 => some h
  | 6 => some (Int.tdiv w 2)
  | 7 => some (Int.tdiv h 2)
  | 8 => some ss
  | 9 => some ls
  | 10 => some (Int.tdiv ss 2) | 11 => some (Int.tdiv ss 4)
  | 12 => some (Int.tdiv ss 6) | 13 => some (Int.tdiv ss 8)
  | 14 => some (Int.tdiv ss 16) | 15 => some (Int.tdiv ss 32)
  | 16 => some (Int.tdiv w 2) | 17 => some (Int.tdiv w 3)
  | 18 => some (Int.tdiv w 4) | 19 => some (Int.tdiv w 5)
  | 20 => some (Int.tdiv w 6) | 21 => some (Int.tdiv w 8)
  | 22 => some (Int.tdiv w 10) | 23 => some (Int.tdiv w 12)
  | 24 => some (Int.tdiv w 32)
  | 25 => some (Int.tdiv h 2) | 26 => some (Int.tdiv h 3)
  | 27 => some (Int.tdiv h 4) | 28 => some (Int.tdiv h 5)
  | 29 => some (Int.tdiv h 6) | 30 => some (Int.tdiv h 8)
  | 31 => some (Int.tdiv h 10) | 32 => some (Int.tdiv h 12)
  | 33 => some (Int.tdiv h 32)
  | 34 => some 10800000 | 35 => some 5400000 | 36 => some 2700000
  | 37 => some 16200000 | 38 => some 8100000 | 39 => some 13500000
  | 40 => some 18900000 | _ => none

def lookupArg (w h : Int) (env : List (Nat × Int)) : GuideArg → Int
  | .lit v => v
  | .var id => (env.lookup id).getD ((builtinVal id w h).getD 0)

def evalGuides (w h : Int) (avLst : List (Nat × Int)) (gdLst : List Guide) : List (Nat × Int) :=
  gdLst.foldl (fun env g =>
    (g.name, evalOp g.op (lookupArg w h env g.a0) (lookupArg w h env g.a1)
      (lookupArg w h env g.a2)) :: env) avLst

theorem evalGuides_dep_order (w h : Int) (av : List (Nat × Int)) (a b : List Guide) :
    evalGuides w h av (a ++ b) = evalGuides w h (evalGuides w h av a) b := by
  simp [evalGuides, List.foldl_append]

theorem evalGuides_lookup_preserved (w h : Int) (env : List (Nat × Int))
    (gs : List Guide) (id : Nat) (fresh : ∀ g ∈ gs, g.name ≠ id) :
    (evalGuides w h env gs).lookup id = env.lookup id := by
  induction gs generalizing env with
  | nil => rfl
  | cons g rest ih =>
    have hg : g.name ≠ id := fresh g (by simp)
    have hr : ∀ g ∈ rest, g.name ≠ id := by
      intro g mem
      exact fresh g (by simp [mem])
    change (evalGuides w h ((g.name, evalOp g.op (lookupArg w h env g.a0)
      (lookupArg w h env g.a1) (lookupArg w h env g.a2)) :: env) rest).lookup id = _
    rw [ih _ hr]
    have hn : (id == g.name) = false := by simp [Ne.symm hg]
    simp [List.lookup, hn]

end Emaki.DiagramFormula
