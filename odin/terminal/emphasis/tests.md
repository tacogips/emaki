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

The model treats RGB as opaque data. It does not establish font shaping,
texture lifetime or pixel correctness. The native tests and Quint replay
exercise those boundaries. Inspect the current manifest and review before
accepting the integration candidate.
