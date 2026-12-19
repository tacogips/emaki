namespace Emaki.Workspace

-- Rows are (positive lifetime key, interned title). Zero requests fallback.
def lookup (title : Nat) : List (Nat × Nat) → Nat
  | [] => 0
  | (k,t) :: xs => if title ≠ 0 ∧ t = title then k else lookup title xs

def choose (title : Nat) (rows : List (Nat × Nat)) : Nat :=
  match rows with
  | [] => 0
  | (k,t) :: xs =>
    let hit := lookup title ((k,t) :: xs)
    if hit = 0 then k else hit

theorem lookup_first (q k : Nat) (xs : List (Nat × Nat)) (hq : q ≠ 0) :
    lookup q ((k,q) :: xs) = k := by
  simp [lookup, hq]

theorem lookup_member (q : Nat) (xs : List (Nat × Nat)) (h : lookup q xs ≠ 0) :
    (lookup q xs, q) ∈ xs := by
  induction xs with
  | nil => simp [lookup] at h
  | cons a xs ih =>
    obtain ⟨k,t⟩ := a
    simp only [lookup] at h ⊢
    by_cases e : q ≠ 0 ∧ t = q
    · rw [ite_eq_left e]
      exact List.mem_cons.mpr (Or.inl (by rw [e.2]))
    · rw [ite_eq_right e] at h ⊢
      exact List.mem_cons.mpr (Or.inr (ih h))

theorem lookup_present (q : Nat) (xs : List (Nat × Nat)) (hq : q ≠ 0)
    (positive : ∀ a ∈ xs, a.1 ≠ 0) (found : ∃ k, (k,q) ∈ xs) :
    lookup q xs ≠ 0 := by
  induction xs with
  | nil => simp at found
  | cons a xs ih =>
    obtain ⟨k,t⟩ := a
    by_cases e : t = q
    · simpa [lookup, hq, e] using positive (k,t) (by simp)
    · rw [lookup, ite_eq_right (by simp [e])]
      apply ih
      · intro b hb
        exact positive b (List.mem_cons_of_mem _ hb)
      · obtain ⟨j,hj⟩ := found
        rcases List.mem_cons.mp hj with he | hm
        · exact False.elim (e (congrArg Prod.snd he).symm)
        · exact ⟨j,hm⟩

theorem choose_live (q k t : Nat) (xs : List (Nat × Nat)) :
    choose q ((k,t)::xs) = k ∨
    (choose q ((k,t)::xs),q) ∈ ((k,t)::xs) := by
  simp only [choose]
  split
  · exact Or.inl rfl
  · exact Or.inr (lookup_member _ _ (by assumption))

theorem missing_first (q k t : Nat) (xs : List (Nat × Nat))
    (h : ∀ i, (i,q) ∉ ((k,t)::xs)) : choose q ((k,t)::xs) = k := by
  have z : lookup q ((k,t)::xs) = 0 := by
    apply Classical.byContradiction
    intro hn
    exact h _ (lookup_member _ _ hn)
  simp [choose, z]

-- tier 0 offscreen, 1 overscan, 2 active. Clip is independent.
def mounted (live tier : Nat) : Nat :=
  if live = 1 ∧ (tier = 1 ∨ tier = 2) then 1 else 0

def paint (live tier clip : Nat) : Nat :=
  if mounted live tier = 1 ∧ clip = 1 then 1 else 0

theorem paint_exact (l t c : Nat) :
    paint l t c = 1 ↔ l = 1 ∧ (t = 1 ∨ t = 2) ∧ c = 1 := by
  grind [paint, mounted]

-- Checked against the current registration, even for a captured continuation.
def effective (key selected active live tier : Nat) : Nat :=
  if active = 1 ∧ mounted live tier = 1 ∧ selected = key then key else 0

def route (key requested owner : Nat) : Nat :=
  if requested = key ∧ owner = key then key else 0

theorem keyboard_exact (k q s a l t : Nat) (hk : k ≠ 0) :
    route k q (effective k s a l t) = k ↔
    q = k ∧ a = 1 ∧ l = 1 ∧ (t = 1 ∨ t = 2) ∧ s = k := by
  unfold route effective mounted
  grind

def pointerOwner (held hit : Nat) : Nat := if held = 0 then hit else held

theorem capture_unique (k q held hit : Nat) (h : held ≠ 0)
    (ok : route k q (pointerOwner held hit) ≠ 0) :
    q = held ∧ k = held := by
  unfold route pointerOwner at ok
  grind

-- The native boundary admits only preserved primary-button continuations.
def primaryContinuation (button up held : Nat) : Nat :=
  if button = 0 ∧ (up = 1 ∨ held = 1) then 1 else 0

theorem foreign_never_continues (b u h : Nat) (hb : b ≠ 0) :
    primaryContinuation b u h = 0 := by simp [primaryContinuation, hb]

theorem lost_primary_never_moves (b : Nat) : primaryContinuation b 0 0 = 0 := by
  simp [primaryContinuation]

-- One pane's two slots. Zero is free. The issuer never reuses a serial.
structure Ledger where
  x : Nat
  y : Nat
  xInc : Nat
  yInc : Nat
  issued : Nat
  retired : Nat
  deriving DecidableEq

def unitDebt (x : Nat) : Nat := if x = 0 then 0 else 1
def debt (s : Ledger) : Nat := unitDebt s.x + unitDebt s.y
def maxSerial : Nat := 18446744073709551615

def valid (s : Ledger) : Prop :=
  s.issued = s.retired + debt s ∧ s.x ≤ s.issued ∧ s.y ≤ s.issued ∧
  (s.x = 0 ∨ s.x ≠ s.y) ∧ s.issued ≤ maxSerial ∧
  (s.x = 0 ↔ s.xInc = 0) ∧ (s.y = 0 ↔ s.yInc = 0)

inductive Admission where
  | limit | pressure | issued
  deriving DecidableEq

def admit (s : Ledger) : Admission :=
  if s.issued ≥ maxSerial then .limit
  else if debt s = 2 then .pressure
  else .issued

def pin (s : Ledger) (inc : Nat) : Ledger :=
  if inc = 0 ∨ admit s ≠ .issued then s
  else if s.x = 0 then {s with x := s.issued + 1, xInc := inc, issued := s.issued + 1}
  else if s.y = 0 then {s with y := s.issued + 1, yInc := inc, issued := s.issued + 1}
  else s

def finish (s : Ledger) (ticket : Nat) : Ledger :=
  if ticket = 0 then s
  else if s.x = ticket then {s with x := 0, xInc := 0, retired := s.retired + 1}
  else if s.y = ticket then {s with y := 0, yInc := 0, retired := s.retired + 1}
  else s

theorem empty_valid : valid ⟨0,0,0,0,0,0⟩ := by simp [valid, debt, unitDebt]

theorem pin_valid (s : Ledger) (inc : Nat) (h : valid s) : valid (pin s inc) := by
  unfold pin admit
  repeat' split
  all_goals simp_all [valid, debt, unitDebt] <;> grind

theorem finish_valid (s : Ledger) (t : Nat) (h : valid s) : valid (finish s t) := by
  unfold finish
  repeat' split
  all_goals simp only [valid, debt, unitDebt] at * <;> grind

theorem pin_progress (s : Ledger) (inc : Nat) :
    (pin s inc).issued = s.issued + 1 ↔ inc ≠ 0 ∧ s.issued < maxSerial ∧ debt s < 2 := by
  unfold pin admit debt unitDebt
  grind

theorem limit_exact (s : Ledger) : admit s = .limit ↔ maxSerial ≤ s.issued := by
  unfold admit
  grind

theorem pressure_exact (s : Ledger) :
    admit s = .pressure ↔ s.issued < maxSerial ∧ debt s = 2 := by
  unfold admit
  grind

