# Tests: `odin/space_paint`

Unit tests live in `space_paint_test.odin` (`#+test`, darwin; every
test procedure also carries `@(test)` — the file-level tag alone does
not register procedures, which previously made `odin test` report
"no procedures with @(test) attribute found"). The
consumer (`consumer/main.odin`) and executable controls
(`controls.py`) carry the GPU and trace evidence; see
`implementation.md` for the full evidence map. Expected values in the
unit suite are hand-derived constants (exact bit patterns, dyadic
fractions, literal codes/phases/pins) or invariants, never recomputed
with the production formulas.

## Decisions and replay

| Test | Covers |
| --- | --- |
| `test_lean_vectors` | Literal Lean vector list `[0, 67108864, 0, 1292, 1, 0, 0, 1, 2, 4, 1, 1, 0]` recomputed through production `decisions` (raster, reserve boundaries, slot phases, stale/pending/terminal pins) |
| `test_book_boundaries` | Two max-size textures exactly fill the 128 MiB bank; a third cell and the 32-count ceiling refuse |
| `test_pending_abort_preserves_pin` | Discard-only phase and pin survive abort evidence 0; evidence 1 releases both |
| `test_decision_lifecycle` | Full counterexample walk: bad index/token `Stale` with no mutation, unavailable acquire, double acquire `Busy`, submit/poll from wrong phases `Busy`, discard-only phase, pending abort/submit/poll pin preservation, abort from encoded, retired generation stays `Stale` after slot reuse, submitted-phase abort `Busy`, terminal GPU failure releases pin but keeps generation/extent, drain closes only from both-idle then `Closed` |
| `test_decision_exhausted` | Generation ceiling 1 and 0 refuse with `Exhausted` and no pin; drain `Busy` while a slot is live |
| `test_decision_replay_trace` | Hand-derived 9-step two-slot trace (code, both phases, both pin serials per step) through `decisions.apply`, ending in drain close |
| `test_decisions_result_advance_direct` | `decisions.result`/`advance`/`pin_of` checked directly (not via `apply`): Closed-before-index precedence, drain either-slot rule, ceiling over evidence, token-before-phase, obs 2 as success everywhere except terminal poll, unknown-op Stale/Busy split, refusal identity for all six non-advancing codes, pin mirror in phases 1–4 |
| `test_decision_generation_cycles` | Four acquire/abort cycles to the ceiling: generation bumps once per cycle, extent replaced, pin serial tracks generation, future/zero tokens stale every cycle, fifth acquire `Exhausted` with gen/extent preserved, untouched slot still acquires |
| `test_decision_replay_trace_terminal` | Hand-derived 15-step trace: discard-only slot rejects submit and poll (even obs 2), pending abort, drain naming the idle slot still `Busy`, obs-0 submit `Pending`, obs-2 submit succeeds, terminal GPU poll releases only its slot, drain then `Closed`; `pin_of` equals the pin ledger after every step; unknown ops/bad indices mutate nothing |
| `test_decision_random_walk` | 20000 deterministic pseudo-random events over the full domain asserting legality, status echo, pin iff phase≠0 with serial=gen/dim=extent, generation monotonicity and ceiling, and slot immutability under refusal codes; closed states restart episodes (≥5) |
| `test_reserve_book_edges` | `raster_bytes` zero/negative/over-axis, exact bank fill at count 31, one-byte-over refusal returning the input usage unchanged, count/negative/oversize refusals, empty book, 32×(1,1) fits / 33 refuse, invalid size mid-book, all `fits` boundaries |
| `test_discard_encode_and_legal_pin` (legal part) | Hand-crafted idle slot still carrying pin `{9,3}`: closing drain returns `Ok`, clears slots, leaves the stray pin in the ledger, and sets `legal` false |
| `test_decisions_legal_counterexamples` | Acquire over a stray pin `{9,3}` returns `Ok` with `legal` false and the pin replaced by `{1,5}`; bad index is `Stale` with status recorded but slots/legality untouched; out-of-domain `obs` (3, −1, 99, 7, −5) is success for acquire/encode/abort/submit and poll, with only poll `obs=2` a GPU error; token 0 never matches a generation-0 slot for ops 1/3/4; `advance` poll/drain `Ok` both land idle keeping gen/extent; `book` returns the accumulated usage `{1,4}` / `{2,128MiB}` at the failing entry; fresh ceiling-0 state drains immediately and legally |
| `test_decision_replay_trace_events` | Hand-derived 11-step trace through `apply` stressing out-of-domain evidence (`obs` 2/3 succeed for acquire/encode/abort/poll; only poll `obs=2` is GPU failure), repeated pending submit, drain refused by the other slot, generation-2 reuse after a successful poll, discard then abort-`obs=2` release; stray pin `{9,3}` survives a token-1 abort legally and is flagged only by the closing drain; zero-extent acquire admitted by the pure reducer; order-sensitive `book` failure `{2,67108868}` and over-cap `reserve` returning its input unchanged |
| `test_decision_trace_interleaved_fresh` | Hand-derived interleaving asserting generations/extents at every step: acquire ignores its token field, abort from Encoded releases only its slot, terminal poll on slot 1 leaves slot 0's generation-2 reservation intact, drain naming the idle slot is `Busy` while the discard slot lives, bad index is `Stale` with slots/pins/`legal` untouched both live and after close, `book` with the invalid entry first returns the zero usage |
| `test_decisions_replay_edges_latest` | Drain ignores token/`dim`/`obs` entirely: a garbage-token drain over an idle post-cycle state still closes it, zeroes both slots (generation included) and pins, and stays `legal`; unavailable acquire (`obs` 0) at the generation ceiling is `Exhausted` through `apply` with slot/pin unchanged; `reserve` returns a negative-count input unchanged; `book` stops at the failing entry reporting the accumulated `{1, 4}`; the geometry `raster_bytes` wrapper matches the decisions values at 4096², 4097, and 1×1 |
| `test_decision_replay_trace_verify` | Hand-derived 18-step two-slot trace at ceiling 3 (code, slots, pins, and legality per step): double acquire `Busy`, discard-only submit `Busy`, pending abort preserving the pin, `obs` 2/3 accepted for acquire/encode/abort, pin ledger mirroring `pin_of` mid-trace, idle poll `Busy` even at `obs` 2, drain refused by the other slot, generation-2 reuse ending in terminal GPU failure, garbage-field drain closing to zeroed slots/pins, post-close acquire `Closed` |
| `test_decision_replay_trace_fresh2` | Hand-derived 8-step trace at ceiling 2: discard-only encode keeps the pin, submit/poll from phase 3 `Busy`, pending abort preserves the pin (`pin_of` mirror, legal/live), abort at out-of-domain `obs` 3 releases it, garbage-field drain closes over both-idle slots to zeroed slots/pins, post-close acquire `Closed`; `book` `{2,67108888}` over `{{2,3},{4096,4096}}`, empty book zero/`Ok`, `fits` at exactly `{32,134217728}` and refusal at count 33/−1 |
| `test_decision_replay_trace_latest` | Hand-derived trace at ceiling 1 on slot 1: double acquire `Busy`, discard-only encode, submit/poll `Busy` from phase 3, wrong-token abort `Stale` (slots/legal untouched), pending abort preserving the pin (`pin_of` mirror), out-of-domain abort `obs` 9 releasing it, ceiling `Exhausted` on reuse with gen/extent preserved, unavailable acquire on the untouched slot, garbage-field drain closing to zeroed slots/pins, post-close poll `Closed`; `book` `{2,20}` over `{{1,2},{3,1}}`, bank filled to `{31,134217728}` by one `1×2` reserve and a further `1×1` refused returning its input unchanged |
| `test_decision_replay_trace_final` | Hand-derived interleaved trace at ceiling 3: out-of-domain acquire (`obs` 3) and submit (`obs` 3) succeed, discard-only submit `Busy`, pending submit holds phase 2, out-of-domain poll (`obs` 3) completes `Ok` freeing the pin, negative-evidence abort (`obs` −1) releases the discard slot, generation-2 reuse with reserved-phase poll `Busy` then abort, closing drain zeroing slots/pins, post-close acquire `Closed`; `book` `{2,68}` over `{{2,5},{7,1}}`, bank filled to `{32,134217728}` by one `1×1` reserve and a further `1×1` refused returning its input, `fits` at exactly `{32,134217728}` and refusal at count 33/−1 |
| `test_decision_replay_trace_round2` | Hand-derived single-slot trace at ceiling 2 on slot 1: out-of-domain acquire/encode (`obs` 2) succeed, poll from encoded `Busy`, pending abort/submit hold the pin, abort from submitted `Busy`, pending poll, terminal poll (`obs` 2) releases only slot 1 keeping gen/extent, unavailable (`obs` 0) then successful re-acquire to generation 2, double acquire `Busy`, wrong-token and bad-index (`idx` 2) encodes `Stale` with slot/pin untouched, discard-only encode, drain naming the idle slot `Busy` while slot 1 lives, out-of-domain abort (`obs` 5) releases, garbage-field drain (`token` 12345, `dim` 77, `obs` −9) closes to zeroed slots/pins, post-close poll `Closed`; direct `advance` encode/`Pending`-identity/drain cases; `book` `{2,304}` over `{{3,7},{5,11}}`, `raster_bytes(4096,1)`/`(1,4096)` = 16384 and `(4096,4097)` = 0, `fits` refusal one byte over the bank |
| `test_decision_replay_trace_audit3` | Hand-derived interleaved trace at ceiling 3: out-of-domain acquire (`obs` 3) and submit (`obs` 7) succeed, poll (`obs` 2) from encoded `Busy`, pending abort/submit hold pins with `pin_of` mirror and legality, discard-only encode, drain `Busy` while slot 0 submitted and slot 1 discard-only, out-of-domain poll (`obs` 99) completes freeing slot 0, wrong-token abort (`token` 9) `Stale` keeping slot 1's pin, out-of-domain abort (`obs` 4) releases, generation-2 reuse ending in terminal GPU poll, garbage-field drain (`token` 777, `dim` 5, `obs` 9) closes to zeroed slots/pins, post-close acquire `Closed`; `book` `{2,156}` over `{{7,3},{2,9}}`, one-byte-over `reserve` returning its input unchanged |
| `test_decision_replay_trace_session_final` | Hand-derived single-slot trace at ceiling 2 on slot 1: double acquire `Busy`, discarding encode, submit/poll (`obs` 2) `Busy` from discard-only, wrong-token abort `Stale` (slots/pins/`legal` untouched), pending abort holding the pin (`pin_of` mirror), out-of-domain abort (`obs` 4) releasing it, unavailable then successful re-acquire to generation 2, poll `Busy` from encoded, abort releasing, garbage-field drain closing to zeroed slots/pins, post-close acquire `Closed`; `book` `{2,368}` over `{{5,3},{11,7}}`, exact-fill `reserve` to `{32,134217728}` then refusal returning its input, `fits` at the bank cap and refusal one byte over / at count −1 |
| `test_decision_replay_trace_lake` | Hand-derived interleaved trace at ceiling 3: out-of-domain acquire (`obs` 2) and encode (`obs` 3) succeed on separate slots, poll from encoded `Busy`, pending submit holds the pin, garbage-field drain `Busy` while both slots live, out-of-domain submit (`obs` 7) succeeds, discarding encode on slot 1 rejects poll (even `obs` 2) and holds its pin through pending abort before out-of-domain abort (`obs` 6) releases it, terminal poll (`obs` 2) releases slot 0 keeping gen/extent, generation-2 reuse aborts cleanly, garbage-field drain (`token` 123, `dim` 77, `obs` −3) closes to zeroed slots/pins legally, post-close acquire `Closed`; `book` `{2,236}` over `{{3,11},{13,2}}`, usage four bytes short of the bank fills exactly with one `1×1` reserve then refuses returning its input, `fits` at the bank cap and refusal one byte over |
| `test_decision_replay_trace_mesa` | Hand-derived slot-1 trace at ceiling 2: out-of-domain acquire (`obs` 4), double acquire `Busy`, discarding encode then submit/poll `Busy` from discard-only, pending abort holding the pin, wrong-token abort `Stale` (slot/pin/`legal`/`live` untouched), drain `Busy` while slot 1 lives, out-of-domain abort (`obs` −2) releasing it, generation-2 reuse through poll-from-encoded `Busy`, pending submit, out-of-domain submit (`obs` 4), submitted abort `Busy`, pending poll, terminal poll (`obs` 2) freeing only slot 1; unavailable acquire on slot 0 then a successful one, garbage drain (`token` 555) `Busy` over the other slot, abort, garbage-field drain (`token` 999, `obs` −7) closing to zeroed slots/pins legally, post-close acquire `Closed`; `book` `{2,272}` over `{{5,7},{11,3}}`, a `2×1` reserve filling the bank exactly from 8 bytes short then refusing returning its input, `fits` refusal at count 33 and one byte over |
| `test_decision_replay_trace_pincheck` | Hand-derived slot-0 trace at ceiling 3: out-of-domain acquire (`obs` 2) and encode (`obs` 3) succeed, poll from encoded `Busy`, pending abort/submit hold the pin (`pin_of` mirror), out-of-domain submit (`obs` 5), submitted abort `Busy`, pending poll, out-of-domain poll (`obs` 9) completing `Ok` and freeing the pin; generation-2 reuse to discard-only, garbage drain (`token` 44, `obs` 4) `Busy` while slot 0 lives, pending abort, wrong-token abort (`token` 7) `Stale` leaving slot/pin/`legal`/`live` untouched, out-of-domain abort (`obs` 6) releasing it; unavailable acquire on slot 1; garbage-field drain (`token` 999, `dim` 3, `obs` −2) closing to zeroed slots/pins legally, post-close acquire `Closed`; `book` `{2,296}` over `{{7,5},{3,13}}`, a `2×1` reserve filling the bank exactly from 8 bytes short then refusing returning its input, `fits` at the bank cap and refusal one byte over / at count −1 |

