/- Abstract terminal contracts. Lists of scalars give valid splice boundaries.
   Pixel intervals are half-open, after device rounding. Native input, shaping
   and host ownership require separate production replay. -/
namespace Parity

def splice (doc : List Char) (start stop : Nat) (inserted : List Char) :=
  doc.take start ++ inserted ++ doc.drop stop

theorem reconstruct (protectedText pre old next post : List Char) :
    splice (protectedText ++ pre ++ old ++ post) (protectedText ++ pre).length
      (protectedText ++ pre ++ old).length next = protectedText ++ pre ++ next ++ post := by
  generalize protectedText ++ pre = front
  simp only [splice, List.append_assoc]
  simp

theorem safeSplit (n p s : Nat) (hp : p ≤ n) (hs : s ≤ n - p) :
    p ≤ n - s ∧ p + s ≤ n := by omega

theorem twoRevisions (rev cap : Nat) (h : 2 ≤ cap) :
    rev + 1 + 1 ≤ cap ↔ rev ≤ cap - 2 := by omega

structure Ticket where
  generation : Nat
  revision : Nat
  deriving DecidableEq

def consume (live : Option Ticket) (t : Ticket) :=
  if live = some t then none else live

theorem singleUse (live : Option Ticket) (t : Ticket) :
    consume live t ≠ some t := by
  unfold consume
  split <;> simp_all

theorem restore (saved limit : Nat) :
    min saved limit ≤ limit ∧ (saved ≤ limit → min saved limit = saved) := by omega

def runLeft (a origin : Nat) := a - origin

theorem rebase (a b origin width x : Nat) :
    (x < width ∧ runLeft a origin ≤ x ∧ x < b - origin) ↔
      (origin ≤ origin + x ∧ origin + x < origin + width ∧
       a ≤ origin + x ∧ origin + x < b) := by unfold runLeft; omega

theorem partition (l mid r x : Nat) (hl : l ≤ mid) (hr : mid ≤ r) :
    ((l ≤ x ∧ x < r) ↔ ((l ≤ x ∧ x < mid) ∨ (mid ≤ x ∧ x < r))) ∧
    ¬ ((l ≤ x ∧ x < mid) ∧ (mid ≤ x ∧ x < r)) := by omega

-- Glyphs carry their already classified UTF-8 byte width and cell advance.
inductive Atom where
  | tab
  | replacement
  | glyph (bytes cells : Nat)

def advance (column : Nat) : Atom → Nat × Nat
  | .tab => (4 - column % 4, 4 - column % 4)
  | .replacement => (3, 1)
  | .glyph b w => (b, w)

def expand (column : Nat) : List Atom → List Unit
  | [] => []
  | x :: xs => List.replicate (advance column x).1 () ++
      expand (column + (advance column x).2) xs

def count (s : Nat × Nat) (x : Atom) : Nat × Nat :=
  let a := advance s.2 x
  (s.1 + a.1, s.2 + a.2)

theorem countExact (xs : List Atom) (b c : Nat) :
    (xs.foldl count (b,c)).1 = b + (expand c xs).length := by
  induction xs generalizing b c with
  | nil => simp [expand]
  | cons x xs ih =>
    simp only [List.foldl_cons, count, ih, expand, List.length_append, List.length_replicate]
    omega

theorem fourSegments (prompt left inserted right : List Atom) :
    (right.foldl count (inserted.foldl count (left.foldl count
      (prompt.foldl count (0,0))))).1 =
    (expand 0 (prompt ++ left ++ inserted ++ right)).length := by
  simpa only [List.foldl_append, Nat.zero_add] using
    countExact (prompt ++ left ++ inserted ++ right) 0 0

end Parity

namespace Parity

def shared : List Char → List Char → List Char
  | x :: xs, y :: ys => if x = y then x :: shared xs ys else []
  | _, _ => []

theorem sharedLeft (a b : List Char) : shared a b ++ a.drop (shared a b).length = a := by
  induction a generalizing b with
  | nil => simp [shared]
  | cons x xs ih =>
    cases b with
    | nil => simp [shared]
    | cons y ys =>
      by_cases h : x = y
      · subst y
        simp [shared, ih]
      · simp [shared, h]

