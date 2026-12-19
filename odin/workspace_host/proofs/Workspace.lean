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

end Emaki.Workspace
