# Installed family resolution

Design contract for Odin dev-2026-12 on 64-bit macOS. This document specifies work and evidence still to be produced.

## Invariant and source

A live catalog publishes one immutable index. Each key identifies the first trimmed spelling in enumeration order. A selection belongs to exactly one owner and publication. Only a miss advances the search. System and installed hits both terminate it. Only a verified base family or the actual system path may enter shaping. Failed replacement preserves the entire previous publication and all its selections.

Historical baseline read with git show at 6937479572a8e8fa83aecd514469fa73a44d409d

* crates/emaki-core/src/typography.rs defines System, Sans, Serif, Mono and Named, binary32 styles and quote-aware, first-spelling list parsing. System is the default, including body. Mono body defaults to 12.5 at 400 and mono caption to 11.5 at 500.
* crates/emaki-gpui/src/fonts.rs indexed trimmed names by Rust lowercase in a process OnceLock, distinguished continue from explicit default via nested options, clamped weight to 100…900 and forwarded italic. Without a catalog it could trust the first token. Replace both the singleton and that unchecked shortcut with explicit ownership and verified names. Preserve the Rune attribution and repository notice when adapting policy.
* crates/emaki-gpui/src/kit/rich_editor/font_rules.rs, design-docs/specs/design-gpui-port.md §3.7.2 and impl-plans/completed/gpui-port-13-rich-editor-part.md require shaping-only size resolution, per-fragment sizes, tallest run geometry and unchanged persisted values. Plan 07 (gpui-port-07-gpui-text-foundation.md) requires synchronous invalidation on font change and font_key in snapshot identity. Plan 12 leaves those rich rules to 13.
* tests/rich_layout_oracle/check.py extracts the original font_rules and sized_shape helpers and compares layout with measured inputs. It omits the native font cache. Keep that oracle unchanged and add independent native evidence below.

## Decision table

Use typography.family_list_for_slot with the three optional override pointers and parse_font_family_list on the selected bytes. Only the active slot matters. Nil override uses the generic, a present empty override means an empty list. Named uses its own list. System bypasses parsing. Respect parser trimming, matching single/double quotes, commas inside quotes, unmatched quote through end, no escape syntax, dropping empty/control-only tokens and lowercase deduplication. Quoting does not disable aliases.

| Input after parsing, case insensitive | Decision in order |
|---|---|
| system-ui, -apple-system, BlinkMacSystemFont, .AppleSystemUIFont (each separately) | Stop at System even if indexed and even before Menlo |
| sans-serif or ui-sans-serif | Helvetica Neue → Inter → Arial → Segoe UI |
| serif or ui-serif | Georgia → New York → Times New Roman → Palatino |
| monospace, ui-monospace or SF Mono | SF Mono → Menlo → JetBrains Mono → Monaco → Cascadia Mono → Consolas → Courier New |
| SF Pro, SF Pro Text, SF Pro Display, San Francisco | Exact installed spelling first, otherwise stop at System |
| Ordinary name | Exact indexed hit or continue |
| Generic with no listed hit | Continue to next outer token, never use the generic literally |
| Empty, missing singleton or exhausted list | System with empty family |

Generic entries are literal probes, including SF Mono. Never recurse. An earlier installed name wins over a later system alias. Keep a distinct internal Miss. Direct lookup never expands aliases. The old rich_layout/native.odin pick_family tested multiple names at 12 points, skipped system-ui before Menlo and could pass literal monospace or an unknown singleton to CoreText. Remove those behaviors.

Validate the slot tag before calling family_list_for_slot. Its default branch returns absent with .Ok for an unknown tag, which would otherwise silently select System. Map its .Invalid_UTF8 to Invalid_Utf8.

