import Std.Tactic

namespace VideoHost

-- Components are lossless encodings of value tuples, never hashes.
structure Key where
  lifetime : Nat
  surface : Nat
  frame : Nat
  batch : Nat
  layout : Nat
  damage : Nat
  placements : Nat
  geometry : Nat := 0
  deriving DecidableEq

inductive Phase where
  | recording | uncertain | submitted | discarded | succeeded | failed | gone
  deriving DecidableEq

inductive Fact where
  | authorize | abandon | submit | success | error | drained
  deriving DecidableEq

-- drained certifies that the composer has retired every obligation.
def advance (p : Phase) (f : Fact) : Phase :=
  match p, f with
  | .recording, .authorize => .uncertain
  | .recording, .abandon | .uncertain, .abandon => .discarded
  | .uncertain, .submit => .submitted
  | .uncertain, .success | .submitted, .success => .succeeded
  | .uncertain, .error | .submitted, .error => .failed
  | .discarded, .drained | .succeeded, .drained | .failed, .drained => .gone
  | q, _ => q

def step (owner supplied : Key) (p : Phase) (f : Fact) : Phase :=
  if owner = supplied then advance p f else p

def releases (owner supplied : Key) (p : Phase) (f : Fact) : Bool :=
  decide (p ≠ .gone ∧ step owner supplied p f = .gone)

def publish (owner supplied live : Key) (p : Phase) (f : Fact)
    (token passOK openNow : Bool) : Bool :=
  releases owner supplied p f && decide (p = .succeeded) &&
    decide (owner = live) && token && passOK && openNow

theorem stale_ignored (a b : Key) (p : Phase) (f : Fact) (h : a ≠ b) :
    step a b p f = p ∧ releases a b p f = false := by
  by_cases hg : p = .gone <;> simp [releases, step, h, hg]

theorem release_contract (a b : Key) (p : Phase) (f : Fact) :
    releases a b p f = true ↔ a = b ∧ f = .drained ∧
      (p = .discarded ∨ p = .succeeded ∨ p = .failed) := by
  by_cases h : a = b
  · subst b
    cases p <;> cases f <;> simp [releases, step, advance]
  · simp [h, (stale_ignored a b p f h).2]

theorem publication_contract (a b live : Key) (p : Phase) (f : Fact)
    (token ok active : Bool) :
    publish a b live p f token ok active = true ↔
      a = b ∧ a = live ∧ p = .succeeded ∧ f = .drained ∧
      token = true ∧ ok = true ∧ active = true := by
  simp only [publish, Bool.and_eq_true, release_contract, decide_eq_true_eq]
  constructor
  · rintro ⟨⟨⟨⟨⟨⟨hab, hf, _⟩, hp⟩, hl⟩, ht⟩, ho⟩, ha⟩
    exact ⟨hab, hl, hp, hf, ht, ho, ha⟩
  · rintro ⟨hab, hl, hp, hf, ht, ho, ha⟩
    exact ⟨⟨⟨⟨⟨⟨hab, hf, Or.inr (Or.inl hp)⟩, hp⟩, hl⟩, ht⟩, ho⟩, ha⟩

theorem no_publication (a b live : Key) (p : Phase) (f : Fact)
    (t ok active : Bool)
    (bad : a ≠ b ∨ a ≠ live ∨ p ≠ .succeeded ∨ t = false ∨ ok = false ∨ active = false) :
    publish a b live p f t ok active ≠ true := by
  intro h
  obtain ⟨rfl, rfl, rfl, _, rfl, rfl, rfl⟩ := (publication_contract a b live p f t ok active).mp h
  simp at bad

-- A submitted path cannot cross onto the discard path, even after failure.
def committed (p : Phase) : Bool :=
  match p with
  | .submitted | .succeeded | .failed | .gone => true
  | _ => false

theorem exclusive (p : Phase) (f : Fact) :
    (committed p = true → committed (advance p f) = true) ∧
    (p = .discarded → advance p f = .discarded ∨ advance p f = .gone) ∧
    (advance p f = .succeeded → p = .succeeded ∨
      ((p = .uncertain ∨ p = .submitted) ∧ f = .success)) := by
  cases p <;> cases f <;> decide

def count (a : Key) (p : Phase) : List (Key × Fact) → Nat
  | [] => 0
  | (b, f) :: xs =>
    (if releases a b p f then 1 else 0) + count a (step a b p f) xs