## Numerical

| Test | Covers |
| --- | --- |
| `test_premultiply_flush` | `(1e-20,0,0,1e-20)` and `(1e-25,0,0,1e-25)` flush red to zero with normal alpha preserved; subnormal alpha also clears RGB; out-of-range and infinite channels refuse |
| `test_premultiply_edges` | Exact binary case `{0.5,0.25,1,0.5}` bit patterns, all-ones, zero alpha clearing RGB, approximate decimal case, negative/over-range/NaN/−inf refusal, f64-subnormal alpha, `flush_f32`/`is_subnormal32`/`finite32` directly |
| `test_divide_and_triangles` | Perspective ratio at 256 passes and at 257 fails; subnormal vertex fails; collinear triangle fails in either winding order |
| `test_divide_edges` | Common-max counter-distinction (w=100 vertex x=1 vs w=1 vertex x=0.01), ratio exactly 1/256 passes and 2/513 fails, uniform w=256, inclusive ±65536 bound per axis and 65537 refusal, negative/zero w, NaN/inf components, normalized f32 subnormal, nonzero f64→f32 underflow, endpoint division and ratio failure, `divide_ok_f32` edges |
| `test_sliver_skip` | f64-distinct endpoints narrowing to identical f32 positions skip; distinct narrowed endpoints do not |
| `test_hom_clip_lerp` | Orthographic corners/centre exact vectors, perspective centre (z=59500/499) and corner (x=−10, z=4500/499), NaN/inf/zero-width/empty-span refusal, `lerp4` exact endpoints and interior, NaN/inf refusal |
| `test_plane_body_corners` | Hand-computed body-crop corners (u∈{1/16,15/16}, v∈{1/10,9/10}) and perspective crop-before-divide w values (10.625/19.375, x=−8.984375); degenerate fractions, negative/over-range insets, zero plane width and NaN inset reject |
| `test_clip_camera_triangle` | Scissor clamp/partial/touching-edge-empty/reversed, `clip_shape_ok` i32 edges, camera bounds (near 1e-6, far, FOV 1..170, distance, target ±1e9, NaN yaw), viewport bounds, `bounded9`, duplicate/collinear/vertical triangles, tiny nonzero area, x/w position scaling and vertex coincidence |
| `test_desired_axis` | Exact desired axis, over-4096 `Capacity`, pixel/logical over 64 `Capacity`, NaN `Invalid` |
| `test_desired_axis_edges` | Ceil edges (100.2→101, 0.1→1), exactly 4096 passes / 4097 `Capacity`, ratio exactly 64 passes / 128 `Capacity`, subpixel logical (0.01) ratio `Capacity`, zero/negative/zero-scale/inf/NaN `Invalid`, finite overflow product `Invalid` not `Capacity` |
| `test_numerical_boundaries_more` | Exact 64 pixel/logical ratio after ceil (65 over 65/64), ceil-to-65 over 1.01 `Capacity`, 4096+ratio64+product-ceiling simultaneously, pre-narrow 65536.00390625 refusal vs exact 65536 pass, endpoint ratio 1/256 pass, z/scale-invariant vertex coincidence and area (collinear only after division), negative subnormal flush, premultiply rgb==alpha bit equality, empty/negative target clip rejection, i32-max point box |
| `test_numerical_more_counterexamples` | Mixed-sign w `divide_prim` rejection, zero-w nonfinite triangle area rejection, zero body insets reproducing hom-clip corners (`-0.75`, `±1/2.4`, `0.125`, z `119/499`), body fractions past 1 rejecting, perspective TR/BR/BL x (`1.875`, `1.875`, `-6.875`) and lerped z (`4812.5/499`, `9187.5/499`) |
| `test_numerical_bit_edges` | Exact f32 bit patterns: largest subnormal `0x007fffff` (both signs) flushes to `+0.0`, smallest normal `0x00800000` and infinity `0x7f800000` pass `flush_f32` unchanged, NaN bits are not subnormal; `divide_ok_f32` overflow-to-inf, f64-min-subnormal underflow, subnormal, −0.0-as-+0.0, exact 65536, NaN/−inf; premultiply −0.0 red to +0.0 bits and nonzero subnormal alpha `{1,1,1,1e-40}` clearing all channels; `desired_axis` product underflow `1e-300²`, zero dpi, negative scale, infinite logical/units, exact `0.5×3→2`; `clip_shape_ok` per-edge i32 range; `clip_intersect` full-i32 box, one-pixel corner, inverted inside box; `lerp4` extrapolation `t=2`/`t=−0.5` exact and infinite `t` refusal; `hom_clip` NaN origin, perspective depth 0 (`w=0`, `z=−500/499`), orthographic depth past far (`599/499`); asymmetric body corners (TR x `−0.0390625`, BR y `−0.5/2.4`) and crossed-fraction/NaN-depth/zero-height rejection; sliver skip across z/scale; y-axis 65536 divide bound |
| `test_numerical_independent_vectors_more` | Dyadic premultiply exacts `{0.75,0.5,0.25,0.5}→{0.375,0.25,0.125,0.5}` and `{0.25,0.5,1,0.25}→{0.0625,0.125,0.25,0.25}`; per-channel out-of-range rejects (g<0, b>1, a<0, a NaN); 9×9 dyadic grid invariant rgb≤alpha with no subnormal/nonfinite output; uniform tiny-w (`1e-40`) divide passing at quotient 1; scaled exact quotient `{65536,−65536,32768,1}`; per-factor `desired_axis` rejects (negative logical/dpi, zero units, −0.0) and exact `2.5×2×0.5×3→8`; `finite`/`bounded9` edges; orthographic near-depth `z=0`, perspective BR/far corners `{±500,500,500}`; out-of-enum projection kind rejected by `camera_ok` and `hom_clip`; camera fov-170/distance-1e9 exact passes and pitch-NaN/target-z/far-inf/near-NaN rejects; viewport height/origin/width edges; `lerp4` midpoint and NaN-endpoint-at-0 reject; other-axis tiny triangle area and x-only coincidence mismatch |
| `test_plane_body_corners_more` | Left-inset-only crop (`u∈{1/4,1}`, `v∈{0,1}`): orthographic TL x `−0.53125`, TR x `0.125`, y `±1/2.4`; perspective cropped widths 12.5 left / 20 right and TL hom x `−5` (crop before divide); negative plane width, NaN plane height, negative bottom inset, infinite left inset, and zero viewport height rejects; depth past far still interpolates |
| `test_numerical_counterexamples_fresh` | Inverted depth span (`far<near`), overflowed NDC (`1e308` client over `1e-6` viewport), and negative viewport height reject in `hom_clip`; NaN client in corner 2 and infinite depth in corner 0 reject the body crop; `lerp4` overflow fails closed for the `±1e308` midpoint (where `(b−a)` overflows) and for `t=2` extrapolation past `1e308`; `1.7e308/0.5` infinite divide quotient rejects before the component bound; negative-w endpoints reject; minimum-subnormal logical axis is `Capacity` (ceil 1 over a subnormal logical, ratio overflowing past 64); signed-zero positions coincide |
| `test_numerical_counterexamples_latest` | Midpoint rounding at the divide bound: f64 `65535.998046875` (exact midpoint between the largest f32 below 65536 and 65536) narrows ties-to-even to exactly `65536` and passes `divide_prim`/`divide_ok_f32` at the inclusive bound; zero-w positions (`0/0` = NaN, `x/0` = Inf) never coincide, not even with themselves, so they are never a sliver skip; negative pixel extents intersect to nothing on either axis; exactly-4096-pixel axis at ratio 128 refuses through the ratio gate as `Capacity`; viewport width exactly `1e9` admitted |
| `test_numerical_dyadic_vectors_verify` | Fresh dyadic exacts at new scales: premultiply `{0.125,0.875,0.625,0.875}→{0.109375,0.765625,0.546875,0.875}` and `{0.5,0.125,0.25,0.25}→{0.125,0.03125,0.0625,0.25}`; ratio floor 4/1024 pass (quotient `1/256`) vs 3/1024 fail; full `divide_prim` quotient matrix under max w=4; exact `desired_axis` products `12.5×2×1.5×2→75` and `0.375×8×2×0.5→3`; `lerp4` at `t=1/4`; hom-clip centre/corner/perspective (`{50,-50,44,50}`) on a new 400×200 viewport with span-100 camera; bottom-only body crop (`v1=3/4`) with bottom row y `−5/24` |
| `test_numerical_counterexamples_verify` | Inclusive `−65536` bound at w=4 (`−262144`) pass vs `−262148` fail; triangles collinear/coincident only after division reject in both windings; coincidence ignoring z and uniform scale but not a moved y; endpoint sliver skip across w scaling (`2/2` vs `3/3`) and its non-skip counterpart; minimum-subnormal f64 dpi (`transmute(f64)u64(1)`) ceils to 1px `Ok`, its negation `Invalid`; ordered-but-empty clip shape passes `clip_shape_ok` yet intersects to nothing; negative perspective depth (`w=−10`, `z=−5500/499`) is finite hom-clip output that all-negative-w `divide_prim` refuses |
| `test_numerical_fresh2_vectors` | Fresh dyadic premultiply `{0.375,0.5,0.875,0.25}→{0.09375,0.125,0.21875,0.25}` and `{1,1,1,0}→0`; negative alpha/green rejects; `desired_axis` `2.5×3×0.5×2→8`, `100→100`, ratio-65 `Capacity`, 4096 pass / 4097 `Capacity`, zero logical `Invalid`; divide floor at max w 512 (min 2 pass with quotients `1/128`, `1/256`; min 1 fail); `lerp4` midpoint `{2,4,0,3}`; hom-clip centre/corner and perspective (`{25,−25,16.5,25}`) on a 200×100 viewport; collinear triangle rejects, y-moved triangle passes |
| `test_numerical_latest_vectors` | Fresh dyadic premultiplies `{0.625,0.375,0.875,0.625}→{0.390625,0.234375,0.546875,0.625}` and `{0.5,0.25,0.75,0.3125}→{0.15625,0.078125,0.234375,0.3125}`; alpha>1, negative blue, and −inf blue rejects; `desired_axis` `3.5×2×0.5×2→7`, ratio exactly 64 pass, `1.5` at dpi 43 ceils to 65 pass, `0.5` at dpi 129 (ceil 65, ratio 130) `Capacity`; divide bound and 1/256 floor at w 8 and w 1024 (min w 4 pass `1/256`, min w 3 fail, over-bound 65537 fail); hom-clip centre `{0,0,0.25,1}`, top-right `{1,1,1,1}`, and perspective `{0,0,22,30}` on a 100×50 viewport (near 10, far 110); `lerp4` at `t=1/4`; collinear triangle rejects in both windings, y-moved passes; negative-origin clip intersects to the full target and a touching right edge intersects to nothing |
| `test_numerical_vectors_final` | Fresh dyadic premultiplies `{0.875,0.625,0.375,0.875}→{0.765625,0.546875,0.328125,0.875}` and `{0.75,0.75,0.75,0.75}→{0.5625,0.5625,0.5625,0.75}`; `desired_axis` `2.5×2×1.5×3→23`, `10` at dpi 6.5→65 pass, ratio-65 `Capacity`, 4096 pass / 8192-product `Capacity`; max-w-16 divide matrix (`{3,-1,16,1}`, `{0,0,0,0.25}`, `{-0.5,0.5,-0.5,1}`); ratio floor at max w 64 (min 0.25 pass at `1/256`, 0.125 fail); hom-clip centre `{0,0,0.5,1}`, corner `{1,1,1,1}`, perspective `{0,0,20,20}` on a 200×100 viewport at origin `{10,20}` (near 0, far 50); `lerp4` at `t=3/4`; collinear triangle rejects, y-moved passes; negative-origin clip intersects to `{0,0,20,10}` |
| `test_numerical_counterexamples_final` | NaN red/alpha and negative-alpha premultiply rejects; all-negative-w and mixed-sign-w `divide_prim` rejects; 65536 bound at w=2 (`131072` pass, `131074` fail); NaN-component primitive rejects; coincidence/sliver-skip across w/z/scale (`{2,2,99,2}` vs `{1,1,-5,1}`) and its moved-y counterpart; z-distinct but 2D-collinear triangle rejects, tiny `1e-30` area passes; zero-span hom-clip, NaN depth/client, and zero-width viewport rejects; infinite-`t` lerp between equal endpoints (0×∞=NaN) and NaN-`t` rejects; equal-edge body fractions (`left=width`, `top=height`) reject; `1e-200` logical axis `Capacity` (ceil 1, ratio overflowing), infinite product and negative dpi `Invalid`; reversed clip shapes and an over-i32 edge reject `clip_shape_ok`, the exact i32-min corner passes |
| `test_encode_guarded_geom_edges_latest` | Genuine host frame with fabricated span/record fields through `encode_guarded`: zero f64 client span Invalid (Host_Error, discard, index kept), narrowed sliver alone Empty, each degenerate body triangle Invalid in isolation (only client corner 1 or 3 moved; cropped vertices coincide on the degenerate pair while the complementary triangle passes `triangle_ok`), duplicate paint handle rejected at its index |
| `test_encode_guarded_edges_audit3` | Genuine host frame through `encode_guarded` in refusal order: span world endpoint `2e9` past the 1e9 bound Host_Error/Invalid at index 0 (Host domain, discard), clip touching only the right target edge Empty, reversed clip Invalid, dpi 30 past the 8192 ceil gate Capacity, 319-wide extent vs 320 ceil Invalid, published stroke width 2 at alpha 1 Unsupported (Host domain, original 0, index 0, discard) |
| `test_numerical_independent_round2` | Fresh dyadic premultiplies `{0.5,0.375,0.25,0.375}→{0.1875,0.140625,0.09375,0.375}` and `{0.875,0.125,0.625,0.25}→{0.21875,0.03125,0.15625,0.25}`; `desired_axis` `1.25×4×0.5×3→8`, `2048×2×1×1→4096` pass / `×2→8192` `Capacity`, zero scale and infinite units `Invalid`; max-w-32 divide matrix (`{2,-1,1,1}`, `{0.25,0.25,0,0.25}`, `{0,0,0,1}`, `{-0.5,0.5,0,0.5}`) and ratio floor at w 32 (min 0.125 pass at `1/256`, 0.0625 fail); hom-clip centre `{0,0,0.5,1}`, top-right `{1,1,1,1}`, bottom-left `{-1,-1,0,1}` on a 500×250 viewport at origin `{50,50}` (near 2, far 102), perspective centre `{0,0,25,25}`; `lerp4` at `t=1/8`; z-carrying collinear triple rejects, y-moved passes |
| `test_numerical_counterexamples_round2` | −inf green and +inf alpha premultiply rejects; subnormal-f64 alpha `1e-320` flushes every channel to `+0.0` bits; NaN-w primitive rejects; z-axis 65536 bound at w=2 (`131072` pass, `131074` fail); `1e-42` narrowed subnormal divide rejects; z-only coincidence is a sliver skip collapsing its triangle; ratio-gated `desired_axis` (`0.75` at dpi 100, ratio 100) `Capacity`; negative-origin (`{-100,-100}`) hom-clip corner `{-1,1,0.5,1}`; right-inset-only body crop (`u∈{0,3/4}`) with x `−1`/`0.5` and negative right inset rejecting; clips wholly beyond the right edge and wholly above the origin intersect to nothing; camera at every inclusive bound (`target`/`yaw`/`pitch` ±1e9, distance 1e9, fov 170, near 1e-6, far 1e9) passes while far 1000000001, near 0, and fov 0.5 reject; viewport at width 1e-6/height 1e9 passes, width 9e-7 rejects |
| `test_numerical_vectors_audit3` | Fresh dyadic premultiplies `{0.625,0.875,0.375,0.75}→{0.46875,0.65625,0.28125,0.75}` and `{0.1875,0.3125,0.4375,0.625}→{0.1171875,0.1953125,0.2734375,0.625}`; `desired_axis` `3.25×2×0.5×4→13`, `7×3×1.5×2→63`, `2.01→3` ceil, ratio exactly 64 pass (`2.5×8×2×4→160`)/80 `Capacity`; max-w-8 divide matrix (`{2,-1,0.5,1}`, `{0.25,0.25,0,0.25}`, `{0,0,0,1}`, `{-0.5,0.5,-0.25,0.5}`); ratio floor at max w 2048 (min 8 pass at `1/256`, min 4 fail); hom-clip centre `{0,0,0.5,1}`, corners `{1,1,1,1}`/`{-1,-1,0,1}`, perspective centre `{0,0,80,80}` on a 640×480 viewport at origin `{100,50}`; `lerp4` at `t=3/8` → `{6,10,9,5}`; top-inset-only body crop (`v0=1/4`) with top row y `0.5`, z `119/499` |
| `test_numerical_counterexamples_audit3` | Negative red, NaN blue, and negative alpha premultiply rejects; scaled-w triangle passes, coincidence across w/z holds and a moved y breaks it; inclusive y bound at w=4 (`262144` pass at 65536, `262148` fail); infinite viewport height and −inf client reject `hom_clip`; negative scale and −0.0 logical `desired_axis` `Invalid`; clip wholly below the target intersects to nothing, exact-cover clip intersects to the full target; camera distance 5e-7 and infinite yaw reject, NaN viewport origin and zero height reject |
| `test_numerical_vectors_session_final` | Fresh dyadic premultiplies `{0.3125,0.6875,0.4375,0.625}→{0.1953125,0.4296875,0.2734375,0.625}` and `{0.875,0.25,0.5,0.3125}→{0.2734375,0.078125,0.15625,0.3125}`; `desired_axis` `4.5×2×0.5×3` ceils 13.5→14, `2.75×4×1×2→22`, `1.25→2` ceil-only, ratio exactly 64 pass (`2×16×1×4→128`)/72 `Capacity`, 4097 `Capacity`; maxw-16 divide matrix (`{2,-1,0.5,1}`, `{0.25,0.25,0,0.25}`, `{0,0,0,1}`, `{-0.5,0.5,-0.25,0.5}`); ratio floor at max w 1024 (min 4 pass at `1/256`, min 3 fail); hom-clip centre `{0,0,0.5,1}`, corner `{1,1,1,1}`, perspective centre `{0,0,25,25}` on a 200×100 viewport at origin `{30,40}`; `lerp4` at `t=5/8` → `{5,3,9,4.5}`; right-inset-only body crop (`u1=3/4`) with right column x `0.5` |
| `test_numerical_counterexamples_session_final` | Green>1, alpha>1, +inf red and −inf blue premultiply rejects; inclusive 65536 bound at w=8 (`524288` pass, `524296` fail) and narrowed-subnormal component rejecting `divide_prim`; triangle collinear only after division rejects, y-moved twin passes; coincidence across w/z/scale (`{4,2,9,4}` vs `{1,0.5,-3,1}`) and its moved-y counterpart; non-sliver endpoint pair; zero-span, NaN-depth, zero-width-viewport and infinite-client-y `hom_clip` rejects; zero-scale, negative-dpi, infinite-logical and overflowing-product (`1e308×10`) `desired_axis` `Invalid`; reversed/equal-edge `clip_shape_ok`, partial `{-10,5,30,45}`→`{0,5,20,40}` intersection and wholly-left clip empty; camera fov 170 / yaw 1e9 pass vs fov 170.5 / yaw 1000000001 reject; viewport width 1e9 pass vs 1000000001 reject |
| `test_numerical_vectors_lake` | Fresh dyadic premultiplies `{0.4375,0.8125,0.1875,0.75}→{0.328125,0.609375,0.140625,0.75}` and `{0.25,0.9375,0.5625,0.4375}→{0.109375,0.41015625,0.24609375,0.4375}`; `desired_axis` `6.5×3×0.5×2=19.5` ceils to 20, `0.75×8×1×2→12`, ratio-32 `2×32→64` pass, ratio-65 and 8192-pixel `Capacity`; max-w-12 divide matrix (`{2,-1,0.5,1}`, `{0.0625,0.0625,0,0.25}`, `{0,0,0,1}`, `{-0.5,0.5,-0.25,0.5}`); ratio floor at max w 512 (min 2 pass at `1/256`, min 1 fail); hom-clip centre `{0,0,0.5,1}`, corner `{1,1,1,1}`, perspective centre `{0,0,25,25}` on a 400×200 viewport at origin `{10,10}`; `lerp4` at `t=1/4` → `{4,12,12,6}`; left-inset-only body crop (`u0=1/2`) with left column x 0 |
| `test_numerical_counterexamples_lake` | Negative red, blue>1 and NaN alpha premultiply rejects; inclusive 65536 bound on z at w=4 (`262144` pass, `262148` fail); uniform-w collinear triangle rejects, y-moved passes; coincidence across w/z/scale (`{6,3,7,6}` vs `{2,1,-9,2}`) and its moved-y counterpart; sliver-skip endpoint pair (`2/2` vs `3/3`) and its moved-y non-skip counterpart; NaN client x, infinite depth and negative viewport height `hom_clip` rejects; zero logical, negative dpi and NaN scale `desired_axis` `Invalid`, ratio-100 `Capacity`; reversed clip shape, clip wholly below the target empty, partial `{-5,-5,25,15}`→`{0,0,20,15}` intersection; camera fov 170 / distance 1e9 pass vs 171 / 1000000001 reject; viewport height 1e9 pass vs 1000000001 reject |
| `test_numerical_vectors_mesa` | Fresh dyadic premultiplies `{0.625,0.3125,0.875,0.75}→{0.46875,0.234375,0.65625,0.75}` and `{0.375,0.6875,0.1875,0.875}→{0.328125,0.6015625,0.1640625,0.875}`; `desired_axis` `4.25×2×0.5×3=12.75` ceils to 13, `9×4×0.25×3→27`, ratio exactly 64 pass (`2×16×1×4→128`), 6144-product `Capacity`; max-w-16 divide matrix (`{24,-8,4,16}`, `{0.5,0.25,0,4}`, `{0,0,0,16}`, `{-4,2,-2,8}`); ratio floor at max w 1024 (min 4 pass at `1/256`, min 3 fail); hom-clip centre `{0,0,0.5,1}`, corner `{1,1,1,1}`, perspective centre `{0,0,20,20}` on a 600×300 viewport at origin `{25,75}` (near 4, far 104); `lerp4` at `t=3/8` → `{2,5,5,3}`; combined left+bottom body crop (`u0=1/4`, `v1=3/4`) with corners x `−0.5`/`1`, y `1`/`−0.5`, z `119/499` |
| `test_numerical_counterexamples_mesa` | Negative green, alpha>1 and NaN green premultiply rejects; inclusive 65536 bound on y at w=8 (`524288` pass, `524296` fail); vertical collinear triangle rejects, x-moved passes; coincidence across w/z/scale (`{8,4,3,8}` vs `{2,1,-7,2}`) and its moved-y counterpart; sliver-skip endpoint pair (`4/4` vs `5/5` at `(1,0.5)`) and its moved-y non-skip counterpart; infinite client y, NaN depth and zero-width viewport `hom_clip` rejects; zero scale, infinite units and negative logical `desired_axis` `Invalid`, ratio-100 (`2×100`) `Capacity`; bottom-reversed clip shape, clip wholly left of the target empty, partial `{-10,5,35,45}`→`{0,5,20,40}` intersection; camera near `1e-6` / far `1e9` / pitch `1e9` pass vs far/pitch `1000000001` and near 0 reject; viewport origin `1e9` pass vs `1000000001` reject |
| `test_numerical_vectors_pincheck` | Fresh dyadic premultiplies `{0.75,0.375,0.5,0.5}→{0.375,0.1875,0.25,0.5}` and `{0.25,0.75,0.375,0.25}→{0.0625,0.1875,0.09375,0.25}`; `desired_axis` `5.5×2×0.25×2` ceils to 6, `3×1.5×0.5×4→9`, ratio exactly 64 pass (`1×16×2×2→64`), 4096 pass / 4097 `Capacity`; uniform-w-6 divide matrix (`{6,-3,1.5,6}`, `{0.375,0.75,0,6}`, `{0,0,0,6}`, `{-1.5,3,-3,6}`); ratio floor at max w 256 (min 1 pass at `1/256`, min 0.5 fail); hom-clip centre `{0,0,0.5,1}`, corner `{1,1,1,1}`, perspective centre `{0,0,25,25}` on a 500×250 viewport at origin `{10,20}` (near 2, far 102); `lerp4` at `t=1/8` → `{2,14,5,-6}`; combined left+top body crop (`u0=1/4`, `v0=1/4`) with corners x `−0.5`/`1`, y `0.5`/`−1`, z `119/499` |
| `test_numerical_counterexamples_pincheck` | Negative blue, alpha>1 and NaN alpha premultiply rejects; subnormal alpha `1e-40` flushes every channel to `+0.0` bits; inclusive 65536 bound on z at w=4 (`262144` pass, `262148` fail); collinear triangle rejects, y-moved passes; coincidence across w/z/scale (`{12,6,5,12}` vs `{3,1.5,-2,3}`) and its moved-y counterpart; sliver-skip endpoint pair (`6/6` vs `7/7` at `(1,0.5)`) and its moved-y non-skip counterpart; NaN client x, infinite depth, zero-height viewport and inverted depth span `hom_clip` rejects; negative dpi, zero logical and NaN scale `desired_axis` `Invalid`, ratio-100 (`1×100`) `Capacity`; reversed clip shape, clip wholly above the target empty, partial `{-20,-10,30,35}`→`{0,0,30,35}` intersection; camera fov 170 / distance `1e9` / yaw `1e9` pass vs `171` / `1000000001` reject |

