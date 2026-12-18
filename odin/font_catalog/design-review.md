# Design Review: `odin/font_catalog`

Verdict: **APPROVED** (`approved: true`)

Independently reviewed `odin/font_catalog/design.md`, `odin/font_catalog/proofs/FontResolution.lean`, and `odin/font_catalog/resolve.qnt` against:
- Scope and gates in `.riela/workflows/font-resolution/README.md`, `.riela/workflows/font-resolution/verify.py`, `AGENTS.md`, and `.agents/skills/odin-package-design/SKILL.md`
- Historical baseline at commit `6937479572a8e8fa83aecd514469fa73a44d409d` (`crates/emaki-gpui/src/fonts.rs`, `crates/emaki-gpui/src/kit/rich_editor/font_rules.rs`, `crates/emaki-core/src/typography.rs`, `design-docs/specs/design-gpui-port.md`, `impl-plans/completed/gpui-port-07-gpui-text-foundation.md`, `impl-plans/completed/gpui-port-13-rich-editor-part.md`) and `THIRD_PARTY_NOTICES.md`
- Live Odin callers and dependencies: `odin/typography/{typography,unicode}.odin`, `odin/rich_layout/{native,build,cache,plan_types,preflight,query,runs,types,acceptance_test,cache_native_test,native_test,regression_native_test}.odin`, `odin/text_cache/{cache,keys}.odin`, `odin/rich_editor/layout.odin`, `vendor/gekko/text/{index,line}.odin`, `tests/rich_layout_oracle/check.py`, `tests/rich_layout_integration/{native,regression}_test.odin`, `mise.toml`, and `.agents/skills/odin-package-design/scripts/darwin_imports.py`
- Pinned Odin `dev-2026-12` (`dev-2026-12-nightly:709b1cf`) standard library (`core:sys/darwin/CoreText`, `core:sys/darwin/CoreFoundation`, `core:unicode`) and live macOS CoreText behavior

---

## Independent Verification Evidence

1. **Proof gate evidence (`font-resolution-prove.log`):**
   - Read `~/.builds/raven/emaki-aa08b52a26b3791a/font-resolution-prove.log`:
     - `.raven/raven lean prove odin/font_catalog/proofs/FontResolution.lean` exited **0** (`axiom audit ok: odin/font_catalog/proofs/FontResolution.lean (67 declarations, 23 theorems, only propext/Classical.choice/Quot.sound)`).
     - `.raven/raven quint check odin/font_catalog/resolve.qnt` exited **0**.
2. **Executable Lean differential oracle:**
   - Ran `mise exec -- lean -DwarningAsError=true --run odin/font_catalog/proofs/FontResolution.lean` (exit **0**): printed `[0, 1, 1, 2, 2, 2, 1, 1, 0, 2, 0, 1, 0, 0]`, matching all 14 rows of `design.md`'s differential table and historical `fonts.rs` alias/generic fallback rules (`mono`, `sans`, `serif`, `SF Pro*`, explicit system termination, first-spelling duplicate precedence, and missing-generic continuation).
   - Verified `canonical`, `ordered`, `earliest`, `genericOrder`, `candidateOrder`, `systemStops`, `exhausted`, and `differential` in `proofs/FontResolution.lean` use Lean core only with no external axioms or `native_decide`.
3. **Quint model & replayability:**
   - Ran `mise exec -- quint run odin/font_catalog/resolve.qnt --invariant=safe --max-samples=200 --max-steps=60 --seed=12345 --verbosity=1` (exit **0**, `[ok] No violation found`).
   - Verified every `pick(c, q)` case against the four replay queries (`"system-ui, Menlo"`, `"Missing, Menlo"`, `"monospace, Georgia"`, `"serif, Menlo"`), balanced `drops` retirement accounting (`epoch == drops + (if (active == 0) 0 else 1)`), `fail` OOM behavior on both dead and live states (every source `1..3` is nonempty), and stale ticket denial including System selections.
