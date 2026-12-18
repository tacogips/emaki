# Design review: `odin/space`

**Verdict: Approved (`approved: true`)**

Independently reviewed `odin/space/design.md`, `odin/space/proofs/Space.lean`, and `odin/space/scene.qnt` against:
- Scope and verification gates: `.riela/workflows/space-core/README.md`, `.riela/workflows/space-core/verify.py`, `AGENTS.md`, `ODIN-PACKAGES.md`, and `.agents/skills/odin-package-design/SKILL.md`.
- Historical behavior reference at `6937479`: `design-docs/specs/design-space.md`, `design-docs/user-qa/space-qa.md`, `src/space/{math,camera,depth,connectors,element,space}.ts`, and `test/space/{depth,picking,connectors,serialize}.test.ts`.
- Sibling Odin packages and harness: `vendor/raven/cli/quint.odin`, `vendor/raven/quint-odin/{driver,replay}.odin`, and replay runners under `odin/{strip,element_host,stream}/replay/main.odin`.
- Pinned toolchain verification (all foreground, exit `0`, matching `.raven/space-core-prove.log`):
  - Odin `dev-2026-12-nightly:709b1cf`, Lean `4.36.0`, Quint `0.35.0`.
  - `.raven/raven lean prove odin/space/proofs/Space.lean`: exit `0`, `axiom audit ok: odin/space/proofs/Space.lean (53 declarations, 25 theorems, only propext/Classical.choice/Quot.sound)`.
  - `.raven/raven quint check odin/space/scene.qnt`: exit `0`.
  - `quint test --backend rust odin/space/scene.qnt`: exit `0`, 3 passing (`visibilityTest`, `reuseTest`, `captureTest`).
  - `quint run --backend rust --invariant safe --max-samples 100 --max-steps 60 --seed 12345 odin/space/scene.qnt`: exit `0`, 100/100 traces (61 states each), no invariant violations.

## Verification of contract and proof obligations

1. **Historical mapping, package boundary, and ownership (`design.md:5-90`)**:
   - Functional mapping from `6937479` plans 01–10 and `src/space` cleanly separates portable scene geometry/interaction from the documented macOS Emaki host and Gekko Metal follow-ups (`design.md:264-282`), explicitly stating that neither native nor GPU behavior is established by this portable gate.
   - `odin/space` remains strictly headless (`base`/`core` only, tests tagged `#+test`, `consumer/` and `replay/` as separate importers, only `replay/` importing `vendor/raven/quint-odin`), aligning with `verify.py`'s `deps.py` closure check.
   - Single-threaded noncopyable owners (`Scene`, `Scratch`, `Snapshot`), caller-sized scratch buffers with rollback on partial init failure, borrow expiry rules, explicit status codes, and zero per-frame heap churn satisfy all ownership and isolation requirements.

2. **Mathematics, projection, rays, overlap stack, and connector clipping (`design.md:92-196`)**:
   - Camera basis (`B`, `R`, `U`, `E`), focal length `F`, perspective/orthographic projection `M + F(X, -Y)/L`, pan delta `distance/F * (-dx R + dy U)`, perspective ray `(E, unit(q - B))`, orthographic ray `(E - near B + distance q, -B)`, and plane local forward/inverse formulas match `6937479:src/space/{camera,math,space}.ts` and first-principles derivations.
   - The physical overlap witness (`design.md:158-164`) checks out analytically: plane 12 (`centre=(0,0,0)`, `A=(2,0,1)/sqrt(5)`, `C=+Y`, `width=100*sqrt(5)`, `height=20`) has centre depth `1000` and overlap-centroid depth `960` at `(80, 0)`, while plane 3 at `(80, 0, 20)` has depth `980`; overlap ordering emits `[3, 12]` and picks `12`, whereas centre-depth sorting emits `[12, 3]` and picks `3`.
   - Evaluating displayed pairs in ascending serial order (`serial(a) < serial(b)`) makes Sutherland-Hodgman clipping, shoelace centroid, and edge direction invariant to slot reuse and input order, while preventing self-loops and 2-cycles.
   - Connector clipping against `[near, far]` and `-W L/2 <= F X <= W L/2` (and `H, Y`) is strictly affine in chord parameter `u`. The perspective screen-to-world fraction conversion `t = s D0 / ((1 - s) D1 + s D0)` is algebraically exact with strictly positive denominator `>= near > 0`.
   - Formulating the occlusion bias in signed perpendicular world distance (`dot(N', X - C_p) < -bias`) with `N'` oriented toward the eye (`dot(N', E - C_p) > 0` in perspective, `dot(N', B) > 0` in orthographic) keeps the biased-plane split strictly linear in world parameter `t` in both projections and guarantees exact sign agreement between splitting and open-interval midpoint testing, with at most `3n + 2` breakpoints per chord.

3. **Lean proof audit and semantic correspondence (`proofs/Space.lean`, `design.md:199-217`)**:
   - `Space.lean` models the exact production priority ranking (`priority`, `place`, `rank`), pairwise overlap graph (`edge`, `ready`), cycle-safe selection (`choose`, `emit`, `paint`), and reverse-scan picking (`eligible`, `pick`).
   - All required proof obligations are proved without `sorry`, custom axioms, or `native_decide`: cycle fallback (`fallback`), strict termination progress (`member`, `progress`, `complete`), permutation and duplicate freedom (`placed`, `ranked`, `permutation`, `unique`), foremost eligible agreement (`foremost`, `noMiss`), and kernel-checked nontrivial examples (`tilted`, `tied`, `cyclic`, `hidden`).
   - Abstractions (exact `Nat` ranks/depths and `Sample` vs `f64` geometry, memory safety, and Odin equivalence) are accurately stated.

