# Review: `odin/element_host`

**Verdict: Approved (`approved: true`)**

Independently reviewed the full package under `odin/element_host/` against:
- `.riela/workflows/element-host/README.md`, `evidence.py`, `verify.py`, and `AGENTS.md`
- Pinned Rust reference kit at `6937479572a8e8fa83aecd514469fa73a44d409d` (`.raven/document-reference/custom_element.rs` and `pdf_embed/{host_embeds,markdown,renderer}.rs`)
- Approved `odin/element_host/design.md` and `odin/element_host/design-review.md`
- Prior `odin/element_host/review.md`, `implementation.md`, and `tests.md`
- Fresh verification transcript `.raven/element-host-workflow.log` and `.raven/element-host-lf8uytu1/commands.log` (`2026-12-16 09:11:34`, strictly newer than all `odin/element_host/` sources; `exact match: True` and `evidence.audit` passed; 60 completed commands, exit 0, zero `-vet` warnings, `status: "complete"`, `pending: []`, `skipped: []`, all 10 manifest groups passed).

## Verified resolution of prior blocking finding

- **Allocation fault sweep for `Provider.acquire`, retained bytes, and callback/lease invariants (resolved)**:
  - `pdf_test.odin:165-215`: `fx_acquire` now allocates a per-lease `Fx_Lease` using the `allocator` parameter passed by `pdf_mount` (returning `{}, .Out_Of_Memory` on allocation failure) and frees it in `fx_drop`. `fault_sweep_pdf_mount_draw_and_crop` grew from 24 to **26 allocation sites** in both `-o:none -debug` and `-o:speed`, sweeping provider-side OOM and `pdf_mount` rollback.
  - `fault_test.odin:104-174, 204-217`: `sweep_before()` and `guard()` now capture and verify full-byte `fingerprint`, `track.current_memory_allocated`, all `Probe` observer counters (`docs`, `hidden`, `shown`, `retired`, `released`, `mounts`, `draws`), and all `Fx` provider counters (`issued`, `drops`, `acquires`, `renders`) on every injected `.Out_Of_Memory` across `register`, `unregister`, `register_pdf`, `open`, `report`, and `render_element`, including empty result / nil pixels on draw OOM, immediate provisional mount/lease balance, and zero backend renders after a failed `acquire`.
  - `fault_test.odin:266-302, 334-360`: `run_pdf_scenario` and `run_markdown_scenario` now wrap `f.backing` in `mem.Tracking_Allocator` (restored via `defer`), asserting unchanged retained bytes on each injected OOM before retry and zero allocated bytes / zero bad frees at teardown.
  - `fault_test.odin:368-411` and `check.py:384-387`: `fault_sweep_request_allocator_never_leaks_on_cancelled_or_failed_results` verifies empty output, nil pixels, zero retained output bytes, zero bad frees, immediate lease retirement, and successful retry across all output allocator ordinals (2 sites: full raster + crop copy), enforced in both build modes.

## Additional verification checks confirmed

- **Lean proofs and independent oracle vectors (`lean`, `vectors`)**: `proofs/Verified.lean` now includes `restored_not_retired` (enforced by `check.py:238`) alongside cleaned-up `restored_not_queued`; all 21 theorems pass `raven lean prove`, `-DwarningAsError=true` olean build, and axiom audit (`propext`, `Quot.sound` only, no `sorry`/`admit`/`axiom`/`native_decide`). Independent `proofs/Oracle.lean` emits 142 unique vectors (`admit=14`, `offset=14`, `fifo=14`, `restore=100`), validated with hardened parsing/bounds checks in `vectors_test.odin` in both build modes (`68 tests` each, 0 leaks, 0 bad frees).
- **Headless production boundary and consumer (`example`, `deps`)**: `odin/element_host` and `odin/element_host/example` remain strictly headless (`deps.py` closure restricted to approved owners, no Bukko/GPU/vendor/test/Darwin imports; `otool -L` on `example-none` and `example-speed` links only `/usr/lib/libSystem.B.dylib`; `example: ok`, `leaks=0 bad_frees=0`).
- **Quint model, strict replay, and negative controls (`quint`, `replay`)**: 11 directed Rust traces (116 steps, max FIFO 16) and 100 randomized Rust simulation traces x 41 states (4,000 steps, 100 distinct streams, all 6 events and 6 statuses) replay cleanly in both `-o:none -debug` and `-o:speed` (111 traces, 4,116 steps, `leaks=0 bad_frees=0`). All 4 negative controls per mode (`flipped-visibility`, `unknown-op`, `truncated`, `empty-states`) fail at their exact expected step and diagnostic.
- **Isolated mutation controls (`mutations`)**: Replay tombstone mutation (`16 -> 15`) fails at step 20 on `fifo` after clean baseline. All 6 single-site unit mutations (`payload_equality`, `fifo_end`, `marker_width`, `alias_dedup`, `crop_origin`, `lease_drop`) pass clean baselines and fail first at their exact pinned test assertions; `check.py:739-755` restricts mutation leak exceptions to the exact expected leak signatures for `lease_drop` (1 `fx_acquire` leak, 0 bad frees) and `fifo_end` (34 `clone_string` leaks / 34 `free_string` bad frees from retaining the freed prefix) while requiring zero leaks on all other mutations.
- **Darwin real-PDF and layout integration (`host_integration`)**: `odin/element_host/host_integration` builds (`#+build darwin`) and passes in both modes with CoreGraphics against real multi-page `fixtures/pages.pdf` (1x/2x page 1, cropped page 2, book pages 2 & 3, `rich_layout.build` placement/clipping/offscreen suppression, obsolete-revision rejection, `Unavailable` missing file, `Invalid_Source` corrupt file, balanced native handles, `leaks=0 bad_frees=0`).
- **Allocation accounting (`allocation`)**: All 6 allocation tests pass in both modes (`registry: 80 sites`, `pdf: 26 sites`, `markdown: 14 sites`, `request: 2 sites`, plus large-to-empty shrink, 16-tombstone bound, and unique-ID churn).

## Non-blocking notes

- **Repo-wide `mise run test`**: `.riela/workflows/element-host/verify.py` executes `mise run build:port-raven` and `odin/element_host/check.py` (package-scoped gate); no files outside `odin/element_host/` were modified by this package.
- **`Snapshot.host` encapsulation (`types.odin:159`, `replay/main.odin:563`)**: `Snapshot.host` remains an exported `^Host_State` pointer read by `replay/main.odin` to compare `last_mount`.
- **Randomized Quint depth (`host.qnt:223-240`)**: Randomized runs hit all 6 events and 6 statuses across 100 distinct 40-step traces, though 2,584/4,000 steps are `stale` with `max fifo = 1` (full 16-tombstone eviction and simultaneous restore+evict are covered by directed runs and unit/vector tests).