theorem once (a : Key) (xs : List (Key × Fact)) (p : Phase) :
    count a p xs ≤ if p = .gone then 0 else 1 := by
  induction xs generalizing p with
  | nil => simp [count]
  | cons x xs ih =>
    obtain ⟨b, f⟩ := x
    have bound := ih (step a b p f)
    by_cases hg : p = .gone
    · subst p
      have fixed : step a b .gone f = .gone := by cases f <;> simp [step, advance]
      simpa [count, releases, fixed] using bound
    · by_cases hn : step a b p f = .gone
      · simp [hn] at bound
        simp [count, releases, hg, hn, bound]
      · simpa [count, releases, hg, hn] using bound

theorem recording_excludes_submission (f : Fact) :
    advance .recording f ≠ .submitted ∧ advance .recording f ≠ .succeeded ∧
    advance .recording f ≠ .failed := by
  cases f <;> decide

-- A quarantine is permanent for this key. Even a claimed drain is refused.
def admitDrain (pinned retired : Bool) : Bool := !pinned && retired

theorem drain_contract (pinned retired : Bool) :
    admitDrain pinned retired = true ↔ pinned = false ∧ retired = true := by
  cases pinned <;> cases retired <;> decide

-- Allow a different live key and eligibility flags at every observation.
abbrev Observation := Key × Fact × Key × Bool × Bool × Bool

def publications (a : Key) (p : Phase) : List Observation → Nat
  | [] => 0
  | (b, f, live, t, ok, opn) :: xs =>
    (if publish a b live p f t ok opn then 1 else 0) +
      publications a (step a b p f) xs

theorem publish_once (a : Key) (xs : List Observation) (p : Phase) :
    publications a p xs ≤ 1 := by
  let events := fun (ys : List Observation) => ys.map (fun x => (x.1, x.2.1))
  have bound : publications a p xs ≤ count a p (events xs) := by
    induction xs generalizing p with
    | nil => simp [events, publications, count]
    | cons x xs ih =>
      obtain ⟨b, f, live, t, ok, opn⟩ := x
      simp only [publications, events, List.map_cons, count]
      apply Nat.add_le_add _ (ih _)
      cases h : releases a b p f <;> simp [publish, h] <;> split <;> decide
  exact Nat.le_trans bound (Nat.le_trans (once a (events xs) p) (by split <;> decide))

-- The native pair, completion cell and composer report are independent.
structure Evidence where
  conflict : Bool
  disposition : Option Bool
  terminal : Option Bool
  writer : Bool
  debt : Bool
  retired : Bool
  pinned : Bool
  untagged : Bool

def paired (e : Evidence) (p : Phase) : Prop :=
  match p with
  | .discarded => e.disposition = some false ∧ e.terminal = none
  | .succeeded => e.disposition = some true ∧ e.terminal = some true
  | .failed => e.disposition = some true ∧ e.terminal = some false
  | _ => False

instance (e : Evidence) (p : Phase) : Decidable (paired e p) := by
  cases p <;> unfold paired <;> infer_instance

def eligible (e : Evidence) (p : Phase) : Bool :=
  decide (paired e p) && !e.writer && !e.debt &&
    admitDrain (e.conflict || e.pinned || e.untagged) e.retired

def retire (e : Evidence) (a b : Key) (p : Phase) : Bool :=
  eligible e p && releases a b p .drained

def visible (e : Evidence) (a b live : Key) (p : Phase) (t ok opn : Bool) : Bool :=
  eligible e p && publish a b live p .drained t ok opn

theorem adapter_release (e : Evidence) (a b : Key) (p : Phase) :
    retire e a b p = true ↔ a = b ∧ paired e p ∧ e.writer = false ∧
      e.debt = false ∧ e.conflict = false ∧ e.pinned = false ∧ e.untagged = false ∧ e.retired = true := by
  cases p <;> simp [retire, eligible, release_contract, paired, admitDrain, and_assoc, and_left_comm, and_comm]

theorem adapter_publication (e : Evidence) (a b live : Key) (p : Phase) (t ok opn : Bool)
    (h : visible e a b live p t ok opn = true) :
    retire e a b p = true ∧ e.disposition = some true ∧ e.terminal = some true ∧
      a = live ∧ t = true ∧ ok = true ∧ opn = true := by
  simp only [visible, Bool.and_eq_true] at h
  obtain ⟨gate, pub⟩ := h
  obtain ⟨eq, current, hp, _, ht, ho, ha⟩ := (publication_contract _ _ _ _ _ _ _ _).mp pub
  subst p
  have r : retire e a b .succeeded = true :=
    by simp [retire, gate, release_contract, eq]
  have pair := ((adapter_release _ _ _ _).mp r).2.1
  exact ⟨r, pair.1, pair.2, current, ht, ho, ha⟩

