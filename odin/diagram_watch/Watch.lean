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

/-- The fixed-width reload (`lc_catalog_admit`): the generation, the descriptor revision and the
    damage serial each need room for one increment below the maximum `W - 1`. -/
def reloadW (l : L) (gen_now : Nat) : L × Bool × Bool :=
  if l.gen + 1 < W ∧ l.dsc + 1 < W ∧ l.demand + 1 < W then reload l gen_now else (l, false, false)

/-- With every counter representable, a reload keeps every counter representable. -/
theorem reloadW_bounded (l : L) (g : Nat) (h1 : l.gen < W) (h2 : l.dsc < W) (h3 : l.demand < W) :
    (reloadW l g).1.gen < W ∧ (reloadW l g).1.dsc < W ∧ (reloadW l g).1.demand < W := by
  unfold reloadW reload
  repeat' split
  all_goals (try dsimp only)
  all_goals (first | omega | (simp_all <;> omega) | simp_all)

/-- A counter at the maximum refuses the reload and changes nothing. -/
theorem reloadW_refuses_at_max (l : L) (g : Nat)
    (h : ¬ (l.gen + 1 < W ∧ l.dsc + 1 < W ∧ l.demand + 1 < W)) :
    reloadW l g = (l, false, false) := by
  unfold reloadW
  rw [ite_eq_right h]

/-! ## Quota with explicit reservations -/

/-- `live` holds committed block charges, `resv` outstanding reservations. -/
structure R where
  limit : Nat
  used : Nat
  live : List Nat
  resv : List Nat

def R.Inv (r : R) : Prop := r.used = r.live.sum + r.resv.sum ∧ r.used ≤ r.limit

inductive RStep : R → R → Prop where
  | reserve (r : R) (c : Nat) (h : r.used + c ≤ r.limit) :
      RStep r { r with used := r.used + c, resv := c :: r.resv }
  | commit (r : R) (pre post : List Nat) (c : Nat) (h : r.resv = pre ++ c :: post) :
      RStep r { r with live := c :: r.live, resv := pre ++ post }
  | rollback (r : R) (pre post : List Nat) (c : Nat) (h : r.resv = pre ++ c :: post) :
      RStep r { r with used := r.used - c, resv := pre ++ post }
  | free (r : R) (pre post : List Nat) (c : Nat) (h : r.live = pre ++ c :: post) :
      RStep r { r with used := r.used - c, live := pre ++ post }
  | refuse (r : R) : RStep r r

theorem rinv_step {r r' : R} (hi : r.Inv) (hs : RStep r r') : r'.Inv := by
  obtain ⟨h1, h2⟩ := hi
  cases hs with
  | reserve c h =>
    refine ⟨?_, ?_⟩
    · show r.used + c = r.live.sum + (c :: r.resv).sum
      simp only [List.sum_cons]
      omega
    · exact h
  | commit pre post c h =>
    rw [h] at h1
    refine ⟨?_, ?_⟩
    · show r.used = (c :: r.live).sum + (pre ++ post).sum
      simp only [List.sum_append, List.sum_cons] at h1 ⊢
      omega
    · exact h2
  | rollback pre post c h =>
    rw [h] at h1
    refine ⟨?_, ?_⟩
    · show r.used - c = r.live.sum + (pre ++ post).sum
      simp only [List.sum_append, List.sum_cons] at h1 ⊢
      omega
    · show r.used - c ≤ r.limit
      omega
  | free pre post c h =>
    rw [h] at h1
    refine ⟨?_, ?_⟩
    · show r.used - c = (pre ++ post).sum + r.resv.sum
      simp only [List.sum_append, List.sum_cons] at h1 ⊢
      omega
    · show r.used - c ≤ r.limit
      omega
  | refuse => exact ⟨h1, h2⟩

