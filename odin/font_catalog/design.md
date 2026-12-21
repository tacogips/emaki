# Font catalog contract for Neon review

Approved by the independent design review. The implementation follows in
`implementation.md`, which records what was written and what was not run.

## Evidence and boundary

At Emaki `6937479572a8e8fa83aecd514469fa73a44d409d`, GPUI
`fonts.rs` snapshots platform names once, resolves lists and constructs a
font. `color.rs` copies four channels into GPUI Rgba and delegates to
`Into<Hsla>`. The conversion body and color tests are absent from that
source. `kit/rich_editor/font_rules.rs` clamps only explicit shaping sizes.
`kit/layout.rs` carries a font key. It supplies no additional lookup rule.

Current Odin already has the following behavior by source inspection.

* Typography owns slots, optional defaults, list parsing and Rust lowercase
  tables. Its style weight stays raw. Expose one checked single-name key
  helper over `trim_ws` and `lower_emit`. Keep the parser and tables there.
* Rich layout's `native_fonts_init` parses the slot. `pick_family` probes
  multiple names with CoreText and equal-fold comparison, then falls back
  to the first token. Empty family selects system UI. This is the approved
  legacy path for `build` and `build_commands`. Preserve both.
* `build_stage` seeds runs from weight, italic and foreground. `runs.odin`
  applies line, mark and span overrides and already owns `effective_font_size`.
  `apply_fonts` requests bold at weight >= 600 and italic independently.
  Unsupported traits can retain the sized face. Rich paint's `plan.odin`
  skips transparent glyphs and passes straight run RGBA to `cache_glyph`.
  Existing integration source checks saved sizes and glyph face sizes.

Add one pure `font_catalog` package importing only Odin base/core and
typography. Keep index internals private. Put Darwin discovery and a
catalog-aware build entry in rich_layout alongside its existing CoreText
owner. No reverse import, second layout engine, paint change or GUI setup.

## First decisive candidate wins

For any prefix of installed names the index contains exactly the first
trimmed spelling of each nonempty lowercase key. Direct `lookup` trims
Unicode White_Space and does nothing syntactic. Never split an installed
name, remove its quotes or discard non-whitespace controls. Lower ASCII
directly and other strings with Rust string lowercase including expansions
and contextual sigma. No normalization, locale rules or case folding.

`resolve_list` consumes typography's ordered tokens. Commas outside quotes
flush. Matching quotes disappear, adjacent fragments join, opposite quotes
and backslashes inside survive. Flush unmatched input at EOF. Trim space,
strip edge quotes, trim again, drop empty and all-control tokens and keep
the first spelling per lowercase key. Apply these rows in order.

| Lowercase candidate | Decision |
| --- | --- |
| system-ui, -apple-system, blinkmacsystemfont, .applesystemuifont | Stop at system even if installed |
| sans-serif, ui-sans-serif | Helvetica Neue → Inter → Arial → Segoe UI |
| serif, ui-serif | Georgia → New York → Times New Roman → Palatino |
| monospace, ui-monospace, sf mono | SF Mono → Menlo → JetBrains Mono → Monaco → Cascadia Mono → Consolas → Courier New |
| Any remaining installed key | Stop at its canonical spelling |
| sf pro, sf pro text, sf pro display, san francisco still unmatched | Stop at system |
| Other miss | Continue |

Each generic row uses the first installed entry in its own order. A miss
continues at the next token, bypassing literal lookup of the generic.
Exhaustion yields system. A later token cannot override a stop.

`resolve_style` uses `family_list_for_slot`. System bypasses parsing.
Sans, Serif and Mono default to sans-serif, serif and monospace respectively.
A present override replaces only its slot, even when empty. Named uses its
own list. With no catalog take the first parsed literal, including aliases.
An empty catalog still executes the table. No tokens means system.
Return a separate system flag, family bytes, f32 weight clamped to [100,900]
without rounding and unchanged italic. Preserve size, tracking and line
height. Pure comparison clamps saturate infinities and preserve NaN.
Validate original nonfinite inputs before native use under existing preflight.