theorem finish_exact (s : Ledger) (t : Nat) :
    (finish s t).retired = s.retired + 1 ↔ t ≠ 0 ∧ (s.x = t ∨ s.y = t) := by
  unfold finish
  grind

theorem stale (s : Ledger) (t : Nat) (hx : s.x ≠ t) (hy : s.y ≠ t) :
    finish s t = s := by simp [finish, hx, hy]

theorem once (s : Ledger) (t : Nat) (h : valid s) :
    finish (finish s t) t = finish s t := by
  unfold valid at h
  unfold finish
  grind (splits := 30)

inductive Witness where
  | pending | discard | success | failure
  deriving DecidableEq

-- The adapter supplies the observed incarnation after validating the host lifetime,
-- physical slot and sequence. The ledger stores the reserved incarnation per ticket.
def classify (expected observed : Nat) (w : Witness) : Witness :=
  if expected = 0 ∨ observed ≠ expected then .pending else w

def expectedInc (s : Ledger) (ticket : Nat) : Nat :=
  if ticket = 0 then 0
  else if s.x = ticket then s.xInc
  else if s.y = ticket then s.yInc
  else 0

theorem missing_incarnation (s : Ledger) (t : Nat) (hx : s.x ≠ t) (hy : s.y ≠ t) :
    expectedInc s t = 0 := by simp [expectedInc, hx, hy]

theorem pin_records_incarnation (s : Ledger) (inc : Nat) (h : valid s)
    (hi : inc ≠ 0) (ha : admit s = .issued) :
    expectedInc (pin s inc) (s.issued + 1) = inc := by
  unfold pin
  simp only [hi, ha, ne_eq, not_true_eq_false, or_self, ite_false]
  unfold admit at ha
  unfold valid at h
  unfold debt unitDebt at ha
  split <;> simp_all [expectedInc] <;> grind

def settle (s : Ledger) (ticket observed : Nat) (w : Witness) : Ledger :=
  if classify (expectedInc s ticket) observed w = .pending then s else finish s ticket

def acknowledge (s : Ledger) (ticket observed : Nat) (w : Witness) : Bool :=
  decide (classify (expectedInc s ticket) observed w = .success ∧
    (settle s ticket observed w).retired = s.retired + 1)

theorem settle_valid (s : Ledger) (t i : Nat) (w : Witness) (h : valid s) :
    valid (settle s t i w) := by
  unfold settle
  split
  · exact h
  · exact finish_valid s t h

theorem pending_keeps_debt (s : Ledger) (t i : Nat) :
    settle s t i .pending = s := by simp [settle, classify]

theorem mismatch_keeps_debt (s : Ledger) (t i : Nat) (w : Witness)
    (h : i ≠ expectedInc s t) : settle s t i w = s := by simp [settle, classify, h]

theorem stale_incarnation_after_pin (s : Ledger) (inc staleInc : Nat) (w : Witness)
    (h : valid s) (hi : inc ≠ 0) (ha : admit s = .issued) (hs : staleInc ≠ inc) :
    settle (pin s inc) (s.issued + 1) staleInc w = pin s inc := by
  apply mismatch_keeps_debt
  rw [pin_records_incarnation s inc h hi ha]
  exact hs

theorem retirement_exact (s : Ledger) (t i : Nat) (w : Witness) :
    (settle s t i w).retired = s.retired + 1 ↔
    expectedInc s t ≠ 0 ∧ i = expectedInc s t ∧ w ≠ .pending ∧
      t ≠ 0 ∧ (s.x = t ∨ s.y = t) := by
  rw [settle]
  split <;> simp_all [classify, finish_exact] <;> grind

theorem acknowledgement_exact (s : Ledger) (t i : Nat) (w : Witness) :
    acknowledge s t i w = true ↔
    expectedInc s t ≠ 0 ∧ i = expectedInc s t ∧ w = .success ∧
      t ≠ 0 ∧ (s.x = t ∨ s.y = t) := by
  simp [acknowledge, retirement_exact, classify]
  grind

theorem ceiling_boundary :
    let s := Ledger.mk 0 0 0 0 (maxSerial - 1) (maxSerial - 1)
    let p := pin s 7
    let r := settle p maxSerial 7 .success
    p.x = maxSerial ∧ p.xInc = 7 ∧ p.issued = maxSerial ∧
      (settle p maxSerial 8 .success).xInc = 7 ∧
      r.x = 0 ∧ r.xInc = 0 ∧ r.retired = maxSerial ∧
      debt r = 0 ∧ admit r = .limit := by decide

def release (closing permitted released : Nat) (s : Ledger) : Nat :=
  if closing = 1 ∧ permitted = 1 ∧ released = 0 ∧ debt s = 0 then 1 else 0

theorem release_after_last (c p r : Nat) (s : Ledger) (h : valid s) :
    release c p r s = 1 ↔ c = 1 ∧ p = 1 ∧ r = 0 ∧ s.issued = s.retired := by
  unfold valid at h
  unfold release
  split <;> omega

-- Down offers and physical owners carry a positive key and a never-reused token.
structure Capture where
  key : Nat
  token : Nat

def captureMatch (owner : Capture) (key token : Nat) : Bool :=
  decide (key ≠ 0 ∧ token ≠ 0 ∧ owner.key = key ∧ owner.token = token)

def captureReply (offer : Capture) (key token reply : Nat) (current : Bool) :
    Option Capture :=
  if captureMatch offer key token && current && (reply == 1 || reply == 2)
  then some offer else none

theorem capture_reply_exact (offer : Capture) (k t r : Nat) (current : Bool) :
    captureReply offer k t r current = some offer ↔
      k ≠ 0 ∧ t ≠ 0 ∧ offer.key = k ∧ offer.token = t ∧
      current = true ∧ (r = 1 ∨ r = 2) := by
  unfold captureReply
  split <;> simp_all [captureMatch, Bool.and_eq_true, Bool.or_eq_true] <;> grind

def endCapture (owner : Capture) (key token : Nat) : Option Capture :=
  if captureMatch owner key token then none else some owner

theorem stale_terminal_keeps_owner (owner : Capture) (key token : Nat)
    (h : token ≠ owner.token) : endCapture owner key token = some owner := by
  simp [endCapture, captureMatch, Ne.symm h]

-- One pair effect commits both admissions. Geometry produces the three witnesses.
def syntheticPair (current downInside upInside : Bool) (key held : Nat) : Nat :=
  if current && downInside && upInside && decide (key ≠ held) then key else 0

theorem synthetic_pair_exact (c d u : Bool) (k h : Nat) (hk : k ≠ 0) :
    syntheticPair c d u k h = k ↔ c = true ∧ d = true ∧ u = true ∧ k ≠ h := by
  unfold syntheticPair
  split <;> simp_all [Bool.and_eq_true] <;> grind

-- Close, permission and zero debt authorize release. The prerequisites persist
-- across cleanup retries, and a consumed authorization cannot emit again.
def releaseReady (closing permitted released : Nat) (s : Ledger) (bridgeGone : Bool) :
    Nat := if bridgeGone then release closing permitted released s else 0

theorem release_ready_exact (c p r : Nat) (s : Ledger) (gone : Bool) (h : valid s) :
    releaseReady c p r s gone = 1 ↔
      c = 1 ∧ p = 1 ∧ r = 0 ∧ s.issued = s.retired ∧ gone = true := by
  cases gone <;> simp [releaseReady, release_after_last c p r s h]

theorem refused_cleanup_preserves_authorization (c p : Nat) (s : Ledger)
    (auth : release c p 0 s = 1) :
    releaseReady c p 0 s false = 0 ∧ releaseReady c p 0 s true = 1 ∧
      releaseReady c p 1 s true = 0 := by
  rw [show releaseReady c p 0 s true = 1 from auth]
  simp [releaseReady, release]

-- A queue entry's child role is assigned once at receipt. An up can still
-- carry a controller obligation when an earlier terminal already won.
inductive TerminalKind where
  | pending | up | cancel
  deriving DecidableEq

