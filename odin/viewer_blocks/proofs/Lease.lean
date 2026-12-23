/-
  Lease.lean: the mathematical contract of the pin and publication decisions in
  `odin/viewer_blocks/lease.odin`.

  Scope. An independent step relation over one owner's lease: closed and bound flags, the bound
  source epoch, the resource generation, the live epoch, the last issued request serial, the
  phase of the single pin (0 idle, 1 pinned, 2 submitted), the pinned serial, epoch and
  generation, and the counters pins, releases and publications. Every field is a `Nat` and flags
  are 0 or 1. The counters of the implementation are 64 bit, so the bound `MAXV` is an explicit
  premise of every transition that increments the serial or the generation.

  Proved here (`Reach` is reachability from the empty lease):
  * the invariant `Inv` holds initially and is preserved by every step, including every
    rejection (`inv_reach`);
  * a held pin freezes the generation, epoch, closed and bound flags and the pinned serial, so a
    pinned generation cannot be replaced or freed (`pinned_frozen`);
  * a release happens only from a held pin and returns the lease to idle, and every held pin
    is counted (`release_only_from_pin`, `conserve`);
  * publication implies a successful report with unchanged authority (`publish_sound`) and
    never exceeds the number of releases (`publications_le_releases`);
  * a lease at the maximum serial or generation neither wraps nor advances
    (`exhausted_serial_holds`, `exhausted_generation_holds`);
  * a successful publish is reachable from empty (`publish_witness`).

  The vectors at zero, one, MAXV - 1 and MAXV for the serial decision are evaluated below and
  repeated by hand in `lease_test.odin`. They are not extracted mechanically.

  NOT covered: allocation, GPU pixels, resource contents, the Odin memory model, and the
  correspondence between this relation and the Odin code beyond those vectors. The Quint model
  and the replay establish the correspondence for the public decisions.

  No `sorry`, no `admit`, no `axiom`.
-/

namespace Emaki.ViewerBlocks

def MAXV : Nat := 18446744073709551615

structure S where
  closed : Nat
  bound : Nat
  epoch : Nat
  gen : Nat
  live : Nat
  last : Nat
  phase : Nat
  pser : Nat
  pep : Nat
  pgen : Nat
  pins : Nat
  rels : Nat
  pubs : Nat
  lastOk : Nat

def empty : S :=
  { closed := 0, bound := 0, epoch := 0, gen := 0, live := 0, last := 0, phase := 0, pser := 0,
    pep := 0, pgen := 0, pins := 0, rels := 0, pubs := 0, lastOk := 0 }

def Inv (s : S) : Prop :=
  s.phase ≤ 2 ∧ s.closed ≤ 1 ∧ s.bound ≤ 1 ∧
  s.pins = s.rels + (if s.phase = 0 then 0 else 1) ∧
  s.pubs ≤ s.rels ∧
  (s.closed = 1 → s.phase = 0 ∧ s.bound = 0) ∧
  (s.phase ≠ 0 → s.bound = 1 ∧ s.pser = s.last ∧ s.pep = s.epoch ∧ s.pgen = s.gen) ∧
  s.pser ≤ s.last ∧ s.last ≤ MAXV ∧ s.gen ≤ MAXV

/-- Serial decision with explicit exhaustion, evaluated in the vectors below. -/
def pinLast (last : Nat) : Option Nat :=
  if last < MAXV then some (last + 1) else none

/-- The public operations of `lease.odin`. Rejections are steps that change nothing. -/
inductive Step : S → S → Prop where
  | bindHit (s : S) (e : Nat) :
      s.closed = 0 → e ≠ 0 → s.phase = 0 → s.bound = 1 → s.epoch = e →
      Step s { s with live := e }
  | bindNew (s : S) (e : Nat) :
      s.closed = 0 → e ≠ 0 → s.phase = 0 → ¬ (s.bound = 1 ∧ s.epoch = e) → s.gen < MAXV →
      Step s { s with gen := s.gen + 1, epoch := e, live := e, bound := 1 }
  | bindReject (s : S) (e : Nat) :
      (s.closed = 1 ∨ e = 0 ∨ s.phase ≠ 0 ∨ (s.gen = MAXV ∧ ¬ (s.bound = 1 ∧ s.epoch = e))) →
      Step s s
  | observe (s : S) (e : Nat) : s.closed = 0 → Step s { s with live := e }
  | observeReject (s : S) (e : Nat) : s.closed = 1 → Step s s
  | pin (s : S) :
      s.closed = 0 → s.bound = 1 → s.phase = 0 → s.last < MAXV →
      Step s { s with last := s.last + 1, phase := 1, pser := s.last + 1, pep := s.epoch,
                      pgen := s.gen, pins := s.pins + 1 }
  | pinReject (s : S) :
      (s.closed = 1 ∨ s.bound = 0 ∨ s.phase ≠ 0 ∨ s.last = MAXV) → Step s s
  | submit (s : S) (n : Nat) : s.phase = 1 → n = s.pser → Step s { s with phase := 2 }
  | submitReject (s : S) (n : Nat) : (s.phase ≠ 1 ∨ n ≠ s.pser) → Step s s
  | discard (s : S) (n : Nat) :
      s.phase = 1 → n = s.pser → Step s { s with phase := 0, rels := s.rels + 1 }
  | discardReject (s : S) (n : Nat) : (s.phase ≠ 1 ∨ n ≠ s.pser) → Step s s
  | terminalPublish (s : S) (n : Nat) :
      s.phase = 2 → n = s.pser → s.pep = s.live → s.pgen = s.gen →
      Step s { s with phase := 0, rels := s.rels + 1, pubs := s.pubs + 1, lastOk := 1 }
  | terminalQuiet (s : S) (n ok : Nat) :
      s.phase = 2 → n = s.pser → ok ≤ 1 → (ok = 0 ∨ s.pep ≠ s.live ∨ s.pgen ≠ s.gen) →
      Step s { s with phase := 0, rels := s.rels + 1, lastOk := ok }
  | terminalReject (s : S) (n : Nat) : (s.phase ≠ 2 ∨ n ≠ s.pser) → Step s s
  | close (s : S) :
      s.closed = 0 → s.phase = 0 → Step s { s with closed := 1, bound := 0 }
  | closeIdem (s : S) : s.closed = 1 → Step s s
  | closeBusy (s : S) : s.closed = 0 → s.phase ≠ 0 → Step s s