## Ownership and allocation

| Test | Covers |
| --- | --- |
| `test_zero_shell` | Zero composer: drain harmless, stats/acquire `Closed`, init without a ready renderer `Device`, shell stays zero |
| `test_find_serial_panel_quiet` | Duplicate/missing/unoccupied serial joins, nil bindings; panel quiet flips on busy/adapters/media |
| `test_bank_helpers` | Bank usage ignores unoccupied cells, open-frame counting, selected-cell protection for hit and miss-assigned cells alike, budget fold fit/overflow, duplicate live cookie detection (self-excepted, zero-cookie exempt), texture alias detection including target identity |
| `test_alloc_counters_maps` | `alloc_ok` zero/negative/overflow/huge-type bounds, saturating counters with sticky overflow, `note_fail` saturating and nil-safe, `extent_code` literals, monotonic nonzero lifetimes, zero-shell identity, `Result` defaults, exhaustive `map_panel_error`/`map_projected`/`map_host` tables |
| `test_ownership_shell` | Nil composer `Owner` on all entry points, drained-shell final summary under `Closed`, wrong self/thread `Owner`, reentry `Busy`, missing storage `Closed`, init on live shell `Busy`/foreign shell `Owner`, init validation order (allocator/pool `Invalid` before renderer `Device`) publishing nothing on failure |
| `test_check_ticket_and_fake_ops` | Ticket owner/lifetime/slot/generation mismatches all `Stale`; stats snapshot on a fake storage (phases, generations, extents, submitted gauge); acquire slot/extent/sealed/busy/exhausted gates with failure counting; abort/submitted/complete phase gates behind a valid ticket; drain `Busy` on a live slot leaving the shell open |
| `test_map_fallthrough_exhaustive` | Regression for the `#partial` switches: `map_host` fallthrough for `Unfocused`/`Read_Only`/`Wrong_Pointer`/`Panel_Error` to `Host_Error`; `map_panel_error` fallthrough for `None`/`Clipboard`/`Command`/`Layout`/`Native`/`Paint` to `Panel_Error` with domain and subordinate error preserved |
| `test_begin_end_op_guard` | `begin_op` admits one holder, reentry is `Busy` with the guard still held, `end_op` releases and is idempotent, `end_op(nil)` is a no-op; encode behind a valid ticket refuses stale/wrong-phase/sealed before native calls, and a nil-command encode on a reserved slot lands in discard-only (`Invalid`, flag set, phase 3, pin retained, guard released) |
| `test_release_cell_and_reset` | `release_cell` reaches the provider exactly once for an occupied nonzero cookie, never for zero-cookie or unoccupied cells, and is idempotent after clearing; `reset_reservation` clears frames/journal/quarantine but keeps cells and the plan slice |
| `test_publish_plan_retires_alternate` | Promoted miss cell gains valid/tags from its plan entry; the obsolete same-content alternate-size cell is released through the provider exactly once (eviction counted), a different-generation cell is untouched |
| `test_alloc_buf_failure_sweep` | Failing allocator aimed at each of the first three `alloc_buf` sites in turn: only the aimed site fails, earlier buffers freed, attempt count exact; `alloc_ok` at the `max(int)/sizeof(T)` boundary for `[4][4]f32` and `u64`; init validation order — an allocator armed to fail first is never consulted on `Invalid` (pool) or `Device` (renderer) paths, shell stays zero |
| `test_alloc_cell_eviction` | `alloc_cell` lowest-free allocation, zero/over-axis cost refusal, count-full in-place reuse of the lowest invalid unselected exact-size cell (lease kept, no release, no eviction; selected cell skipped), all-valid/all-selected refusal with no eviction, valid exact-size in-place reuse under pressure (tags cleared, lease kept, one eviction), byte-full bank (two max cells) releasing the invalid cell for a fresh slot |
| `test_snapshot_stats_mirror` | `snapshot_stats` mirrors phases/gens/extents, lease count/bytes ignoring unoccupied cells, active frames `{2,0}` vs submitted tokens `{2,0}` (aborted submitted frame counts as token, not active), both-submitted gauge 2 with stored peak preserved, all cumulative counters and overflow |
| `test_bindings_and_host_fail` | `bindings_of` nil for nil host and nil storage, live slice otherwise; `host_fail` preserves domain/`original`/key/index, reads subordinate panel error only for `Panel_Error` (`.GPU` from storage, `.None` for nil host), ignores it for `Stale_Frame` |
| `test_discard_encode_and_legal_pin` (discard part) | Valid ticket: slot to discard-only phase 3 with pin retained, failure counted, discard flag set. Stale ticket: slot/pin unchanged, flag and failure still recorded |
| `test_free_storage_buffers` | Tracking allocator: all ten owned buffers (eight storage slices plus both bank plans) allocated then freed exactly once, outstanding back to zero; all-nil storage is a no-op |
| `test_ownership_edges_more` | `sat_add` at `max+0` (no overflow), `0+max` (exact, no overflow), then `max+max` (sticky overflow); 64 `issue_lifetime` values strictly increasing and nonzero; `extent_code({8192,1})`; `find_serial` over occupied zero serials returns the last index with count 2; empty-bank usage is zero and `open_frame_count` honours `frame_count=0` over a present frame; `cell_selected` ignores plan entries past `plan_count`; `fold_plan` true at count 0, false for a zero-pixel hit cell and a zero-size miss, true for a `{1,1}` miss; unoccupied cookie/texture aliases are invisible to `live_cookie_dup`/`texture_alias`, nil texture/target alias by identity; `alloc_cell` byte-exact fit at the bank cap evicts nothing, and an exact-size invalid resident max cell is reused in place (cookie 11 kept, no release, no eviction, cells 1 and 2 untouched); `reset_reservation` clears `proj_token` and command/target handles; fail allocator armed at site 99 never fires (two allocations attempted, both succeed) |
| `test_alloc_sweep_ten_sites` | Failing allocator aimed at each of init's ten buffer sites in turn (init order/types via `test_alloc_ten_buffers`): only the aimed site fails, the other nine succeed and are freed, attempt count exact at 10; arming at site 11 never fires; `alloc_ok` boundaries at `max(int)/size_of(Storage)` and `max(int)/size_of(Plan_Entry)`, plus zero/negative counts |
| `test_ownership_precedence_more` | `begin_op` on nil `Owner` / zero shell `Closed` / missing storage `Closed`, thread checked before the reentry guard (`Owner` over `Busy`); acquire precedence sealed `Busy` > bad slot `Stale` > zero axis `Invalid` > over-capacity pixels `Capacity` > phase `Busy` at `{8192,8192}`; busy shell with a final summary reports `Busy` with zero stats while a storage-less final shell reports the final summary `Closed` and drains `Ok`; self/thread-correct storage-less shell is `Closed` to `init`; wrong-phase `complete`/`submitted` gates for phases 0/1/3; `discard_encode` and `encode` through slot 5 leave slots/pins untouched with failure counting and the guard released |
| `test_publish_plan_and_snapshot_windows` | `publish_plan` with a `hit_cell=-1` miss (promotes nothing), a same-size same-content valid cell (not retired), an invalid same-content cell (not retired), a different-generation cell, and a hit entry (untouched), zero provider releases/evictions; frame records past `frame_count` invisible to `open_frame_count` and `snapshot_stats`; submitted+aborted record excluded from the open count but counted as a submitted token |
| `test_shell_identity_fields_fresh` | Each identity field (`self`/thread/storage/`busy`) independently breaks `is_zero_shell`, while `has_final` alone does not; `ok_result`/`fail_result` carry exactly their documented fields; a ticket naming an idle slot's preserved generation validates, and the same ticket against another shell is `Stale` |
| `test_alloc_cell_fresh_edges` | Lowest-hole reuse with no eviction, per-bank budgets independent (`{3,24}` vs `{1,4}`), a miss-assigned cell is `cell_selected` and protected (the next invalid exact cell is reused in place instead), a valid exact-size cell is preserved while a fresh slot fits, and an invalid exact-size cell at a higher index is reused in place ahead of the lower-index valid cell with its lease kept and tags cleared |
| `test_fold_plan_fresh_edges` | Hit cells `32`/`−1`/`100` reject; unallocated zero-size miss (`hit_cell=-1`) rejects; zero-axis miss at a valid cell folds at that cell's size; sized miss at `hit_cell=2` folds at its `4096×4096` desired size (three entries exceed the bank, two exactly fill it) |
| `test_publish_plan_retires_multiple_fresh` | One promoted miss retires both valid same-content alternates (`{10,10}` and `{30,30}`) in ascending order (cookies 62 then 63, two evictions) while dpi-, logical-, and generation-mismatched cells survive |
| `test_encode_native_gates_fresh` | Renderer mismatch and nil-renderer ownership failure behind a valid ticket both land discard-only (`Device`, flag set, phase 3, pin retained, command/target journaled with the bank extent still at its acquired size, guard released), before the extent/DPI/host checks |
| `test_native_refusals_fresh` | Zeroed-pass native refusals: acquire feeds `Unavailable` evidence, returns the zero ticket with slot/pin untouched; abort's overlay gate converts `check_overlay` `Unavailable` evidence to `Pending` (`Domain.GPU`) with `cancel_done` still false; submitted and complete feed pending evidence returning `Closed`/`Projected` with slot, pin, journal, and cell validity untouched — one failure counted and the guard released on every path |
| `test_journaled_retries_fresh` | Journaled substeps are not repeated: `cancel_done` abort skips the overlay gate and cancel and finishes (`Ok`, pin dropped, reservation reset, no failure); `submitted_done` submitted skips the projected call, counts the registration (11) and raises the peak to 2 across both submitted slots; `terminal_done` complete replays success (`Ok`, pin dropped, valid cell kept) and GPU error (`GPU_Error`, one failure, every cell invalidated but none released) |
| `test_ownership_drain_and_exhaustion_latest` | Production `acquire` at generation `max(u64)` is `Exhausted` (zero ticket, slot/pin unchanged, one failure); `note_fail` saturates at `max(u64)` with sticky overflow; `issue_lifetime` refuses at the ceiling (global restored after the check); `snapshot_stats` over a zeroed-but-inited pass reports zero projected counters; `abort` with raster not entered reaches `proj.cancel` on the zeroed pass (`Closed`/`Projected`, reducer `Pending`, pin and open frame kept); `drain` with a failing projected destroy seals the shell, restores the pre-drain reducer preserving both slots' generations/extents, releases nothing, keeps `pass_inited`, and refuses identically on retry; successful `drain` over heap storage releases each nonzero cookie exactly once (zero-cookie cell cleared silently), publishes a final summary preserving cumulative counters with live gauges zeroed, the shell reads as zero again, and repeat `drain`/`stats` agree |
| `test_alloc_failure_tracking_verify` | Failing allocator over a tracking backing allocator: the aimed middle `alloc_buf` site fails, attempt count is 3 with 2 tracked allocations and 32 outstanding bytes, freeing the survivors returns outstanding to zero; `alloc_ok` boundaries for non-power-of-two element sizes (`[3]u64` at `max(int)/24`, `[3][3]f32` at `max(int)/36`); `init` with a pool missing only `release` (or only `make`) is `Invalid` with the fail allocator never consulted and the shell still zero |
| `test_ownership_matrix_verify` | Busy-only shell (`busy=1`, all identity fields zero) is not a zero shell and reports `Owner` from `stats`/`drain`, never the zero-shell `Closed`/harmless-drain path; generation-0 and future-generation tickets are `Stale` against a generation-0 slot; a mutated ticket copy is `Stale` while the original still validates; `sat_add` exact-ceiling arrival is not overflow and one past it saturates with the sticky flag; `extent_code` corners `{0,0}→0`, `{1,0}→16384`, `{0,1}→1`, `{2,3}→32771`, `{4096,4096}→67112960`; `encode` at phases 2 and 4 is `Busy` without `discard_required`, slot/pin unchanged, one failure counted, guard released |
| `test_texture_alias_identity_latest2` | Regression for the `-o:none` heap-dummy failure (zero-size `gpu.Texture`, so `new` yields nil) and the `-o:speed` stack-merge failure: distinct never-dereferenced identity pointers `0x30`/`0x40` are non-nil and unequal; empty-bank alias is target-identity only (nil/nil aliases, nil/`0x40` does not); occupied bank-1 cell aliases from bank 0 but not when excepted, the reverse texture direction does not alias, cookie 55 duplicates except when its own cell is excepted, cookie 0 never duplicates; an unoccupied cell carrying the same texture/cookie is invisible to both checks |
| `test_alloc_failure_fresh2` | Failing allocator at site 1 (no allocation, count 1) and site 2 (first buffer succeeds and is freed, count 2); `alloc_ok` boundary at element size 5 (`max(int)/5` pass, +1 fail) plus zero/negative counts; `init` with an empty pool is `Invalid` with the allocator never consulted and the shell still zero |
| `test_ownership_fresh2` | `sat_add` exact-ceiling arrival and a zero delta stay clean, one past saturates with the sticky flag; `extent_code` `{3,5}→49157`, `{0,7}→7`, `{5,0}→81920`; wrong-owner, wrong-slot, and wrong-lifetime tickets are `Stale` while the exact ticket validates; `begin_op` admits one holder (storage returned, guard held), reentry is `Busy` with the guard still held, `end_op` releases and `end_op(nil)` is a no-op |
| `test_alloc_ownership_latest` | Failing allocator at site 3 (first two buffers succeed and are freed, count exact at 3); `alloc_ok` boundary at element size 7 (`max(int)/7` pass, +1 fail) plus zero/negative counts; `note_fail` at the `max(u64)` counter ceiling saturates with the sticky overflow flag; `extent_code` `{7,9}→114697`; past-generation (6), future-generation (8), and negative-slot tickets are `Stale` while the exact generation-7 ticket validates; `begin_op` re-admits after `end_op` releases the guard |
| `test_alloc_failure_final` | Failing allocator at site 4 (first three buffers succeed and are freed, count exact at 4); tracking allocator over `u32×3` + `u16×5` reports 22 outstanding bytes / 2 allocs, then 10/one-free and zero/two-frees after each `delete`; `alloc_ok` boundary at element size 9 (`max(int)/9` pass, +1 fail) plus zero/negative counts; `init` with a pool missing only `release` (or only `make`) is `Invalid` with the fail allocator never consulted (count 0) and the shell still zero |
| `test_ownership_final` | `note_fail(nil)` is a no-op; `sat_add` exact arrival at `max(u64)` from counter 10 with delta `max−10` stays clean, one more saturates with the sticky flag; `extent_code` `{11,13}→180237`, `{12,1}→196609`, `{0,0}→0`; nil and lifetime-only shells are not zero shells; slot-2, slot-(−2), and zero tickets are `Stale` while the exact ticket validates; `begin_op(nil)` returns no storage with `Owner` |
| `test_alloc_failure_round2` | Failing allocator at site 5 (first four buffers succeed and are freed, count exact at 5); tracking allocator over `u8×13` + `u64×2` reports 29 outstanding bytes / 2 allocs, then 16/one-free and zero/two-frees after each `delete`; `alloc_ok` boundary at element size 11 (`max(int)/11` pass, +1 fail) plus zero/negative counts; `init` on a nil composer is `Owner` and on a nil-procedure allocator is `Invalid`, both with the failing allocator never consulted (count 0) and the shell still zero |
| `test_ownership_round2` | `sat_add` two-step arrival from counter 3: `max−4` stops one below the ceiling clean, `+1` arrives exactly clean, one more saturates with the sticky flag; `note_fail` from 41 records exactly 42; `extent_code` `{17,19}→278547`, `{100,200}→1638600`; slot-1 generation-3 ticket validates while its lifetime-43, cross-slot (slot 0), and zero-generation copies are `Stale`; `ok_result()` is exactly `Result{status = .Ok}` and `fail_result(.Capacity)` carries no domain/original/index/secondary/discard fields; `begin_op`/`end_op` admits, releases idempotently, and re-admits on a fake composer |
| `test_alloc_failure_audit3` | Failing allocator at site 6 (first five buffers succeed and are freed, count exact at 6); tracking allocator over `u8×7` + `u32×4` reports 23 outstanding bytes / 2 allocs, then 16/one-free and zero/two-frees; a tracked allocation over a failing backing allocator leaves the tracker at 11 bytes / 1 alloc with no free counted, then zero after delete; `alloc_ok` boundary at element size 13 (`max(int)/13` pass, +1 fail) plus zero/negative counts; zero-count `alloc_buf` succeeds empty; `init` with a nil pool `make` is `Invalid` with the failing allocator never consulted (count 0) and the shell still zero |
| `test_ownership_audit3` | `sat_add` from counter 7: `max−9` stops at `max−2` clean, a zero delta stays clean, `+2` arrives exactly clean, one more saturates with the sticky flag; `note_fail` from `max−1` arrives at `max` clean then saturates; `extent_code` `{31,17}→507921`, `{4096,4095}→67112959`, `{1,16383}→32767`; generation-7 ticket validates while its zero-lifetime, nil-owner, and foreign-owner copies are `Stale`; `begin_op` is `Owner` for a wrong thread even with the guard held (guard untouched); `destroy_bank_painters` twice on an uninited bank is a no-op; `bank_usage` `{2,104}` ignoring an unoccupied cell's 9999 bytes; `release_cell` clears a zero-cookie occupied cell with no provider call and releases cookie 977 exactly once |
| `test_alloc_failure_session_final` | Failing allocator aimed at buffer sites 7 and 8 in turn (eight `alloc_buf(u8,4)` sites): only the aimed site fails, the other seven succeed and are freed, attempt count exact at 8; `alloc_ok` boundaries at element sizes 15 and 17 (`max(int)/size` pass, +1 fail) plus zero-count pass / negative-count fail; `init` with a pool missing only `make` (or only `release`) is `Invalid` with the failing allocator never consulted (count 0) and the shell still zero |
| `test_ownership_session_final` | `sat_add` from counter 100: `max−101` stops at `max−1` clean, `+1` arrives exactly clean, one more saturates with the sticky flag; `note_fail` from `max−2` arrives at `max−1`, then `max` clean, then saturates; `extent_code` `{6,11}→98315`, `{0,9}→9`, `{13,0}→212992`; generation-5 ticket validates while its slot-1, slot-(−1), lifetime-41, generation-4 and generation-6 copies are `Stale`; a storage-less shell with the guard held reports `Closed` with the guard untouched (storage gate before reentry), `begin_op(nil)` is `Owner` and `end_op(nil)` a no-op; `ok_result()` is exactly `Result{status = .Ok}` and `fail_result(.Stale, .GPU, 9)` carries exactly status/domain/original |
| `test_alloc_failure_lake` | Failing allocator aimed at buffer sites 9 and 10 in turn (ten `alloc_buf(u8,6)` sites): only the aimed site fails, the other nine succeed and are freed, attempt count exact at 10; tracking allocator over `u8×11` + `u64×2` reports 27 outstanding bytes / 2 allocs, then 16/one-free and zero/two-frees after each `delete`; `alloc_ok` boundaries at element sizes 19 and 21 (`max(int)/size` pass, +1 fail) plus zero-count pass / negative-count fail; `init` on a nil composer is `Owner` with the failing allocator never consulted (count 0) |
| `test_ownership_lake` | `sat_add` from counter 1000: `max−1001` stops at `max−1` clean, `+1` arrives exactly clean, `+5` saturates with the sticky flag; `note_fail` from `max−3` arrives at `max−2`, `max−1`, then `max` clean, then saturates; `extent_code` `{21,3}→344067`, `{0,4095}→4095`, `{256,0}→4194304`; generation-9 slot-1 ticket validates while its zero-lifetime, nil-owner, foreign-owner, slot-0, generation-8 and generation-10 copies are `Stale`; `begin_op` is `Owner` for a wrong-thread busy shell with the guard untouched; `destroy_bank_painters` twice on an uninited bank is a no-op; `bank_usage` `{2,104}` ignoring an unoccupied cell's 7777 bytes; `release_cell` clears a zero-cookie occupied cell with no provider call and releases cookie 12345 exactly once |
| `test_alloc_failure_mesa` | Failing allocator aimed at buffer sites 3 and 6 in turn (ten `alloc_buf(u8,9)` sites): only the aimed site fails, the other nine succeed and are freed, attempt count exact at 10; tracking allocator over `u8×7` + `u32×3` reports 19 outstanding bytes / 2 allocs, then 12/one-free and zero/two-frees after each `delete`; `alloc_ok` boundaries at element sizes 23 and 29 (`max(int)/size` pass, +1 fail) plus zero-count pass / negative-count fail; `init` with a pool missing only `release` is `Invalid` with the failing allocator never consulted (count 0) and the shell still zero |
| `test_ownership_mesa` | `sat_add` from counter 5000: `max−5000` arrives exactly at `max` clean, a zero delta stays clean, `+1` saturates with the sticky flag; `note_fail` from `max−2` arrives at `max−1`, then `max` clean, then saturates; `extent_code` `{9,17}→147473`, `{0,8191}→8191`, `{512,0}→8388608`; generation-11 slot-0 ticket validates while its generation-10, generation-12, lifetime-43 and slot-(−1) copies are `Stale`; `begin_op` is `Owner` for a wrong-thread busy shell and `Busy` for a correct-thread busy shell, the guard untouched in both cases; `destroy_bank_painters` twice on an uninited bank is a no-op; `bank_usage` `{2,200}` ignoring an unoccupied cell's 5555 bytes; `release_cell` clears a zero-cookie occupied cell with no provider call and releases cookie 777 exactly once |
| `test_alloc_failure_pincheck` | Failing allocator aimed at buffer sites 2 and 8 in turn (ten `alloc_buf(u8,12)` sites): only the aimed site fails, the other nine succeed and are freed, attempt count exact at 10; tracking allocator over `u8×5` + `u16×4` reports 13 outstanding bytes / 2 allocs, then 8/one-free and zero/two-frees after each `delete`; `alloc_ok` boundaries at element sizes 31 and 37 (`max(int)/size` pass, +1 fail) plus zero-count pass / negative-count fail; `init` with a pool missing only `make` is `Invalid` with the failing allocator never consulted (count 0) and the shell still zero |
| `test_ownership_pincheck` | `sat_add` from counter 777: `max−778` stops at `max−1` clean, `+1` arrives exactly clean, `+3` saturates with the sticky flag; `note_fail` from `max−4` arrives at `max−3`, `max−2`, `max−1`, then `max` clean, then saturates; `extent_code` `{13,7}→212999`, `{0,0}→0`, `{1024,0}→16777216`; generation-13 slot-1 ticket validates while its zero-lifetime, nil-owner, slot-2, slot-(−1), generation-12 and generation-14 copies are `Stale`; `begin_op` admits one holder (storage returned, guard held), reentry is `Busy` with the guard still held, `end_op` releases and is idempotent, re-admission succeeds, and a wrong-thread busy shell reports `Owner` with the guard untouched; `bank_usage` `{2,120}` ignoring an unoccupied cell's 4242 bytes; `release_cell` clears a zero-cookie occupied cell with no provider call and releases cookie 31337 exactly once |
| `test_alloc_cell_reuse_order_pincheck` | Regression for the latest `alloc_cell` repair (`(cell, reused, ok)`): an unselected invalid exact-size cell at index 4 is reused in place ahead of a lower-index valid exact cell and a free slot (cookie 204 kept, tags cleared, no release, no eviction, usage unchanged `{2,512}`); a valid exact cell is preserved while a fresh slot fits (fresh cell 0, `reused=false`); a selected invalid exact cell is skipped for the next unselected one; under count pressure a valid exact cell (index 5, `{6,6}`) is invalidated and reused in place (one eviction, lease kept); with no exact cell the lowest valid cell is released for a fresh slot (one release of cookie 600, one eviction) |

