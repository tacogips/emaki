-- One fixed cache key. Generation numbers can have gaps from other keys and reads.
namespace Replay

inductive Cell where
  | missing
  | pending (generation : Nat)
  | ready (generation : Nat)
  deriving DecidableEq

structure Cache where
  high : Nat
  cell : Cell
  attempts : Nat
  deriving DecidableEq

inductive Work where
  | start (generation : Nat)
  | withdraw
  | poll (generation : Nat)

-- Successful bitmap, sufficient capacity. Only a current Pending slot reaches upload.
def advance (c : Cache) : Work → Cache
  | .start g =>
    if c.cell = .missing ∧ c.high < g then ⟨g, .pending g, c.attempts⟩ else c
  | .withdraw =>
    match c.cell with
    | .pending _ => { c with cell := .missing }
    | _ => c
  | .poll g =>
    if c.cell = .pending g then { c with cell := .ready g, attempts := c.attempts + 1 }
    else c

def Current (c : Cache) : Prop :=
  ∀ g, c.cell = .pending g ∨ c.cell = .ready g → g = c.high

theorem progress (c : Cache) (h : Current c) (w : Work) :
    Current (advance c w) ∧ c.high ≤ (advance c w).high := by
  cases c with
  | mk n cell a =>
    cases cell <;> cases w <;> simp [Current, advance] at *
    all_goals first | assumption | (split <;> simp_all <;> omega)

theorem history (c : Cache) (h : Current c) (ws : List Work) :
    Current (ws.foldl advance c) ∧ c.high ≤ (ws.foldl advance c).high := by
  induction ws generalizing c with
  | nil => exact ⟨h, Nat.le_refl _⟩
  | cons w ws ih =>
    obtain ⟨hc, hn⟩ := progress c h w
    obtain ⟨hc', hn'⟩ := ih _ hc
    exact ⟨hc', Nat.le_trans hn hn'⟩

-- Arbitrary further withdrawals, issues and completions cannot revive an older slot.
theorem stale_forever (old fresh a : Nat) (lt : old < fresh) (ws : List Work) :
    let c := ws.foldl advance ⟨fresh, .pending fresh, a⟩
    advance c (.poll old) = c ∧ c.cell ≠ .ready old := by
  let c := ws.foldl advance ⟨fresh, .pending fresh, a⟩
  obtain ⟨hc, hn⟩ := history ⟨fresh, .pending fresh, a⟩ (by simp [Current]) ws
  have ne : old ≠ c.high := Nat.ne_of_lt (Nat.lt_of_lt_of_le lt hn)
  have hp : c.cell ≠ .pending old := fun e => ne (hc old (.inl e))
  exact ⟨ite_eq_right hp, fun e => ne (hc old (.inr e))⟩

-- From withdrawal until the first fresh launch, even repeated old polls are inert.
-- After that launch stale_forever covers the entire remaining history.
theorem withdrawn_forever (old a : Nat) (ws : List Work) :
    let c := ws.foldl advance ⟨old, .missing, a⟩
    advance c (.poll old) = c ∧ c.cell ≠ .ready old := by
  induction ws with
  | nil => simp [advance]
  | cons w ws ih =>
    cases w with
    | start fresh =>
      by_cases lt : old < fresh
      · simpa only [List.foldl_cons, advance, lt, and_self, ite_true] using
          stale_forever old fresh a lt ws
      · simpa [advance, lt] using ih
    | withdraw | poll _ => exact ih

theorem reissue (old fresh a : Nat) (lt : old < fresh) :
    let gone := advance ⟨old, .pending old, a⟩ .withdraw
    let next := advance gone (.start fresh)
    advance gone (.poll old) = gone ∧
    advance next (.poll old) = ⟨fresh, .pending fresh, a⟩ ∧
    advance (advance next (.poll old)) (.poll fresh) = ⟨fresh, .ready fresh, a+1⟩ := by
  simp [advance, lt, Nat.ne_of_gt lt]

-- One reusable host slot. Counts are cumulative, even across owner replacement.
inductive Phase where
  | free
  | prepared (leases : Nat)
  | submitted (leases : Nat) (signal : Option Bool)

def held : Phase → Nat
  | .free => 0
  | .prepared n | .submitted n _ => n

def waiting : Phase → Nat
  | .prepared _ => 1
  | _ => 0

def flying : Phase → Nat
  | .submitted _ _ => 1
  | _ => 0

structure Slot where
  id : Nat
  phase : Phase
  made : Nat
  sent : Nat
  aborted : Nat
  retired : Nat
  acquired : Nat
  released : Nat

def empty : Slot := ⟨0, .free, 0, 0, 0, 0, 0, 0⟩

inductive Action where
  | prepare (id leases : Nat)
  | submit (id : Nat)
  | abort (id : Nat)
  | signal (id : Nat) (success : Bool)
  | retire
  | keep