Use straight normalized [4]f32 RGBA. Provide a pure HSLA projection for
the GPUI boundary. For channel max M, min m and d = M − m, L = (M+m)/2.
Gray gives H=S=0. Otherwise S = d/(1−abs(2L−1)) and H is the first
maximal red, green or blue sector ((g−b)/d, 2+(b−r)/d or 4+(r−g)/d)
divided by six and wrapped into [0,1). Use widened intermediates and
preserve alpha exactly. Reject nonfinite or out-of-range input to this
new bridge. Keep original RGBA for paint, including RGB at zero alpha.
These are proposed mathematical fixtures. GPUI bit equivalence is unverified.

## Ownership and actual consumer

* `from_names` builds an immutable move-only snapshot. Use a sorted index
  by key then source ordinal, compact duplicates and binary search. Own
  keys and canonical bytes. Bound storage by input bytes plus entry count.
  Check count products, sums, lowercase expansion and signed CF lengths
  before allocation or narrowing. No truncation or arbitrary family cap.
* Use explicit live freeing allocators. Borrow inputs only during calls.
  Lookup hits borrow the catalog until destruction. List and style results
  own their selected bytes even without a catalog. Free parser and key
  scratch on every exit. Zero-safe destroy clears owners. Invalid consumed
  UTF-8, overflow, allocation and native failure stay distinct from misses.
  Stage replacements, preserve live owners and observers on failure and
  release old storage only after success. Serialize mutation and reads.
* A host-owned Darwin snapshot lazily enumerates CoreText family names
  once per owner, preserving provider order. Copy borrowed array elements
  before releasing the copied array. Failed initialization permits retry.
  Test repeated access without re-enumeration and teardown. This scopes
  Rust's process singleton to an explicit host lifetime. Provider names
  and ordering need not equal GPUI's.
* Add `rich_layout.build_catalog` taking existing plan, workspace, content
  and options plus optional catalog and slot overrides. Resolve once before
  staging. Pass clamped style and validated straight color to the existing
  uncached build path. Thread an optional resolved family through private
  staging to native font initialization. A present empty family requests
  system. Clone a present name directly, including embedded commas, without
  reparsing or probing. Keep the existing path for absent decisions.
  Reuse base creation, run precedence, size fragments, glyph extraction
  and transactional plan swap. Preserve caller font_key and content_key
  responsibilities on font and color changes. No new cache identity.
* Release all temporary decisions and created or retained CF objects on
  success and every failure. Plan owns face names, glyphs and styles.
  Views survive failed builds and expire on successful replacement or
  plan destruction. No catalog, source, workspace or native handle may
  be needed to read a committed plan. No host-wide switch is proposed.

## Acceptance after approval

Check independent literal expected values from an importing package.
Do not derive expectations from production tables, parser or host inventory.

1. Reproduce the pinned catalog with Helvetica Neue, Menlo and Hiragino Sans.
   `"Missing Font", 'hiragino sans', Menlo` selects Hiragino Sans,
   monospace selects Menlo, system-ui before Menlo and NonExistentOnly
   yield system. With Menlo and Georgia, mono 13/600 italic selects Menlo.
   Exercise every alias in mixed case, every preference rank with earlier
   names removed and later names installed in reverse, and every empty
   chain followed by a hit. Install literal generic and system aliases.
   Check direct hits versus list decisions, SF Pro installed and absent,
   SF Mono absent with Menlo present, and literal near misses like system.
2. Check blank names, NBSP, first of Inter and INTER in both orders,
   İ versus i + U+0307, ΟΣ versus ος and οσ, ß versus ss, composed and
   decomposed accents. Check quoted commas, unmatched and mixed quotes,
   literal backslash, controls, duplicate tokens and empty lists. Cross all
   slots with absent, empty and populated overrides and nil versus empty
   catalog. Invalid unused defaults must not affect a valid choice.
3. Check 0, 100, 599.5, 600, 900, 901, infinities and NaN, both italics
   and unchanged style fields. Check explicit 0→1, 800→400, 14.5→14.5,
   endpoints and absent base 16 and 500 unchanged. Exercise real command
   save/load/save for 24, 0 and 800, parse persisted raw values and compare
   live and reloaded shaping. Check black, white, gray, primaries at hues
   0, 1/3, 2/3, tied maxima, magenta wrap, (.75,.25,.5,.375) →
   (11/12,.5,.5,.375), alpha zero and one. Require exact straight channels
   and alpha, HSL absolute error ≤ 1e-6 with circular hue distance.