-- Only consume a latched terminal on a positive disposition.
def joinTerminal (a b : Key) (p : Phase) (d result : Option Bool) : Phase :=
  match d, result with
  | some true, some success => step a b p (if success then .success else .error)
  | _, _ => p

theorem early_waits (a b : Key) (p : Phase) (d result : Option Bool)
    (h : joinTerminal a b p d result ≠ p) :
    d = some true ∧ result ≠ none ∧ a = b ∧ (p = .uncertain ∨ p = .submitted) := by
  by_cases eq : a = b
  · subst b
    cases d with
    | none => exact False.elim (h rfl)
    | some committed =>
      cases committed <;> cases result <;> try exact False.elim (h rfl)
      rename_i success
      cases success <;> cases p <;> simp_all [joinTerminal, step, advance]
  · cases d with
    | none => exact False.elim (h rfl)
    | some committed =>
      cases committed <;> cases result <;> simp [joinTerminal, step, eq] at h

-- Each boundary has its own callback key and independently sampled authority.
structure Checkpoint where
  supplied : Key
  live : Key
  allowed : Bool

def checkCopy (owner : Key) (prior : Bool) (c : Checkpoint) : Bool :=
  prior && decide (owner = c.supplied) && decide (owner = c.live) && c.allowed

def finalizeCopy (e : Evidence) (a b sampled : Key) (p : Phase)
    (token passOK openNow : Bool) (endRelease : Checkpoint) : Bool :=
  checkCopy a (visible e a b sampled p token passOK openNow) endRelease

def acknowledge (a : Key) (installed : Bool) (beforeClear : Checkpoint) : Bool :=
  checkCopy a installed beforeClear

def readCopy (a : Key) (approved : Bool) (now : Checkpoint) : Bool :=
  checkCopy a approved now

theorem check_contract (a : Key) (prior : Bool) (c : Checkpoint) :
    checkCopy a prior c = true ↔
      prior = true ∧ a = c.supplied ∧ a = c.live ∧ c.allowed = true := by
  simp [checkCopy, and_assoc]

theorem read_history (e : Evidence) (a b sampled : Key) (p : Phase)
    (t ok opn : Bool) (f d r : Checkpoint)
    (h : readCopy a (acknowledge a (finalizeCopy e a b sampled p t ok opn f) d) r = true) :
    retire e a b p = true ∧ e.disposition = some true ∧ e.terminal = some true ∧
    a = sampled ∧ t = true ∧ ok = true ∧ opn = true ∧
    a = f.live ∧ a = d.live ∧ a = r.live ∧ f.allowed ∧ d.allowed ∧ r.allowed := by
  unfold readCopy acknowledge finalizeCopy at h
  obtain ⟨hd, _, hr, ar⟩ := (check_contract _ _ _).mp h
  obtain ⟨hf, _, hc, ac⟩ := (check_contract _ _ _).mp hd
  obtain ⟨hv, _, hl, al⟩ := (check_contract _ _ _).mp hf
  obtain ⟨ret, disp, term, eq, ht, hok, ho⟩ := adapter_publication _ _ _ _ _ _ _ _ hv
  exact ⟨ret, disp, term, eq, ht, hok, ho, hl, hc, hr, al, ac, ar⟩

theorem invalidation (a : Key) (candidate : Bool) (f d r : Checkpoint) :
    let installed := checkCopy a candidate f
    let approved := acknowledge a installed d
    (a ≠ f.live → installed = false ∧ approved = false) ∧
    (a ≠ d.live → approved = false ∧ readCopy a approved r = false) ∧
    (a ≠ r.live → readCopy a approved r = false) := by
  dsimp only
  refine ⟨?_, ?_, ?_⟩ <;> intro h <;> simp [acknowledge, readCopy, checkCopy, h]

-- Accumulate contradictions for one occupied ticket, even across later reports.
def latch (owner supplied : Key) (prior contradiction : Bool) : Bool :=
  prior || (decide (owner = supplied) && contradiction)