Allocation-failure behaviour of `init` itself (every allocation site
failing in turn to a clean zero shell) is additionally exercised by
the `alloc` GPU mode in `controls.py`; the unit sweep above covers
`alloc_buf` unwinding and init's pre-allocation validation order,
which need no renderer.

## Controls evidence

`controls.py` (one fresh evidence directory, full subprocess logs,
`SPACE_PAINT_CONTROLS_OK` only at the end) covers:

- Directed Quint `reverseTest`/`cancelTest` replayed through the
  Odin replay (single and combined).
- Tamper rejection at the intended step/field: `pins[1].serial`,
  `pins[0].dim`, `pins[1].dim`, `slots[0].ph`, `slots[1].ph`,
  `slots[1].gen`, `status`, `live`, `legal`, plus malformed JSON, empty
  trace (step 0), repeated init (step 1), and non-zero `dimArg` on
  encode — each requiring nonzero exit with the named
  `STATE_MISMATCH`/`BAD_TRACE`/`ACTION_REJECTED` kind.
- Independent vectors recomputed in Python-side expectations
  (Lean list, premultiply bit patterns including the exact binary
  case and nonzero subnormal alpha clearing all channels, ratio
  256/257, sliver skip, both triangle windings, body
  left edge client x=70, desired-axis boundaries including the
  `1e-300²` underflow product, `lerp4` extrapolation at `t=2`,
  common-max divide,
  65536 bound, hom-clip centre/corner and perspective depth-0
  (`w=0`, `z=−500/499`), clip edges, reserve/book
  boundaries including partial accumulation `{1,4}` at the failing
  entry).