inductive Reach : S → Prop where
  | init : Reach empty
  | step {s t : S} : Reach s → Step s t → Reach t

theorem init_inv : Inv empty := by
  unfold Inv empty MAXV
  decide

set_option maxHeartbeats 4000000 in
theorem inv_step {s t : S} (h : Inv s) (hs : Step s t) : Inv t := by
  unfold Inv at h ⊢
  cases hs <;> grind (splits := 50)

theorem inv_reach {s : S} (h : Reach s) : Inv s := by
  induction h with
  | init => exact init_inv
  | step _ hs ih => exact inv_step ih hs

/-- Every issued pin is either released or currently held. -/
theorem conserve {s : S} (h : Reach s) :
    s.pins = s.rels + (if s.phase = 0 then 0 else 1) :=
  (inv_reach h).2.2.2.1

theorem publications_le_releases {s : S} (h : Reach s) : s.pubs ≤ s.rels :=
  (inv_reach h).2.2.2.2.1

/-- While a pin is held the generation, epoch, flags and pinned serial are frozen, so the
    pinned generation can be neither replaced nor freed. -/
theorem pinned_frozen {s t : S} (hs : Step s t) (hp : s.phase ≠ 0) :
    t.gen = s.gen ∧ t.epoch = s.epoch ∧ t.closed = s.closed ∧ t.bound = s.bound ∧
      t.pser = s.pser := by
  cases hs <;> grind

/-- Releases come only from a held pin and return the lease to idle. -/
theorem release_only_from_pin {s t : S} (hs : Step s t) (hr : t.rels = s.rels + 1) :
    s.phase ≠ 0 ∧ t.phase = 0 := by
  cases hs <;> grind

/-- Publication implies a successful report with the pinned authority still current. -/
theorem publish_sound {s t : S} (hs : Step s t) (hp : t.pubs = s.pubs + 1) :
    t.lastOk = 1 ∧ s.phase = 2 ∧ s.pep = s.live ∧ s.pgen = s.gen := by
  cases hs <;> grind

/-- A lease at the maximum serial does not advance and one at the maximum generation does not
    replace. -/
theorem exhausted_serial_holds {s t : S} (hs : Step s t) (hm : s.last = MAXV) :
    t.last = s.last := by
  cases hs <;> grind

theorem exhausted_generation_holds {s t : S} (hs : Step s t) (hm : s.gen = MAXV) :
    t.gen = s.gen := by
  cases hs <;> grind

theorem pin_matches_decision {s t : S} (hs : Step s t) (hc : t.last ≠ s.last) :
    pinLast s.last = some t.last := by
  cases hs <;> grind [pinLast]

example : pinLast 0 = some 1 := by decide
example : pinLast 1 = some 2 := by decide
example : pinLast (MAXV - 1) = some MAXV := by decide
example : pinLast MAXV = none := by decide

/-- A bound lease can pin, submit and publish from empty. -/
theorem publish_witness : ∃ s, Reach s ∧ s.pubs = 1 :=
  ⟨_,
    Reach.step
      (Reach.step
        (Reach.step
          (Reach.step Reach.init
            (Step.bindNew empty 1 (by decide) (by decide) (by decide) (by decide) (by decide)))
          (Step.pin _ (by decide) (by decide) (by decide) (by decide)))
        (Step.submit _ 1 (by decide) (by decide)))
      (Step.terminalPublish _ 1 (by decide) (by decide) (by decide) (by decide)),
    rfl⟩

end Emaki.ViewerBlocks
