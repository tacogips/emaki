# Terminal emphasis verification

Run `mise run verify:terminal-emphasis` on macOS. Each invocation writes
a separate manifest and command logs under `.raven/emphasis-run.*`. The
aggregate `mise run test` includes the same task.

## Component checks on 2026-12-16

* The 44 native view tests passed with vet and tracked memory in the
  unoptimized build. The eight visible rows used five color-only and three
  emphasized rasterizations. A warm frame performed eight draws with no
  rasterization or uploads. Changing scale retired eight sprites and drew
  eight replacements without reshaping.
* Raven checked Mapping.lean. Both consumer builds agreed with all 32
  evaluated Lean rows for visibility, weight, slant and four RGB payloads.
  Each build checked 64 inputs across two incoming alpha values and ran the
  session lifecycle. RGB comparison uses exact binary32 representations.
* The 13 verification harness tests include malformed and duplicate records,
  incorrect route totals, missing RGB fields and contradictory summaries.

## Generation and fault checks

* The Rust evaluator passed 11 directed histories, including refused
  collection, reuse of both slots, retirement and two closes. Before adding
  the warm-state invariant, both replay builds matched those histories
  and six sampled traces of 30 transitions each. Changing only one ID at
  step 7 produced the intended mismatch for each of the two rows, the
  retirement slot, released set and retirement history in both builds.
* Two additional native tests passed with Metal validation and tracked
  memory. They force equal signatures on changed pen attributes, exhaust
  allocation sites before first shape, fail the cache-key snapshot,
  interrupt run storage and rasterization, and force upload rejection.
  A retry must produce one new sprite with the existing shaped row.
* The replay self-test recycles one address and tries duplicate retirement
  and destruction. This tests observer behavior independently of device
  address reuse.

The Lean model treats RGB as opaque data. Native tests and Quint traces
provide separate evidence for rendering and ownership. These are component
results. Inspect the new full manifest and Neon review before integration.