- Lean `SpacePaint.vectors` evaluated by `lean` in a scratch copy
  and compared against the literal list and the production
  `decisions` values.
- GPU failure modes on an isolated mirror: tracking-allocator
  allocation sweep with Closed-shell verification on every armed
  failure, partial-discard pending evidence for both
  Already_Submitted (legitimately committed slot-1 command) and
  Unavailable (memoryless target) overlay refusals with gauges
  pinned and no provider releases, uncommitted abort recovery,
  malformed join, reentrant host close, nonfinite dpi, duplicate
  lease cookies, terminal GPU_Error (only the failing ticket
  retires, bank contents invalidated, clean recovery), and
  sliver/zero-span geometry through encode.
- Left-inset mutation in the isolated mirror: passing baseline,
  mutant failing with `BODY_EDGE_MISMATCH`, restored baseline passing.

GPU pixel/lifetime evidence (consumer probes, cache counters, flight
exhaustion, teardown) runs under `verify.py`, not in the unit suite
or controls.

## Reproduction

The Riela verify step reproduces all of the above with, in the
repository root:

```sh
mise exec -- odin test odin/space_paint -vet        # none mode
mise exec -- odin test odin/space_paint -vet -o:speed
python3 -B odin/space_paint/controls.py <fresh-evidence-dir>
```