def enqueueTerminal (winner incoming : TerminalKind) : TerminalKind :=
  if winner = .pending then incoming else winner

theorem first_up_beats_loss :
    enqueueTerminal (enqueueTerminal .pending .up) .cancel = .up := by decide

theorem first_loss_beats_up :
    enqueueTerminal (enqueueTerminal .pending .cancel) .up = .cancel := by decide

theorem terminal_winner_sticky (winner incoming : TerminalKind)
    (chosen : winner ≠ .pending) :
    enqueueTerminal winner incoming = winner := by simp [enqueueTerminal, chosen]

structure TerminalPlan where
  childUp : Bool
  childCancel : Bool
  controllerUp : Bool

-- For a controller-only receipt kind is pending and hasUp is true.
def terminalPlan (active : Bool) (interval savedInterval : Nat) (owner receipt : Capture)
    (kind : TerminalKind) (hasUp primary : Bool) : TerminalPlan :=
  let current := active && decide (savedInterval = interval)
  let exact := current && captureMatch owner receipt.key receipt.token
  let childUp := exact && decide (kind = .up)
  ⟨childUp, exact && decide (kind = .cancel),
    current && hasUp && (!primary || decide (owner.key = 0) || childUp)⟩

-- Receipt identity projection for one active interval. Slots 0–63 identify
-- raw Ups, and slot 64 identifies the independent child-loss record.
def cancelSlot : Nat := 64

def appendReceipt (slots : List Nat) (slot : Nat) : List Nat :=
  if slot ≤ cancelSlot ∧ slot ∉ slots then slots ++ [slot] else slots

def receiptSlots (slots : List Nat) (lossEligible : Bool) (rawUp : Option Nat) : List Nat :=
  let afterLoss := if lossEligible then appendReceipt slots cancelSlot else slots
  match rawUp with
  | some raw => if raw < cancelSlot then appendReceipt afterLoss raw else afterLoss
  | none => afterLoss

def validReceiptSlots (slots : List Nat) : Prop :=
  slots.Nodup ∧ ∀ slot ∈ slots, slot ≤ cancelSlot

theorem appendReceipt_valid (slots : List Nat) (slot : Nat) (valid : validReceiptSlots slots) :
    validReceiptSlots (appendReceipt slots slot) := by
  obtain ⟨unique, bounded⟩ := valid
  by_cases fresh : slot ≤ cancelSlot ∧ slot ∉ slots
  · simp [appendReceipt, fresh, validReceiptSlots, List.nodup_append, unique]
    refine ⟨fun a mem eq => fresh.2 (eq ▸ mem), ?_⟩
    intro n member
    rcases member with old | equal
    · exact bounded n old
    · subst n
      exact fresh.1
  · simpa [appendReceipt, fresh, validReceiptSlots] using And.intro unique bounded

theorem receiptSlots_valid (slots : List Nat) (lossEligible : Bool) (rawUp : Option Nat)
    (valid : validReceiptSlots slots) :
    validReceiptSlots (receiptSlots slots lossEligible rawUp) := by
  cases lossEligible <;> cases rawUp <;>
    simp only [receiptSlots, Bool.false_eq_true, ite_false, ite_true]
  all_goals first | exact valid | exact appendReceipt_valid _ _ valid |
    split <;> first
      | exact appendReceipt_valid _ _ (appendReceipt_valid _ _ valid)
      | exact appendReceipt_valid _ _ valid
      | exact valid

theorem receiptSlots_capacity (slots : List Nat) (valid : validReceiptSlots slots) :
    slots.length ≤ 65 := by
  have subset : slots ⊆ List.range 65 := by
    intro slot mem
    have bound := valid.2 slot mem
    exact List.mem_range.mpr (by simpa [cancelSlot] using Nat.lt_succ_of_le bound)
  simpa using valid.1.length_le_of_subset subset

theorem duplicate_raw_up_keeps_first (slots : List Nat) (raw : Nat) (queued : raw ∈ slots) :
    receiptSlots slots false (some raw) = slots := by
  simp [receiptSlots, appendReceipt, queued]

theorem foreign_loss_precedes_new_up (slots : List Nat) (raw : Nat)
    (foreign : raw ≠ 0) (valid : raw < cancelSlot)
    (noLoss : cancelSlot ∉ slots) (newUp : raw ∉ slots) :
    receiptSlots slots true (some raw) = slots ++ [cancelSlot, raw] ∧ raw ≠ 0 := by
  have distinct : raw ≠ cancelSlot := Nat.ne_of_lt valid
  simp [receiptSlots, appendReceipt, noLoss, newUp, distinct, valid, Nat.le_of_lt valid, foreign]

-- The returned code represents the category actually passed to the strip.
-- Raw identity remains on the queue entry and selects its native payload.
def controllerCategory (raw : Nat) : Nat :=
  if raw ≥ cancelSlot then 0 else if raw < 3 then raw + 1 else 4

def rawControllerUp (active : Bool) (interval savedInterval : Nat) (owner receipt : Capture)
    (kind : TerminalKind) (raw : Nat) : TerminalPlan × Nat :=
  let hasUp := kind ≠ .cancel ∧ raw < cancelSlot
  let plan := terminalPlan active interval savedInterval owner receipt
    (if kind = .up ∧ (raw ≠ 0 ∨ ¬hasUp) then .pending else kind) (decide hasUp) (decide (raw = 0))
  (plan, if plan.controllerUp then controllerCategory raw else 0)

theorem loss_only_creates_no_controller_up (active : Bool) (interval savedInterval raw : Nat)
    (owner receipt : Capture) :
    let result := rawControllerUp active interval savedInterval owner receipt .cancel raw
    result.1.controllerUp = false ∧ result.2 = 0 := by
  simp [rawControllerUp, terminalPlan]

theorem foreign_up_dispatch_is_controller_only (raw interval : Nat) (owner receipt : Capture)
    (foreign : raw ≠ 0) (valid : raw < cancelSlot) :
    rawControllerUp true interval interval owner receipt .pending raw =
      (⟨false, false, true⟩, controllerCategory raw) := by
  simp [rawControllerUp, terminalPlan, foreign, valid]

theorem middle_up_has_its_own_category : controllerCategory 2 = 3 := by decide

theorem distinct_other_ups_keep_both_receipts :
    receiptSlots (receiptSlots (receiptSlots [] false (some 3)) false (some 63)) false (some 3) =
      [3, 63] ∧ controllerCategory 3 = 4 ∧ controllerCategory 63 = 4 := by decide

theorem old_interval_inert (a u p : Bool) (i j : Nat) (owner event : Capture)
    (k : TerminalKind) (old : j ≠ i) :
    terminalPlan a i j owner event k u p = ⟨false, false, false⟩ := by
  simp [terminalPlan, old]

theorem replacement_protects_child_and_primary_controller
    (a u : Bool) (i j : Nat) (owner event : Capture) (k : TerminalKind)
    (present : owner.key ≠ 0) (stale : event.token ≠ owner.token) :
    terminalPlan a i j owner event k u true = ⟨false, false, false⟩ := by
  simp [terminalPlan, captureMatch, present, Ne.symm stale]

theorem revoked_child_allows_current_controller_up (i : Nat) (event : Capture)
    (k : TerminalKind) :
    terminalPlan true i i ⟨0,0⟩ event k true true = ⟨false, false, true⟩ := by
  simp [terminalPlan, captureMatch] <;> grind

theorem matching_up_has_both_effects (i : Nat) (owner : Capture)
    (key : owner.key ≠ 0) (token : owner.token ≠ 0) :
    terminalPlan true i i owner owner .up true true = ⟨true, false, true⟩ := by
  simp [terminalPlan, captureMatch, key, token]

theorem matching_cancel_has_only_child_effect (i : Nat) (owner : Capture)
    (key : owner.key ≠ 0) (token : owner.token ≠ 0) :
    terminalPlan true i i owner owner .cancel false true = ⟨false, true, false⟩ := by
  simp [terminalPlan, captureMatch, key, token]