4. **Quint state-machine correspondence and replay contract (`scene.qnt`, `design.md:219-262`)**:
   - `scene.qnt` faithfully models all 9 observable state fields (`issued`, `a`, `b`, `va`, `vb`, `focus`, `owner`, `pointer`, `link`), all 11 operations (`add`, `remove`, `hide`, `show`, `focus`, `blur`, `down`, `up`, `cancel`, `link`, `unlink`), all 6 status outcomes (`ok`, `full`, `stale`, `hidden`, `busy`, `wrongPointer`), status precedence (`Stale` before `Hidden` before `Busy`, `Full` before issuing), independent owner/focus clearing on hide/remove, link preservation on hide and atomic deletion on remove, and monotonic serial reuse.
   - Every observable field is mapped to public queries on `odin/space`, and `design.md:234-262` matches `verify.py` and `.riela/workflows/space-core/README.md` (unit tests in `none`/`speed` with `-vet`, seed `12345`, bad-memory checks, `SPACE_CONSUMER_OK`, `Replayed 100 traces`, and `controls.py` with directed Quint replay, tamper mismatch, independent vectors, and isolated ordering/picking/clipping mutations printing `SPACE_CONTROLS_OK`).

## Non-blocking implementation notes

1. **Pick boundary rounding vs `1e-8` local tolerance (`design.md:153-156`)**:
   - In `f64` perspective projection on a tilted plane (e.g., 30° Y-rotation), exact boundary points returned by `to_client(h, {0, y})` can yield negative 2D edge cross products (`~ -1e-13`) against the projected corner quad. A zero-tolerance screen-space `containsPoint` pre-check before ray-plane intersection would reject both exact boundary round-trips and fringe hits within `1e-8` local units.
   - Ensure the ray-plane intersection + `[-1e-8, width + 1e-8] x [-1e-8, height + 1e-8]` local-bounds check (clamped to `[0, width] x [0, height]` on acceptance) is authoritative (or apply a matching tolerance to any screen-quad prefilter so it never rejects points accepted by the `1e-8` local bound).

2. **Raster scale quarter-octave rounding and `worldUp` (`design.md:110, 132-134`)**:
   - `worldUp` in `design.md:110` is `(0, 1, 0)` (matching right-handed `+Y` up and `6937479:src/space/camera.ts`).
   - For raster scale "rounded to nearest quarter octave (half up)" (`design.md:133-134`), use `math.floor(4 * math.log2(v) + 0.5)` (half toward `+infinity`, matching JS `Math.round` in `6937479:src/space/space.ts:159` so negative half-steps like `-0.5` round up to `0` / scale `1.0`) rather than Odin's `core:math.round`, which rounds half away from zero (`-0.5 -> -1`).

3. **Connector interval coverage and biased-plane splitting (`design.md:178-194`)**:
   - When testing each open breakpoint interval `(t_i, t_{i+1})` at `t_mid = (t_i + t_{i+1}) / 2`, determine plane `k` coverage from plane `k`'s clipped `[t_enter_k, t_exit_k]` interval (`t_enter_k < t_exit_k` and `t_enter_k <= t_mid <= t_exit_k`) rather than re-testing strict 2D `containsPoint(quad_k, project(P_mid))` to avoid edge-disagreement noise.
   - Compute the biased-plane split via strict opposite-sign testing of `d0 = dot(N', P0 - C_p) + bias` and `d1 = dot(N', P1 - C_p) + bias`: split only when `(d0 < 0) != (d1 < 0)` at `t = d0 / (d0 - d1)`, avoiding division by zero on parallel or coplanar chords.

4. **Validation precedence and replay runner build (`design.md:30-90, 219-230`)**:
   - Guard `nil` owners, zero allocators, and already-initialized owners on `init`/`scratch_init`/`restore` (`Invalid`), keep `destroy`/`scratch_destroy`/`snapshot_destroy` idempotent on nil/zeroed owners, validate `pointer == 0` (`Invalid`) before state checks (`Wrong_Pointer` on `up(0)`, `Stale`/`Hidden`/`Busy` on `down(h, 0)`), check `pan`'s derived `target` against `[-1e9, 1e9]` (`Invalid`), and check derived world coordinates in `resolve`/`to_client`/`to_local` against `[-1e9, 1e9]` (`Miss`).
   - Because `.raven/raven quint test` builds `RAVEN_RUNNER=odin/space/replay` via `odin build odin/space/replay -out:...` without `-collection:` flags (`vendor/raven/cli/quint.odin:63`), use relative imports in `odin/space/replay/` (`import space ".."` and `import q "../../../vendor/raven/quint-odin"`). On `link`, pass `Handle(id)` and `Handle(arg)` directly to `set_connectors` and verify actual stored endpoints (`id == 1`, `from == st.a`, `to == st.b`) through public queries.
