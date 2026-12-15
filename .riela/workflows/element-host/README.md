# Custom elements and embedded PDF documents in Emaki

Port .raven/document-reference/custom_element.rs and pdf_embed/{host_embeds,markdown,renderer}.rs under odin/element_host/. Inspect odin/{page,page_catalog,page_images,pdf_reader,pdf_viewport,pdf_cache,rich,rich_layout,rich_paint,document_view} and their consumers. Map each user-visible behavior and lifecycle decision to concrete Odin APIs and tests. Write idiomatic Odin dev-2026-12 for macOS. Preserve useful behavior while fixing unsafe or ambiguous legacy behavior. Keep rendering behind Gekko through Emaki. No GPU internals, Rust runtime or new dependency.

Implement a reusable registry for rich custom elements, direct and contextual dispatch, missing-kind placeholders and once-per-renderer document notifications and release across aliases. Define registration lifetime, replacement, borrowed data, callback reentry, errors and teardown. Provide PDF page and book handlers using a typed source provider and existing page APIs for resolution, crop, page selection and rendering. Keep file access under host control. Exercise a real local PDF through the production pipeline, including invalid and unavailable sources. Include a public consumer showing how to supply a provider, report a document, render visible embeds and release. Keep app-specific storage and navigation out.

Isolate hosts and revisions. Admit only reported elements, key by id, kind and exact payload. Avoid stale callbacks reviving earlier revisions or resurrecting a different payload. Support lazy mounting, visibility, hide and undo reuse, bounded deterministic retirement of deleted entries (16 tombstones), revision replacement including empty documents and exactly-once release. Account for retained bytes and transient allocations, callback failure, reentrant mutation and rollback. Bound live metadata to current reported data. Verify ownership with allocation fault injection, counters and tracked memory.

Convert whole-line Markdown PDF directives into real rich block anchors compatible with document_view. Reuse page/embed_spec.odin. Preserve non-directives, invalid targets, fenced code, CRLF, final lines and UTF-8 byte offsets including adjacent anchors. Cover false positives like .pdf.bak, uppercase extensions, fragments, page and crop errors, Japanese, longer fences and embedded delimiters. Verify actual placement with rich layout and visible PDF page pixels at 1x and 2x via a test-only macOS CoreGraphics PDF provider behind page.Page_Source. The application PDF provider lives downstream in Bukko. Never import Bukko or implement a second production PDF loader. Distinguish provider doubles from real platform evidence.

Use Raven Lean for key admission, retirement and offset invariants, evaluate independent vectors in Odin. Use Rust-backend Quint for directed and randomized lifecycle traces. Replay against production with exact state, ordered effects and meaningful coverage. Include negative controls after successful baselines, each a single change failing for the expected reason. Test debug and speed with -vet, clean external imports and no test-only production dependencies. Follow AGENTS.md and the Odin and Raven skills. Edit only odin/element_host/, including check.py, design.md, design-review.md, implementation.md, tests.md and review.md. No vendor, workflow or git edits. Use scripts/odin_paths.py for hashed scratch and .raven for verification output. Inspect .raven/element-host-workflow.log and prior review before retries. Document any upstream blocker with a minimal reproduction.

From the repository root, prepare the immutable Rust reference in a fresh directory before starting.

    mkdir -p .raven/document-reference
    git archive 6937479572a8e8fa83aecd514469fa73a44d409d:crates/emaki-gpui/src/kit | tar xf - -C .raven/document-reference
    python3 -B .riela/workflows/element-host/routes.py
    riela workflow run element-host --workflow-definition-dir .riela/workflows --max-steps 104

## Verification evidence

The final JSON object printed by check.py must contain status `complete`, pending
`[]`, no skipped steps, the absolute log path and the number of completed commands.
Keep the existing fresh `.raven/element-host-*/commands.log` format, including the
two test and vector summaries. Mirror the command log to stdout. The passed list
must name the groups `lean`, `vectors`, `odin test`, `example`, `deps`, `quint`,
`replay`, `mutations`, `host_integration` and `allocation` only after their checks
succeed. Include the Rust evaluator traces, clean and mutated runs, actual Darwin
adapter checks and allocation fault sweep in the evidence for review. An incomplete
report returns to implementation even if check.py exits zero.

Use the exact output format in evidence.py. Record one "exit <code> ... [end of command]" line per completed process and emit "tests -o:<mode>: <positive count> tests; vectors <counts>" for each of none and speed. The host_integration group includes real PDF rendering and rich anchor placement. Publish a fresh transcript each invocation.