inductive RReach : R → Prop where
  | init (limit : Nat) : RReach { limit := limit, used := 0, live := [], resv := [] }
  | step {r r' : R} : RReach r → RStep r r' → RReach r'

theorem rinv_reach {r : R} (h : RReach r) : r.Inv := by
  induction h with
  | init limit => exact ⟨rfl, Nat.zero_le _⟩
  | step _ hs ih => exact rinv_step ih hs

/-- An allocation failure after the reservation refunds the reservation exactly. -/
theorem alloc_failure_rollback (r : R) (c : Nat) (h : r.used + c ≤ r.limit) :
    ∃ r1 r2, RStep r r1 ∧ RStep r1 r2 ∧ r2 = r := by
  refine ⟨_, _, RStep.reserve r c h, RStep.rollback _ [] r.resv c rfl, ?_⟩
  cases r
  simp

/-- A resize holds both blocks at its peak: after the new block is committed `used` includes the
    old charge and the new charge and still fits; the old charge is then released exactly once. -/
theorem resize_peak_held (r : R) (old new : Nat) (pre post : List Nat)
    (h : r.live = pre ++ old :: post) (hf : r.used + new ≤ r.limit) :
    ∃ r1 r2 r3, RStep r r1 ∧ RStep r1 r2 ∧ RStep r2 r3 ∧
      r2.used = r.used + new ∧ r2.used ≤ r.limit ∧ r3.used = r.used + new - old ∧
      r3.live = new :: (pre ++ post) ∧ r3.resv = r.resv := by
  refine ⟨_, _, _, RStep.reserve r new hf, RStep.commit _ [] r.resv new rfl,
    RStep.free _ (new :: pre) post old ?_, rfl, hf, rfl, ?_, rfl⟩
  · simp [h]
  · rfl

/-- A failed resize (reservation refused) leaves the old block and every counter in place. -/
theorem resize_failure_preserves (r : R) : RStep r r := RStep.refuse r

/-! ## Size admission and the quota charge -/

def maxInt : Nat := 9223372036854775807
def maxAlign : Nat := 4096

def sizeAdmitB (size : Int) (used perFile total : Nat) : Bool :=
  decide (0 ≤ size) && decide (size.toNat ≤ perFile) && withinB used total size.toNat

theorem size_admit_iff (size : Int) (used perFile total : Nat) :
    sizeAdmitB size used perFile total = true ↔
      (0 ≤ size ∧ size.toNat ≤ perFile ∧ used + size.toNat ≤ total) := by
  unfold sizeAdmitB withinB
  simp only [Bool.and_eq_true, decide_eq_true_eq]
  omega

/-- A supported alignment is a power of two from 1 to `maxAlign`. -/
def alignOk (a : Nat) : Bool := (List.range 13).any (fun k => a == 2 ^ k)

def alignRow (a : Nat) : Bool :=
  (a != 0 && (a &&& (a - 1)) == 0) == alignOk a

def alignRows : Nat → Bool
  | 0 => true
  | n + 1 => alignRow n && alignRows n

theorem alignRows_all : ∀ n, alignRows n = true → ∀ a, a < n → alignRow a = true := by
  intro n
  induction n with
  | zero => intro _ a h; omega
  | succ n ih =>
    intro h a ha
    simp only [alignRows, Bool.and_eq_true] at h
    by_cases e : a = n
    · rw [e]; exact h.1
    · exact ih h.2 a (by omega)

set_option maxRecDepth 16384 in
theorem alignRows_ok : alignRows 4097 = true := by decide +kernel

/-- The Odin test `a != 0 && a <= MAX_ALIGN && a & (a - 1) == 0` accepts exactly those. -/
theorem align_bit_trick :
    ∀ a : Fin 4097, (a.val ≠ 0 ∧ a.val &&& (a.val - 1) = 0) ↔ alignOk a.val = true := by
  intro a
  have h := alignRows_all 4097 alignRows_ok a.val a.isLt
  simp only [alignRow, beq_iff_eq] at h
  rw [← h]; simp

/-- The charge: `none` for a negative size, an unsupported alignment or an unrepresentable
    allocator length, otherwise `(charged, pad)`. -/
def chargeFor (size align : Int) : Option (Nat × Nat) :=
  if 0 ≤ size ∧ 0 < align ∧ alignOk align.toNat = true then
    if padOf align.toNat + size.toNat ≤ maxInt then
      some (padOf align.toNat + size.toNat, padOf align.toNat)
    else none
  else none

theorem pad_pow2 (a : Nat) (h : ∃ k, a = 2 ^ k) : ∃ j, padOf a = 2 ^ j := by
  by_cases hlt : a < header
  · have hlt' : a < 16 := hlt
    have e : padOf a = 16 := by simp [padOf, header, hlt']
    exact ⟨4, e⟩
  · obtain ⟨k, hk⟩ := h
    have e : padOf a = a := by
      unfold padOf
      rw [ite_eq_right hlt]
    exact ⟨k, e.trans hk⟩

theorem chargeFor_spec (s a : Int) (c p : Nat) (h : chargeFor s a = some (c, p)) :
    0 ≤ s ∧ 0 < a ∧ alignOk a.toNat = true ∧ p = padOf a.toNat ∧ c = p + s.toNat ∧ c ≤ maxInt := by
  unfold chargeFor at h
  split at h
  · rename_i hc
    split at h
    · rename_i hm
      simp only [Option.some.injEq, Prod.mk.injEq] at h
      obtain ⟨h1, h2⟩ := h
      subst h1
      subst h2
      exact ⟨hc.1, hc.2.1, hc.2.2, rfl, rfl, hm⟩
    · simp at h
  · simp at h

theorem chargeFor_complete (s a : Int) (h1 : 0 ≤ s) (h2 : 0 < a) (h3 : alignOk a.toNat = true)
    (h4 : padOf a.toNat + s.toNat ≤ maxInt) :
    chargeFor s a = some (padOf a.toNat + s.toNat, padOf a.toNat) := by
  unfold chargeFor
  have hc : 0 ≤ s ∧ 0 < a ∧ alignOk a.toNat = true := ⟨h1, h2, h3⟩
  rw [ite_eq_left hc, ite_eq_left h4]

/-- `header + (align - 1) + size` representable covers the worst case padding: the charge exists
    and neither checked addition of the Odin code can overflow. -/
theorem chargeFor_worst_case (s a : Int) (h1 : 0 ≤ s) (h2 : 0 < a) (h3 : alignOk a.toNat = true)
    (hf : header + (a.toNat - 1) + s.toNat ≤ maxInt) :
    chargeFor s a = some (padOf a.toNat + s.toNat, padOf a.toNat) := by
  have hp := pad_le a.toNat (by omega)
  have hm : maxInt = 9223372036854775807 := rfl
  have hh : header = 16 := rfl
  apply chargeFor_complete s a h1 h2 h3
  omega

/-- A charge is header-capable, at least the requested alignment and a power of two. -/
theorem chargeFor_pad (s a : Int) (c p : Nat) (h : chargeFor s a = some (c, p)) :
    header ≤ p ∧ a.toNat ≤ p ∧ (∃ j, p = 2 ^ j) := by
  obtain ⟨_, _, h3, hp, _, _⟩ := chargeFor_spec s a c p h
  have hpow : ∃ k, a.toNat = 2 ^ k := by
    unfold alignOk at h3
    simp only [List.any_eq_true, List.mem_range, beq_iff_eq] at h3
    obtain ⟨k, _, hk⟩ := h3
    exact ⟨k, hk⟩
  refine ⟨?_, ?_, ?_⟩
  · rw [hp]; unfold padOf; split <;> omega
  · rw [hp]; unfold padOf; split <;> omega
  · rw [hp]; exact pad_pow2 _ hpow

/-! ## Boundary vectors compared with production Odin

`check.py` extracts these tables and the identical tables of
`odin/diagram_watch/vectors_test.odin` and requires them to be token-for-token equal; the native
test then asserts that the production predicates return the listed values. The theorems below
prove each listed value from the Lean definitions. W - 1 is 18446744073709551615 and the
largest `int` is 9223372036854775807. -/

-- VECTORS within: used, limit, n, expected
def withinVectors : List (Nat × Nat × Nat × Bool) := [
  (0, 0, 0, true),
  (0, 10, 10, true),
  (0, 10, 11, false),
  (10, 10, 0, true),
  (11, 10, 0, false),
  (18446744073709551615, 18446744073709551615, 0, true),
  (18446744073709551615, 18446744073709551615, 1, false),
  (18446744073709551614, 18446744073709551615, 2, false),
  (18446744073709551614, 18446744073709551615, 1, true),
  (0, 18446744073709551615, 18446744073709551615, true),
  (18446744073709551615, 0, 0, false),
  (120, 128, 16, false)
]
-- END VECTORS

theorem withinVectors_ok :
    withinVectors.all (fun (u, l, n, e) => withinB u l n == e) = true := by decide

-- VECTORS due: last, now, interval, expected
def dueVectors : List (Nat × Nat × Nat × Bool) := [
  (0, 0, 0, true),
  (5, 4, 0, false),
  (0, 250, 250, true),
  (0, 249, 250, false),
  (18446744073709551614, 18446744073709551615, 1, true),
  (18446744073709551614, 18446744073709551615, 2, false),
  (18446744073709551615, 18446744073709551615, 0, true),
  (0, 18446744073709551615, 18446744073709551615, true),
  (1, 18446744073709551615, 18446744073709551615, false)
]
-- END VECTORS

theorem dueVectors_ok :
    dueVectors.all (fun (l, n, i, e) => dueB l n i == e) = true := by decide

def succV (x : Nat) : Bool × Nat :=
  match succ? x with
  | some y => (true, y)
  | none => (false, x)

-- VECTORS succ: x, ok, value
def succVectors : List (Nat × Bool × Nat) := [
  (0, true, 1),
  (18446744073709551614, true, 18446744073709551615),
  (18446744073709551615, false, 18446744073709551615)
]
-- END VECTORS

theorem succVectors_ok :
    succVectors.all (fun (x, ok, v) => succV x == (ok, v)) = true := by decide

-- VECTORS size: size, used, per_file, total, expected
def sizeVectors : List (Int × Nat × Nat × Nat × Bool) := [
  (0, 0, 10, 10, true),
  (-1, 0, 10, 10, false),
  (10, 0, 10, 10, true),
  (11, 0, 10, 10, false),
  (5, 6, 10, 10, false),
  (4, 6, 10, 10, true),
  (1, 18446744073709551615, 10, 18446744073709551615, false),
  (0, 18446744073709551615, 10, 18446744073709551615, true),
  (9223372036854775807, 0, 18446744073709551615, 18446744073709551615, true)
]
-- END VECTORS

theorem sizeVectors_ok :
    sizeVectors.all (fun (s, u, p, t, e) => sizeAdmitB s u p t == e) = true := by decide

def chargeV (s a : Int) : Bool × Nat × Nat :=
  match chargeFor s a with
  | some (c, p) => (true, c, p)
  | none => (false, 0, 0)

-- VECTORS charge: size, align, ok, charged, pad
def chargeVectors : List (Int × Int × Bool × Nat × Nat) := [
  (0, 8, true, 16, 16),
  (10, 32, true, 42, 32),
  (5, 16, true, 21, 16),
  (5, 4096, true, 4101, 4096),
  (0, 1, true, 16, 16),
  (1, 0, false, 0, 0),
  (1, 3, false, 0, 0),
  (1, 8192, false, 0, 0),
  (1, -1, false, 0, 0),
  (-1, 8, false, 0, 0),
  (9223372036854775807, 8, false, 0, 0),
  (9223372036854775791, 8, true, 9223372036854775807, 16),
  (9223372036854775792, 8, false, 0, 0),
  (9223372036854771711, 4096, true, 9223372036854775807, 4096),
  (9223372036854771712, 4096, false, 0, 0)
]
-- END VECTORS

theorem chargeVectors_ok :
    chargeVectors.all (fun (s, a, e, c, p) => chargeV s a == (e, c, p)) = true := by decide

/-! ## Ownership with stage, observation aliasing and timer reachability -/

def O.refs (o : O) (x : Nat) : Prop :=
  o.active = some x ∨ o.proposal = some x ∨ o.retired = some x

/-- `o` is the merged-owner state; `stage` marks a staged proposal; `obs` is the observed record,
    which may alias the active or a proposed record; `timer` is true while a timer can still fire
    into the watcher; `destroyed` is set once every owner was released. -/
structure P where
  o : O
  stage : Bool
  obs : Option Nat
  timer : Bool
  destroyed : Bool

def P.init : P := { o := O.init, stage := false, obs := none, timer := false, destroyed := false }

def P.Inv (p : P) : Prop :=
  p.o.Inv ∧
  (∀ x, p.obs = some x → p.o.refs x) ∧
  (p.stage = true → p.o.proposal ≠ none) ∧
  (p.timer = true → p.destroyed = false) ∧
  (p.destroyed = true → ∀ x, ¬ p.o.refs x) ∧
  (p.destroyed = true → p.o.stopped = true)

inductive PStep : P → P → Prop where
  | acquire (p : P) (h1 : p.o.proposal = none) (h2 : p.o.stopped = false) :
      PStep p { p with o := { p.o with proposal := some p.o.next, next := p.o.next + 1 } }
  | stageIt (p : P) (q : Nat) (h : p.o.proposal = some q) :
      PStep p { p with stage := true }
  | reject (p : P) (q : Nat) (h : p.o.proposal = some q) :
      PStep p { p with o := { p.o with proposal := none, freed := q :: p.o.freed }, stage := false,
                       obs := if p.obs = some q then none else p.obs }
  | accept (p : P) (q : Nat) (h : p.o.proposal = some q) (hr : p.o.retired = none)
      (hs : p.stage = true) :
      PStep p { p with o := { p.o with proposal := none, active := some q, retired := p.o.active },
                       stage := false }
  | retire (p : P) (r : Nat) (h : p.o.retired = some r) :
      PStep p { p with o := { p.o with retired := none, freed := r :: p.o.freed },
                       obs := if p.obs = some r then none else p.obs }
  | observeActive (p : P) : PStep p { p with obs := p.o.active }
  | observeProposal (p : P) : PStep p { p with obs := p.o.proposal }
  | arm (p : P) (h : p.destroyed = false) (h2 : p.o.stopped = false) :
      PStep p { p with timer := true }
  | disarm (p : P) : PStep p { p with timer := false }
  | stop (p : P) : PStep p { p with o := { p.o with stopped := true } }
  | destroy (p : P) (h : p.o.stopped = true) (ht : p.timer = false) :
      PStep p { p with o := p.o.torn, stage := false, obs := none, destroyed := true }

theorem pinv_init : P.init.Inv := by
  refine ⟨oinv_init, ?_, ?_, ?_, ?_, ?_⟩ <;> simp [P.init, O.init, O.refs]

theorem pinv_step {p p' : P} (hi : p.Inv) (hs : PStep p p') : p'.Inv := by
  obtain ⟨i0, i1, i2, i3, i4, i5⟩ := hi
  unfold O.refs at i1 i4
  cases hs with
  | acquire h1 h2 =>
    refine ⟨oinv_step i0 (OStep.acquire p.o h1 h2), ?_, ?_, ?_, ?_, ?_⟩ <;> intros <;>
      grind [O.refs]
  | stageIt q h =>
    refine ⟨i0, ?_, ?_, ?_, ?_, ?_⟩ <;> intros <;>
      grind [O.refs]
  | reject q h =>
    refine ⟨oinv_step i0 (OStep.reject p.o q h), ?_, ?_, ?_, ?_, ?_⟩ <;> intros <;>
      grind [O.refs]
  | accept q h hr hs =>
    refine ⟨oinv_step i0 (OStep.accept p.o q h hr), ?_, ?_, ?_, ?_, ?_⟩ <;> intros <;>
      grind [O.refs]
  | retire r h =>
    refine ⟨oinv_step i0 (OStep.retire p.o r h), ?_, ?_, ?_, ?_, ?_⟩ <;> intros <;>
      grind [O.refs]
  | observeActive =>
    refine ⟨i0, ?_, ?_, ?_, ?_, ?_⟩ <;> intros <;>
      grind [O.refs]
  | observeProposal =>
    refine ⟨i0, ?_, ?_, ?_, ?_, ?_⟩ <;> intros <;>
      grind [O.refs]
  | arm h h2 =>
    refine ⟨i0, ?_, ?_, ?_, ?_, ?_⟩ <;> intros <;>
      grind [O.refs]
  | disarm =>
    refine ⟨i0, ?_, ?_, ?_, ?_, ?_⟩ <;> intros <;>
      grind [O.refs]
  | stop =>
    refine ⟨oinv_step i0 (OStep.stop p.o), ?_, ?_, ?_, ?_, ?_⟩ <;> intros <;>
      grind [O.refs]
  | destroy h ht =>
    refine ⟨oinv_step i0 (OStep.destroy p.o h), ?_, ?_, ?_, ?_, ?_⟩ <;> intros <;>
      grind [O.refs, O.torn]

inductive PReach : P → Prop where
  | init : PReach P.init
  | step {p p' : P} : PReach p → PStep p p' → PReach p'

theorem pinv_reach {p : P} (h : PReach p) : p.Inv := by
  induction h with
  | init => exact pinv_init
  | step _ hs ih => exact pinv_step ih hs

/-- A reachable timer precludes freeing the watcher's owners. -/
theorem timer_precludes_free {p : P} (h : PReach p) (ht : p.timer = true) : p.destroyed = false :=
  (pinv_reach h).2.2.2.1 ht

/-- The active owner is never in the release log. -/
theorem active_never_freed {p : P} (h : PReach p) (x : Nat) (hx : p.o.active = some x) :
    x ∉ p.o.freed :=
  (pinv_reach h).1.2.2.2.2.2.2.2.1 x hx

/-- Observing the active record aliases it: the observed reference is the active reference and
    is backed by an owner. -/
theorem observe_aliases_active (p : P) (_hi : p.Inv) (x : Nat) (hx : p.o.active = some x) :
    ∃ p', PStep p p' ∧ p'.obs = some x ∧ p'.o.refs x := by
  refine ⟨{ p with obs := p.o.active }, PStep.observeActive p, hx, ?_⟩
  exact Or.inl hx

/-! Startup recovery and manual reload admission (recovery.odin, `observe` with `force`). -/

/-- What one configured source yields when read. `refused` covers unsafe files, other I/O
    errors, limits and allocation failures. -/
inductive Source where
  | good
  | missing
  | malformed
  | refused
  deriving DecidableEq

def repairable : Source → Bool
  | .missing => true
  | .malformed => true
  | .good => false
  | .refused => false

def safeSource : Source → Bool
  | .refused => false
  | .good => true
  | .missing => true
  | .malformed => true

/-- The builtin baseline replaces the sources only for an opted-in caller, with a repairable
    failure and no refused source anywhere in the set. -/
def recoverB (optIn : Bool) (sources : List Source) : Bool :=
  optIn && sources.any repairable && sources.all safeSource

theorem strict_never_recovers (l : List Source) : recoverB false l = false := by
  simp [recoverB]

theorem refused_anywhere_refuses (o : Bool) (l : List Source) (h : Source.refused ∈ l) :
    recoverB o l = false := by
  have ha : l.all safeSource = false := by
    rw [List.all_eq_false]
    exact ⟨Source.refused, h, by decide⟩
  simp [recoverB, ha]

theorem recovery_needs_cause (l : List Source) (h : recoverB true l = true) :
    ∃ s, s ∈ l ∧ repairable s = true := by
  unfold recoverB at h
  simp only [Bool.true_and, Bool.and_eq_true, List.any_eq_true] at h
  exact h.1

theorem repairable_fallback : recoverB true [.good, .missing] = true := by decide

theorem later_refusal_not_masked : recoverB true [.missing, .refused] = false := by decide

theorem healthy_is_not_recovery : recoverB true [.good] = false := by decide

/-- A proposal follows changed bytes, or any manual request. -/
def proposes (force same : Bool) : Bool := force || !same

theorem forced_proposes (same : Bool) : proposes true same = true := by
  simp [proposes]

theorem unchanged_poll_silent : proposes false true = false := by decide

end Emaki.DiagramWatch