-- The ingress press is distinct from the strip's later provisional capture.
def pressMatches (current receipt : Nat) : Bool :=
  decide (current ≠ 0 ∧ receipt = current)

def observePressEnd (current receipt : Nat) (primaryEnd terminated : Bool) : Bool :=
  terminated || (primaryEnd && pressMatches current receipt)

def offerPress (current candidate : Nat) (terminated hit : Bool) : Bool :=
  pressMatches current candidate && !terminated && hit

theorem matching_end_blocks_offer (p : Nat) (old hit : Bool) (hp : p ≠ 0) :
    offerPress p p (observePressEnd p p true old) hit = false := by
  simp [offerPress, observePressEnd, pressMatches, hp]

theorem stale_end_preserves_offer (p r : Nat) (old hit : Bool) (h : r ≠ p) :
    offerPress p p (observePressEnd p r true old) hit = offerPress p p old hit := by
  simp [observePressEnd, pressMatches, h]

theorem fresh_press_allows_current_hit (p : Nat) (hp : p ≠ 0) :
    offerPress p p false true = true := by
  simp [offerPress, pressMatches, hp]

-- Closing the window disables admission while the lease ledger remains owned.
def admissionOpen (stopped eligible : Bool) : Bool := !stopped && eligible

theorem stopped_admits_nothing (eligible : Bool) :
    admissionOpen true eligible = false := by
  rfl

theorem stopped_draw_keeps_debt (s : Ledger) (inc : Nat) (eligible : Bool) :
    (if admissionOpen true eligible then pin s inc else s) = s := by
  simp [admissionOpen]

theorem stopped_input_is_inert (i j : Nat) (owner event : Capture)
    (kind : TerminalKind) (up primary : Bool) :
    terminalPlan (admissionOpen true true) i j owner event kind up primary =
      ⟨false, false, false⟩ := by
  simp [admissionOpen, terminalPlan]

-- A window blur that cannot advance the interval takes the stop path
-- in the same transition. The receipt payload is immaterial to that decision.
structure InputInterval where
  serial : Nat
  active : Bool
  stopped : Bool
  receipts : List Nat

def intervalLimit (s : InputInterval) (gain : Bool) : Bool :=
  !s.stopped && s.active && !gain && decide (maxSerial ≤ s.serial)

def windowInterval (s : InputInterval) (gain : Bool) : InputInterval :=
  if s.stopped then s
  else if intervalLimit s gain then { s with active := false, stopped := true, receipts := [] }
  else if s.active && !gain then { s with serial := s.serial + 1, active := false }
  else { s with active := gain }

theorem interval_last_successor (q : List Nat) :
    windowInterval ⟨maxSerial - 1, true, false, q⟩ false =
      ⟨maxSerial, false, false, q⟩ := by
  simp [windowInterval, intervalLimit, maxSerial]

theorem interval_ceiling_stops (q : List Nat) :
    intervalLimit ⟨maxSerial, true, false, q⟩ false = true ∧
    windowInterval ⟨maxSerial, true, false, q⟩ false =
      ⟨maxSerial, false, true, []⟩ := by
  simp [windowInterval, intervalLimit]

theorem interval_stopped_is_sticky (s : InputInterval) (gain : Bool)
    (h : s.stopped = true) :
    windowInterval s gain = s ∧ intervalLimit s gain = false := by
  simp [windowInterval, intervalLimit, h]

theorem exhausted_interval_refuses_regain (q : List Nat) (eligible : Bool) :
    let regained := windowInterval (windowInterval ⟨maxSerial, true, false, q⟩ false) true
    admissionOpen regained.stopped eligible = false ∧ regained.active = false ∧
      regained.receipts = [] := by
  rw [(interval_ceiling_stops q).2]
  simp [windowInterval, admissionOpen]

-- Ticket Limit closes admission in the draw transition and preserves the
-- existing ledger for retirement. Pressure preserves admission.
def drawAdmission (s : InputInterval) (l : Ledger) (eligible : Bool) (inc : Nat) :
    InputInterval × Ledger :=
  if !admissionOpen s.stopped (eligible && decide (inc ≠ 0)) then (s, l)
  else
    match admit l with
    | .limit => ({ s with active := false, stopped := true, receipts := [] }, l)
    | .pressure => (s, l)
    | .issued => (s, pin l inc)

theorem ticket_limit_stops (s : InputInterval) (l : Ledger) (inc : Nat)
    (hs : s.stopped = false) (hi : inc ≠ 0) (hl : admit l = .limit) :
    drawAdmission s l true inc =
      ({ s with active := false, stopped := true, receipts := [] }, l) := by
  simp [drawAdmission, admissionOpen, hs, hi, hl]

theorem ticket_pressure_preserves_admission (s : InputInterval) (l : Ledger)
    (eligible : Bool) (inc : Nat) (hl : admit l = .pressure) :
    drawAdmission s l eligible inc = (s, l) := by
  unfold drawAdmission
  split <;> simp [hl]

theorem ticket_stops_other_draws (s : InputInterval) (l : Ledger)
    (eligible : Bool) (inc : Nat) (hs : s.stopped = true) :
    drawAdmission s l eligible inc = (s, l) := by
  simp [drawAdmission, admissionOpen, hs]

theorem ticket_ceiling_drains :
    let s : InputInterval := ⟨1, true, false, [1]⟩
    let empty : Ledger := ⟨0, 0, 0, 0, maxSerial - 1, maxSerial - 1⟩
    let last := drawAdmission s empty true 7
    let exhausted := drawAdmission last.1 last.2 true 8
    let retired := settle exhausted.2 maxSerial 7 .success
    last.2.x = maxSerial ∧ exhausted.1.stopped = true ∧
      exhausted.1.receipts = [] ∧ exhausted.2 = last.2 ∧
      settle exhausted.2 maxSerial 8 .success = exhausted.2 ∧
      release 1 1 0 exhausted.2 = 0 ∧ release 1 1 0 retired = 1 ∧
      retired.retired = maxSerial ∧ settle retired maxSerial 7 .success = retired := by
  decide

-- Authorization origin is independent of revocation and of the delivered effect.
inductive TerminalOrigin where
  | pending | up | lossCancel | lifecycleCancel
  deriving DecidableEq

-- The native adapter validates the lifetime/registration key and synchronous
-- strip scope before constructing this observation.
structure TerminalAuthorization where
  owner : Capture
  interval : Nat
  origin : TerminalOrigin
  blocked : Bool

def terminalScopeMatches (a : TerminalAuthorization) (key token interval : Nat) : Bool :=
  captureMatch a.owner key token && decide (a.interval = interval) && decide (a.origin ≠ .pending)

def consumeTerminal (pending : Option TerminalAuthorization)
    (key token interval currentInterval : Nat) (activeMounted : Bool)
    (callback : TerminalKind) (lifecycle : Bool) :
    Option TerminalAuthorization × TerminalKind :=
  match pending with
  | none => (none, .pending)
  | some a =>
    if terminalScopeMatches a key token interval then
      if decide (callback = .cancel) && (lifecycle || decide (a.origin = .lossCancel)) then
        (none, .cancel)
      else if decide (callback = .up) && decide (a.origin = .up) then
        if a.blocked then (none, .cancel)
        else if activeMounted && decide (currentInterval = interval) then (none, .up)
        else (pending, .pending)
      else (pending, .pending)
    else (pending, .pending)

def terminalScopeEnd (pending : Option TerminalAuthorization) (key token interval : Nat) :
    Option TerminalAuthorization × Bool :=
  match pending with
  | none => (none, false)
  | some a => if terminalScopeMatches a key token interval then (none, true) else (pending, false)

