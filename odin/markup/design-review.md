# Design Review: `odin/markup` (Revision 2)

## Verdict

**APPROVED (`approved: true`)**

Independently re-reviewed the revised `odin/markup/design.md` against:
- All four blocking findings from the prior `design-review.md`
- Rust baseline at `6937479572a8e8fa83aecd514469fa73a44d409d` (`crates/emaki-markup/src/{lib.rs,djot.rs,tests.rs,typeset.rs}`, inspected one file at a time) and baseline/Odin caller search (confirming no existing Odin Djot caller)
- Repository package rules (`AGENTS.md`, `ODIN-PACKAGES.md`, `.agents/skills/odin-package-design/SKILL.md` and `scripts/deps.py`, `odin/rich/rich.odin`, `odin/rich_layout/runs.odin`, `scripts/odin_paths.py`)
- Pinned toolchain directly probed on this macOS host (`odin dev-2026-12`, `vendor/raven/cli/{lean,quint}.odin`, `lean-odin/audit_axioms.py`, `quint-odin/shrink.py`, `vendor/raven/quint-odin`, and `otool -L`)

All four prior blocking findings are resolved cleanly, and no new blocking defects were found. The design is ready for implementation.

---

## Resolution of Prior Blocking Findings

1. **Public API Compilation & Declarations (`design.md` lines 38–85, 148–161):**
   - `parse` now uses compile-time constant `DEFAULT_LIMITS :: Limits{...}` (`limits := DEFAULT_LIMITS`). Directly probed with `odin build -vet` using an external importing consumer against pinned Odin `dev-2026-12`: compiles cleanly.
   - `Limits`, `Document`, `Result`, named `Style_Flag :: enum u8` / `Style :: bit_set[Style_Flag]`, and all seven render cap constants (`MAX_RENDER_REQUESTS` through `MAX_RENDER_PNG_BYTES`) are declared.
   - Nil-pointer and zero-owner behavior is explicitly specified across all accessors, destructors, and `render` (`(Result{}, .Bad_Index)` without allocation or callback).

2. **Linear Parsing & Inline/Container Semantics (`design.md` lines 108–145, 229–337, 410–420):**
   - Unclosed trailing `{...}` attributes now have a strictly linear single-pass rule (commit closed destination, scan braces once bounded by `depth`, emit unclosed tail from `{` as literal unlinked prose without backtracking), backed by an explicit doubling test up to 64 copies (`DEFAULT_LIMITS.depth`).
   - Unknown closed colon divs are unambiguously `Kind.Code` with no request or inner discovery, explicitly documented as an intentional conservative divergence from `djot.rs`.
   - Run ownership and style flags are unambiguous (`Kind.Typeset` owns `block.request` with sole fallback run `request = -1`, `style = {.Code}`; inline math owns `run.request >= 0` with `block.request = -1`; nonempty `Kind.Code` uses plain `{}` matching Rust `Block::plain`).
   - Shared ASCII whitespace (`' '`, `'\t'`, `'\r'`, `'\n'`; horizontal `' '`, `'\t'`; U+3000 and NBSP as content), standalone `Format.Typst`/`Format.Latex` anchors/text, empty quote separators vs isolated empty markers, post-media/display-math split resumption, math inside labels/alts, `[![alt](src)](href)`, `$$$`+ backticks, length-1 `*`/`_` pairing, and all item-6 triggers are specified unambiguously.

3. **Quint Model Production Alignment & Liveness (`design.md` lines 471–520):**
   - `previousOrdinary` and the append guard `!failed && lines < 40 && !(previousOrdinary && ordinary)` keep random transitions aligned with production block boundaries without soft-break divergence, while closer-only tokens stay gated to opaque mode and `reset` remains unconditionally enabled in every state (including `init`, `Depth_Limit`, and 40-line saturation) so simulation never deadlocks.
   - All sample byte offsets and line numbers (`LinesAndMerges`, `djot_structure_anchors_and_styles`, `djot_embeds_and_literal_code`, `markup.qnt` `typedCloseTest`) were re-verified byte-for-byte against the Rust fixtures and match.

4. **Verification Gate Flags, Working Directories, and Isolated Controls (`design.md` lines 522–620):**
   - Compile-time `-define:ODIN_TEST_THREADS=1`, `-define:ODIN_TEST_TRACK_MEMORY=true`, and `-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true` were directly probed in both `-o:none -debug` and `-o:speed`, including clean vs intentional-leak tests (exits nonzero with exact test name and leaked byte count in both modes).
   - `vendor/raven/quint-odin` was probed with `odin check -no-entry-point -vet` and passed cleanly; `deps.py` `--forbid-tests-under odin` and exact reported local directory checks (compensating for `--require` matching descendants under `odin/markup`) are correctly specified.
   - `otool -L` on a pure-Odin build was verified to link only `/usr/lib/libSystem.B.dylib`.
   - Working directories and isolation for `.raven/raven lean prove` (root), `lean --root=odin/markup/proofs -DwarningAsError=true -o <unique_run>/olean/Verified.olean`, `.raven/raven quint simulate` (`<unique_run>`), `.raven/raven quint shrink` (root), and all three negative controls under `<unique_run>/controls` match `vendor/raven/cli/{lean,quint}.odin` and `lean-odin/audit_axioms.py`.

---

## Non-Blocking Implementation Notes

- **Zero `Status` discriminant (`design.md` lines 81–82, 150):** Because `Status.Text` is ordinal `0`, `Reply{}` returned by `view(nil)` / `view(&zero_result)` carries `status == .Text` with `text == ""`. Keep `ReviewEdges` testing that `view(nil)` returns `Reply{}` with empty `text` and `pages == nil`, and ensure `render` rejects any provider-returned `Reply{}` as `.Invalid_Result` via the nonblank check.
- **Shrinker diagnostic line (`quint-odin/shrink.py` line 38):** When implementing `replay/main.odin`, print `<path> step <n> action <name> [kind <KIND>]` as the first diagnostic line on step mismatch so `.raven/raven quint shrink --runner` can parse and minimize deterministic failing traces without friction.
