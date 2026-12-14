# One JSON call on a window-owned edit session

## Scope and review basis

Design only for `odin/diagram_command`, Odin dev-2026-12 on macOS. The future Metal window owns a stable edit session, immutable catalog and camera. It serializes command calls with input events, frame reads, replacement and teardown. No reentry, asynchronous work, window code, transport, new command, reload endpoint or persistent adapter. The coordinator owns window integration, task wiring and the full suite.

Reviewed [design.md](design.md) and [Command.lean](Command.lean) against [session](session.odin), [dispatch](execute.odin), [wire](wire.odin), [queries](query.odin), [results](types.odin), [edit](../diagram_edit/session.odin), [catalog](../diagram_catalog/catalog.odin), [camera](../diagram/camera.odin), [controller](../diagram_input/controller.odin) and [events](../diagram_input/events.odin). The approved owned session caches a scene. Direct edits behind that cache would invalidate its contract. Use a standalone external edit owner for the window. Never pass the embedded edit of an active command owner to this bridge.

## Boundary and ownership

Proposed additive entry point, with the same JSON and result conventions as `execute_json`.

```odin
execute_json_borrowed :: proc(
    ed: ^edit.Session, camera: ^dg.Diagram_Camera, catalog: ^cat.Catalog,
    text: string, out: ^Json_Result, result_allocator: mem.Allocator,
    scratch_allocator := context.allocator,
)
```

* Require independent writable camera and zero or destroyed result storage. A nil output cannot receive a status, so return without work. Otherwise zero it first. Reject nil session, current revision, catalog or camera, zero generation, nil allocator procedure on session, result or scratch, mismatched `ed.catalog != cat.view(catalog)`, unequal metadata and shape counts, or zoom outside inclusive `dg.MIN_ZOOM..dg.MAX_ZOOM`. Return native `.Invalid_Input` with no bytes or diagnostic allocation before snapshot, scene build or decoding. Accept full i64 pan and a matching empty catalog. Equal catalog contents at another address fail identity.
* The host supplies genuine live owners, valid revision links and aligned projection, immutable catalog storage and reclaiming allocators. Guards cannot detect freed pointers. The session and its allocator stay at their original addresses and remain live through all controller uses. The catalog owner and nested data outlive the edit borrow through successful external replacement or edit destruction. End all scene and frame borrows before replacement. Rebind input with fresh epochs as appropriate. The bridge never installs a catalog.
* Borrow text through decoding and preparation, including text backed by the prior revision. Finish all reads before publication. Keep the result at one address and release with `json_result_destroy` on every status. Bytes or deep-owned command errors survive input reuse, further edits and teardown while their allocator lives. Scratch expires on return. Never retain request, session pointer, scene or catalog in the reply.

## Reviewed invariants

At each serialized boundary let X = (D,U,R,g,K,C) denote full current revision with geometry, ordered undo and redo chains, generation, catalog identity and camera. The only persistent history is the external edit session. Entry extends X with I = index(D,K) for this call. Exit forgets I. The next entry derives I from the then-current revision even if the controller changed it between calls.

| Transition | Required observable effect |
| --- | --- |
| Accepted nonempty command batch or committed input batch yielding W | Install W, push D once on U, discard R, increment g once. Preserve K and C. A nonempty batch with zero touches still counts. |
| Available undo or redo from either caller | Pop the source top into D, push old D onto the opposite stack and increment g once. Preserve current K and C. Return flags from resulting depths. |
| Preview, read, empty ops or unavailable history | Preserve X and revision addresses. Report actual flags and changed=false for unavailable history. Only committed data appears in reads. |
| Camera navigation, set, zoom or fit | Change C alone. Use the latest C for anchors and the fresh full index for fit, including hidden geometry and routed connectors. Empty fit resets to default. |
| Any failed command | Preserve X, depths, node identities, links, projection, allocator configuration and existing edit borrows. No partial success, redo loss or compensating history operation. |

Reject required generation or depth overflow before mutation. Reads, camera calls and unavailable history need no successor. Successful generation changes expire old snapshot borrows even when undo restores equal content. Host authorization, including read-only mode, precedes dispatch. The JSON bridge cannot infer controller editability.

Input stores its camera by value. Use one authoritative camera location, for example the stable controller camera field, or explicitly transfer `controller_camera` to the host after navigation and `controller_set_camera` back before the next event. After a generation change synchronize via `controller_sync` or the next acquiring event before consuming previews. A stale release must never commit. Synchronization and rendering are separate host operations outside command success.

## Implementation constraints for the next phase

1. Preserve the public Session layout, existing signatures, owned initialization, replacement, getters and destruction. Factor a private call context with a resolved edit pointer, catalog pointer, camera pointer and scene pointer. Resolve owned calls to the embedded fields and borrowed calls to external edit, external camera or staged camera value, and a local scene. Use one internal edit accessor across apply, history, commit, short IDs, resolution, detail, outline and both exports. Keep existing entry points as thin wrappers where needed. Owned dispatch keeps its cached scene with no extra build, allocation or document copy.
2. Only borrowed entry builds a fresh default scene from `ed.current` and the exact catalog view with `ed.allocator`. Propagate build failure before decoding. Defer destruction through the local scene slot so cleanup follows any swap. Never run command or edit session destruction on the borrowed owner. At most one entry scene and one pending replacement coexist in the bridge. Memory scales with current work and reply, independent of history depth.
3. Share the existing decode → prepare → render owned bytes → commit sequence for all eleven tags. Preserve wire errors and precedence after entry. Use the live allocator for transferable revisions. Keep the existing private `Pending.tmp` initialized in place from the full typed document for nonempty apply, with live generation and chunk size. Never copy or relocate an edit session, clone history, reconstruct from JSONL or run a speculative live edit. Inspect history targets before unlinking. Prepare candidate scenes against current K. Stage camera values until rendering succeeds.
4. On failure discard pending scene before private revisions and release all temporary work. Preserve native failure distinctions including OOM during diagnostic copying. On success use only infallible publication and cleanup. Transfer the candidate node and retire redo only for apply, perform exactly one checked history transfer for available history, or write the camera only for camera success. Scene swap destroys the retired entry scene. Deferred cleanup destroys the remaining local scene exactly once. No old scene or index survives return.