theorem exact_up_consumes_authorization (a : TerminalAuthorization) (k t i : Nat)
    (h : terminalScopeMatches a k t i = true) (kind : a.origin = .up)
    (openScope : a.blocked = false) :
    consumeTerminal (some a) k t i i true .up false = (none, .up) := by
  simp [consumeTerminal, h, kind, openScope]

theorem lifecycle_cancel_consumes_exact_terminal (a : TerminalAuthorization) (k t i j : Nat)
    (h : terminalScopeMatches a k t i = true) (activeMounted : Bool) :
    consumeTerminal (some a) k t i j activeMounted .cancel true = (none, .cancel) := by
  simp [consumeTerminal, h]

theorem blocked_exact_up_consumes_as_cancel (a : TerminalAuthorization) (k t i j : Nat)
    (h : terminalScopeMatches a k t i = true) (kind : a.origin = .up)
    (blocked : a.blocked = true) (activeMounted lifecycle : Bool) :
    consumeTerminal (some a) k t i j activeMounted .up lifecycle = (none, .cancel) := by
  simp [consumeTerminal, h, kind, blocked]

theorem unrevoked_wrong_interval_cannot_deliver_up (a : TerminalAuthorization) (k t i j : Nat)
    (openScope : a.blocked = false) (stale : j ≠ i) (activeMounted : Bool) :
    consumeTerminal (some a) k t i j activeMounted .up false = (some a, .pending) := by
  simp [consumeTerminal, openScope, stale]

theorem stale_callback_cannot_consume (a : TerminalAuthorization) (k t i j : Nat)
    (h : terminalScopeMatches a k t i = false) (activeMounted lifecycle : Bool)
    (kind : TerminalKind) :
    consumeTerminal (some a) k t i j activeMounted kind lifecycle = (some a, .pending) := by
  simp [consumeTerminal, h]

theorem consumed_or_expired_scope_cannot_deliver (k t i j : Nat)
    (activeMounted lifecycle : Bool) (kind : TerminalKind) :
    consumeTerminal none k t i j activeMounted kind lifecycle = (none, .pending) := rfl

theorem unused_scope_expires (a : TerminalAuthorization) (k t i : Nat)
    (h : terminalScopeMatches a k t i = true) :
    terminalScopeEnd (some a) k t i = (none, true) := by
  simp [terminalScopeEnd, h]

-- A delivered offer revoked before the handler returns reserves cleanup
-- for that handler's reply scope. Lifecycle observation never spends it.
structure OfferCleanup where
  offer : Capture
  interval : Nat

def revokeOffer (offer : Option Capture) (interval : Nat) (revoked : Bool) :
    Option Capture × Option OfferCleanup :=
  if revoked then (none, offer.map (fun owner => ⟨owner, interval⟩)) else (offer, none)

def settleOfferCleanup (pending : Option OfferCleanup) (key token interval : Nat) :
    Option OfferCleanup × Bool :=
  match pending with
  | none => (none, false)
  | some entry =>
    if captureMatch entry.offer key token && decide (entry.interval = interval)
    then (none, true)
    else (pending, false)

theorem revoke_delivered_offer (c : Capture) (i : Nat) :
    revokeOffer (some c) i true = (none, some ⟨c, i⟩) := rfl

theorem revoke_without_delivery (i : Nat) :
    revokeOffer none i true = (none, none) := rfl

theorem revoked_offer_reply_cleans_without_capture (c : Capture) (k t i r : Nat)
    (exact : captureMatch c k t = true) :
    settleOfferCleanup (revokeOffer (some c) i true).2 k t i = (none, true) ∧
      captureReply c k t r false = none := by
  simp [settleOfferCleanup, revokeOffer, captureReply, exact]

theorem stale_offer_reply_keeps_cleanup (entry : OfferCleanup) (k t i : Nat)
    (stale : captureMatch entry.offer k t = false ∨ entry.interval ≠ i) :
    settleOfferCleanup (some entry) k t i = (some entry, false) := by
  rcases stale with h | h <;> simp [settleOfferCleanup, h]

theorem settled_offer_cleanup_is_single_use (k t i : Nat) :
    settleOfferCleanup none k t i = (none, false) := rfl

-- Every delivered Down has this scope, including a still-live offer.
structure DownReplyScope where
  owner : Capture
  interval : Nat
  revoked : Bool

def downScopeMatches (a : DownReplyScope) (k t i : Nat) : Bool :=
  captureMatch a.owner k t && decide (a.interval = i)

def settleDownReply (pending : Option DownReplyScope) (k t i r : Nat) :
    Option DownReplyScope × (Option Capture × Bool) :=
  match pending with
  | none => (none, (none, false))
  | some a =>
    if downScopeMatches a k t i then
      (none, (captureReply a.owner k t r (!a.revoked), a.revoked))
    else (pending, (none, false))

def stopForMissing (s : InputInterval) : InputInterval :=
  { s with active := false, stopped := true, receipts := [] }

def expireDownReply (s : InputInterval) (pending : Option DownReplyScope) (k t i : Nat) :
    InputInterval × (Option DownReplyScope × Bool) :=
  match pending with
  | none => (s, (none, false))
  | some a =>
    if downScopeMatches a k t i then (stopForMissing s, (none, true))
    else (s, (pending, false))

def expireTerminal (s : InputInterval) (pending : Option TerminalAuthorization)
    (k t i : Nat) : InputInterval × (Option TerminalAuthorization × Bool) :=
  let result := terminalScopeEnd pending k t i
  (if result.2 then stopForMissing s else s, result)

theorem wrong_down_reply_keeps_scope (a : DownReplyScope) (k t i r : Nat)
    (h : downScopeMatches a k t i = false) :
    settleDownReply (some a) k t i r = (some a, (none, false)) := by
  simp [settleDownReply, h]

theorem exact_down_reply_consumes_scope (a : DownReplyScope) (k t i r : Nat)
    (h : downScopeMatches a k t i = true) :
    settleDownReply (some a) k t i r =
      (none, (captureReply a.owner k t r (!a.revoked), a.revoked)) := by
  simp [settleDownReply, h]

theorem exact_down_expiry_stops_and_rejects_late_reply (a : DownReplyScope)
    (s : InputInterval) (l : Ledger) (k t i r inc : Nat) (eligible : Bool)
    (h : downScopeMatches a k t i = true) :
    let expired := expireDownReply s (some a) k t i
    expired = (stopForMissing s, (none, true)) ∧
      settleDownReply expired.2.1 k t i r = (none, (none, false)) ∧
      expireDownReply expired.1 expired.2.1 k t i = (expired.1, (none, false)) ∧
      admissionOpen expired.1.stopped eligible = false ∧
      drawAdmission expired.1 l eligible inc = (expired.1, l) ∧
      windowInterval expired.1 true = expired.1 := by
  simp [expireDownReply, h, settleDownReply, stopForMissing, admissionOpen,
    drawAdmission, windowInterval]

theorem unused_terminal_stops_before_abort (a : TerminalAuthorization) (s : InputInterval)
    (k t i : Nat) (h : terminalScopeMatches a k t i = true) :
    expireTerminal s (some a) k t i = (stopForMissing s, (none, true)) := by
  simp [expireTerminal, terminalScopeEnd, h]

-- The first confirmed revocation owns the old identity across lifecycle edges.
-- A pending terminal or reply already owns its gesture and uses its own gate.
def revokeConfirmed (held : Option Capture) (saved : Option TerminalAuthorization)
    (interval : Nat) (revoked : Bool) : Option Capture × Option TerminalAuthorization :=
  match saved with
  | some a => (held, some a)
  | none =>
    if revoked then (none, held.map (fun c => ⟨c, interval, .lifecycleCancel, true⟩))
    else (held, none)

-- Native provenance checks certify the owning strip call and cleared record.
def consumeLifecycleCancel (pending : Option TerminalAuthorization) (k t i : Nat)
    (stripLifecycle : Bool) : Option TerminalAuthorization × TerminalKind :=
  if stripLifecycle then consumeTerminal pending k t i i false .cancel true
  else (pending, .pending)