theorem symmetric (a b : List Char) : shared a b = shared b a := by
  induction a generalizing b with
  | nil => cases b <;> simp [shared]
  | cons x xs ih =>
    cases b with
    | nil => simp [shared]
    | cons y ys =>
      by_cases h : x = y
      · subst y
        simp only [shared, ↓reduceIte, ih ys]
      · simp [shared, h, Ne.symm h]

def bytes (s : List Char) := (String.ofList s).utf8ByteSize

def vectors : IO Unit := do
  let parts := ["", "a", "é", "ê", "日", "本", "😀", "😁", "́"]
  let words := parts.flatMap fun a => parts.map fun b => a ++ b
  for (a,i) in words.zipIdx do
    for (b,j) in words.zipIdx do
      let pre := shared a.toList b.toList
      let post := shared (a.toList.drop pre.length).reverse (b.toList.drop pre.length).reverse
      IO.println s!"splice {i} {j} {bytes pre} {a.utf8ByteSize - bytes post} {b.utf8ByteSize - bytes post}"

end Parity

namespace Parity

/-- Geometry is measured after the target's integer pixel conversion.
    A nonempty step consumes at most 4096 columns, including the last tail. -/
def stripEnd (a r : Nat) := a + min 4096 (r - a)

theorem stripProgress (a r : Nat) (h : a < r) :
    a < stripEnd a r ∧ stripEnd a r ≤ r ∧
    stripEnd a r - a ≤ 4096 ∧ r - stripEnd a r < r - a := by
  unfold stripEnd
  omega

theorem stripLast (a r : Nat) (h : a ≤ r) :
    stripEnd a r = r ↔ r - a ≤ 4096 := by
  unfold stripEnd
  omega

theorem uniqueStrip (a r x i : Nat) (ha : a ≤ x) (hr : x < r) :
    (a + i*4096 ≤ x ∧ x < stripEnd (a + i*4096) r) ↔ i = (x-a)/4096 := by
  unfold stripEnd
  omega

/-- One token per nonempty upload, in slot order. Vacant and textureless
    slots carry no token. A pin transfers the first remaining owner only. -/
structure Owners where
  pinned : List Nat
  live : List Nat

def pin (cap : Nat) (o : Owners) : Owners :=
  match o.live with
  | [] => o
  | k :: ks => if o.pinned.length < cap then ⟨o.pinned ++ [k], ks⟩ else o

def inventory (o : Owners) := o.pinned ++ o.live

theorem transfer (cap k : Nat) (pins rest : List Nat) (room : pins.length < cap) :
    let o := pin cap ⟨pins, k :: rest⟩
    o.pinned = pins ++ [k] ∧ o.live = rest ∧ o.pinned.length = pins.length + 1 := by
  simp [pin, room]

theorem refusal (cap : Nat) (o : Owners) (full : cap ≤ o.pinned.length) :
    pin cap o = o := by
  cases o with
  | mk pins live =>
    cases live <;> simp [pin, Nat.not_lt.mpr full]

theorem pinInventory (cap : Nat) (o : Owners) :
    inventory (pin cap o) = inventory o := by
  cases o with
  | mk pins live =>
    cases live with
    | nil => rfl
    | cons k ks =>
      by_cases h : pins.length < cap <;> simp [inventory, pin, h]

def drainPrefix (cap : Nat) (o : Owners) : Nat → Owners
  | 0 => o
  | n+1 => pin cap (drainPrefix cap o n)

theorem partialRefusal (cap n : Nat) (o : Owners) (unique : (inventory o).Nodup) :
    inventory (drainPrefix cap o n) = inventory o ∧
    (inventory (drainPrefix cap o n)).Nodup := by
  induction n with
  | zero => exact ⟨rfl, unique⟩
  | succ n ih => simpa only [drainPrefix, pinInventory] using ih

end Parity

namespace Parity

