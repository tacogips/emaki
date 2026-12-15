/-
  Watch.lean: the mathematical contract of the arithmetic and ownership decisions of
  `odin/diagram_watch` (admission.odin, quota.odin, watcher.odin) and of the lifecycle rule
  `lc_catalog_reloaded` (odin/diagram_window/watch.odin).

  Scope. Every statement is over `Nat` (no machine words): the fixed-width Odin predicates are
  the guards below, which never form a sum that could exceed the width. `W` is 2^64.

  Proved here
  * `within_iff`: `used <= limit && n <= limit - used` is exactly `used + n <= limit`;
    `naive_wraps` shows the unguarded sum modulo `W` is not equivalent (a wrapped sum is small).
  * `succ` is exact below the maximum and refused at it (`succ_exact`, `succ_refuses`).
  * `due_iff`: elapsed admission `last <= now && interval <= now - last` is exactly
    `last + interval <= now`; a backward sample is never due (`backward_not_due`).
  * `pad_le`, `charge_covers`: the padding of a quota block (`max align 16`) never exceeds
    `header + (align - 1)`, so both checked additions of the design cover the worst case.
  * The quota model `Q` / `Step`: `used` equals the sum of the live charges and never exceeds
    the limit across allocation (guard `used + c <= limit`), refused allocation (nothing
    changes), free (refunds exactly the live charge, no underflow) and resize (admitted at peak
    while the old block is live; the old charge is released once after the copy)
    (`inv_step`, `inv_reach`, `free_refunds`, `peak_refuses`).
  * The owner model `O` / `OStep`: by induction over acquire, reject, accept, retire, stop and
    destroy every occupied slot holds a distinct live owner, an owner is released at most once and
    never while referenced, the active owner is never released by a failure, and a successful
    transfer retires the previous active owner exactly once after detachment (`oinv_reach`,
    `accept_retires_previous`, `reject_keeps_active`).
  * The lifecycle rule `Reload`: refusal changes nothing, success advances the generation by
    exactly one and the descriptor and damage counters by one, keeps `ack <= demand` and keeps
    outstanding damage covered by a request, a deferral or a suspension (`reload_*`).

  NOT covered: allocator behaviour, file system atomicity, AppKit scheduling and the
  correspondence of this model with the Odin code. The native tests compare the Odin decisions
  with these statements at zero, exact limits, one over and the integer maxima.

  No `sorry`, no `admit`, no `axiom`.
-/

namespace Emaki.DiagramWatch

def W : Nat := 18446744073709551616

/-! ## Checked arithmetic -/

/-- The fixed-width guard: no sum is formed. -/
def withinB (used limit n : Nat) : Bool := decide (used ≤ limit) && decide (n ≤ limit - used)

theorem within_iff (used limit n : Nat) :
    withinB used limit n = true ↔ used + n ≤ limit := by
  unfold withinB
  simp only [Bool.and_eq_true, decide_eq_true_eq]
  omega

/-- A sum reduced modulo the word size is not the mathematical sum: the unguarded check
    `(used + n) % W <= limit` accepts a request that does not fit. -/
theorem naive_wraps :
    ∃ used limit n : Nat, used < W ∧ limit < W ∧ n < W ∧
      (used + n) % W ≤ limit ∧ ¬ (used + n ≤ limit) :=
  ⟨W - 1, 0, 1, by decide, by decide, by decide, by decide, by decide⟩

def succ? (x : Nat) : Option Nat := if x + 1 < W then some (x + 1) else none

theorem succ_exact (x : Nat) (h : x + 1 < W) : succ? x = some (x + 1) := by
  unfold succ?
  simp [h]

theorem succ_refuses : succ? (W - 1) = none := by
  unfold succ?
  decide

def dueB (last now interval : Nat) : Bool := decide (last ≤ now) && decide (interval ≤ now - last)

theorem due_iff (last now interval : Nat) :
    dueB last now interval = true ↔ last + interval ≤ now := by
  unfold dueB
  simp only [Bool.and_eq_true, decide_eq_true_eq]
  omega