structure CallbackScope where
  pending : Option TerminalAuthorization
  borrowed : Option TerminalAuthorization

def recordSettlement (scope : CallbackScope) (pending : Option TerminalAuthorization)
    (settled : Bool) : CallbackScope :=
  if settled then ⟨pending, scope.borrowed.or scope.pending⟩ else scope

-- The pending origin marks a Down borrow. Its identity still matches at strip return.
def callbackIdentityMatches (a : TerminalAuthorization) (k t i : Nat) : Bool :=
  captureMatch a.owner k t && decide (a.interval = i)

def terminalDeliveryAllowed (scope : CallbackScope) (k t i : Nat)
    (callback : TerminalKind) (lifecycle : Bool) : Bool :=
  match scope.borrowed with
  | none => true
  | some outer =>
    decide (outer.origin = .pending) && !outer.blocked && callbackIdentityMatches outer k t i &&
      lifecycle && decide (callback = .cancel) &&
      scope.pending.any (fun a => decide (a.origin = .lifecycleCancel))

def deliverCallback (scope : CallbackScope) (k t i current : Nat) (activeMounted : Bool)
    (callback : TerminalKind) (lifecycle : Bool) : CallbackScope × TerminalKind :=
  if terminalDeliveryAllowed scope k t i callback lifecycle then
    let (pending, effect) := consumeTerminal scope.pending k t i current activeMounted callback lifecycle
    (recordSettlement scope pending (decide (effect ≠ .pending)), effect)
  else (scope, .pending)

def expireCallback (s : InputInterval) (scope : CallbackScope) (k t i : Nat) :
    InputInterval × CallbackScope × Bool :=
  if scope.borrowed.isNone then
    let (next, pending, abort) := expireTerminal s scope.pending k t i
    (next, recordSettlement scope pending abort, abort)
  else (s, scope, false)

def unwindCallback (scope : CallbackScope) (k t i : Nat)
    (stripReturned : Bool := false) : CallbackScope :=
  match scope.borrowed with
  | none => scope
  | some a =>
    let exact := if stripReturned then
      decide (a.origin = .pending) && callbackIdentityMatches a k t i
      else terminalScopeMatches a k t i
    if exact then { scope with borrowed := none } else scope

def lifecycleOpen (s : InputInterval) (scope : CallbackScope) : Bool :=
  s.active && !s.stopped && scope.pending.isNone && scope.borrowed.isNone

def scopeOwns (k : Nat) (entry : Option TerminalAuthorization) : Bool :=
  entry.any (fun a => a.owner.key == k)

def releaseAfterScope (k closing permitted released : Nat) (s : Ledger)
    (bridgeGone : Bool) (scope : CallbackScope) : Nat :=
  if scopeOwns k scope.pending || scopeOwns k scope.borrowed then 0
  else releaseReady closing permitted released s bridgeGone

theorem pinned_scope_defers_release (a : TerminalAuthorization) (c p r : Nat)
    (s : Ledger) (gone : Bool) :
    releaseAfterScope a.owner.key c p r s gone ⟨some a, none⟩ = 0 ∧
    releaseAfterScope a.owner.key c p r s gone ⟨none, some a⟩ = 0 := by
  simp [releaseAfterScope, scopeOwns, Option.any]

theorem unwind_restores_release_rule (a : TerminalAuthorization) (k t i c p r : Nat)
    (s : Ledger) (gone : Bool) (h : terminalScopeMatches a k t i = true) :
    releaseAfterScope a.owner.key c p r s gone (unwindCallback ⟨none, some a⟩ k t i) =
      releaseReady c p r s gone := by
  simp [unwindCallback, h, releaseAfterScope, scopeOwns, Option.any]

theorem stale_unwind_keeps_borrow (a : TerminalAuthorization) (k t i : Nat)
    (h : terminalScopeMatches a k t i = false) :
    unwindCallback ⟨none, some a⟩ k t i = ⟨none, some a⟩ := by
  simp [unwindCallback, h]

-- Host-local receipt. The lifetime key and input interval remain owned by
-- the workspace, distinct from the strip's registration and operation.
structure StripReturn where
  registration : Nat
  token : Nat
  source : Nat
  serial : Nat
  deriving DecidableEq

def finishLifecycle (scope : CallbackScope) (saved : StripReturn)
    (returned : Option StripReturn) (busy : Bool) (depth k i : Nat) : CallbackScope :=
  if busy = false ∧ depth = 0 ∧ returned = some saved then
    unwindCallback scope k saved.token i
  else scope

theorem incomplete_return_retains_registration (a : TerminalAuthorization)
    (saved : StripReturn) (returned : Option StripReturn) (busy : Bool)
    (depth k i c p r : Nat) (s : Ledger) (gone : Bool)
    (early : busy = true ∨ depth ≠ 0 ∨ returned ≠ some saved) :
    releaseAfterScope a.owner.key c p r s gone
      (finishLifecycle ⟨none, some a⟩ saved returned busy depth k i) = 0 := by
  have miss : ¬(busy = false ∧ depth = 0 ∧ returned = some saved) := by
    rintro ⟨rfl, rfl, rfl⟩
    simp at early
  rw [finishLifecycle, ite_eq_right miss]
  exact (pinned_scope_defers_release a c p r s gone).2

theorem exact_return_checks_workspace_identity (a : TerminalAuthorization)
    (saved : StripReturn) (k i : Nat) :
    finishLifecycle ⟨none, some a⟩ saved (some saved) false 0 k i =
      if terminalScopeMatches a k saved.token i then ⟨none, none⟩ else ⟨none, some a⟩ := by
  simp [finishLifecycle, unwindCallback]

theorem cancel_settles_before_unwind (a : TerminalAuthorization) (k t i : Nat)
    (input : InputInterval) (s : Ledger) (h : terminalScopeMatches a k t i = true) :
    let delivery := deliverCallback ⟨some a, none⟩ k t i i false .cancel true
    delivery = (⟨none, some a⟩, .cancel) ∧
      lifecycleOpen input delivery.1 = false ∧
      releaseAfterScope a.owner.key 1 1 0 s true delivery.1 = 0 ∧
      deliverCallback delivery.1 k t i i false .cancel true = (delivery.1, .pending) ∧
      lifecycleOpen input (unwindCallback delivery.1 k t i) = (input.active && !input.stopped) := by
  simp [deliverCallback, terminalDeliveryAllowed, consumeTerminal, h, recordSettlement, lifecycleOpen,
    releaseAfterScope, scopeOwns, Option.any, unwindCallback]

theorem pending_terminal_blocks_until_exact_unwind
    (a : TerminalAuthorization) (input : InputInterval) (k t i stale : Nat)
    (exact : terminalScopeMatches a k t i = true)
    (wrong : terminalScopeMatches a k t stale = false)
    (callback : TerminalKind)
    (kind : (a.origin = .up ∧ a.blocked = true ∧ callback = .up) ∨
      (a.origin = .lossCancel ∧ callback = .cancel)) :
    let scope : CallbackScope := ⟨some a, none⟩
    let settled := deliverCallback scope k t i input.serial true callback false
    lifecycleOpen input scope = false ∧
      settled = (⟨none, some a⟩, .cancel) ∧
      lifecycleOpen input settled.1 = false ∧
      lifecycleOpen input (unwindCallback settled.1 k t stale) = false ∧
      deliverCallback settled.1 k t i input.serial true callback false = (settled.1, .pending) ∧
      lifecycleOpen input (unwindCallback settled.1 k t i) = (input.active && !input.stopped) := by
  rcases kind with ⟨up, blocked, observedUp⟩ | ⟨loss, observedCancel⟩ <;>
    simp [deliverCallback, terminalDeliveryAllowed, consumeTerminal, recordSettlement, lifecycleOpen, unwindCallback, *]

