# Window retirement dependency

The Gekko integration pin includes the proposed
[retained window contract](../../vendor/gekko/window/retirement/design.md).
Review candidate signatures, including disposition, reconcile, release
and retirement_progress against the Emaki owner. Record any additional
missing capability before the framework API is finalized.

At f176a3d the retirement layer is a specification with Lean and Quint
models. The native entry points are still pending. Keep the live-window
acceptance gate closed until a reviewed implementation is pinned and
verified through an actual editor session. Never infer command completion
from a timeout or discard from the return value of the draw hook.