theorem backward_not_due (last now interval : Nat) (h : now < last) :
    dueB last now interval = false := by
  unfold dueB
  simp only [Bool.and_eq_false_iff, decide_eq_false_iff_not]
  omega

/-! ## Quota charges -/

def header : Nat := 16

def padOf (a : Nat) : Nat := if a < header then header else a

theorem pad_le (a : Nat) (_h : 1 ≤ a) : padOf a ≤ header + (a - 1) := by
  unfold padOf header
  split <;> omega

/-- Both checked additions of `header + (align - 1) + size` cover the worst case padding. -/
theorem charge_covers (a size limit : Nat) (h : 1 ≤ a) (hf : header + (a - 1) + size ≤ limit) :
    padOf a + size ≤ limit := by
  have := pad_le a h
  omega

/-! ## Quota allocator model -/

structure Q where
  limit : Nat
  used : Nat
  blocks : List Nat

def Q.Inv (q : Q) : Prop := q.used = q.blocks.sum ∧ q.used ≤ q.limit

inductive Step : Q → Q → Prop where
  | alloc (q : Q) (c : Nat) (h : q.used + c ≤ q.limit) :
      Step q { q with used := q.used + c, blocks := c :: q.blocks }
  | refuse (q : Q) : Step q q
  | free (q : Q) (pre post : List Nat) (c : Nat) (h : q.blocks = pre ++ c :: post) :
      Step q { q with used := q.used - c, blocks := pre ++ post }
  | resize (q : Q) (pre post : List Nat) (old new : Nat) (h : q.blocks = pre ++ old :: post)
      (hf : q.used + new ≤ q.limit) :
      Step q { q with used := q.used - old + new, blocks := new :: (pre ++ post) }

theorem inv_step {q q' : Q} (hi : q.Inv) (hs : Step q q') : q'.Inv := by
  obtain ⟨h1, h2⟩ := hi
  cases hs with
  | alloc c h =>
    refine ⟨?_, ?_⟩
    · show q.used + c = (c :: q.blocks).sum
      simp only [List.sum_cons]
      omega
    · show q.used + c ≤ q.limit
      exact h
  | refuse => exact ⟨h1, h2⟩
  | free pre post c h =>
    rw [h] at h1
    simp only [List.sum_append, List.sum_cons] at h1
    refine ⟨?_, ?_⟩
    · show q.used - c = (pre ++ post).sum
      simp only [List.sum_append]
      omega
    · show q.used - c ≤ q.limit
      omega
  | resize pre post old new h hf =>
    rw [h] at h1
    simp only [List.sum_append, List.sum_cons] at h1
    refine ⟨?_, ?_⟩
    · show q.used - old + new = (new :: (pre ++ post)).sum
      simp only [List.sum_cons, List.sum_append]
      omega
    · show q.used - old + new ≤ q.limit
      omega