Index names are individual strings, never CSS. Trim Unicode White_Space, ignore blanks and control-only names, retain interior punctuation and spelling. Apply the identical key operation to index, lookup, aliases and native family comparison. Use locale-independent Unicode lowercase per scalar with U+0130 expanded to i plus U+0307 and both Greek sigma forms mapped to σ. This intentionally unifies final sigma for caseless lookup beyond Rust contextual lowercase. Use Odin core Unicode data, no normalization, transliteration or accent stripping. The typography parser keeps its own Rust deduplication. Exercise É/é, İ/i plus dot, Σ/ς, Japanese, composed versus decomposed accents and a quoted comma.

## API, storage and errors

One package emaki:font_catalog. Portable files depend only on base/core and ../typography. Only the Darwin file imports CoreText and CoreFoundation. No Gekko, UI, GPU, AppKit, new library or mutable global. Keep helper declarations private. Test files use #+test and the Darwin guard where needed. Proposed public surface (A denotes runtime.Allocator, t denotes typography, all strings UTF-8).

| Operation | Result and lifetime |
|---|---|
| replace(c: ^Catalog, names: []string, a: A) | Error. Accept a zero owner or replace a live one |
| refresh(c: ^Catalog, a: A) on Darwin | Error. Same transaction from installed names |
| destroy(c: ^Catalog) | Idempotent even for nil. Free current publication, preserve generation counter |
| snapshot(c: ^Catalog) | Value with ready, generation u64 and unique count, zero for nil |
| lookup(c: ^Catalog, name: string) | Selection, found bool, Error. Miss is false with zero selection and None |
| resolve(c: ^Catalog, spec: t.Text_Style_Spec, overrides: Overrides, scratch: A) | Selection, Error. Overrides has sans, serif and mono nullable ^string fields |
| read(c: ^Catalog, s: Selection) | Canonical borrowed string, Error. Empty on successful System |

Catalog is move-forbidden at a stable address from first use, single-threaded and non-reentrant. Keep the owner object alive through ticket checks, never zero/recycle its address with outstanding tickets. Selection is a copyable value with owner identity, generation, one-based entry index (zero System), kind System/Installed, size, weight, italic, tracking and line_height by value. Lookup may leave style zero. Never retain spec.family, overrides, parser storage or entry pointers. Check live owner, identity, generation, kind and index before dereference, including System. A zero, foreign or expired ticket yields Stale. A successful read expires on next successful replacement or destroy. Copy before retaining longer. No ticket cleanup. Never use old borrowed strings to test staleness.

Require readable inputs and live freeing allocators through last use. Borrow input only during the call. Build privately using checked allocations, e.g. contiguous entries and a power-of-two open-addressed table at most half full, full key equality on collisions, bounded probes and explicit wrapping only for the hash. Own spelling and key bytes from a, retain a with the publication. Free temporary buffers and every partial allocation on failure. Defer typography.destroy_family_list after successful parse. Swap only after complete construction, increment generation once even for identical or empty input and release old storage with its original allocator. Destroy marks dead without resetting generation. Reject generation wrap before work. No in-place mutation of a live table. Permit inputs borrowed from the old publication until commit.

