# Design revision

Revise the existing design after a rejection. Read the latest design-review.md findings and any reported failure first, address each one and preserve earlier fixes. Edit only the design documents and design proofs assigned below; implementation, tests and verification named there are context only. Never approve the design; the separate design-review step decides.

Odin dev-2026-12, macOS. Follow AGENTS.md, odin-coding and odin-package-design. Own only these harness files and new evidence documents under tests/diagram-fixtures/. No writes to git, vendor, production, other tests, models, gate scripts, inventory, mise or workflows. Use unique .raven directories for scratch.
odin/diagram_view/bench_interleave/main.odin
odin/diagram_view/harness_test.odin
odin/diagram_view/interleave_gpu_test.odin
odin/diagram_view/interleave_test.odin
odin/diagram_window/gpu_test.odin

Replace all direct Metal usage in this scope with vendor/gekko/gputest and vendor/gekko/gpu operations. Reuse the published API through that exact root. Read gputest/{types,fixture,command,sample,upload,observe}.odin, its reviewed lifecycle design, checked Lean bounds and Quint transitions. No native handles, raw casts to native types, selectors, proxy classes, Objective-C dispatch or new GPU abstraction here. Use observe for real diagnostic counts, never synthetic counts. If obsolete observer machinery becomes empty retain the file with a package declaration and explanatory comment. Preserve real rendering, A/B workload and all negative cases, actual pixel, ink and draw count checks, encoder order, timings, allocation and lifetime assertions. Do not skip, weaken, mock or hardcode checks. Exercise actual GPU fixtures in tests and both benchmark variants. Use stable owner addresses, release on all paths and distinguish borrowed versus owned memory. Review original files from HEAD. Use previous independent oracle behavior as invariant. If the API lacks a primitive identify it precisely for coordinator repair in Gekko. Avoid native workarounds and never write to another repository.

The external verifier runs [['mise', 'run', 'test:diagram-view'], ['mise', 'run', 'test:diagram-window'], ['odin', 'build', 'odin/diagram_view/bench_interleave', '-vet', '-o:speed', '-out:.raven/diagram-fixture-bench'], ['.raven/diagram-fixture-bench', '--warmup', '1', '--pairs', '2']] plus speed tests and a strict boundary check. The coordinator owns full suites, published dependencies and inventory. Read .raven/diagram-fixtures-check.log after failures and tests/diagram-fixtures/review.md on retries. Do not launch a full mise run test from a worker. Do not edit shared task outputs. If a command is unavailable record the limitation.

All documents go in tests/diagram-fixtures/. Write only design.md. Specify the behavior, API mapping, ownership and per-test acceptance matrix before changes. Resolve design-review.md on retries.
