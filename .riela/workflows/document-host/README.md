# Read-only document input and native presentation

Port the interactive and presentation behavior of Rust DocumentViewPart into reusable Emaki code under odin/document_host/. Read .raven/document-reference/document_view.rs, document_view/interaction.rs, blocks.rs, model.rs, styles.rs, snapshot.rs, adjacent layout and lasso sources. Inspect odin/document_view/ and its public example, rich_layout, rich_paint, lasso, editor, vim, mac, terminal/view and the Gekko window, text, IME and clipboard APIs before choosing the package boundary. Write an explicit behavior map. Prefer a small native Odin interface, stable ownership and bounded visible work. No Rust runtime. Target macOS with Odin dev-2026-12. All GPU work uses the Gekko APIs exposed through Emaki. No direct Metal, device or shader calls. Never import the internal Darwin oracle as production code.

Implement a usable native read-only view for plain text, rich text and streaming entries. Include selection drag, wrapped-row hit testing, vertical navigation retaining preferred x, keyboard selection and copy, select all, read-only Vim navigation, scroll, focus, Escape, lasso and stale publication handling. Platform text queries must support UTF-16 including Japanese, surrogate pairs and combining marks. Reject all edit attempts (including paste, cut, Vim operators, marked text and platform replacement) without altering the document. Keep the model as the single owner and publish text and media from the same visible geometry. Accommodate new generations, end pinning, width and scale changes and partial failures. Support rich media placement, fit-to-width without upscaling and selection, with typed host callbacks for block painting and explicit fallback. Playback and concrete block providers are separate work. Specify reusable contracts, borrowed lifetimes, teardown and cached work bounds. Document any missing upstream capabilities with exact reproductions.

Implement an external consumer and a finite, real Gekko window smoke. Use real text shaping, rich layout, input dispatch and frame settlement. Verify coordinates through independent probes and validated offscreen pixel readbacks at 1x and 2x through Gekko. Include Japanese, bidi and tall wrapped rows, scroll/resize during selection, repeated source replacement, stale callbacks and memory fault injection. Never modify the user's system clipboard in automated tests. Distinguish synthetic inputs from native callbacks. Run debug and speed tests with -vet and tracked memory, verify clean production imports and use deterministic work counters for unchanged and changed frames.

Audit range and layout decisions in Lean via .raven/raven, independently evaluate proof vectors and check them in Odin. Use Quint with the Rust evaluator for focused and randomized input and publication traces. Replay against production transitions with every projected state and effect checked, witness meaningful progression and reject corrupt traces. Every mutation requires a clean baseline pass, a single intended change and the specific predicted mismatch. No success from unrelated errors. Follow AGENTS.md and available Odin and Raven skills. Only edit odin/document_host/, including check.py, design.md, design-review.md, implementation.md, tests.md and review.md. Do not change vendor, existing packages, workflows or git state. Use hashed scratch through scripts/odin_paths.py, and .raven for verification output. Inspect .raven/document-host-workflow.log and prior review on retries. If your shell is unavailable, complete the assigned source edits and document unchecked commands. The command node verifies independently.

## Implementation order on retries

Read the public surface and implementation map in odin/document_host/design.md
and the outstanding requirements in check.py before editing. A failed
native_render gate requires production code. Work through these dependencies
in order, starting with the first missing behavior on every retry.

1. Implement publication.odin on Host. Start with configure, sample, invalidate
   and stale ticket rejection. Connect install_rows, measure, publish and frame
   to the existing document view. Exercise these calls from the external
   consumer. Test resampling, a rejected old ticket and failure atomicity.
2. Finish source staging, interaction and layout using that publication path.
   Prove the remaining decisions, run vectors and replay both input and
   publication against the production transitions. Include work counters.
3. Implement native.Surface and Darwin input. Replace fabricated selection
   rectangles with Host results in the readback tests and route window events
   through production hit testing and frame settlement. Check dependencies.
4. Replace each pending entry and unconditional failure only with its real
   executable checks. Preserve the complete evidence contract below.

Each implementation visit must add missing production behavior or repair a
specific failing check. Keep tests alongside it. If verification stops at a
known missing feature, implement that feature or its next prerequisite before
another round of unrelated edge cases or report updates.

From the repository root, prepare the immutable Rust reference in a fresh directory before starting.

    mise run build:port-raven
    mkdir -p .raven/document-reference
    git archive 6937479572a8e8fa83aecd514469fa73a44d409d:crates/emaki-gpui/src/kit | tar xf - -C .raven/document-reference
    python3 -B .riela/workflows/document-host/routes.py
    riela workflow run document-host --workflow-definition-dir .riela/workflows --max-steps 104

## Verification evidence

The final JSON object printed by check.py must contain status `complete`, pending
`[]`, no skipped steps, the absolute log path and the number of completed commands.
Keep the existing fresh `.raven/document-host-*/commands.log` format, including the
two test and vector summaries. Mirror the command log to stdout. The passed list
must name the groups `lean`, `vectors`, `odin test`, `example`, `deps`, `quint`,
`replay`, `publication_replay`, `interaction_replay`, `mutations`, `native_render` and `allocation` only after their checks
succeed. Include the Rust evaluator traces, clean and mutated runs, actual Darwin
adapter checks and allocation fault sweep in the evidence for review. An incomplete
report returns to implementation even if check.py exits zero.

Use the exact output format in evidence.py. Record one "exit <code> ... [end of command]" line per completed process and emit "tests -o:<mode>: <positive count> tests; vectors <counts>" for each of none and speed. The native_render group includes actual rendering evidence and the window smoke. Publish a fresh transcript each invocation.
