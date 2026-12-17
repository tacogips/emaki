# Reading sessions with embedded images

Read AGENTS.md and the local Odin, package and Raven skills. Read the
approved tests/reading_session design, proof and review, reading.odin,
reading_session.odin, window.odin, rich_paint and rich_images. A reader
using run_reader with rich_images.provider needs the same production
draw path during a finite native session. The existing finite contract
explicitly omits a provider. This addendum supersedes that omission only.

Keep the reviewed session transitions, status and resource ownership.
Extend run_reading_session with a trailing optional rp.Media_Provider
as in run_reader. Pass it to the shared window adapter through Client.
Do not accept attached video observers, introduce another event loop,
expose GPU implementation details, retain draw arguments, add allocation
per frame, or introduce book-specific code. No new scheduling model is
needed. Leave the existing Quint and Lean obligations intact. Do not
copy or modify tests/reading_session or other work in progress.

Limit edits to odin/rich_editor/reading_session.odin and tests/reading_media.
No vendor or workflow edits, commits or push. Use checkout-specific scratch
from AGENTS.md and Raven home. Design an explicit lifetime contract for
the provider context and any retained image resources including failure
and unsafe teardown. Prove an applicable safety property in Provider.lean
using the existing session semantics, audit both proofs, and distinguish
the mathematical scope from the native observations.

Provide tests/reading_media/check.py, called via mise exec -- python -B
from the repository root after building Raven. Require an external
consumer importing public Emaki packages only, in debug and speed with
allocation checks. Open a bounded real Metal window on macOS with Metal
validation. Exercise two presentations with distinct, deterministic image
content via the real rich_images provider on both sides of a handler-driven
replacement. Verify draws, ids, clipped geometry, action order, settlement
and release safety. Check the default nil-provider path, forced draw failure,
guarded reentry and no callback after release. Fail if the provider is
dropped in a staged source mutant with specific diagnostics, with successful
clean and restored baselines. Verify no skip or timeout can count as a pass.
Preserve the model and all invariants of the existing finite reader.

Use READING_MEDIA_EVIDENCE for the fresh output directory. Write manifest.json
only on success with complete true, failures and skipped empty arrays,
and stages mapping exactly lean, consumer, debug, speed, native, failures,
mutations to distinct nonempty relative logs containing commands and exit
codes. The coordinator also runs the existing rich image and editor tests
and package checks. Inspect .raven/reading-media-check.log on retries.