def step (s : Slot) (op : Action) : Slot :=
  match op, s.phase with
  | .prepare i n, .free =>
    if s.id < i then { s with id := i, phase := .prepared n, made := s.made+1,
                               acquired := s.acquired+n } else s
  | .submit i, .prepared n =>
    if i = s.id then { s with phase := .submitted n none, sent := s.sent+1 } else s
  | .abort i, .prepared n =>
    if i = s.id then { s with phase := .free, aborted := s.aborted+1,
                               released := s.released+n } else s
  | .signal i ok, .submitted n none =>
    if i = s.id then { s with phase := .submitted n (some ok) } else s
  | .retire, .submitted n (some _) =>
    { s with phase := .free, retired := s.retired+1, released := s.released+n }
  | _, _ => s

def Balanced (s : Slot) : Prop :=
  s.made = s.aborted + s.sent + waiting s.phase ∧
  s.sent = s.retired + flying s.phase ∧
  s.acquired = s.released + held s.phase

theorem preserves (s : Slot) (h : Balanced s) (op : Action) :
    Balanced (step s op) := by
  rcases s with ⟨i, p, m, t, a, r, got, lost⟩
  cases p with
  | submitted n signal => cases signal <;> cases op <;> simp [step] <;> grind [Balanced, held, waiting, flying]
  | _ => cases op <;> simp [step] <;> grind [Balanced, held, waiting, flying]

theorem conserved (ops : List Action) : Balanced (ops.foldl step empty) := by
  suffices ∀ s, Balanced s → Balanced (ops.foldl step s) from this empty (by simp [Balanced, empty, waiting, flying, held])
  induction ops with
  | nil => exact fun _ h => h
  | cons op ops ih => exact fun s h => ih _ (preserves s h op)

theorem stale_signal (s : Slot) (old : Nat) (lt : old < s.id) (ok : Bool) :
    step s (.signal old ok) = s := by
  rcases s with ⟨i, p, m, t, a, r, got, lost⟩
  change old < i at lt
  cases p with
  | submitted n signal => cases signal <;> simp [step, Nat.ne_of_lt lt]
  | _ => rfl

theorem two_slots (xs ys : List Action) :
    let x := xs.foldl step empty
    let y := ys.foldl step empty
    x.made + y.made = x.aborted + y.aborted + x.retired + y.retired +
      waiting x.phase + waiting y.phase + flying x.phase + flying y.phase ∧
    x.acquired + y.acquired = x.released + y.released + held x.phase + held y.phase := by
  have hx := conserved xs
  have hy := conserved ys
  unfold Balanced at hx hy
  dsimp
  omega

-- One mailbox and the registry's single catalog launch credit.
-- No polling occurs during these owner-thread transitions. The last
-- consumer barrier has already discarded all work for the released source.
structure Credit where
  owner : Option Nat
  blocked : Bool
  dirty : Bool
  deriving DecidableEq

def notify (s : Credit) (known : Bool) : Credit :=
  if known && s.blocked then { s with blocked := false, dirty := true } else s

def unbind (s : Credit) (source refs : Nat) (released known : Bool) : Credit :=
  if released = true ∧ refs = 1 ∧ s.owner = some source then
    notify { s with owner := none } known
  else s

def takeDirty (s : Credit) : Bool × Credit :=
  (s.dirty, { s with dirty := false })

theorem unbind_preserves_credit (s : Credit) (source refs : Nat) (released known : Bool)
    (h : released = false ∨ refs ≠ 1 ∨ s.owner ≠ some source) :
    unbind s source refs released known = s := by
  rcases h with h | h | h <;> simp [unbind, h]

theorem unrelated_unbinds (owner : Nat) (s : Credit) (sources : List Nat)
    (busy : s.owner = some owner) (other : owner ∉ sources) :
    sources.foldl (fun state id => unbind state id 1 true true) s = s := by
  induction sources with
  | nil => rfl
  | cons id ids ih =>
    simp only [List.mem_cons, not_or] at other
    have distinct : s.owner ≠ some id := by simp [busy, other.1]
    simp only [List.foldl_cons, unbind_preserves_credit s id 1 true true
      (Or.inr (Or.inr distinct))]
    exact ih other.2

theorem discard_wakes_once (owner : Nat) (s : Credit)
    (busy : s.owner = some owner) (waiting : s.blocked = true) :
    let freed := unbind s owner 1 true true
    let first := takeDirty freed
    let again := takeDirty (unbind first.2 owner 1 true true)
    freed.owner = none ∧ first.1 = true ∧ again.1 = false ∧ again.2.blocked = false := by
  simp [unbind, notify, takeDirty, busy, waiting]

theorem deferred_wake (owner : Nat) (s : Credit)
    (busy : s.owner = some owner) (waiting : s.blocked = true) :
    let freed := unbind s owner 1 true false
    freed.owner = none ∧ freed.dirty = s.dirty ∧ freed.blocked = true ∧
      notify freed true = unbind s owner 1 true true := by
  simp [unbind, notify, busy, waiting]

end Replay