theorem expiry_stops_before_abort_and_unwind (a : TerminalAuthorization) (k t i : Nat)
    (input : InputInterval) (s : Ledger) (h : terminalScopeMatches a k t i = true) :
    let expired := expireCallback input ⟨some a, none⟩ k t i
    expired = (stopForMissing input, ⟨none, some a⟩, true) ∧
      lifecycleOpen expired.1 expired.2.1 = false ∧
      releaseAfterScope a.owner.key 1 1 0 s true expired.2.1 = 0 ∧
      expireCallback expired.1 expired.2.1 k t i = (expired.1, expired.2.1, false) ∧
      deliverCallback expired.2.1 k t i i false .cancel true = (expired.2.1, .pending) ∧
      lifecycleOpen expired.1 (unwindCallback expired.2.1 k t i) = false := by
  simp [expireCallback, expireTerminal, terminalScopeEnd, h, stopForMissing,
    recordSettlement, lifecycleOpen, releaseAfterScope, scopeOwns, Option.any,
    deliverCallback, terminalDeliveryAllowed, unwindCallback]

theorem unwound_release_waits_for_debt (a : TerminalAuthorization) (k t i : Nat)
    (s : Ledger) (h : terminalScopeMatches a k t i = true) :
    releaseAfterScope a.owner.key 1 1 0 s true (unwindCallback ⟨none, some a⟩ k t i) = 1 ↔ debt s = 0 := by
  rw [unwind_restores_release_rule a k t i 1 1 0 s true h]
  simp [releaseReady, release]

-- A Down borrow uses the same keyed release gate. Its unwind additionally
-- requires the adapter's observation that the enclosing strip Down returned.
def downBorrow (a : DownReplyScope) : TerminalAuthorization :=
  ⟨a.owner, a.interval, .pending, a.revoked⟩

structure DownCallback where
  pending : Option DownReplyScope
  borrowed : Option DownReplyScope

def replyInCallback (s : DownCallback) (k t i r : Nat) :
    DownCallback × (Option Capture × Bool) :=
  let (pending, effect) := settleDownReply s.pending k t i r
  match s.pending with
  | some a =>
    if pending.isNone then (⟨none, some a⟩, effect) else (s, effect)
  | none => (s, effect)

def expireDownCallback (input : InputInterval) (s : DownCallback) (k t i : Nat) :
    InputInterval × DownCallback × Bool :=
  let (next, _, abort) := expireDownReply input s.pending k t i
  (next, if abort then ⟨none, s.pending⟩ else s, abort)

def downGate (s : DownCallback) : CallbackScope :=
  ⟨s.pending.map downBorrow, s.borrowed.map downBorrow⟩

def unwindDown (s : DownCallback) (k t i : Nat) (stripReturned : Bool) : DownCallback :=
  if stripReturned then
    match s.borrowed with
    | some a => if downScopeMatches a k t i then { s with borrowed := none } else s
    | none => s
  else s

def routeDuringScope (input : InputInterval) (scope : CallbackScope) (k q owner : Nat) : Nat :=
  if lifecycleOpen input scope then route k q owner else 0

def drainDuringScope (input : InputInterval) (scope : CallbackScope) (savedInterval : Nat)
    (owner receipt : Capture) (kind : TerminalKind) (hasUp primary : Bool) : TerminalPlan :=
  if lifecycleOpen input scope then
    terminalPlan input.active input.serial savedInterval owner receipt kind hasUp primary
  else ⟨false, false, false⟩

theorem down_reply_keeps_borrow (a : DownReplyScope) (k t i r : Nat)
    (h : downScopeMatches a k t i = true) :
    let reply := replyInCallback ⟨some a, none⟩ k t i r
    reply = (⟨none, some a⟩, (captureReply a.owner k t r (!a.revoked), a.revoked)) ∧
      replyInCallback reply.1 k t i r = (reply.1, (none, false)) := by
  simp [replyInCallback, settleDownReply, h]

theorem down_expiry_keeps_borrow (a : DownReplyScope) (input : InputInterval) (k t i : Nat)
    (h : downScopeMatches a k t i = true) :
    let expired := expireDownCallback input ⟨some a, none⟩ k t i
    expired = (stopForMissing input, ⟨none, some a⟩, true) ∧
      lifecycleOpen expired.1 (downGate (unwindDown expired.2.1 k t i true)) = false ∧
      expireDownCallback expired.1 expired.2.1 k t i = (expired.1, expired.2.1, false) := by
  simp [expireDownCallback, expireDownReply, h, stopForMissing, lifecycleOpen]

theorem settled_down_blocks_reentry (a : DownReplyScope) (input : InputInterval)
    (k t i r q owner : Nat) (receipt captured : Capture) (kind : TerminalKind) (up primary : Bool)
    (h : downScopeMatches a k t i = true) :
    let gate := downGate (replyInCallback ⟨some a, none⟩ k t i r).1
    routeDuringScope input gate k q owner = 0 ∧
      drainDuringScope input gate i captured receipt kind up primary = ⟨false, false, false⟩ := by
  simp [replyInCallback, settleDownReply, h, downGate, routeDuringScope, drainDuringScope, lifecycleOpen]

theorem down_release_once_after_unwind (a : DownReplyScope) (k t i r : Nat)
    (s : Ledger) (h : downScopeMatches a k t i = true) (zero : debt s = 0) :
    let settled := (replyInCallback ⟨some a, none⟩ k t i r).1
    let unwound := unwindDown settled k t i true
    releaseAfterScope a.owner.key 1 1 0 s true (downGate settled) = 0 ∧
      unwindDown settled k t i false = settled ∧
      releaseAfterScope a.owner.key 1 1 0 s true (downGate unwound) = 1 ∧
      unwindDown unwound k t i true = unwound ∧
      releaseAfterScope a.owner.key 1 1 1 s true (downGate unwound) = 0 := by
  simp [replyInCallback, settleDownReply, h, unwindDown, downGate, downBorrow,
    releaseAfterScope, scopeOwns, Option.any, releaseReady, release, zero]

theorem last_retirement_during_down_cleanup (a : DownReplyScope) (k t i : Nat)
    (s : Ledger) (ticket inc : Nat) (revoked : a.revoked = true)
    (exact : downScopeMatches a k t i = true)
    (last : debt (settle s ticket inc .success) = 0) :
    let settled := (replyInCallback ⟨some a, none⟩ k t i 2).1
    let retired := settle s ticket inc .success
    releaseAfterScope a.owner.key 1 0 0 s true (downGate settled) = 0 ∧
      releaseAfterScope a.owner.key 1 1 0 retired true (downGate settled) = 0 ∧
      releaseAfterScope a.owner.key 1 1 0 retired true
        (downGate (unwindDown settled k t i true)) = 1 := by
  simp [replyInCallback, settleDownReply, exact, revoked, unwindDown, downGate, downBorrow,
    releaseAfterScope, scopeOwns, Option.any, releaseReady, release, last]

theorem stale_down_unwind_keeps_borrow (a : DownReplyScope) (k t i : Nat)
    (h : downScopeMatches a k t i = false) :
    unwindDown ⟨none, some a⟩ k t i true = ⟨none, some a⟩ := by
  simp [unwindDown, h]