inductive QReach : Q → Prop where
  | init (limit : Nat) : QReach { limit := limit, used := 0, blocks := [] }
  | step {q q' : Q} : QReach q → Step q q' → QReach q'

theorem inv_reach {q : Q} (h : QReach q) : q.Inv := by
  induction h with
  | init limit => exact ⟨rfl, Nat.zero_le _⟩
  | step _ hs ih => exact inv_step ih hs

/-- Free refunds exactly the live charge: the previous total is the new total plus the charge. -/
theorem free_refunds {q : Q} (hi : q.Inv) (pre post : List Nat) (c : Nat)
    (h : q.blocks = pre ++ c :: post) : q.used - c + c = q.used := by
  obtain ⟨h1, _⟩ := hi
  rw [h] at h1
  simp only [List.sum_append, List.sum_cons] at h1
  omega

/-- A resize is admitted against the peak (`used` still includes the old block): a request that
    would fit only after refunding the old block is refused. -/
theorem peak_refuses (used limit new : Nat) (h : ¬ used + new ≤ limit) :
    withinB used limit new = false := by
  cases hb : withinB used limit new
  · rfl
  · exact absurd ((within_iff used limit new).mp hb) h

/-! ## Ownership of merged candidates -/

/-- Slots hold owner identities. `freed` is the release log; `next` is the fresh-identity
    counter. -/
structure O where
  active : Option Nat
  proposal : Option Nat
  retired : Option Nat
  freed : List Nat
  next : Nat
  stopped : Bool

def O.init : O := { active := none, proposal := none, retired := none, freed := [], next := 0, stopped := false }

/-- Identities currently referenced by a slot. -/
def O.owned (o : O) : List Nat := o.active.toList ++ o.proposal.toList ++ o.retired.toList

/-- The state after teardown releases every referenced identity. -/
def O.torn (o : O) : O :=
  { active := none, proposal := none, retired := none, freed := o.owned ++ o.freed,
    next := o.next, stopped := o.stopped }

inductive OStep : O → O → Prop where
  | acquire (o : O) (h1 : o.proposal = none) (h2 : o.stopped = false) :
      OStep o { o with proposal := some o.next, next := o.next + 1 }
  | reject (o : O) (p : Nat) (h : o.proposal = some p) :
      OStep o { o with proposal := none, freed := p :: o.freed }
  | accept (o : O) (p : Nat) (h : o.proposal = some p) (hr : o.retired = none) :
      OStep o { o with proposal := none, active := some p, retired := o.active }
  | retire (o : O) (r : Nat) (h : o.retired = some r) :
      OStep o { o with retired := none, freed := r :: o.freed }
  | stop (o : O) : OStep o { o with stopped := true }
  | destroy (o : O) (h : o.stopped = true) :
      OStep o o.torn

/-- Every identity in a slot or in the release log is below `next`, the slots are pairwise
    distinct, an identity is never both referenced and released, and nothing is released twice. -/
def O.Inv (o : O) : Prop :=
  (∀ x, o.active = some x → x < o.next) ∧
  (∀ x, o.proposal = some x → x < o.next) ∧
  (∀ x, o.retired = some x → x < o.next) ∧
  (∀ x, x ∈ o.freed → x < o.next) ∧
  (∀ x y, o.active = some x → o.proposal = some y → x ≠ y) ∧
  (∀ x y, o.active = some x → o.retired = some y → x ≠ y) ∧
  (∀ x y, o.proposal = some x → o.retired = some y → x ≠ y) ∧
  (∀ x, o.active = some x → x ∉ o.freed) ∧
  (∀ x, o.proposal = some x → x ∉ o.freed) ∧
  (∀ x, o.retired = some x → x ∉ o.freed) ∧
  o.freed.Nodup

theorem oinv_init : O.init.Inv := by
  unfold O.Inv O.init
  simp

theorem oinv_step {o o' : O} (hi : o.Inv) (hs : OStep o o') : o'.Inv := by
  obtain ⟨a1, a2, a3, a4, d1, d2, d3, f1, f2, f3, nd⟩ := hi
  cases hs with
  | acquire h1 h2 =>
    refine ⟨?_, ?_, ?_, ?_, ?_, ?_, ?_, ?_, ?_, ?_, ?_⟩ <;> simp_all <;> grind
  | reject p h =>
    refine ⟨?_, ?_, ?_, ?_, ?_, ?_, ?_, ?_, ?_, ?_, ?_⟩ <;> simp_all <;> grind
  | accept p h hr =>
    refine ⟨?_, ?_, ?_, ?_, ?_, ?_, ?_, ?_, ?_, ?_, ?_⟩ <;> simp_all <;> grind
  | retire r h =>
    refine ⟨?_, ?_, ?_, ?_, ?_, ?_, ?_, ?_, ?_, ?_, ?_⟩ <;> simp_all <;> grind
  | stop => exact ⟨a1, a2, a3, a4, d1, d2, d3, f1, f2, f3, nd⟩
  | destroy h =>
    refine ⟨?_, ?_, ?_, ?_, ?_, ?_, ?_, ?_, ?_, ?_, ?_⟩ <;>
      simp_all [O.torn, O.owned] <;> grind

inductive OReach : O → Prop where
  | init : OReach O.init
  | step {o o' : O} : OReach o → OStep o o' → OReach o'

theorem oinv_reach {o : O} (h : OReach o) : o.Inv := by
  induction h with
  | init => exact oinv_init
  | step _ hs ih => exact oinv_step ih hs

/-- A rejected candidate never touches the active owner. -/
theorem reject_keeps_active (o : O) (p : Nat) (h : o.proposal = some p) :
    ∃ o', OStep o o' ∧ o'.active = o.active ∧ o'.proposal = none :=
  ⟨_, OStep.reject o p h, rfl, rfl⟩

/-- A successful transfer makes the previous active owner the retired one, exactly once, and
    detaches it from the active slot. -/
theorem accept_retires_previous (o : O) (p : Nat) (h : o.proposal = some p) (hr : o.retired = none) :
    ∃ o', OStep o o' ∧ o'.active = some p ∧ o'.retired = o.active ∧ o'.proposal = none := by
  exact ⟨_, OStep.accept o p h hr, rfl, rfl, rfl⟩

/-! ## Lifecycle rule for a catalog reload -/

structure L where
  gen : Nat
  dsc : Nat
  demand : Nat
  ack : Nat
  req : Bool
  susp : Bool
  deferred : Bool
  live : Bool
  failed : Bool

def L.Inv (l : L) : Prop :=
  l.ack ≤ l.demand ∧ (l.live = true → l.ack < l.demand → l.req = true ∨ l.deferred = true ∨ l.susp = true)

/-- Result of the Odin `lc_catalog_reloaded`: the new state, `accepted` and `want`. -/
def reload (l : L) (gen_now : Nat) : L × Bool × Bool :=
  if l.live = true ∧ l.failed = false ∧ gen_now = l.gen + 1 then
    let l1 := { l with gen := gen_now, dsc := l.dsc + 1, demand := l.demand + 1 }
    if l.susp = true ∨ l.deferred = true then (l1, true, false)
    else ({ l1 with req := true }, true, l.req = false)
  else (l, false, false)

theorem reload_refusal (l : L) (g : Nat) (h : ¬ (l.live = true ∧ l.failed = false ∧ g = l.gen + 1)) :
    reload l g = (l, false, false) := by
  unfold reload
  simp [h]

theorem reload_generation (l : L) (g : Nat) (hl : l.live = true) (hf : l.failed = false)
    (hg : g = l.gen + 1) : (reload l g).1.gen = l.gen + 1 := by
  unfold reload
  by_cases hs : l.susp = true ∨ l.deferred = true <;> simp [hl, hf, hg, hs]

theorem reload_preserves_inv (l : L) (g : Nat) (hi : l.Inv) : (reload l g).1.Inv := by
  obtain ⟨h1, h2⟩ := hi
  by_cases hc : l.live = true ∧ l.failed = false ∧ g = l.gen + 1
  · by_cases hs : l.susp = true ∨ l.deferred = true
    · have e : (reload l g).1 = { l with gen := g, dsc := l.dsc + 1, demand := l.demand + 1 } := by
        simp [reload, hc, hs]
      rw [e]
      refine ⟨?_, fun _ _ => ?_⟩
      · show l.ack ≤ l.demand + 1
        omega
      · show l.req = true ∨ l.deferred = true ∨ l.susp = true
        rcases hs with hs | hs
        · exact Or.inr (Or.inr hs)
        · exact Or.inr (Or.inl hs)
    · have e : (reload l g).1 =
          { l with gen := g, dsc := l.dsc + 1, demand := l.demand + 1, req := true } := by
        simp [reload, hc, hs]
      rw [e]
      refine ⟨?_, fun _ _ => ?_⟩
      · show l.ack ≤ l.demand + 1
        omega
      · show true = true ∨ l.deferred = true ∨ l.susp = true
        exact Or.inl rfl
  · have e : (reload l g).1 = l := by
      simp [reload, hc]
    rw [e]
    exact ⟨h1, h2⟩

/-- Acknowledged damage is untouched by a reload. -/
theorem reload_keeps_ack (l : L) (g : Nat) : (reload l g).1.ack = l.ack := by
  unfold reload
  split <;> (try split) <;> simp

end Emaki.DiagramWatch