theorem conflict_sticks (a b : Key) (prior next : Bool) :
    latch a b (latch a a prior true) next = true ∧
    (a ≠ b → latch a b prior true = prior) := by
  simp [latch]
  intro h
  simp [h]

theorem conflict_blocks (e : Evidence) (a b live : Key) (p : Phase)
    (t ok opn : Bool) (h : e.conflict = true) :
    retire e a b p = false ∧ visible e a b live p t ok opn = false := by
  simp [retire, visible, eligible, admitDrain, h]

def approval (a : Key) (installed : Bool) (d : Checkpoint) : Option Key :=
  if acknowledge a installed d then some a else none

def readApproved (a : Key) (stored : Option Key) (r : Checkpoint) : Bool :=
  readCopy a (decide (stored = some a)) r

theorem exact_approval (a b : Key) (installed : Bool) (d r : Checkpoint) :
    readApproved b (approval a installed d) r = true ↔
      acknowledge a installed d = true ∧ a = b ∧ checkCopy b true r = true := by
  cases h : acknowledge a installed d <;>
    simp [readApproved, approval, h, readCopy, checkCopy, and_assoc]

-- The raw post-conflict cell has no authority over the consumed evidence.
structure Disputed where
  phase : Phase
  outcome : Nat
  facts : Evidence
  late : Option Bool

def receiveLate (a b : Key) (s : Disputed) (result : Bool) : Disputed :=
  if a = b ∧ s.facts.conflict ∧ s.facts.writer then
    { s with facts := { s.facts with writer := false }, late := some result }
  else s

theorem disputed_frozen (a b live : Key) (s : Disputed) (result t ok opn : Bool)
    (h : s.facts.conflict = true) :
    let n := receiveLate a b s result
    n.phase = s.phase ∧ n.outcome = s.outcome ∧
    n.facts = { s.facts with writer := n.facts.writer } ∧
    retire n.facts a b n.phase = false ∧ visible n.facts a b live n.phase t ok opn = false := by
  unfold receiveLate
  split <;> simp [retire, visible, eligible, admitDrain, h]
  rw [← h]

theorem late_once (a : Key) (s : Disputed) (result other : Bool)
    (h : s.facts.conflict = true) (w : s.facts.writer = true) :
    let n := receiveLate a a s result
    n.late = some result ∧ n.facts.writer = false ∧ receiveLate a a n other = n := by
  simp [receiveLate, h, w]

theorem geometry_revokes (a : Key) (prior : Bool) (c : Checkpoint)
    (changed : a.surface ≠ c.live.surface) :
    checkCopy a prior c = false ∧ approval a prior c = none ∧
    readApproved a (some a) c = false := by
  have ne : a ≠ c.live := fun eq => changed (congrArg Key.surface eq)
  simp [approval, acknowledge, readApproved, readCopy, checkCopy, ne]

def publicClear (ordered current success : Bool) : Bool :=
  !ordered && current && success

theorem ordered_exclusion (current success : Bool) :
    publicClear true current success = false ∧
    publicClear false current success = (current && success) := by
  simp [publicClear]

-- Hold every other field fixed, including the supplied identity and permission.
-- Probe ownership without consulting the approval slot or the retirement phase.
theorem raw_geometry_probe (a : Key) (next : Nat) (changed : a.surface ≠ next) :
    checkCopy a true ⟨a, a, true⟩ = true ∧
    checkCopy a true ⟨a, { a with surface := next }, true⟩ = false := by
  have ne : a ≠ { a with surface := next } := fun eq => changed (congrArg Key.surface eq)
  simp [checkCopy, ne]

-- Each probe uses its own key. Both see the same generation change even
-- when their frame and batch differ and neither probe checks approval.
theorem paired_raw_geometry_probe (old current : Key) (next : Nat)
    (shared : old.surface = current.surface) (changed : current.surface ≠ next) :
    (checkCopy old true ⟨old, old, true⟩ = true ∧
      checkCopy current true ⟨current, current, true⟩ = true) ∧
    (checkCopy old true ⟨old, { old with surface := next }, true⟩ = false ∧
      checkCopy current true ⟨current, { current with surface := next }, true⟩ = false) := by
  have stale : old.surface ≠ next := shared.symm ▸ changed
  have history := raw_geometry_probe old next stale
  have inflight := raw_geometry_probe current next changed
  exact ⟨⟨history.1, inflight.1⟩, ⟨history.2, inflight.2⟩⟩