-- Compose the settled Down borrow with a confirmed lifecycle authorization.
theorem nested_cancel_spends_only_terminal_authority (a : DownReplyScope)
    (pending : TerminalAuthorization) (input : InputInterval) (s : Ledger) (k t i stale : Nat)
    (live : a.revoked = false) (down : downScopeMatches a k t i = true)
    (wrong : downScopeMatches a k t stale = false)
    (cancel : terminalScopeMatches pending k t i = true)
    (origin : pending.origin = .lifecycleCancel) (zero : debt s = 0) :
    let scope : CallbackScope := ⟨some pending, some (downBorrow a)⟩
    let delivered := deliverCallback scope k t i input.serial input.active .cancel true
    let unwound := unwindCallback delivered.1 k t i true
    deliverCallback scope k t i input.serial input.active .cancel false = (scope, .pending) ∧
      deliverCallback scope k t stale input.serial input.active .cancel true = (scope, .pending) ∧
      delivered = (⟨none, some (downBorrow a)⟩, .cancel) ∧
      deliverCallback delivered.1 k t i input.serial input.active .cancel true =
        (delivered.1, .pending) ∧
      unwindCallback delivered.1 k t i = delivered.1 ∧
      unwindCallback delivered.1 k t stale true = delivered.1 ∧
      lifecycleOpen input delivered.1 = false ∧
      releaseAfterScope a.owner.key 1 1 0 s true delivered.1 = 0 ∧
      releaseAfterScope a.owner.key 1 1 0 s true unwound = 1 ∧
      releaseAfterScope a.owner.key 1 1 1 s true unwound = 0 := by
  simp only [downScopeMatches] at down wrong
  simp [terminalScopeMatches, origin] at cancel
  simp [deliverCallback, terminalDeliveryAllowed, consumeTerminal, recordSettlement, downBorrow,
    callbackIdentityMatches, terminalScopeMatches, down, wrong, cancel.1, cancel.2, origin, live,
    unwindCallback, lifecycleOpen, releaseAfterScope, scopeOwns, Option.any, releaseReady, release, zero]

theorem nested_expiry_waits_for_strip_return (a : DownReplyScope) (input : InputInterval)
    (s : Ledger) (k t i stale : Nat) (down : downScopeMatches a k t i = true)
    (wrong : downScopeMatches a k t stale = false) (owner : a.owner.key = k)
    (exact : captureMatch a.owner k t = true) (zero : debt s = 0) :
    let pending : TerminalAuthorization := ⟨a.owner, i, .lifecycleCancel, true⟩
    let scope : CallbackScope := ⟨some pending, some (downBorrow a)⟩
    let returned := unwindCallback scope k t i true
    let expired := expireCallback input returned k t i
    expireCallback input scope k t i = (input, scope, false) ∧
      unwindCallback scope k t i = scope ∧
      unwindCallback scope k t stale true = scope ∧
      returned = ⟨some pending, none⟩ ∧
      lifecycleOpen input returned = false ∧
      releaseAfterScope k 1 1 0 s true returned = 0 ∧
      expired = (stopForMissing input, ⟨none, some pending⟩, true) ∧
      expireCallback expired.1 expired.2.1 k t i = (expired.1, expired.2.1, false) ∧
      deliverCallback expired.2.1 k t i input.serial input.active .cancel true =
        (expired.2.1, .pending) ∧
      releaseAfterScope k 1 1 0 s true expired.2.1 = 0 ∧
      lifecycleOpen expired.1 (unwindCallback expired.2.1 k t i) = false ∧
      releaseAfterScope k 1 1 0 s true (unwindCallback expired.2.1 k t i) = 1 ∧
      releaseAfterScope k 1 1 1 s true (unwindCallback expired.2.1 k t i) = 0 := by
  simp [downScopeMatches, exact] at down wrong
  rw [down] at wrong
  simp [expireCallback, expireTerminal, terminalScopeEnd, terminalScopeMatches, recordSettlement,
    downBorrow, callbackIdentityMatches, unwindCallback, down, wrong, exact, lifecycleOpen,
    deliverCallback, terminalDeliveryAllowed, releaseAfterScope, scopeOwns, Option.any,
    owner, stopForMissing, releaseReady, release, zero]

theorem no_revocation_keeps_confirmed (c : Capture) (i : Nat) :
    revokeConfirmed (some c) none i false = (some c, none) := rfl

theorem overlapping_revocation_keeps_first_scope (c : Capture) (first next : Nat) :
    let started := revokeConfirmed (some c) none first true
    revokeConfirmed started.1 started.2 next true =
      (none, some ⟨c, first, .lifecycleCancel, true⟩) := rfl

theorem lifecycle_request_blocks_admission (c : Capture) (i : Nat) (s : InputInterval) :
    lifecycleOpen s ⟨(revokeConfirmed (some c) none i true).2, none⟩ = false := by
  simp [lifecycleOpen, revokeConfirmed]

theorem wrong_origin_keeps_lifecycle_authorization (c : Capture) (k t i : Nat)
    (input : InputInterval) (s : Ledger) (exact : captureMatch c k t = true) :
    let scope : CallbackScope := ⟨(revokeConfirmed (some c) none i true).2, none⟩
    let refused := deliverCallback scope k t i input.serial true .cancel false
    refused = (scope, .pending) ∧
      lifecycleOpen input refused.1 = false ∧
      releaseAfterScope c.key 1 1 0 s true refused.1 = 0 := by
  simp [revokeConfirmed, deliverCallback, terminalDeliveryAllowed, consumeTerminal, terminalScopeMatches, exact,
    recordSettlement, lifecycleOpen, releaseAfterScope, scopeOwns, Option.any]

theorem revoked_loss_cancel_remains_eligible (a : TerminalAuthorization) (k t i : Nat)
    (exact : terminalScopeMatches { a with blocked := true } k t i = true)
    (loss : a.origin = .lossCancel) (current : Nat) (activeMounted : Bool) :
    deliverCallback ⟨some { a with blocked := true }, none⟩
        k t i current activeMounted .cancel false =
      (⟨none, some { a with blocked := true }⟩, .cancel) := by
  simp only [loss] at exact
  simp [deliverCallback, terminalDeliveryAllowed, consumeTerminal, loss, exact, recordSettlement]

theorem revocation_saves_identity_until_one_cancel (c : Capture) (k t i : Nat)
    (h : captureMatch c k t = true) :
    let revoked := revokeConfirmed (some c) none i true
    let delivery := deliverCallback ⟨revoked.2, none⟩ k t i i false .cancel true
    revoked.1 = none ∧ delivery = (⟨none, revoked.2⟩, .cancel) ∧
      deliverCallback delivery.1 k t i i false .cancel true = (delivery.1, .pending) := by
  simp [revokeConfirmed, deliverCallback, terminalDeliveryAllowed, consumeTerminal, terminalScopeMatches, recordSettlement, h]

theorem wrong_lifecycle_callback_keeps_saved_identity (c : Capture) (k t i j : Nat)
    (h : captureMatch c k t = false ∨ i ≠ j) :
    let pending := (revokeConfirmed (some c) none i true).2
    consumeLifecycleCancel pending k t j true = (pending, .pending) := by
  rcases h with badOwner | badInterval
  · simp [revokeConfirmed, consumeLifecycleCancel, consumeTerminal, terminalScopeMatches, badOwner]
  · simp [revokeConfirmed, consumeLifecycleCancel, consumeTerminal, terminalScopeMatches, badInterval]

def beginChildPress (active idle queueEmpty : Bool) (held offered current candidate high : Nat) : Bool :=
  active && idle && queueEmpty &&
    decide (held = 0 ∧ offered = 0 ∧ current = 0 ∧ high < candidate ∧ candidate ≤ maxSerial)

theorem held_press_is_recovery_only (a idle q : Bool) (held offered current candidate high : Nat)
    (h : held ≠ 0) :
    beginChildPress a idle q held offered current candidate high = false := by
  simp [beginChildPress, h]

theorem fresh_press_can_reserve (candidate high : Nat)
    (fresh : high < candidate) (bounded : candidate ≤ maxSerial) :
    beginChildPress true true true 0 0 0 candidate high = true := by
  simp [beginChildPress, fresh, bounded]

theorem down_expiry_blocks_fresh_press (a : DownReplyScope) (s : InputInterval)
    (k t i candidate high : Nat) (h : downScopeMatches a k t i = true) :
    let expired := expireDownReply s (some a) k t i
    beginChildPress expired.1.active true true 0 0 0 candidate high = false := by
  simp [expireDownReply, stopForMissing, beginChildPress, h]

end Emaki.Workspace