def stripVectors : IO Unit := do
  for a in [0, 1, 37, 268427263] do
    for n in [0, 1, 4095, 4096, 4097, 8191, 8192, 8193] do
      IO.println s!"strip edge {a} {n} {stripEnd a (a+n)}"
  for cap in [1:5] do
    for held in [:cap+1] do
      for count in [:6] do
        let o := drainPrefix cap ⟨List.replicate held 9, (List.range count).map Nat.succ⟩ count
        let ids := fun (xs : List Nat) => xs.foldl (fun x y => 10*x+y) 0
        IO.println s!"strip pins {cap} {held} {count} {ids o.pinned} {ids o.live}"

end Parity

namespace Parity

-- One finite timestamp bucket, after the nil and stale event guards.
def recordTied (seen : List Nat) (id : Nat) : List Nat × Bool :=
  if id ∈ seen ∨ seen.length ≥ 32 then (seen, false) else (id :: seen, true)

theorem tiedPreserved (seen : List Nat) (id : Nat) (rest : List Nat)
    (spent : id ∈ seen) :
    id ∈ rest.foldl (fun s k => (recordTied s k).1) seen := by
  induction rest generalizing seen with
  | nil => exact spent
  | cons k ks ih =>
    simp only [List.foldl_cons]
    apply ih
    unfold recordTied
    split <;> simp [spent]

theorem tiedNoRedelivery (seen : List Nat) (id : Nat) (rest : List Nat)
    (accepted : (recordTied seen id).2 = true) :
    let final := rest.foldl (fun s k => (recordTied s k).1) (recordTied seen id).1
    recordTied final id = (final, false) := by
  have spent : id ∈ (recordTied seen id).1 := by
    unfold recordTied at *
    split <;> simp_all
  have h := tiedPreserved _ _ rest spent
  exact ite_eq_left (Or.inl h)

theorem tiedCapacity (seen : List Nat) (id : Nat) (h : seen.length ≤ 32) :
    (recordTied seen id).1.length ≤ 32 := by
  unfold recordTied
  split
  · exact h
  · simp only [List.length_cons]
    omega

end Parity

namespace Parity

-- Raw session_replace, after non-document input handling. These fields
-- exclude native key provenance, Vim prefixes and pending IME cleanup.
structure Editable where
  text : List UInt8
  prompt : Nat
  anchor : Nat
  head : Nat
  revision : Nat
  history : List (List UInt8)
  browsing : Option (Nat × List UInt8)

inductive EditOutcome where
  | rejected | overflow | allocation | applied
  deriving DecidableEq

def replaceTail (s : Editable) (lo hi cap : Nat) (ins : List UInt8)
    (permitted boundaries valid allocated : Bool) : EditOutcome × Editable :=
  if permitted ∧ s.prompt ≤ lo ∧ lo ≤ hi ∧ hi ≤ s.text.length ∧ boundaries ∧ valid then
    if s.revision < cap then
      if allocated then
        (.applied, { s with text := s.text.take lo ++ ins ++ s.text.drop hi,
                            anchor := lo + ins.length, head := lo + ins.length,
                            revision := s.revision + 1, browsing := none })
      else (.allocation, s)
    else (.overflow, s)
  else (.rejected, s)

theorem rejectedPreservesEdit (s : Editable) (lo hi cap : Nat) (ins : List UInt8)
    (p b v alloc : Bool)
    (rejected : (replaceTail s lo hi cap ins p b v alloc).1 ≠ .applied) :
    (replaceTail s lo hi cap ins p b v alloc).2 = s := by
  unfold replaceTail at *
  split <;> simp_all
  split <;> simp_all
  split <;> simp_all