-- Both reads present their own exact keys, even granting each its old approval.
theorem same_metrics_retirement (old current : Key) (e : Evidence)
    (history now : Checkpoint) (done : eligible e .succeeded = true)
    (shared : old.surface = current.surface)
    (live : history.live.surface = now.live.surface)
    (changed : current.surface ≠ now.live.surface) :
    retire e current current .succeeded = true ∧
    retire e current current (step current current .succeeded .drained) = false ∧
    visible e current current now.live .succeeded true true true = false ∧
    approval current true now = none ∧
    readApproved old (some old) history = false ∧
    readApproved current (some current) now = false := by
  have stale : old.surface ≠ history.live.surface := by rw [shared, live]; exact changed
  have ne : current ≠ now.live := fun eq => changed (congrArg Key.surface eq)
  refine ⟨?_, ?_, ?_, (geometry_revokes current true now changed).2.1,
    (geometry_revokes old true history stale).2.2, (geometry_revokes current true now changed).2.2⟩
  · simp [retire, done, releases, step, advance]
  · simp [retire, releases, step, advance]
  · simp [visible, publish, ne]

-- A missing state is irreversible exhaustion. A startup publication is
-- provisional. Discovery revokes authority before abandonment can reenter.
inductive GeometryPhase where
  | startupPending | startupResize | startupRefused
  | unpublished | drawablePending | changePending (known : Bool)
  | viewportPending | ready
  deriving DecidableEq, Repr

abbrev Geometry := Option (Nat × GeometryPhase)

inductive DrawablePath where
  | equal | changed
  deriving DecidableEq, Repr

def advanceGeometry (n : Nat) (next : GeometryPhase) : Geometry :=
  if n < 2^64 - 1 then some (n + 1, next) else none

def invalidateGeometry (g : Geometry) : Geometry :=
  match g with
  | some (_, .startupRefused) => g
  | some (n, phase) =>
    advanceGeometry n (match phase with
      | .startupPending | .startupResize => phase
      | .unpublished | .changePending false => .unpublished
      | _ => .drawablePending)
  | none => none

def finishStartup (g : Geometry) (captured : Nat) (valid : Bool) : Geometry × Bool :=
  match g with
  | some (n, .startupPending) =>
    if valid then
      if captured = n then (some (n, .startupResize), true) else (some (n, .unpublished), false)
    else (some (n, .startupRefused), false)
  | _ => (g, false)

def finishStartupResize (g : Geometry) : Geometry :=
  match g with
  | some (n, .startupResize) => some (n, .drawablePending)
  | _ => g

-- An otherwise deliverable dirty frame request, before any backend borrow.
def frameCycleAdmitted (g : Geometry) : Bool :=
  match g with
  | none | some (_, .startupPending) | some (_, .startupResize)
  | some (_, .startupRefused) => false
  | _ => true

def confirmDrawable (g : Geometry) (captured : Nat) (valid : Bool)
    (path : DrawablePath) : Geometry :=
  match g with
  | some (n, phase) =>
    if frameCycleAdmitted g = true ∧ captured = n ∧ valid = true then
      match path with
      | .equal => if phase = .drawablePending then some (n, .viewportPending) else g
      | .changed =>
        match phase with
        | .startupPending | .startupResize | .startupRefused => g
        | .unpublished => advanceGeometry n (.changePending false)
        | .changePending known => advanceGeometry n (.changePending known)
        | _ => advanceGeometry n (.changePending true)
    else g
  | none => none

def publishChanged (g : Geometry) (captured : Nat) (valid : Bool) : Geometry :=
  match g with
  | some (n, .changePending _) =>
    if captured = n ∧ valid = true then some (n, .drawablePending) else g
  | _ => g

def resampleGeometry (g : Geometry) (captured : Nat) (valid : Bool) : Geometry :=
  match g with
  | some (n, .viewportPending) =>
    if captured = n ∧ valid = true then some (n, .ready) else g
  | _ => g

def geometryReady (g : Geometry) : Bool :=
  match g with
  | some (_, .ready) => true
  | _ => false

def geometryCheckpoint (g : Geometry) (c : Checkpoint) : Checkpoint :=
  match g with
  | some (generation, phase) =>
    { c with live := { c.live with geometry := generation },
             allowed := c.allowed && geometryReady (some (generation, phase)) }
  | none => { c with allowed := false }

