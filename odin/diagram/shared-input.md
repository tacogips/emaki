# Shared diagram input

The model uses an origin in world coordinates, a logical pointer and a
positive zoom. Device pixels never enter the model. The source references
are Bukko e27daa7 (canvas_window/input.odin, drag.odin and Window.lean)
and Nodetto 29f34c14 (packages/core/src/camera.ts, rotated-connectors.test.ts,
rotation-picking.test.ts and the pointer adapter). The new native Nodetto
design supplies the hundredth-tick and preview fixtures.

| Operation | Shared property or implementation | Policy remaining in the apps |
| --- | --- | --- |
| Inverse | Emaki checks both world coordinates before narrowing to i64 | Bukko has a fixed-point range. Nodetto retains logical f64 positions |
| Cursor zoom | reanchor computes world at old zoom minus displacement at new zoom | Bukko stores origin and clamps 25–300%. Nodetto stores negative origin and clamps 10–800% |
| Node motion | camera_drag_origin uses the original grip and the current cursor, independent of pan or intermediate events | Bukko starts after a threshold and checks store bounds. Nodetto previews from down |
| Release | Recompute from the release point, never trust a stale preview | Bukko emits a versioned storage intent. Nodetto records one history entry |
| Focus loss | Discard preview and ignore late release | Per-window capture and invalidation stay in the host |
| Connector picking | Squared screen-space distance and deterministic ties belong in Gekko paths | Node priority, ports, routing and selection belong to the document |
| Fit, minimap | Share projection and bounds before sharing any widget | Insets, occupied panes and desired max zoom vary |

The last four rows are integration obligations. They are not established
by the camera proof. Do not treat a read-only disallowed edit as a successful
history operation, or a preview as an acknowledged storage write.

[Geometry.lean](proofs/Geometry.lean) proves the origin and offset forms
equivalent, the anchor stable and the original grab preserved in exact
arithmetic. Width checks apply to the world and the candidate origin.
The proof does not model IEEE rounding. The Odin tests exercise both axes,
nonfinite input, overflow, cancellation and the clamped Nodetto examples.

Run `mise run verify:diagram-camera`. The [model](camera.qnt) uses cursor
coordinates for which both inverse displacements are integral hundredths.
One [replay](camera_replay/main.odin) drives the real shared API with both
scale conventions on each step, including repeated clamping and negative
screen coordinates. This checks the common implementation. Native dispatch,
event normalization, GPU output and persistence need each host's own tests.

## Testing both consumers

With recursive app checkouts and their native build prerequisites ready,
run this in Emaki after `mise run verify:diagram-camera`.

```sh
mise exec -- python -B tests/shared_camera/check.py --bukko ../bukko --nodetto ../nodetto-app
```

The paths are arguments, so both checkouts can be anywhere. Each binary
links just one app and its own pinned Emaki. The runner gives both binaries
the same directed history and 100 random histories. Each action checks
camera state against Quint and projected grip displacement independently.
It then corrupts a different axis in each app's trace and requires both to
reject step one. This tests Bukko canvas_window and Nodetto viewport. It
does not test the OS input callback or interactive window in either app.