4. **Pinned Odin `dev-2026-12` bindings and macOS CoreText:**
   - Verified `core:sys/darwin/CoreText` and `core:sys/darwin/CoreFoundation` already declare `CT.FontManagerCopyAvailableFontFamilyNames`, `CT.FontCopyFamilyName`, `CT.FontCreateUIFontForLanguage`, `CT.FontDescriptorCreateWithAttributes`, `CT.FontCreateWithFontDescriptor`, `CF.GetTypeID`, `CF.ArrayGetTypeID`, `CF.ArrayGetCount`, `CF.ArrayGetValueAtIndex`, `CF.StringGetTypeID`, `CF.StringGetLength`, `CF.StringGetBytes`, and `CF.Release`, avoiding duplicate incompatible foreign declarations.
   - Verified `core:unicode.to_lower` is single-scalar, confirming explicit handling for `U+0130 -> i + U+0307` and Greek sigma (`Σ`/`ς -> σ`) is required and matches `design.md`.
   - Probed live macOS CoreText across all 199 installed families returned by `CTFontManagerCopyAvailableFontFamilyNames`: `0` base-family mismatches and `0` symbolic-trait (`1`, `2`, `3`) mismatches through `CTFontDescriptorCreateWithAttributes` -> `CTFontCreateWithFontDescriptor` -> `CTFontCopyFamilyName` / `CTFontCreateCopyWithSymbolicTraits`, confirming the strict family-match check will not produce false `.Native` rejections.
5. **Caller and scope compatibility:**
   - Confirmed `odin/rich_layout/Options` stays unchanged so external callers (`odin/rich_editor/layout.odin`, `odin/space_editor`, `odin/element_host/host_integration`, `tests/rich_layout_integration`) remain source-compatible.
   - Confirmed existing tests in `odin/rich_layout/{acceptance_test,cache_native_test,native_test,regression_native_test}.odin` use weights in `[400, 700]` and base sizes `<= 800`, compatible with clamping base weight to `[100, 900]` and capping size at `(0, 4096]`.
   - Confirmed `odin/typography/typography.odin:289-290` silently returns `("", false, .Ok)` on an unknown `Font_Kind` tag, validating `design.md`'s requirement to reject invalid slot tags before calling `family_list_for_slot`.

---

## Non-Blocking Implementation Notes

1. **Native family comparison using the identical key operation:** `odin/rich_layout/native.odin` must not use `strings.equal_fold` (which uses `unicode.simple_fold`, differing on `U+0130`, final sigma, and fold pairs like Kelvin `K` / long `s`) to verify `CT.FontCopyFamilyName` or `gt.Line.family`. Instead, retain `catalog: ^fc.Catalog` and the resolved `fc.Selection` on build-local `Native_Fonts` (cleared in `native_fonts_destroy`) and verify native family strings via `fc.lookup(nf.catalog, resolved)` checking `found && got.index == nf.selection.index` (zero heap allocation, identical key operation).
2. **Workspace catalog allocator separation:** `Workspace.catalog` must allocate from `w.allocator` (not `w.cache_alloc`) so `odin/rich_layout/cache_native_test.odin:590-592` (`rig.store.live_bytes == charged + scratch_bytes`) remains exact.
3. **Preflight before lazy refresh:** Validate the slot tag, finite size in `(0, 4096]`, finite numeric fields, positive finite resolved line height, UTF-8, embedded NUL, and 64 KiB list limit before triggering the lazy `fc.refresh(&w.catalog, w.allocator)` in `native_fonts_init` (and in `validate`/`preflight` where appropriate), so invalid requests never enumerate system fonts or mutate `w.catalog`.
4. **Embedded NUL before parser/control filtering:** Check raw consumed input bytes for `0x00` before calling `typography.parse_font_family_list` and before skipping control-only entries in `replace`, since `typography.odin` treats `0x00` as valid UTF-8 and drops control-only tokens.
5. **Darwin import guard for `darwin_imports.py`:** `mise.toml:1090` scans production `.odin` files under `odin/` with `darwin_imports.py`. Keep `CoreText`/`CoreFoundation` imports strictly in a `*_darwin.odin` / `#+build darwin` file inside `odin/font_catalog`, and add `#+build darwin` to `odin/font_catalog/consumer/main.odin` if it imports Darwin frameworks directly.
6. **Direct `lookup` scratch bound:** Validate UTF-8 and embedded NUL, trim Unicode `White_Space`, and return a miss (`{}, false, .None`) when `len(trimmed) > 1024` before lowercasing; valid candidate keys then fit in a fixed `[4096]u8` stack buffer with no allocator parameter needed.