theorem drawable_confirms_only_sampled (n older : Nat) (older_ne : older ≠ n)
    (path : DrawablePath) :
    confirmDrawable (some (n, .drawablePending)) older true path = some (n, .drawablePending) ∧
    confirmDrawable (some (n, .drawablePending)) n false path = some (n, .drawablePending) := by
  cases path <;> simp [confirmDrawable, frameCycleAdmitted, older_ne]

theorem confirmation_requires_resample (n : Nat) (older : Nat) (stale : older ≠ n) :
    let pending : Geometry := some (n, .drawablePending)
    let confirmed := confirmDrawable pending n true .equal
    geometryReady pending = false ∧ resampleGeometry pending n true = pending ∧
    confirmed = some (n, .viewportPending) ∧ geometryReady confirmed = false ∧
    resampleGeometry confirmed older true = confirmed ∧
    resampleGeometry confirmed n true = some (n, .ready) := by
  simp [confirmDrawable, frameCycleAdmitted, resampleGeometry, geometryReady, stale]

theorem startup_race_leaves_provisional_metrics_unpublished (n : Nat) (below : n < 2^64 - 1) :
    let invalidated := invalidateGeometry (some (n, .startupPending))
    finishStartup invalidated n true = (some (n + 1, .unpublished), false) ∧
    confirmDrawable (some (n + 1, .unpublished)) (n + 1) true .equal =
      some (n + 1, .unpublished) := by
  simp [invalidateGeometry, advanceGeometry, below, finishStartup, confirmDrawable, frameCycleAdmitted]

theorem startup_publication_requires_drawable (n : Nat) :
    let published := finishStartup (some (n, .startupPending)) n true
    let afterResize := finishStartupResize published.1
    published = (some (n, .startupResize), true) ∧
    frameCycleAdmitted published.1 = false ∧
    geometryReady published.1 = false ∧ resampleGeometry published.1 n true = published.1 ∧
    frameCycleAdmitted afterResize = true ∧ geometryReady afterResize = false := by
  simp [finishStartup, finishStartupResize, frameCycleAdmitted, geometryReady, resampleGeometry]

theorem startup_frame_requests_preserve_invalidation (n : Nat) (below : n < 2^64 - 1)
    (phase : GeometryPhase) (startup : phase = .startupPending ∨ phase = .startupResize)
    (captured : Nat) (valid : Bool) (path : DrawablePath) :
    let before := some (n, phase)
    let notified := invalidateGeometry before
    frameCycleAdmitted before = false ∧
    notified = some (n + 1, phase) ∧ frameCycleAdmitted notified = false ∧
    confirmDrawable notified captured valid path = notified := by
  rcases startup with h | h <;> subst phase <;>
    simp [invalidateGeometry, advanceGeometry, below, frameCycleAdmitted, confirmDrawable]

theorem invalid_startup_is_terminal (n sampled retry : Nat) (valid : Bool)
    (path : DrawablePath) :
    let refused := (finishStartup (some (n, .startupPending)) sampled false).1
    refused = some (n, .startupRefused) ∧
    finishStartup refused retry true = (refused, false) ∧
    finishStartupResize refused = refused ∧ invalidateGeometry refused = refused ∧
    frameCycleAdmitted refused = false ∧ confirmDrawable refused retry valid path = refused ∧
    publishChanged refused retry valid = refused ∧ resampleGeometry refused retry valid = refused ∧
    geometryReady refused = false := by
  simp [finishStartup, finishStartupResize, invalidateGeometry, frameCycleAdmitted,
    confirmDrawable, publishChanged, resampleGeometry, geometryReady]

theorem changed_requires_reacquisition (n : Nat) (below : n < 2^64 - 1) :
    let discovered := confirmDrawable (some (n, .ready)) n true .changed
    let published := publishChanged discovered (n + 1) true
    discovered = some (n + 1, .changePending true) ∧ geometryReady discovered = false ∧
    confirmDrawable discovered (n + 1) true .equal = discovered ∧
    published = some (n + 1, .drawablePending) ∧ geometryReady published = false ∧
    resampleGeometry published (n + 1) true = published ∧
    confirmDrawable published (n + 1) true .equal = some (n + 1, .viewportPending) := by
  simp [confirmDrawable, frameCycleAdmitted, advanceGeometry, publishChanged, resampleGeometry, geometryReady, below]