4. Headless Darwin tests must find two distinct usable installed families.
   Shape a simple supported Latin glyph through the new entry. Independently
   create CoreText references from the expected family and system UI.
   Compare actual indexed face PostScript names, nonzero glyph IDs, sizes
   and positive advances within 1/64 pt on an unwrapped untracked sample.
   Require a changed face on reversed choices and supported bold and italic
   controls. Inspect the same glyph-bearing pieces for numeric weight,
   italic, foreground, translucent span override and transparent color.
   Compare against a changed-color build with identical geometry. Record
   resolved faces and OS. Fail missing controls. This observes shaping and
   run colors, not final pixels or arbitrary numeric native weight axes.
5. Poison or release source buffers, parser scratch, snapshot and workspace
   in legal order. Recheck every still-live result, cached observer and plan
   view. Reacquire expired views. Count allocations, peak bytes and CF
   balances. Fail each allocation ordinal through success, inject discovery
   and font failures, check rollback, retry and repeated destroy. Exercise
   empty, long duplicate-heavy and expansion-heavy inputs, boundary and
   one-past arithmetic with checked helpers and no fabricated slices.

## Independent checks

In `proofs/Verified.lean` define executable selection over lists of miss,
system and installed ordinal outcomes. Prove by induction for every prefix
and suffix that all misses defer to the suffix and a first non-miss after
only misses fixes the result for every suffix, including a system stop.
Prove generic search chooses the least available rank or continues.
Run concrete examples and kernel checks without admits or new axioms.
Compare exhaustive short encoded vectors with public Odin list results
using actual names. This proves abstract selection only. No Lean runtime
dependency, Unicode, floating point, FFI or memory proof is implied.

Quint models absent, empty and ordered snapshots, replace, lookup, resolve,
change slot/defaults/style/color, failed replacement and release/reuse.
Record `op = "init"` then every operation and input in its post-state.
Use a finite independent fixture relation. Observe presence, canonical
bytes, status, system choice, weight, italic and color using exact scaled
values. Replay directed ITF for collisions, alias stops, fallback misses,
rollback and reinitialization plus seeded walks (seeds 17 and 693747,
100 walks each, depth 30). Require nonempty traces and action coverage.
Check model and typed schema drift. A separate Odin driver owns real
catalogs, copies retained ITF bytes and invokes public procedures using
only decoded inputs. Compare all observations initially and after each step.
In isolated copies mutate first-wins, system termination, generic order,
nil handling, clamp and channel order individually. Require each compiled
mutant to fail at its predicted observation, restore byte-identical sources,
rebuild and pass the same traces. Compilation failure cannot kill a mutant.
Keep seed and failing ITF, shrink and replay before and after correction.
Keep only minimized regression inputs under tests.

Add only `verify:font-catalog` to mise after approval, following
`build:port-raven` conventions. Use the pinned tools, resolve the quoted
root with `python3 -B scripts/odin_paths.py` before HOME changes, create
`mktemp -d "$root/run.XXXXXXXX"`, set TMPDIR, TMP and TEMP there and
clean only that run. Keep generated traces, binaries and evidence under
`.raven`. Run foreground checks with complete logs, paths and exit codes.

Run portable Darwin import scans and compiler closure checks before and
after for existing consumers. Require typography under font_catalog,
exclude native, vendor, replay and tests there, require font_catalog under
rich_layout and exclude test files from production. Check linked imports,
external access and expected private-access rejection. Use `#+test` guards.
Execute actual `odin test` in both `-debug` and `-o:speed` with vet and
bad-memory failure enabled for catalog, external fixtures, typography,
rich_layout and rich_layout_integration. Report case and replay counts,
proof scope, mutation results and native evidence separately.

The coordinator owns `git diff --check HEAD` and
`mise run --jobs 1 verify:font-catalog`. Aggregate integration remains
separate. No passing result is claimed here.

## Status

`verify:font-catalog` passed as a focused gate in its separate checkout
(95.08 seconds, including ten rich_layout_integration cases per build mode)
and is now appended once to the `[tasks.test]` depends list. It has not yet
run as part of the integrated full suite; the coordinator's integrated scope
check and compiled checks decide that. Known GPUI limitations and existing
fixture expectations remain open gaps, and no parity is claimed. The parity
matrix is not updated.