theorem editAdvancesOnce (s : Editable) (lo hi cap : Nat) (ins : List UInt8)
    (p b v alloc : Bool)
    (ok : (replaceTail s lo hi cap ins p b v alloc).1 = .applied) :
    let dst := (replaceTail s lo hi cap ins p b v alloc).2
    dst.revision = s.revision + 1 ∧ dst.revision ≤ cap ∧
      dst.anchor = dst.head ∧ dst.history = s.history ∧ dst.browsing = none ∧
      dst.text.take s.prompt = s.text.take s.prompt := by
  unfold replaceTail at *
  split <;> simp_all
  split <;> simp_all
  split <;> simp_all
  have limit : s.revision + 1 ≤ cap := by omega
  have front : s.prompt ≤ lo := by omega
  have hlen : s.prompt ≤ (s.text.take lo).length := by simp; omega
  simp only [limit, true_and]
  rw [List.take_append_of_le_length hlen, List.take_take, Nat.min_eq_left front]

end Parity

namespace Parity

-- Saturate by attempting every delivery through recordTied. Never construct
-- an unreachable bucket with 33 members. Probe each prior identity and a fresh one.
def admissionVectors : IO Unit := do
  for n in [0, 1, 31, 32, 33] do
    let seen := (List.range n).foldl (fun s k => (recordTied s k).1) []
    for probe in List.range (n + 1) do
      let (final, accepted) := recordTied seen probe
      let ids := String.join (final.map fun k => s!" {k}")
      IO.println s!"tied {n} {probe} {accepted} {final.length}{ids}"
  let cap : Nat := 2^64 - 1
  for cmd in ["run", "cd"] do
    for rev in [0, 1, cap-3, cap-2, cap-1, cap] do
      -- Use the unbounded side of twoRevisions to check Odin's subtraction.
      let issued := decide (rev + 1 + 1 ≤ cap)
      let submitted := if issued then rev + 1 else rev
      let completed := if issued then submitted + 1 else submitted
      IO.println s!"revision {cmd} {rev} {issued} {submitted} {completed}"

end Parity

namespace Parity

-- In the same order as row_matches_layout. Distinct UTF-8 controls of
-- lengths one, two and three all render as a single replacement.
def rowVectors : IO Unit := do
  let parts : List (List Atom) :=
    [[], [.glyph 1 1], [.glyph 3 2], [.tab], [.glyph 2 0],
     [.replacement], [.replacement], [.replacement]]
  let mut i := 0
  for prompt in parts do
    for left in parts do
      for inserted in parts do
        for right in parts do
          let n := (expand 0 (prompt ++ left ++ inserted ++ right)).length
          let bounds := [0, 1, n - 1, n, n + 1]
          let flags := String.join (bounds.map fun b => if n ≤ b then "1" else "0")
          IO.println s!"row {i} {n} {flags}"
          i := i + 1

end Parity

namespace Parity

def geometryVectors : IO Unit := do
  for limit in [0, 1, 7] do
    for saved in [0, 1, limit-1, limit, limit+1] do
      IO.println s!"strip restore {limit} {saved} {min saved limit}"
  for width in [1, 4095, 4096, 4097, 262143, 262144, 262145] do
    let origin := 17
    let hi := origin + width
    for a in [0, origin-1, origin, hi-1] do
      for b in [hi, hi+1] do
        let probes := [0, 1, width-1, width, width+1]
        let flags := String.join (probes.map fun x =>
          if x < width ∧ a ≤ origin+x ∧ origin+x < b then "1" else "0")
        IO.println s!"strip rebase {width} {a} {b} {flags}"
    for b in [origin+1, max (origin+1) (hi-1)] do
      let flags := String.join ([0, 1, width-1, width, width+1].map fun x =>
        if x < width ∧ origin+x < b then "1" else "0")
      IO.println s!"strip rebase {width} 0 {b} {flags}"
  for scale in [1, 2] do
    for l in [0, 1, 37] do
      for w in [0, 1, 4095, 4096, 4097, 8191, 8192] do
        let r := l+w
        let mid := stripEnd l r
        let probes := [0, l, mid-1, mid, mid+1, r-1, r, r+1]
        let flags := String.join (probes.map fun x =>
          if l ≤ x ∧ x < mid then "L" else if mid ≤ x ∧ x < r then "R" else "-")
        IO.println s!"strip partition {scale} {l} {w} {flags}"

end Parity