theorem changed_callouts_cannot_confirm_superseded_geometry (n : Nat) (below : n < 2^64 - 1) :
    let duringAbandon := invalidateGeometry (some (n, .changePending true))
    let duringResize := invalidateGeometry (some (n, .drawablePending))
    publishChanged duringAbandon n true = duringAbandon ∧
    confirmDrawable duringResize n true .equal = duringResize ∧
    resampleGeometry duringResize n true = duringResize ∧
    geometryReady duringAbandon = false ∧ geometryReady duringResize = false := by
  simp [invalidateGeometry, advanceGeometry, below, publishChanged, confirmDrawable, frameCycleAdmitted,
    resampleGeometry, geometryReady]

theorem abandoned_first_tuple_is_not_a_comparison_tuple (n : Nat) (below : n < 2^64 - 1) :
    let raced := invalidateGeometry (some (n, .changePending false))
    raced = some (n + 1, .unpublished) ∧
    confirmDrawable raced (n + 1) true .equal = raced := by
  simp [invalidateGeometry, advanceGeometry, confirmDrawable, frameCycleAdmitted, below]

theorem changed_discovery_at_limit_exhausts (phase : GeometryPhase)
    (entered : frameCycleAdmitted (some (2^64 - 1, phase)) = true) :
    confirmDrawable (some (2^64 - 1, phase)) (2^64 - 1) true .changed = none := by
  cases phase <;> simp_all [confirmDrawable, frameCycleAdmitted, advanceGeometry]

theorem geometry_exhaustion_is_permanent (phase : GeometryPhase)
    (live : phase ≠ .startupRefused) (captured : Nat) (valid : Bool) (path : DrawablePath) :
    let exhausted := invalidateGeometry (some (2^64 - 1, phase))
    exhausted = none ∧ invalidateGeometry exhausted = none ∧
    confirmDrawable exhausted captured valid path = none ∧
    publishChanged exhausted captured valid = none ∧
    finishStartup exhausted captured valid = (none, false) ∧
    resampleGeometry exhausted captured valid = none ∧ geometryReady exhausted = false := by
  cases phase <;> simp_all [invalidateGeometry, advanceGeometry, confirmDrawable,
    publishChanged, finishStartup, resampleGeometry, geometryReady]

theorem unready_geometry_denies_authority (g : Geometry) (e : Evidence) (a : Key)
    (p : Phase) (c : Checkpoint) (unready : geometryReady g = false) :
    finalizeCopy e a a a p true true true (geometryCheckpoint g c) = false ∧
    acknowledge a true (geometryCheckpoint g c) = false ∧
    readApproved a (some a) (geometryCheckpoint g c) = false := by
  cases g with
  | none => simp [geometryCheckpoint, finalizeCopy, acknowledge, readApproved, readCopy, checkCopy]
  | some pair =>
    obtain ⟨n, phase⟩ := pair
    simp [geometryCheckpoint, unready, finalizeCopy, acknowledge, readApproved, readCopy, checkCopy]

theorem unready_geometry_allows_historical_retirement (g : Geometry) (e : Evidence) (a : Key)
    (p : Phase) (cleanup : eligible e p = true) (c : Checkpoint)
    (unready : geometryReady g = false) :
    readApproved a (some a) (geometryCheckpoint g c) = false ∧
    retire e a a p = true ∧ retire e a a (step a a p .drained) = false := by
  have refused := unready_geometry_denies_authority g e a p c unready
  have retired : retire e a a p = true := by
    cases p <;> simp_all [retire, eligible, paired, releases, step, advance]
  have gone : step a a p .drained = .gone := by
    cases p <;> simp_all [eligible, paired, step, advance]
  exact ⟨refused.2.2, retired, by simp [gone, retire, eligible, paired]⟩

theorem exhausted_geometry_allows_historical_retirement (e : Evidence) (a : Key)
    (p : Phase) (cleanup : eligible e p = true) (phase : GeometryPhase)
    (live : phase ≠ .startupRefused) (captured : Nat) (valid : Bool) (path : DrawablePath) (c : Checkpoint) :
    let confirmed := confirmDrawable (invalidateGeometry (some (2^64 - 1, phase))) captured valid path
    geometryReady confirmed = false ∧ readApproved a (some a) (geometryCheckpoint confirmed c) = false ∧
    retire e a a p = true ∧ retire e a a (step a a p .drained) = false := by
  have closed := (geometry_exhaustion_is_permanent phase live captured valid path).2.2.1
  rw [closed]
  exact ⟨rfl, unready_geometry_allows_historical_retirement none e a p cleanup c rfl⟩

