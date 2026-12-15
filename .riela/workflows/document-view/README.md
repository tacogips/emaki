# Read-only document model and combined selection snapshot

Read .raven/document-reference/document_view.rs, document_view/{model,snapshot,styles,blocks,interaction}.rs and adjacent layout and lasso contracts from the pinned Rust source. Port the complete behavior of model.rs, snapshot.rs and styles.rs into reusable Odin for a read-only document view. Keep full window rendering, event routing, playback and block painters in later consumers. Reuse odin/stream, editor, rich, rich_layout, decor and lasso/layout where appropriate. Inspect the actual APIs before choosing package boundaries. Present one coherent public read-only API with an external consumer exercising real stream updates, rich text and selection. Do not copy owner records or fork the existing engine, height map or interaction state. Keep rendering and GPU concerns outside this layer.

Cover exact UTF-8 byte ranges, empty entries, consecutive and trailing newlines, queries and overlap policy, rich colors and decorations, fallback and precedence. Preserve stable entry IDs and local line offsets under growth, shrinkage, replacement, wrapping, deletion, missing anchors and bottom pinning. Check overflow before indexing. Design efficient lookup and refresh for long streams and repeated appends. Demonstrate bounded work on unchanged frames. Publish clipped text and media for lasso using the same frame geometry and viewport. Invalidate on stale text revision or layout changes. Cover missing sources, obsolete requests, zero area, revision exhaustion, allocation failure and owner destruction. Show how text input stays with the text surface. Specify lifetimes, rollback, visibility and costs. Compare behavior to the Rust tests without preserving accidental Rust constraints.

Use Raven Lean proofs plus executable Lean vectors against Odin for the checked line/range and anchor decisions. Use Quint with Rust evaluation and replay directed and randomized ITF through the real production transitions for updates, frame publication, stale selection, cancellation and recovery. Require witnesses beyond initialization, matching clean baselines and precise targeted mutation failures. Include real external consumer, debug and speed tests with -vet and memory tracking, allocation fault sweeps, independent assertions for Japanese and multiline data and production dependency closure. Do not accept compiler failures as evidence of targeted rejection.

Only edit odin/document_view/ including design.md, design-review.md, implementation.md, tests.md, review.md, proofs and check.py. No git writes or changes to vendor, workflows or sibling packages. Follow AGENTS.md, odin-coding, odin-package-design, raven-lean and raven-quint. Mark test-only sources #+test. Use scripts/odin_paths.py and unique scratch under the hashed Odin build root. Keep evidence in .raven. Inspect .raven/document-view-workflow.log and previous findings on retry. The command node builds Raven and runs mise exec -- python -B odin/document_view/check.py. If shell approval is unavailable use the file tools for assigned edits and report pending checks accurately. The verification node runs commands independently.

From the repository root, prepare the immutable Rust reference in a fresh directory before starting.

    mkdir -p .raven/document-reference
    git archive 6937479572a8e8fa83aecd514469fa73a44d409d:crates/emaki-gpui/src/kit | tar xf - -C .raven/document-reference
    python3 -B .riela/workflows/document-view/routes.py
    riela workflow run document-view --workflow-definition-dir .riela/workflows --max-steps 60

## Verification evidence

The final JSON object printed by check.py must contain status `complete`, pending
`[]`, no skipped steps, the absolute log path and the number of completed commands.
Keep the existing fresh `.raven/document-view-*/commands.log` format, including the
two test and vector summaries. Mirror the command log to stdout. The passed list
must name the groups `lean`, `vectors`, `odin test`, `example`, `deps`, `quint`,
`replay`, `mutations`, `darwin_oracle` and `allocation` only after their checks
succeed. Include the Rust evaluator traces, clean and mutated runs, actual Darwin
adapter checks and allocation fault sweep in the evidence for review. An incomplete
report returns to implementation even if check.py exits zero.