## Acceptance matrix

Use real `diagram_input` on Darwin in tests only, a bound controller with nonzero epochs and a loaded catalog. Check the session address, current doc and projection, complete stack orders and depths, generation, camera, catalog and exact replies after each step.

| Case | Required evidence |
| --- | --- |
| Alternating writers | Start at g=1 with a 100×100 rectangle at (0,0). Drive pointer down (50,50), move and up (70,60). Preview leaves g=1, release gives (20,10) at g=2. JSON move +5 x gives g=3. Controller undo restores x=20 at 4, JSON undo x=0 at 5, controller redo x=20 at 6, JSON redo x=25 at 7. Branch after undo from each side and verify redo disappears only on success. |
| Reads and interruption | Interleave list_shapes, get_element, scene_outline, export_jsonl and export_svg during preview, after release and with redo pending. Compare full decoded payloads to independent live fixture expectations including metadata, labels, ports and connector endpoints. Check byte-exact embedded exports. A JSON mutation mid-drag invalidates the old release. A query leaves the gesture usable. |
| Camera and scene freshness | Alternate wheel or pinch with zoom_at, set_camera and a hit at transformed coordinates. Fit after controller movement, deletion, undo and empty content. Compare fixed-point camera to independently rebuilt bounds. Preserve pending redo across navigation and reads. |
| Invalid binding and lifetime | Exercise every guard, zero and destroyed session, separate identical catalog, stale catalog after external replacement, bad zoom and both valid endpoints. Reject before allocations. Retain bytes and error candidates across request poisoning, teardown and catalog release. Destroy results twice safely. |
| Atomicity | Test malformed JSON, invalid second op, empty ops, zero-touch nonempty batch, unavailable history, max generation and depth guards. With populated stacks compare exact pre-state on failure and exercise subsequent undo and redo. |
| Allocation failures | Count then fail each allocation and resize independently for live, scratch and result allocators on fresh fixtures. Include entry and candidate builds, apply with redo, undo, redo, camera, queries, diagnostics and final bytes. Require native OOM, no partial result, unchanged nodes and camera, successful retry and balanced frees. |
| Owned regression | Run existing tests and parity. Compare owned allocation counts and cached scene identity across reads and camera calls. Verify unchanged owned reload and teardown. |

## Proof and replay obligations

Add `Shared.lean` in implementation. Define enrichment and projection on X, prove projection after enrichment is identity, fresh entry is coherent after arbitrary valid intervening input, and failed entry or preparation projects to X. Reuse the transition laws of `Command.lean` for projected camera isolation, single increment, flags and cross-caller undo/redo restoration modulo two generations. Treat accepted input batches as reducer outcomes. No admits or new axioms. Pointer lifetime, geometry, allocation and codec correspondence require native evidence.

Model alternating callers in `shared.qnt` with invariant `safe`, bounded coordinates, camera, ordered histories, generation, gesture capture and observed replies. Record op and inputs in post-states starting with init. Include stale release, bad catalog, failed publication and reads after direct edits. Check effects against pre-state independently. Drive `shared_replay/` with decoded inputs through actual controller events and borrowed JSON calls. Compare real observations at initialization and each step, never synthesizing actual results from expected fields. Target 100 traces × 60 steps at seed 12345 with deterministic witnesses. Keep generated artifacts under `.raven`, shrink and replay any deterministic divergence before promoting a regression. These additions and reports `shared_implementation.md`, `shared_tests.md` and `shared_review.md` belong to later phases.

## Existing baseline only

Foreground runs from repository root with `MISE_OFFLINE=1 MISE_AUTO_INSTALL=0 CARGO_NET_OFFLINE=true`. Complete combined logs include terminal exit status. No bridge code, proof or replay was produced or tested in this design phase.

| Command | Exit and evidence | Complete log |
| --- | --- | --- |
| `mise run test:diagram-command` | 0. All 30 Odin tests, Lean audit, Quint check, 10 witnesses and 100 replay traces passed. Zero replay leaks or bad frees. | `.raven/logs/diagram-shared-session-42-design-test.log` |
| `mise run parity:diagram-command` | 1. Cargo exited 101 opening the configured external build lock. | `.raven/logs/diagram-shared-session-42-design-parity.log` |
| `CARGO_TARGET_DIR="$PWD/.raven/diagram-shared-session-42-cargo" mise run parity:diagram-command` | 1. Same build lock failure. | `.raven/logs/diagram-shared-session-42-design-parity-local.log` |
| `CARGO_BUILD_BUILD_DIR="$PWD/.raven/diagram-shared-session-42-build" CARGO_TARGET_DIR="$PWD/.raven/diagram-shared-session-42-cargo" mise run parity:diagram-command` | 0. All 211 Rust replies matched in each of -o:none and -o:speed. | `.raven/logs/diagram-shared-session-42-design-parity-build.log` |