theorem changed_publication_and_historical_retirement (n : Nat) (below : n < 2^64 - 1)
    (e : Evidence) (a : Key) (p : Phase) (cleanup : eligible e p = true) (c : Checkpoint) :
    let published := publishChanged (confirmDrawable (some (n, .ready)) n true .changed) (n + 1) true
    readApproved a (some a) (geometryCheckpoint published c) = false ∧
    retire e a a p = true ∧ retire e a a (step a a p .drained) = false := by
  exact unready_geometry_allows_historical_retirement _ e a p cleanup c
    (changed_requires_reacquisition n below).2.2.2.2.1

-- This is permission to call the private damage writer. Its successful
-- return is an additional condition for storing approval.
theorem stale_geometry_denies_damage_and_approval (a : Key) (installed : Bool)
    (now : Checkpoint) (changed : a.surface ≠ now.live.surface) :
    acknowledge a installed now = false ∧ approval a installed now = none := by
  have ne : a ≠ now.live := fun eq => changed (congrArg Key.surface eq)
  simp [approval, acknowledge, checkCopy, ne]

def reacquireGeometry (n : Nat) (path : DrawablePath) : Geometry :=
  let live : Geometry := some (n, .ready)
  let pending := match path with
    | .equal => invalidateGeometry live
    | .changed => publishChanged (confirmDrawable live n true .changed) (n + 1) true
  resampleGeometry (confirmDrawable pending (n + 1) true .equal) (n + 1) true

theorem reacquisition_revokes_exact_ticket (n : Nat) (below : n < 2^64 - 1)
    (path : DrawablePath) (a : Key) (saved : a.geometry = n)
    (e : Evidence) (p : Phase) (cleanup : eligible e p = true) :
    let g := reacquireGeometry n path
    let before := geometryCheckpoint (some (n, .ready)) ⟨a, a, true⟩
    let after := geometryCheckpoint g ⟨a, a, true⟩
    readApproved a (some a) before = true ∧
    geometryReady g = true ∧ after.live.geometry = n + 1 ∧
    finalizeCopy e a a a p true true true after = false ∧
    acknowledge a true after = false ∧ approval a true after = none ∧
    readApproved a (some a) after = false ∧
    retire e a a p = true ∧ retire e a a (step a a p .drained) = false := by
  have ready : reacquireGeometry n path = some (n + 1, .ready) := by
    cases path <;> simp [reacquireGeometry, invalidateGeometry, confirmDrawable,
      frameCycleAdmitted, publishChanged, resampleGeometry, advanceGeometry, below]
  have agrees : { a with geometry := n } = a := by cases a; simp_all
  have differs : a ≠ { a with geometry := n + 1 } := by
    intro eq
    have gen := congrArg Key.geometry eq
    simp [saved] at gen
  have retired := unready_geometry_allows_historical_retirement none e a p cleanup
    ⟨a, a, true⟩ rfl
  simp [ready, geometryCheckpoint, geometryReady, agrees, differs, finalizeCopy,
    acknowledge, approval, readApproved, readCopy, checkCopy, retired.2.1, retired.2.2]

-- A stopped renderer return forbids frame acquisition. A stopped frame
-- return can still carry one candidate requiring abandonment.
def acquisitionAfterRenderer (live : Bool) : Bool := live

def acquisitionAfterFrame (live hasCandidate : Bool) : Bool × Bool :=
  (live && hasCandidate, !live && hasCandidate)

theorem stopped_acquisition_boundary (hasCandidate : Bool) :
    acquisitionAfterRenderer false = false ∧
    acquisitionAfterFrame false hasCandidate = (false, hasCandidate) := by
  cases hasCandidate <;> decide

def authorizeAfterCleanup (a : Key) (g : Geometry) (live : Bool) (c : Checkpoint) : Bool :=
  checkCopy a live (geometryCheckpoint g c)

theorem cleanup_revokes_authorization (a : Key) (g : Geometry) (c : Checkpoint)
    (live : Bool) (unready : geometryReady g = false) :
    authorizeAfterCleanup a g false c = false ∧ authorizeAfterCleanup a g live c = false := by
  cases g with
  | none => simp [authorizeAfterCleanup, geometryCheckpoint, checkCopy]
  | some pair =>
    obtain ⟨n, phase⟩ := pair
    simp [authorizeAfterCleanup, geometryCheckpoint, checkCopy, unready]

end VideoHost