* At most 65,536 supplied entries, 16 MiB total raw names, 1,024 bytes per trimmed catalog name (Gekko MAX_FAMILY_BYTES), 64 KiB per active CSS list or direct query. Bound before allocation, including CF conversion. A valid query token longer than 1,024 trimmed bytes cannot match. Use at most four times input bytes for lowercase scratch, checked i64/int sums, products, capacity rounding and conversions. Reject excess with Overflow, never truncate. Parser work is bounded by the list limit, including its duplicate scan.
* Error.None means success. Invalid_Data covers nil destination, dead lookup/resolve, invalid slot tag, unusable allocator and invalid numeric input. Invalid_Utf8 covers malformed consumed bytes. Ignore inactive strings. Reject embedded NUL in consumed input as Invalid_Data. Preserve typography Overflow and map Allocation_Failed to Out_Of_Memory. Native covers failed or inconsistent platform calls and substitutions. Failed value calls return zero outputs. Propagate like-named rich_layout errors, mapping internal Stale to Invalid_Data. No error turns into a miss. Empty supplied catalog is live. Nil or empty native enumeration is Native.
* Require finite f32 size in (0,4096] per Gekko MAX_FONT_SIZE, finite tracking including negatives, finite weight and finite line_height. Preserve size, tracking, italic and raw line_height. Require positive finite resolved height (nonpositive uses typography's 1.35 × size). Clamp finite CSS weight continuously to [100,900], including fractions. Reject NaN and both infinities before clamp or native calls. Keep f32 values through resolution and widen exactly to CG.Float/f64. Preserve existing geometry overflow checks. Explicit finite span sizes alone clamp to [1,400] at shaping, including 0→1, 800→400 and 14.5 unchanged. Absent uses base, even above 400. Reject nonfinite explicit sizes. Never mutate input or saved content.

## Darwin and rich layout

Use CTFontManagerCopyAvailableFontFamilyNames once per refresh. Check signed CF.Index counts, types, bounds and complete UTF-16 to UTF-8 conversion (measure then copy, verify both counts). Borrow array elements until array release, copy bytes into owned storage. Release every Create/Copy/retain exactly once on all paths, including temporary strings, descriptors and trait dictionaries. Use existing core declarations where present and matching C ABI for missing symbols, no duplicate incompatible declarations. Count acquisitions and releases in tests.

Workspace owns a typed Catalog separate from build-local Native_Fonts. Lazily refresh once on first list-bearing build, including cached builds, then reuse through workspace_destroy. System can bypass the catalog with identical numeric policy. Pass the owner into native_fonts_init from build_stage. Add workspace_refresh_fonts(w) between builds to stage a fresh native publication and clear both cache tiers via workspace_cache_clear on success only. Guard a ready workspace first. Failure keeps prior catalog, cache and plans. Explicit cache clear alone retains the catalog. Destroy fonts and catalog on workspace teardown. No per-keystroke enumeration. A successful initial publication can survive a later shaping failure. Preserve existing staged Plan swap and cleanup.

Resolve before cache lookup. For layout overrides use the existing Named slot with the chosen list, including empty, or the default slot directly. Clone the selected family into nf.family for its existing destructor. Use empty only for System via CT.FontCreateUIFontForLanguage. For Installed create a family descriptor at spec.size and check CT.FontCopyFamilyName against the canonical key. Reject mismatch as Native before caching. Check sized and trait variants too. Pass that same family and size to gt.line_init, check line.family for installed matches and keep the legal lattice unchanged. Do not reject legitimate CTRun glyph fallback. Extract actual PostScript face and size as today.

Carry clamped base weight into build_stage's base_style and shape identity. Preserve runs.odin precedence for line, token and rich overrides including explicit false (400/upright) and true (700/italic as appropriate). Keep numeric weight in styles and keys. Native realization retains the existing symbolic bold threshold >=600 and italic mask, with current same-family sized fallback for unavailable traits. This is a discrete native approximation, not a promise of a distinct face for every CSS number. Keep tracking as kCTKernAttributeName and use fragment size in font_for. Avoid changing unrelated geometry or caret code.

cache.odin already keys by slot, nf.family, caller font_key, style and run data. Preserve these and use effective values consistently. Never key by ticket address. Clear even on same-name successful refresh since faces may change. Host must change Inputs.font_key on environment/override change and invalidate published views synchronously before reuse. Existing plans own their face names and survive workspace refresh as snapshots. Test same-key builds across cache flush separately from is_current with changed live key.

## Executable contract and differential cases

Use the mise.toml tools Lean 4.36.0 and Quint 0.35.0. Run `mise exec -- lean -DwarningAsError=true --run odin/font_catalog/proofs/FontResolution.lean` from the checkout root for the vector oracle. The coordinator audits the same source with Raven and type checks the standalone Quint module. Neither contract requires generated bindings.

proofs/FontResolution.lean uses Lean core only, no Mathlib, external axioms, native decision procedure or linked FFI. lookup returns first matching source position starting at 1. first folds probes by structural recursion on the remaining list and only recurses on none. classify uses lookup and first for each group, resolve uses first again then defaults exhaustion to zero. canonical covers duplicate precedence. ordered removes an arbitrary missed prefix, earliest specializes it to a hit, genericOrder and candidateOrder apply it at both levels. systemStops specializes candidateOrder to an explicit system with arbitrary suffix. exhausted covers all misses. differential reduces the same executable functions by kernel equality. These laws assume parsed tokens, correct key equality, alias classification and group order. They do not establish Odin equivalence, allocations, Unicode conversion, floating arithmetic, native results or lifecycle safety.

Keys 1…7 are Menlo, SF Mono, JetBrains Mono, Monaco, Cascadia Mono, Consolas, Courier New. Keys 8…11 and 12…15 follow the sans and serif rows above. Keys 16, 17 and 99 mean 日本語, SF Pro Text and Missing. Feed the following in order through real replace, resolve with Named and read. Compare exact canonical spelling with source position (zero means System). Also compare the duplicate case's unique count. Never derive the expected spelling by production lookup.

| Supplied names in order | Raw CSS | Position |
|---|---|---:|
| Menlo | system-ui, Menlo | 0 |
| Menlo | "Missing", 'menlo' | 1 |
| Menlo | monospace | 1 |
| Menlo, SF Mono | ui-monospace | 2 |
| Arial, Inter | sans-serif | 2 |
| Times New Roman, Georgia | ui-serif | 2 |
| 日本語 | monospace, '日本語' | 1 |
| Menlo, MENLO | mEnLo | 1 |
| Menlo | SF Pro Text, Menlo | 0 |
| Menlo, SF Pro Text | sf pro text, Menlo | 2 |
| Menlo | Missing | 0 |
| Menlo | Menlo, system-ui | 1 |
| empty catalog | empty string | 0 |
| Menlo | Missing, system-ui, Menlo | 0 |

Make the comparison executable. Have the consumer emit a separate machine-readable vector line of observed positions. In controls.py run lean --run on the audited source under the pinned environment and parse main's printed list, compare all 14 elements to actual consumer output. Keep the kernel-checked constants as independent unit expectations too. Fail on missing, duplicate or malformed output. The audit alone does not perform this differential.

## Replay handoff

resolve.qnt models one stable owner. init is zero/dead with saved and result -1. Decode only op, source and query as inputs, including unused choices. Source 1 supplies Menlo, 2 Georgia, 3 both in that order. Queries 0…3 are respectively “system-ui, Menlo”, “Missing, Menlo”, “monospace, Georgia”, “serif, Menlo”. Use a valid 16 pt 400 Named spec. Choice codes -1, 0, 1, 2 mean no output, System, Menlo, Georgia. They are independent of Lean's position numbering.

* replace calls replace, fail does the same with a forced first allocation failure even when dead. destroy is repeatable. select calls resolve and reads the result on success, saving the actual ticket, query and a scalar choice code only then. read calls read on the retained ticket, initially zero. Keep stale tickets across replacement and destruction. Map None, Out_Of_Memory, Invalid_Data and Stale to ok, oom, invalid and stale. Reject any other outcome.
* replay/ must observe active via live status and exact lookup of both names, epoch via snapshot, drops via actual retiring allocations (track each publication's allocator batch until its last free, excluding scratch and aborted batches). Check no partial leaks. Record before fields from actual previous observations. Compare every field after init and each step including saved state, status, result and pre-state witnesses. Copy any retained trace data. Never drive actual state from expected fields. Clean up at trace end.
* safe checks one live publication at most, balanced retirements, ticket validity, atomic failures, stale denial and decision consistency. Bounded exploration does not prove storage safety. Add deterministic select → failed replace → read → identical replacement → stale read → destroy twice → rebuild → stale read, foreign ticket and generation exhaustion tests. Retain seed and failing ITF under .raven, shrink and check in a minimized regression under tests when applicable.

## Evidence and public consumer

The coordinator owns commands, logs and commits. The design gate in .riela/workflows/font-resolution/verify.py runs .raven/raven lean prove on this file's sibling proofs/FontResolution.lean with nonzero audited theorem count and .raven/raven quint check on resolve.qnt, then stamps all three files. Read .raven/font-resolution-prove.log on retry. No verification result is asserted here.

1. Unit tests cover every alias and each generic rank with earlier entries removed, missing generic continuation, slot defaults and active/inactive overrides, quotes, malformed bytes, limits ±1, empty input, Unicode and duplicate ownership after overwriting caller buffers. Check exact f32 clamp boundaries and adjacent values, tiny positive sizes, 4096, signed zero, fractions, nonfinite cases and explicit span overrides. Sweep allocation failures through index, parser, native conversion, refresh and layout with distinct old/new allocators. Assert unchanged prior reads and plan, balanced CF and allocation counts, and recovery.
2. Replace the regression_native_test private pick_family assertions with live checks of missing→Menlo, Menlo before Helvetica, two missing and missing singleton→System. Add the two reported counterexamples, mixed sizes, italic, tracking, weights either side of 600, overrides, Japanese fallback, warm hits and cold refresh. Inspect actual base family and sized fonts in package tests. Prove no repeated enumeration with a test counter. Compare cached, uncached and refreshed glyphs. Keep all unrelated tests and fixtures.
3. consumer/ imports emaki:font_catalog and emaki:rich_layout via -collection:emaki=odin. Exercise supplied and Darwin catalogs, ownership, failure and refresh externally in both -o:none and -o:speed. Require real Menlo and discover the first available mono candidate independently in historical order (SF Mono can precede Menlo). Verify system-ui before Menlo against an independent system reference, missing before Menlo against explicit Menlo, and monospace against that first available reference. Use actual CoreText family and PostScript names at configured sizes such as 13 and 23.5, with Latin glyphs that distinguish system and mono. Inspect view.rows → pieces → glyphs → view.faces by glyph.face, assert nonempty coverage, IDs, actual sizes, advances and row geometry against explicit reference builds. Require distinguishable controls. Check mixed Japanese glyphs separately without requiring all glyphs to share the base family. Exercise build_commands cache and workspace refresh, plus a failed refresh. Use always-active checks with labeled errors and nonzero exit. Print FONT_RESOLUTION_CONSUMER_OK exactly once after all assertions.
4. controls.py receives one fresh directory. Use isolated copies preserving relative imports and symlinks without writing through links to original sources. Run passing baseline, three independent single-site source mutations and restored passing runs. Make explicit system continue, ordinary miss terminate, and bypass the selected native family in favor of system for a named match. Require respectively the precise alias, missing fallback and shaped Menlo failure labels. Check exactly one source replacement, real diffs, successful compilation separately, normal predicted assertion exit and no success marker on each negative. Reject crashes, timeouts, skips, missing fonts or unrelated failures. Log commands, paths and full outputs. Print FONT_RESOLUTION_CONTROLS_OK once only after restoration and differential checks.
5. Full gate repeats proofs, checks dependency closure and test exclusion, runs seeded bad-memory unit tests and both consumer modes with Metal diagnostics, then Raven Quint safe 100 traces × 60 steps seed 12345 with RAVEN_RUNNER=odin/font_catalog/replay, mise run test:rich-layout and controls. Preserve the repository mise run test requirement for delivery. Record actual exit statuses and complete log paths from the coordinator, including .raven/font-resolution-verify.log, in verification evidence. Inspect prior review and log on retries. Missing or incomplete evidence is pending. Keep implementation.md, tests.md and review records separate from this contract.
