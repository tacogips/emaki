/-
  Window.lean: the mathematical contract of `odin/drawing_window` (design.md "Proof and replay
  contract"; lifecycle.odin, checked.odin).

  Additions over the diagram window: the clean flag (persistent bytes equal the saved
  baseline), the explicit-discard flag, vetoed close requests (`closeVeto`,
  `dirty_close_needs_discard`, `veto_keeps_live`, `read_only_clean`, `clean_up_cause`), and the
  checked arithmetic of `checked.odin` over `Nat` with a limit (`succ_within_iff`,
  `add_within_iff`, `mul_within_iff`, `bgra_ok_iff`, `add_no_wrap`, `succ_no_wrap`,
  `add_refused_iff`).

  Scope. An independent pure step relation over the window host's lifecycle and publication
  state: phase, authority (editability), the document generation, the descriptor revision, the
  damage serial (demand), the acknowledged serial, the prepared stamp, two completion slots with
  unique incarnations, the release obligations created and released, the retained-damage,
  request and suspension flags, sticky failure, the pinned flag of a timed-out close, and the
  saved baseline with its save guard. Every field is a `Nat` (flags are 0 or 1) so that all
  linear obligations are discharged by `grind` and `omega`. The checked counters of the implementation are
  the explicit precondition that a counter is below its maximum, which `Nat` makes vacuous.

  Slot states: 0 free, 1 reserved, 2 encoded, 3 submitted. Phases: 0 destroyed, 1 live,
  2 stopping, 3 drained.

  Proved here (`Reach` is reachability from a fresh open):
  * the invariant `Inv` holds initially and is preserved by every action (`inv_reach`);
  * conservation: created = released + outstanding, so every obligation is retired exactly once
    (`conserve`, `released_le_created`, `released_mono`, `created_mono`);
  * acknowledgement is monotone and bounded by demand (`ack_mono`, `ack_le_demand`);
  * only the exact current prepared descriptor is encoded (`encode_exact`);
  * a busy or abandoned attempt acknowledges nothing and creates no obligation (`retry_preserves`);
    a draw callback that finds the host busy retains its damage (`busy_draw_retains`) and the
    wake is guaranteed once a slot is free (`busy_wake`);
  * a drained or destroyed window owns no slot and a drained window is never pinned (part of `Inv`);
  * no unauthorized mutation: the generation changes only in a live editable window
    (`gen_authorized`) and a read-only window never advances its baseline (`read_only_baseline`);
    the baseline advances only by a verified save (`baseline_verified_only`);
  * close admits nothing new: demand and the incarnation counter are frozen outside the live
    phase (`closed_admits_nothing`);
  * destruction needs zero outstanding work (`destroy_needs_quiet`) and a drained window with a
    free slot pair can always be destroyed (`quiet_can_destroy`); each occupied slot can be
    completed, so a window closed while busy drains and is destroyed given the completions
    (`close_busy_progress`).

  NOT covered: AppKit scheduling, GPU pixels, filesystem atomicity, Odin memory safety, the
  floating-point document model, and the correspondence between this relation and the Odin
  code. The Quint model, the native tests and the replay of 100 traces of 60 steps establish the
  correspondence for the procedures that matter.

  No `sorry`, no `admit`, no `axiom`.
-/

namespace Emaki.DrawingWindow

structure Slot where
  st : Nat
  inc : Nat
  seq : Nat
  serial : Nat
  ob : Nat

def Slot.empty : Slot := { st := 0, inc := 0, seq := 0, serial := 0, ob := 0 }

structure S where
  phase : Nat
  gen : Nat
  dsc : Nat
  editable : Nat
  demand : Nat
  ack : Nat
  prepOk : Nat
  prepGen : Nat
  prepDsc : Nat
  s0 : Slot
  s1 : Slot
  nextInc : Nat
  created : Nat
  released : Nat
  deferred : Nat
  req : Nat
  susp : Nat
  wakes : Nat
  failed : Nat
  pinned : Nat
  baseline : Nat
  saving : Nat
  saveOff : Nat
  clean : Nat
  discard : Nat
  vetoes : Nat

/-- The state after a successful open (`lc_open`). -/
def initS (e : Nat) : S :=
  { phase := 1, gen := 1, dsc := 1, editable := e, demand := 1, ack := 0, prepOk := 0,
    prepGen := 0, prepDsc := 0, s0 := Slot.empty, s1 := Slot.empty, nextInc := 1,
    created := 0, released := 0, deferred := 0, req := 1, susp := 0, wakes := 0,
    failed := 0, pinned := 0, baseline := 1, saving := 0, saveOff := 0,
    clean := 1, discard := 0, vetoes := 0 }

/-- One slot is well formed: bounded state and obligation, free slots carry nothing, reserved
    slots carry no obligation, occupied slots have a fresh incarnation and a serial that does
    not exceed the demand. -/
def SlotOk (n d : Nat) (x : Slot) : Prop :=
  x.st ≤ 3 ∧ x.ob ≤ 1 ∧ (x.st = 0 → x.ob = 0) ∧ (x.st = 1 → x.ob = 0) ∧
    (x.st ≠ 0 → 1 ≤ x.inc ∧ x.inc < n ∧ x.serial ≤ d)

def Inv (s : S) : Prop :=
  s.created = s.released + s.s0.ob + s.s1.ob ∧
  s.ack ≤ s.demand ∧
  s.prepGen ≤ s.gen ∧ s.prepDsc ≤ s.dsc ∧
  SlotOk s.nextInc s.demand s.s0 ∧ SlotOk s.nextInc s.demand s.s1 ∧
  (s.s0.st ≠ 0 → s.s1.st ≠ 0 → s.s0.inc ≠ s.s1.inc) ∧
  (((s.phase = 0 ∨ s.phase = 3) → s.s0.st = 0 ∧ s.s1.st = 0) ∧ (s.phase = 3 → s.pinned = 0)) ∧
  (s.phase = 0 → s.pinned = 0) ∧
  (s.failed = 1 → s.phase ≠ 1) ∧
  (s.saving = 1 → s.editable = 1) ∧
  (s.phase = 1 → s.ack < s.demand →
    s.req = 1 ∨ s.deferred = 1 ∨ s.susp = 1 ∨
    (s.s0.st ≠ 0 ∧ s.demand ≤ s.s0.serial) ∨ (s.s1.st ≠ 0 ∧ s.demand ≤ s.s1.serial)) ∧
  s.phase ≤ 3 ∧ 1 ≤ s.nextInc ∧
  (s.editable = 0 → s.clean = 1) ∧ s.clean ≤ 1 ∧ s.discard ≤ 1 ∧
  ((s.phase = 2 ∨ s.phase = 3) → s.editable = 1 → s.clean = 0 → s.discard = 1 ∨ s.failed = 1)

/-- The actions of `lifecycle.odin`. Slot-specific actions are written for both slots. -/
inductive Step : S → S → Prop where
  /-- `lc_open` after a full teardown, with a fresh identity. -/
  | reopen (s : S) (e : Nat) : s.phase = 0 → e ≤ 1 → Step s (initS e)
  /-- `lc_changed` / overlay: an authorized change requests a display. -/
  | changeReq (s : S) (g d c : Nat) :
      s.phase = 1 → s.gen ≤ g → s.dsc ≤ d → (s.gen < g ∨ s.dsc < d) →
      (s.gen < g → s.editable = 1) → s.deferred = 0 → s.susp = 0 →
      c ≤ 1 → (c ≠ s.clean → s.editable = 1) →
      Step s { s with gen := g, dsc := d, demand := s.demand + 1, req := 1, clean := c }
  /-- A change while waiting for capacity or a valid size coalesces. -/
  | changeWait (s : S) (g d c : Nat) :
      s.phase = 1 → s.gen ≤ g → s.dsc ≤ d → (s.gen < g ∨ s.dsc < d) →
      (s.gen < g → s.editable = 1) → (s.deferred = 1 ∨ s.susp = 1) →
      c ≤ 1 → (c ≠ s.clean → s.editable = 1) →
      Step s { s with gen := g, dsc := d, demand := s.demand + 1, clean := c }
  /-- `lc_resize` with valid metrics and no retained damage. -/
  | resizeReq (s : S) :
      s.phase = 1 → s.deferred = 0 →
      Step s { s with dsc := s.dsc + 1, demand := s.demand + 1, susp := 0, req := 1 }
  /-- `lc_resize` with valid metrics while damage is retained. -/
  | resizeWait (s : S) :
      s.phase = 1 → s.deferred = 1 →
      Step s { s with dsc := s.dsc + 1, demand := s.demand + 1, susp := 0 }
  /-- `lc_resize` with zero or invalid extent: suspend. -/
  | resizeBad (s : S) :
      s.phase = 1 →
      Step s { s with dsc := s.dsc + 1, demand := s.demand + 1, susp := 1, req := 0 }
  /-- `lc_begin_draw`: reserve a free slot for the current demand. -/
  | beginGo0 (s : S) (q : Nat) :
      s.phase = 1 → s.s0.st = 0 →
      Step s { s with req := 0, susp := 0, nextInc := s.nextInc + 1,
                      s0 := { st := 1, inc := s.nextInc, seq := q, serial := s.demand, ob := 0 } }
  | beginGo1 (s : S) (q : Nat) :
      s.phase = 1 → s.s1.st = 0 →
      Step s { s with req := 0, susp := 0, nextInc := s.nextInc + 1,
                      s1 := { st := 1, inc := s.nextInc, seq := q, serial := s.demand, ob := 0 } }
  /-- No free slot: damage is retained and a wake is awaited. -/
  | beginDefer (s : S) :
      s.phase = 1 → s.s0.st ≠ 0 → s.s1.st ≠ 0 →
      Step s { s with req := 0, susp := 0, deferred := 1 }
  /-- Zero extent: wait for a valid resize. -/
  | beginSuspend (s : S) :
      s.phase = 1 → Step s { s with req := 0, susp := 1 }
  /-- `lc_busy_draw`: a draw callback arrived while the host was mutating, preparing, encoding
      or saving. The attempt consumes the display request and is abandoned; nothing is reserved
      and the damage is retained for one wake (`wakeReq` / `wakeSusp`). -/
  | beginBusy (s : S) :
      s.phase = 1 → Step s { s with req := 0, deferred := 1 }
  /-- A successful `view_prepare` publishes the stamp that may be encoded. -/
  | prepare (s : S) :
      Step s { s with prepOk := 1, prepGen := s.gen, prepDsc := s.dsc }
  /-- Busy or no capacity: release the reservation and retain the damage. -/
  | cancelRetry0 (s : S) :
      s.phase = 1 → s.s0.st = 1 → Step s { s with s0 := Slot.empty, deferred := 1 }
  | cancelRetry1 (s : S) :
      s.phase = 1 → s.s1.st = 1 → Step s { s with s1 := Slot.empty, deferred := 1 }
  /-- A permanent failure of the attempt: release, fail and close. -/
  | cancelFail0 (s : S) :
      s.phase = 1 → s.s0.st = 1 →
      Step s { s with s0 := Slot.empty, failed := 1, phase := 2, req := 0, deferred := 0, susp := 0 }
  | cancelFail1 (s : S) :
      s.phase = 1 → s.s1.st = 1 →
      Step s { s with s1 := Slot.empty, failed := 1, phase := 2, req := 0, deferred := 0, susp := 0 }
  /-- Outside the live phase a reservation is simply released. -/
  | cancelDrop0 (s : S) :
      s.phase ≠ 1 → s.s0.st = 1 → Step s { s with s0 := Slot.empty }
  | cancelDrop1 (s : S) :
      s.phase ≠ 1 → s.s1.st = 1 → Step s { s with s1 := Slot.empty }
  /-- `lc_encoded`: only the exact current prepared descriptor is encoded; a nonnil submission
      (`b = 1`) creates one release obligation. -/
  | encode0 (s : S) (b : Nat) :
      s.s0.st = 1 → b ≤ 1 → s.prepOk = 1 → s.prepGen = s.gen → s.prepDsc = s.dsc →
      Step s { s with created := s.created + b,
                      s0 := { st := 2, inc := s.s0.inc, seq := s.s0.seq, serial := s.s0.serial, ob := b } }
  | encode1 (s : S) (b : Nat) :
      s.s1.st = 1 → b ≤ 1 → s.prepOk = 1 → s.prepGen = s.gen → s.prepDsc = s.dsc →
      Step s { s with created := s.created + b,
                      s1 := { st := 2, inc := s.s1.inc, seq := s.s1.seq, serial := s.s1.serial, ob := b } }
  /-- `lc_reconcile`: an encoded slot Gekko committed becomes submitted. -/
  | commit0 (s : S) (n : Nat) :
      s.s0.st = 2 → s.s0.seq ≤ n →
      Step s { s with s0 := { s.s0 with st := 3 } }
  | commit1 (s : S) (n : Nat) :
      s.s1.st = 2 → s.s1.seq ≤ n →
      Step s { s with s1 := { s.s1 with st := 3 } }
  /-- `lc_reconcile`: an encoded slot beyond the committed count is abandoned; its obligation is
      retired and, while live, the damage retained. -/
  | abandonLive0 (s : S) (n : Nat) :
      s.phase = 1 → s.s0.st = 2 → n < s.s0.seq →
      Step s { s with released := s.released + s.s0.ob, s0 := Slot.empty, deferred := 1 }
  | abandonLive1 (s : S) (n : Nat) :
      s.phase = 1 → s.s1.st = 2 → n < s.s1.seq →
      Step s { s with released := s.released + s.s1.ob, s1 := Slot.empty, deferred := 1 }
  | abandonStop0 (s : S) (n : Nat) :
      s.phase ≠ 1 → s.s0.st = 2 → n < s.s0.seq →
      Step s { s with released := s.released + s.s0.ob, s0 := Slot.empty }
  | abandonStop1 (s : S) (n : Nat) :
      s.phase ≠ 1 → s.s1.st = 2 → n < s.s1.seq →
      Step s { s with released := s.released + s.s1.ob, s1 := Slot.empty }
  /-- `lc_complete` with a matching incarnation: success acknowledges at most the serial
      encoded (a newer acknowledgement is never regressed). -/
  | doneNew0 (s : S) :
      2 ≤ s.s0.st → s.ack ≤ s.s0.serial →
      Step s { s with released := s.released + s.s0.ob, ack := s.s0.serial, s0 := Slot.empty }
  | doneOld0 (s : S) :
      2 ≤ s.s0.st → s.s0.serial < s.ack →
      Step s { s with released := s.released + s.s0.ob, s0 := Slot.empty }
  | doneNew1 (s : S) :
      2 ≤ s.s1.st → s.ack ≤ s.s1.serial →
      Step s { s with released := s.released + s.s1.ob, ack := s.s1.serial, s1 := Slot.empty }
  | doneOld1 (s : S) :
      2 ≤ s.s1.st → s.s1.serial < s.ack →
      Step s { s with released := s.released + s.s1.ob, s1 := Slot.empty }
  /-- An error completion is sticky: it releases the obligation, acknowledges nothing and
      requests close. -/
  | errLive0 (s : S) :
      s.phase = 1 → 2 ≤ s.s0.st →
      Step s { s with released := s.released + s.s0.ob, s0 := Slot.empty, failed := 1, phase := 2,
                      req := 0, deferred := 0, susp := 0 }
  | errLive1 (s : S) :
      s.phase = 1 → 2 ≤ s.s1.st →
      Step s { s with released := s.released + s.s1.ob, s1 := Slot.empty, failed := 1, phase := 2,
                      req := 0, deferred := 0, susp := 0 }
  | errOther0 (s : S) :
      s.phase ≠ 1 → 2 ≤ s.s0.st →
      Step s { s with released := s.released + s.s0.ob, s0 := Slot.empty, failed := 1 }
  | errOther1 (s : S) :
      s.phase ≠ 1 → 2 ≤ s.s1.st →
      Step s { s with released := s.released + s.s1.ob, s1 := Slot.empty, failed := 1 }
  /-- `lc_tick`: capacity returned, exactly one wake for the retained damage. -/
  | wakeReq (s : S) :
      s.phase = 1 → s.deferred = 1 → s.susp = 0 → (s.s0.st = 0 ∨ s.s1.st = 0) →
      Step s { s with deferred := 0, wakes := s.wakes + 1, req := 1 }
  | wakeSusp (s : S) :
      s.phase = 1 → s.deferred = 1 → s.susp = 1 → (s.s0.st = 0 ∨ s.s1.st = 0) →
      Step s { s with deferred := 0, wakes := s.wakes + 1 }
  /-- `lc_request_close` admitted: the session is read-only, clean or explicitly discarded.
      Stop admitting work and suppress retries. -/
  | close (s : S) (dsc : Nat) :
      s.phase = 1 → dsc ≤ 1 → (s.editable = 0 ∨ s.clean = 1 ∨ dsc = 1) →
      Step s { s with phase := 2, req := 0, deferred := 0, susp := 0, discard := dsc }
  /-- `lc_request_close` vetoed: unsaved edits and no discard keep the window live. -/
  | closeVeto (s : S) :
      s.phase = 1 → s.editable = 1 → s.clean = 0 → Step s { s with vetoes := s.vetoes + 1 }
  /-- `lc_fail` from the live phase and elsewhere. -/
  | failLive (s : S) :
      s.phase = 1 →
      Step s { s with failed := 1, phase := 2, req := 0, deferred := 0, susp := 0 }
  | failOther (s : S) : s.phase ≠ 1 → Step s { s with failed := 1 }
  /-- `lc_drain`: every slot free and nothing pinned. -/
  | drain (s : S) :
      s.phase = 2 → s.s0.st = 0 → s.s1.st = 0 → s.pinned = 0 → Step s { s with phase := 3 }
  /-- `lc_timeout`: the bounded wait expired with an occupied slot. -/
  | timeout (s : S) :
      s.phase = 2 → (s.s0.st ≠ 0 ∨ s.s1.st ≠ 0) → Step s { s with pinned := 1, failed := 1 }
  /-- `lc_teardown`: drained, nothing pinned, no outstanding work. -/
  | teardown (s : S) :
      s.phase = 3 → s.pinned = 0 → s.s0.st = 0 → s.s1.st = 0 → Step s { s with phase := 0 }
  /-- `lc_save_begin`: live, editable, not disabled, no save running. -/
  | saveBegin (s : S) :
      s.phase = 1 → s.editable = 1 → s.saveOff = 0 → s.saving = 0 → Step s { s with saving := 1 }
  /-- `lc_save_end`: verified replacement advances the baseline. At the counter ceiling the
      production code checks the successor like every other counter (`succ_u64`) and fails the
      host instead of saturating; as for the other counters, that refusal is the absence of
      this step plus `failLive`/`failOther`, not a separate transition. -/
  | saveVerified (s : S) :
      s.saving = 1 → Step s { s with saving := 0, baseline := s.baseline + 1, clean := 1 }
  /-- Conflict and failures before the rename keep the baseline. -/
  | saveKeep (s : S) : s.saving = 1 → Step s { s with saving := 0 }
  /-- An uncertain replacement disables further saves. -/
  | saveUncertain (s : S) : s.saving = 1 → Step s { s with saving := 0, saveOff := 1 }

inductive Reach : S → Prop where
  | init (e : Nat) : e ≤ 1 → Reach (initS e)
  | step {s s' : S} : Reach s → Step s s' → Reach s'

theorem init_inv (e : Nat) (_he : e ≤ 1) : Inv (initS e) := by
  simp [Inv, SlotOk, initS, Slot.empty]

set_option maxHeartbeats 4000000 in
theorem inv_step {s s' : S} (h : Inv s) (hs : Step s s') : Inv s' := by
  unfold Inv SlotOk at h ⊢
  cases hs <;> dsimp only [initS, Slot.empty] <;> grind (splits := 50)

theorem inv_reach {s : S} (h : Reach s) : Inv s := by
  induction h with
  | init e he => exact init_inv e he
  | step _ hs ih => exact inv_step ih hs

/-- Conservation: every successful nonnil encode created one obligation, each is retired
    exactly once (by a completion or by abandonment), and what is outstanding is exactly what
    the occupied slots hold. -/
theorem conserve {s : S} (h : Reach s) : s.created = s.released + s.s0.ob + s.s1.ob :=
  (inv_reach h).1

theorem released_le_created {s : S} (h : Reach s) : s.released ≤ s.created := by
  have := (inv_reach h).1
  omega

theorem ack_le_demand {s : S} (h : Reach s) : s.ack ≤ s.demand :=
  (inv_reach h).2.1

theorem ack_mono {s s' : S} (hs : Step s s') : s.ack ≤ s'.ack ∨ s.phase = 0 := by
  cases hs <;> dsimp only [initS, Slot.empty] <;> omega

theorem released_mono {s s' : S} (hs : Step s s') : s.released ≤ s'.released ∨ s.phase = 0 := by
  cases hs <;> dsimp only [initS, Slot.empty] <;> omega

theorem created_mono {s s' : S} (hs : Step s s') : s.created ≤ s'.created ∨ s.phase = 0 := by
  cases hs <;> dsimp only [initS, Slot.empty] <;> omega

/-- Matching-source publication: an encode happens only for the exact current descriptor that
    a successful prepare produced. A permanent prepare failure leaves the old stamp, which no
    longer matches once anything changed, so the previous image is never submitted. -/
theorem encode_exact {s s' : S} (hs : Step s s') (hc : s'.created ≠ s.created) :
    s.prepOk = 1 ∧ s.prepGen = s.gen ∧ s.prepDsc = s.dsc ∨ s.phase = 0 := by
  cases hs <;> dsimp only [initS, Slot.empty] at hc ⊢ <;> omega

/-- The same holds for an empty (toolbar-only, `b = 0`) encode, which creates no obligation: a
    slot moves from reserved to encoded, with or without a submission, only for the exact
    prepared descriptor. -/
theorem encode_any_exact {s s' : S} (hs : Step s s')
    (h0 : (s.s0.st = 1 ∧ s'.s0.st = 2) ∨ (s.s1.st = 1 ∧ s'.s1.st = 2)) :
    s.prepOk = 1 ∧ s.prepGen = s.gen ∧ s.prepDsc = s.dsc := by
  cases hs <;> dsimp only [initS, Slot.empty] at h0 ⊢ <;> first | omega | grind

/-- A draw callback that finds the host busy retains the damage and acknowledges nothing: the
    request is consumed, the retained flag is set and no slot, serial or obligation changes. -/
theorem busy_draw_retains {s : S} (hp : s.phase = 1) :
    ∃ s', Step s s' ∧ s'.deferred = 1 ∧ s'.req = 0 ∧ s'.demand = s.demand ∧ s'.ack = s.ack ∧
      s'.created = s.created :=
  ⟨{ s with req := 0, deferred := 1 }, Step.beginBusy s hp, rfl, rfl, rfl, rfl, rfl⟩

/-- The wake is guaranteed: after a busy draw, as soon as a slot is free (and drawing is not
    suspended) one `lc_tick` issues exactly one display request and clears the retained
    flag. The host reaches it on unwind and from the service timer. -/
theorem busy_wake {s : S} (hp : s.phase = 1) (hs : s.susp = 0) (hf : s.s0.st = 0 ∨ s.s1.st = 0) :
    ∃ s1 s2, Step s s1 ∧ Step s1 s2 ∧ s2.req = 1 ∧ s2.deferred = 0 ∧ s2.wakes = s.wakes + 1 :=
  ⟨{ s with req := 0, deferred := 1 },
   { s with req := 1, deferred := 0, wakes := s.wakes + 1 },
   Step.beginBusy s hp, Step.wakeReq { s with req := 0, deferred := 1 } hp rfl hs hf, rfl, rfl, rfl⟩

/-- A busy or abandoned attempt neither acknowledges damage nor creates an obligation. -/
theorem retry_preserves {s s' : S} (hs : Step s s') (hr : s'.deferred = 1 ∧ s.deferred = 0 ∧ s.phase = 1 ∧ s'.phase = 1) :
    s'.ack = s.ack ∧ s'.created = s.created := by
  cases hs <;> dsimp only [initS, Slot.empty] at hr ⊢ <;> omega

/-- The generation changes only in a live editable window (or at a fresh open). -/
theorem gen_authorized {s s' : S} (hs : Step s s') (hg : s'.gen ≠ s.gen) :
    (s.phase = 1 ∧ s.editable = 1) ∨ s.phase = 0 := by
  cases hs <;> dsimp only [initS, Slot.empty] at hg ⊢ <;> omega

/-- A read-only window never advances its baseline (no persistence). -/
theorem read_only_baseline {s s' : S} (h : Reach s) (hs : Step s s') (ro : s.editable = 0)
    (alive : s.phase ≠ 0) : s'.baseline = s.baseline := by
  have hi : s.saving = 1 → s.editable = 1 := by
    obtain ⟨_, _, _, _, _, _, _, _, _, _, hv, _⟩ := inv_reach h
    exact hv
  cases hs <;> dsimp only [initS, Slot.empty] <;> omega

/-- The baseline advances only by a verified save that was granted earlier. -/
theorem baseline_verified_only {s s' : S} (hs : Step s s') (hb : s'.baseline ≠ s.baseline) :
    s.saving = 1 ∨ s.phase = 0 := by
  cases hs <;> dsimp only [initS, Slot.empty] at hb ⊢ <;> omega

/-- Outside the live phase nothing new is admitted: the damage serial and the incarnation
    counter are frozen (a destroyed window may be reopened with a fresh identity). -/
theorem closed_admits_nothing {s s' : S} (hs : Step s s') (hp : s.phase ≠ 1) (alive : s.phase ≠ 0) :
    s'.demand = s.demand ∧ s'.nextInc = s.nextInc ∧ s'.gen = s.gen := by
  cases hs <;> dsimp only [initS, Slot.empty] at hp alive ⊢ <;> omega

/-- Destruction needs zero outstanding work and no pin. -/
theorem destroy_needs_quiet {s s' : S} (hs : Step s s') (hp : s'.phase = 0) (alive : s.phase ≠ 0) :
    s.s0.st = 0 ∧ s.s1.st = 0 ∧ s.pinned = 0 := by
  cases hs <;> dsimp only [initS, Slot.empty] at hp alive ⊢ <;> omega

/-- A drained window with a free slot pair is destroyed in one step. -/
theorem quiet_can_destroy {s : S} (hp : s.phase = 3) (h0 : s.s0.st = 0) (h1 : s.s1.st = 0)
    (hz : s.pinned = 0) : ∃ s', Step s s' ∧ s'.phase = 0 :=
  ⟨{ s with phase := 0 }, Step.teardown s hp hz h0 h1, rfl⟩

/-- Progress under the assumption that the completion (or a confirmed abandonment) is
    delivered: a stopping window whose slot pair is free drains, then is destroyed. -/
theorem drain_then_destroy {s : S} (hp : s.phase = 2) (h0 : s.s0.st = 0) (h1 : s.s1.st = 0)
    (hz : s.pinned = 0) : ∃ s1 s2, Step s s1 ∧ Step s1 s2 ∧ s2.phase = 0 :=
  ⟨{ s with phase := 3 }, { s with phase := 0 }, Step.drain s hp h0 h1 hz,
    Step.teardown { s with phase := 3 } rfl hz h0 h1, rfl⟩

/-- Every occupied slot can be completed (success or confirmed abandonment), after which the
    window is no longer busy on that slot. Together with `drain_then_destroy` a window closed
    while busy drains and is destroyed. -/
theorem complete_slot0 {s : S} (h : 2 ≤ s.s0.st) :
    ∃ s', Step s s' ∧ s'.s0.st = 0 ∧ s'.s1 = s.s1 ∧ s'.phase = s.phase ∧ s'.pinned = s.pinned := by
  by_cases hk : s.ack ≤ s.s0.serial
  · exact ⟨_, Step.doneNew0 s h hk, rfl, rfl, rfl, rfl⟩
  · exact ⟨_, Step.doneOld0 s h (by omega), rfl, rfl, rfl, rfl⟩

theorem complete_slot1 {s : S} (h : 2 ≤ s.s1.st) :
    ∃ s', Step s s' ∧ s'.s1.st = 0 ∧ s'.s0 = s.s0 ∧ s'.phase = s.phase ∧ s'.pinned = s.pinned := by
  by_cases hk : s.ack ≤ s.s1.serial
  · exact ⟨_, Step.doneNew1 s h hk, rfl, rfl, rfl, rfl⟩
  · exact ⟨_, Step.doneOld1 s h (by omega), rfl, rfl, rfl, rfl⟩

/-- Close while busy with only slot 0 occupied: complete it, drain and destroy. -/
theorem close_busy_progress {s : S} (hp : s.phase = 2) (h0 : 2 ≤ s.s0.st) (h1 : s.s1.st = 0)
    (hz : s.pinned = 0) : ∃ s1 s2 s3, Step s s1 ∧ Step s1 s2 ∧ Step s2 s3 ∧ s3.phase = 0 := by
  obtain ⟨a, ha, ha0, ha1, hap, hapin⟩ := complete_slot0 h0
  have hs1 : a.s1.st = 0 := by rw [ha1]; exact h1
  refine ⟨a, { a with phase := 3 }, { a with phase := 0 }, ha, ?_, ?_, rfl⟩
  · exact Step.drain a (by rw [hap]; exact hp) ha0 hs1 (by rw [hapin]; exact hz)
  · exact Step.teardown { a with phase := 3 } rfl (by rw [hapin]; exact hz) ha0 hs1

/-- A dirty editable window is never closed without an explicit discard (or a failure). -/
theorem dirty_close_needs_discard {s : S} (h : Reach s) (hp : s.phase = 2 ∨ s.phase = 3)
    (he : s.editable = 1) (hc : s.clean = 0) : s.discard = 1 ∨ s.failed = 1 := by
  obtain ⟨_, _, _, _, _, _, _, _, _, _, _, _, _, _, _, _, _, hd⟩ := inv_reach h
  exact hd hp he hc

/-- A veto changes nothing but the veto count: the window stays live and dirty. -/
theorem veto_keeps_live {s : S} (hp : s.phase = 1) (he : s.editable = 1) (hc : s.clean = 0) :
    ∃ s', Step s s' ∧ s'.phase = 1 ∧ s'.clean = 0 ∧ s'.baseline = s.baseline ∧
      s'.vetoes = s.vetoes + 1 :=
  ⟨{ s with vetoes := s.vetoes + 1 }, Step.closeVeto s hp he hc, hp, hc, rfl, rfl⟩

/-- Clean flips from dirty to clean only by an edit that returns to the baseline in a live
    editable window, or by a verified save. -/
theorem clean_up_cause {s s' : S} (hs : Step s s') (h0 : s.clean = 0) (h1 : s'.clean = 1) :
    s.saving = 1 ∨ (s.phase = 1 ∧ s.editable = 1) ∨ s.phase = 0 := by
  cases hs <;> dsimp only [initS, Slot.empty] at h0 h1 ⊢ <;> omega

/-- A read-only window is never dirty. -/
theorem read_only_clean {s : S} (h : Reach s) (ro : s.editable = 0) : s.clean = 1 := by
  have hi := inv_reach h
  unfold Inv at hi
  omega

/-! Checked arithmetic of `checked.odin`, modelled over `Nat` with an explicit limit `L`
    (`L = 2^64 - 1` or `2^32 - 1`, or smaller to reach the failure path). Failure is decided
    before any narrowing, and success implies the exact mathematical value fits. -/

def succWithin (x L : Nat) : Bool := decide (x < L)

def addWithin (a b L : Nat) : Bool := decide (a ≤ L) && decide (b ≤ L - a)

def mulWithin (a b L : Nat) : Bool := decide (a = 0) || decide (b ≤ L / a)

def bgraOk (w h L : Nat) : Bool := mulWithin w h L && mulWithin (w * h) 4 L

theorem succ_within_iff (x L : Nat) : succWithin x L = true ↔ x + 1 ≤ L := by
  simp [succWithin]
  omega

theorem add_within_iff (a b L : Nat) : addWithin a b L = true ↔ a + b ≤ L := by
  simp [addWithin]
  omega

theorem mul_within_iff (a b L : Nat) : mulWithin a b L = true ↔ a * b ≤ L := by
  unfold mulWithin
  by_cases ha : a = 0
  · subst ha
    simp
  · have hpos : 0 < a := Nat.pos_of_ne_zero ha
    simp [ha, Nat.le_div_iff_mul_le hpos, Nat.mul_comm]

theorem bgra_ok_iff (w h L : Nat) : bgraOk w h L = true ↔ w * h * 4 ≤ L := by
  unfold bgraOk
  simp only [Bool.and_eq_true, mul_within_iff]
  constructor
  · intro hh
    omega
  · intro hh
    refine ⟨?_, by omega⟩
    omega

/-- No wrap: a checked sum below a limit under `2^64` is exact after narrowing. -/
theorem add_no_wrap (a b L : Nat) (hL : L < 2 ^ 64) (h : addWithin a b L = true) :
    (a + b) % 2 ^ 64 = a + b := by
  rw [add_within_iff] at h
  exact Nat.mod_eq_of_lt (by omega)

theorem succ_no_wrap (x L : Nat) (hL : L < 2 ^ 64) (h : succWithin x L = true) :
    (x + 1) % 2 ^ 64 = x + 1 := by
  rw [succ_within_iff] at h
  exact Nat.mod_eq_of_lt (by omega)

/-- A refused operation is exactly an out-of-range sum: failure is decided before mutation. -/
theorem add_refused_iff (a b L : Nat) : addWithin a b L = false ↔ L < a + b := by
  have := add_within_iff a b L
  cases hh : addWithin a b L <;> simp_all <;> omega

end Emaki.DrawingWindow
