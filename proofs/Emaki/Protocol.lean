/-
  Emaki/Protocol.lean: Formal specification of the Frontend / Backend separation:
  - Transport-agnostic backend reducer (`FrontendCommand -> BackendState -> BackendState × RenderFrame`)
  - Frontend equivalence: GPUI native in-process calls and Canvas/WASM serialized calls
    produce identical backend states and render frames for any command sequence.
-/

namespace Emaki.Protocol

/-- Abstract deterministic backend engine parameterized by State, Command, and RenderFrame. -/
structure Backend (S C F : Type) where
  init     : S
  step     : S → C → S
  snapshot : S → F

/-- Run a sequence of frontend commands through the backend (direct in-process GPUI path). -/
def runDirect {S C F : Type} (b : Backend S C F) (s : S) : List C → S
  | []      => s
  | c :: cs => runDirect b (b.step s c) cs

/-- A wire codec (e.g., WASM binary/JSON bridge between browser Canvas and Rust backend). -/
structure WireCodec (C W : Type) where
  encode : C → W
  decode : W → Option C
  roundtrip : ∀ c, decode (encode c) = some c

/-- Run a sequence of commands through a serialized transport (e.g., Canvas <-> WASM). -/
def runViaWire {S C F W : Type} (b : Backend S C F) (codec : WireCodec C W) (s : S) :
    List C → Option S
  | []      => some s
  | c :: cs =>
    match codec.decode (codec.encode c) with
    | none    => none
    | some c' => runViaWire b codec (b.step s c') cs

/-- Frontend Equivalence Theorem:
    Dispatching any command sequence over a lossless wire codec (Canvas <-> WASM)
    reaches the EXACT same backend state as direct in-process GPUI dispatch. -/
theorem wire_eq_direct {S C F W : Type} (b : Backend S C F) (codec : WireCodec C W)
    (s : S) (cmds : List C) :
    runViaWire b codec s cmds = some (runDirect b s cmds) := by
  induction cmds generalizing s with
  | nil => rfl
  | cons c cs ih =>
    simp [runViaWire, runDirect, codec.roundtrip, ih]

/-- Snapshot Equivalence Corollary:
    Both GPUI and Canvas/WASM frontends receive identical `RenderFrame` snapshots. -/
theorem wire_snapshot_eq_direct {S C F W : Type} (b : Backend S C F) (codec : WireCodec C W)
    (s : S) (cmds : List C) :
    (runViaWire b codec s cmds).map b.snapshot = some (b.snapshot (runDirect b s cmds)) := by
  rw [wire_eq_direct]
  rfl

/-- Composition law: splitting a command stream into batches (e.g., frame batching over WASM)
    does not change the final backend state. -/
theorem runDirect_append {S C F : Type} (b : Backend S C F) (s : S) (xs ys : List C) :
    runDirect b s (xs ++ ys) = runDirect b (runDirect b s xs) ys := by
  induction xs generalizing s with
  | nil => rfl
  | cons x xs ih =>
    simp [runDirect, ih]

end Emaki.Protocol