plus the `verify.py` gates (both compiler modes for consumer and
replay, dependency closure, 100 Quint traces at seed 12345, Metal
validation). Expected outcome: every `test_*` proc in
`space_paint_test.odin` passes in both modes and controls prints
`SPACE_PAINT_CONTROLS_OK`. Any compile or assertion failure there is
the regression signal for the tests added above, in particular
`test_map_fallthrough_exhaustive` (the `#partial` switch fix),
`test_alloc_buf_failure_sweep`, and the latest additions
`test_alloc_cell_eviction`, `test_snapshot_stats_mirror`,
`test_bindings_and_host_fail`, `test_discard_encode_and_legal_pin`,
`test_free_storage_buffers`,
`test_numerical_more_counterexamples`,
`test_decisions_legal_counterexamples`, `test_numerical_bit_edges`,
and `test_ownership_edges_more`, plus the newest additions
`test_alloc_sweep_ten_sites`,
`test_numerical_independent_vectors_more`,
`test_plane_body_corners_more`,
`test_decision_replay_trace_events`,
`test_ownership_precedence_more`,
`test_publish_plan_and_snapshot_windows`,
`test_numerical_counterexamples_fresh`,
`test_decision_trace_interleaved_fresh`,
`test_shell_identity_fields_fresh`,
`test_alloc_cell_fresh_edges`,
`test_fold_plan_fresh_edges`,
`test_publish_plan_retires_multiple_fresh`,
`test_encode_native_gates_fresh`,
`test_native_refusals_fresh`, and
`test_journaled_retries_fresh`,
`test_numerical_counterexamples_latest`,
`test_decisions_replay_edges_latest`, and
`test_ownership_drain_and_exhaustion_latest`, plus the newest
additions `test_numerical_dyadic_vectors_verify`,
`test_numerical_counterexamples_verify`,
`test_decision_replay_trace_verify`,
`test_alloc_failure_tracking_verify`, and
`test_ownership_matrix_verify`, plus the newest additions
`test_texture_alias_identity_latest2`,
`test_numerical_fresh2_vectors`,
`test_alloc_failure_fresh2`,
`test_ownership_fresh2`, and
`test_decision_replay_trace_fresh2`, plus the newest additions
`test_numerical_latest_vectors`,
`test_decision_replay_trace_latest`, and
`test_alloc_ownership_latest`, plus the newest additions
`test_numerical_vectors_final`,
`test_numerical_counterexamples_final`,
`test_alloc_failure_final`,
`test_ownership_final`, and
`test_decision_replay_trace_final`, plus the newest additions
`test_numerical_independent_round2`,
`test_numerical_counterexamples_round2`,
`test_decision_replay_trace_round2`,
`test_alloc_failure_round2`,
`test_ownership_round2`, and
`test_encode_guarded_geom_edges_latest`, plus the newest additions
`test_numerical_vectors_audit3`,
`test_numerical_counterexamples_audit3`,
`test_decision_replay_trace_audit3`,
`test_alloc_failure_audit3`,
`test_ownership_audit3`, and
`test_encode_guarded_edges_audit3` (89 `@(test)` procedures in
total before this revision — the previously recorded count of 84
was off by one against the 83 tests the last completed verify log
ran — plus the 5 newest `session_final` additions below), plus the `pins[1].dim`, `slots[1].ph`,
`slots[1].gen`, `live`, and `legal` tamper cases and the
subnormal-alpha, desired-underflow, lerp-extrapolation,
perspective-depth-0, and partial-book vectors in `controls.py`.
The audit3 additions were likewise written statically in this
file-tools-only test step (no production code changed; their
executable results in both compiler modes are pending the separate
Riela verify step, as is the controls result for this revision).
The 5 newest `session_final` additions
(`test_numerical_vectors_session_final`,
`test_numerical_counterexamples_session_final`,
`test_decision_replay_trace_session_final`,
`test_alloc_failure_session_final`, and
`test_ownership_session_final`) were likewise written statically
in this file-tools-only test step (no production code changed;
all expected values hand-derived above, never recomputed with the
production formulas) — their executable results in both compiler
modes are pending the separate Riela verify step.
The newest additions before them were written statically in this
file-tools-only test step (no production code changed, and the
replay `dec`→`red` field rename plus the controls harness
repairs from the latest implemented fixes — the `distinct`
keyword collision renamed to `far_pair`, the restored `->`
return arrow on `partial_discard`, the allocation sweep
widened from 90 to 300 armed failures, and the far-pair
`dok` ok-flag check, all recorded in
`implementation.md` — were verified by reading alone); their
executable results are pending the separate Riela verify step,
which also owes the `controls.py` result not reached by the
last failed run (every earlier gate in that log passed,
including both unit builds, both consumer builds, and the
100-trace replay).
The `test_texture_alias_identity_latest2` regression covers the
last failed verify case (heap `new(gpu.Texture)` yielding nil at
`-o:none`, lines 57–64 of the latest log) with identity pointers
that also cannot merge under `-o:speed`.
As in
the implementation step, the perspective body-corner expectation at `-6.875`
(hom-clip TL x lerps `-7.5 → 2.5` at `u=1/16`) is hand-derived
here, not recomputed with the production formula.
The 5 newest `lake` additions
(`test_numerical_vectors_lake`,
`test_numerical_counterexamples_lake`,
`test_decision_replay_trace_lake`,
`test_alloc_failure_lake`, and
`test_ownership_lake`) were likewise written statically
in this file-tools-only test step (no production code changed;
all expected values hand-derived above, never recomputed with the
production formulas) — their executable results in both compiler
modes are pending the separate Riela verify step. The latest
verify log available to this step still records the earlier
consumer blur-probe failure (`blur changed 0 pixels`) after
95 passing unit tests; the consumer-side repair for that probe
is recorded in `implementation.md`, and its executable result
likewise remains with the verify step. No pass is claimed here
for the consumer run, the controls GPU modes, or the new tests
above.
The 5 newest `mesa` additions
(`test_numerical_vectors_mesa`,
`test_numerical_counterexamples_mesa`,
`test_decision_replay_trace_mesa`,
`test_alloc_failure_mesa`, and
`test_ownership_mesa`, bringing the suite to 105 `@(test)`
procedures) were likewise written statically in this
file-tools-only test step (no production code changed; all
expected values hand-derived above from the production formulas
in `geometry.odin`/`decisions.odin`, never recomputed with those
formulas at test time) — their executable results in both
compiler modes are pending the separate Riela verify step. The
latest verify log available to this step (100 unit tests passing
in both modes, consumer passing in both modes with
`SPACE_PAINT_CONSUMER_OK`, 100 Quint traces replayed) records
exactly one failure: the controls `gpu-geom` mode
(`HARNESS_FAIL: set conns2`). The implement step's repair for
that failure (harness host-link capacity raised so the
two-connector publish is admitted, the baseline second connector
moved inside the viewport, and the fabricated-span/degenerate-
triangle cases driven through `encode_guarded` in the `geom`
mode, plus the mirrored-tilt consumer probe) is recorded in
`implementation.md`; its executable result, like the mesa tests
above and the full controls run to `SPACE_PAINT_CONTROLS_OK`,
remains with the verify step. No pass is claimed here for the
mesa tests, the repaired `geom` mode, or the controls run.
The 6 newest `pincheck` additions
(`test_numerical_vectors_pincheck`,
`test_numerical_counterexamples_pincheck`,
`test_decision_replay_trace_pincheck`,
`test_alloc_failure_pincheck`, `test_ownership_pincheck`,
and `test_alloc_cell_reuse_order_pincheck`, bringing the
suite to 111 `@(test)` procedures on the mesa count of 105)
were likewise written statically in this file-tools-only
test step (no production code changed; `design.md`,
`proofs/SpacePaint.lean`, and `paint.qnt` untouched; all
expected values hand-derived above, never recomputed with
the production formulas) — their executable results in both
compiler modes (see Reproduction above), the consumer runs,
the Quint replay, and the full `controls.py` run to
`SPACE_PAINT_CONTROLS_OK` for this revision are pending the
separate Riela verify step. The reuse-order test is the
regression for the latest implement repair (in-place exact
reuse ahead of fresh slots and valid cells, valid-exact
reuse only under pressure, `encode_raster` skipping
`pool.make` on reuse); the degenerate-triangle isolation it
relates to remains covered by
`test_encode_guarded_geom_edges_latest` and the controls
`geom` mode. No pass is claimed here for the pincheck
tests or any executable gate.
