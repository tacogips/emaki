# Design review: `odin/element_host`

**Verdict: Approved (`approved: true`)**

Independently reviewed the updated [design.md](design.md) against:
- Scope and verification requirements: `.riela/workflows/element-host/README.md`, `evidence.py`, `verify.py`, and `AGENTS.md`.
- Pinned Rust reference kit at `6937479572a8e8fa83aecd514469fa73a44d409d`: `.raven/document-reference/custom_element.rs` and `.raven/document-reference/pdf_embed/{host_embeds,markdown,renderer}.rs`.
- Sibling Odin packages and callers: `odin/page/{embed_spec,model,coords,rgba}.odin`, `odin/page_catalog/range.odin`, `odin/page_images/{consumer/main,render_darwin}.odin`, `odin/pdf_viewport/pdf_viewport.odin`, `odin/pdf_reader/helpers_test.odin`, `odin/rich/rich.odin`, `odin/document/document.odin`, `odin/document_view/{view,model,example/main,check.py,darwin_oracle/oracle}.odin`, `odin/rich_layout/{types,plan_types,build,source}.odin`, `odin/rich_paint/plan.odin`, `odin/rich_editor/frame.odin`, and `odin/strip_controller/controller.odin`.
- Pinned toolchain and harness: Odin `dev-2026-12-nightly:709b1cf`, Lean `4.36.0`, Quint `0.35.0`, `vendor/raven/cli/quint.odin`, and `.agents/skills/odin-package-design/scripts/deps.py`.

## Resolution of prior blocking findings

All four blocking findings from the previous review are resolved cleanly without introducing contradictions:

1. **Package boundaries, `example/`, `host_integration/`, `deps.py`, and `otool -L` (`design.md:9, 85, 87, 115-120`)**:
   - `odin/element_host` and `odin/element_host/example/` remain strictly headless (`--forbid vendor/gekko --forbid odin/rich_layout --forbid odin/metalview --forbid odin/element_host/host_integration --forbid odin/element_host/replay`, `--forbid-tests-under odin`), with `otool -L` on `example` restricted to `/usr/lib/libSystem.B.dylib` in both debug and speed modes.
   - Platform CoreGraphics `Page_Source`, `rich_layout.build`, and `document_view` integration live in the dedicated `#+build darwin` executable `odin/element_host/host_integration/`, with its own `deps.py` closure requiring `odin/element_host`, `odin/document_view`, and `odin/rich_layout` and forbidding direct vendor/GPU imports.

2. **Error codes, callback pass-through allowlists, allocator boundaries, and failure precedence (`design.md:22-75`)**:
   - Receiver, zero-allocator, busy-guard, closed-registry, host-token (`Stale`), route-mutation (`In_Use` before argument checks), and `pdf_init` error rules are completely specified and totally ordered.
   - Exact static placeholder labels for all eight diagnostic reasons (`Missing` through `Callback`), explicit pass-through allowlists for `draw`/`mount`/`draw_element` and `Provider.acquire`, and malformed-success cleanup rules (with PDF backend checks preceding generic callback normalization) are unambiguous.
   - Request validation (`Invalid` -> `Overflow` -> `Cancelled`) precedes `mount`/`Provider.acquire`/direct `Needs_Context`; `next_serial` is pre-checked against `max(u64)` before provisional `mount` and advances only on commit after successful initial draw, output validation, and final cancellation check.
   - Allocator lifetimes are cleanly separated (`r.allocator` for registry state, routes, hosts, staging, keys, `mount`, mount-time spec parsing, and `Provider.acquire`/`drop`; `Request.allocator` for `page_source_render`, crop `page.bitmap_init`, and `Result` through `result_destroy`; separate allocator for `Markdown`).
   - PDF adapter mappings for partial/invalid leases (`Invalid_Source`), empty resolved ranges (`Out_Of_Range`), invalid/missing `page_meta` (`Invalid_Source`), malformed bitmaps/unknown render errors (`Backend`), and pixel crop metadata (`page.Px_Rect`) are exact.

3. **Markdown fence parsing and uninitialized `Markdown` guards (`design.md:79-83`)**:
   - Backtick openers now exclude backticks in the info suffix (CommonMark §4.5) while tilde openers allow any suffix, preventing inline triple-backtick spans from swallowing subsequent directives.
   - `markdown_init` rejects `nil` (`Invalid`), already-ready (`In_Use`), zero allocator (`Invalid`), invalid UTF-8 (`Invalid`), and `uint(len(input)) > document.MAX_TEXT_LEN` (`Overflow`), while `markdown_source`, `markdown_elements`, and `markdown_destroy` guard `nil`/unready owners before touching asserting `rich` accessors.
   - Verified `page.pdf_embed_spec_parse` fallthrough (`.Pdf_Page` then `.Pdf_Book` only on `.Invalid`), `rich.store_init` / `rich.append_element`, and byte positions (`5` and `9` for `日\r\n![[a.pdf]]\n![[b.PDF#page=2]]`) against `odin/page/embed_spec.odin` and `odin/rich/rich.odin`.

4. **Quint / Replay harness, pinned CLI alignment, and negative controls (`design.md:93-100, 122-128`)**:
   - Fixed route model (`a`/`b` aliased to contextual table A, `c` to table B, `x` unsupported), two-position host open/release/reopen lifecycle, independent callback handle bookkeeping, and named directed runs (including simultaneous oldest restoration + 2 live deletions over 16 tombstones) are well-defined.
   - `check.py` aligns with `vendor/raven/cli/quint.odin` (running `quint test --backend rust` for directed ITF traces and `.raven/raven quint simulate` for 100 x 41-state randomized traces, then building `replay/` explicitly with `-collection:emaki=odin -vet -vet-packages:main` in both modes), includes all four replay negative controls in each mode, all six single-edit production mutations with clean baselines, and matches the `evidence.py` manifest and `commands.log` contract.

## Non-blocking implementation notes

- **Closing fence indentation (`design.md:81`)**: When scanning inside an open fence in `markdown.odin`, trim leading spaces/tabs before testing for a closing fence run (matching CommonMark §4.5 and `markdown.rs:24`) so indented closing fences terminate the block cleanly.
- **Cold serial check on direct-only routes (`design.md:56, 65`)**: Ensure the `next_serial == max(u64)` -> `Overflow` pre-check runs only when a contextual route is about to perform a cold provisional `mount`; direct-only routes never mount and never consume a mount serial.
