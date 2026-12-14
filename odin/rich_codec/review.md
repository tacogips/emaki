# Review: `odin/rich_codec` (`emaki-doc-v1` Persistence Codec)

- **Baseline:** `6937479572a8e8fa83aecd514469fa73a44d409d` (`.raven/emaki-baseline/crates/emaki-core/src/rich/{persist,json,persist_canvas}.rs`, cross-checked against `.raven/emaki-baseline/crates/emaki-core/src/{canvas,rich}.rs`)
- **Targets reviewed:** `odin/rich_codec/{design.md,implementation.md,tests.md,codec.odin,scan.odin,number.odin,decode.odin,encode.odin,codec_test.odin,independent_test.odin,proofs/Codec.lean,codec.qnt,replay/main.odin}`; cross-checked against `odin/rich/rich.odin`, `odin/drawing/drawing.odin`, `mise.toml`, and `tests/codec_oracle/{check.py,reference.py,reference.rs,main.odin}`
- **Toolchain:** `odin version dev-2026-12-nightly:709b1cf`, `Lean 4.36.0`, `quint 0.35.0` (macOS 64-bit)
- **Verdict:** **APPROVE** — No High or Medium blocking defects were found. Every automated verification gate was executed independently in the foreground from the repository root and passed cleanly: `odin check -no-entry-point -vet`, **59/59** Odin tests across `-debug -vet`, `-o:speed -vet`, `-disable-assert`, and `-o:speed -vet -disable-assert` (`ODIN_TEST_FAIL_ON_BAD_MEMORY=true`, zero leaks/bad frees), compiled-Rust differential parity (`1,054` accepted + `125` rejected envelopes, live text/canvas edit + undo/redo + save/reopen, and `4` explicit budget rejections in both `-o:none` and `-o:speed`), independent compiled-Rust binary32 sweeps (`10,000` finite binary32 values across all 255 exponents plus `1,580` true Dragon4 shortest-digit exact midpoint ties, `0` differences), Raven Lean proof & axiom audit (`62` declarations, `41` theorems, standard axioms only), Quint typecheck, `500x60` `safe` invariant simulation (`30,500` states), `16/16` directed `*_run` witnesses + `2/2` `*_refusal` witnesses, real Odin replay of all `16` directed traces in both debug and speed (`leaks=0 bad_frees=0`), and `100x60` random replay (`6,100` states, `leaks=0 bad_frees=0`). Five non-blocking Low follow-up items are recorded below for optional cleanup.

---

## Independent verification results

Although `implementation.md` and `tests.md` recorded the package as uncompiled/unrun because earlier turns' shells refused tool invocations, every gate was executed directly in the foreground during this review from the repository root with complete logs retained under `.raven/rich-codec-review/`. No source files, `mise.toml`, or files outside `odin/rich_codec/review.md` were edited.

| Check | Command | Exit | Result & Log |
| --- | --- | --- | --- |
| Odin check (`rich_codec`, `-vet`) | `mise exec -- odin check odin/rich_codec -no-entry-point -vet` | `0` | Clean, 0 warnings/errors (`.raven/rich-codec-review/odin-check-vet.log`) |
| Odin tests (`-debug -vet`, strict mem) | `mise exec -- odin test odin/rich_codec -debug -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/rich-codec-review/rich-codec-debug` | `0` | **59/59 passed** in 9.666s, 0 leaks, 0 bad frees (`.raven/rich-codec-review/odin-test-debug.log`) |
| Odin tests (`-o:speed -vet`, strict mem) | `mise exec -- odin test odin/rich_codec -o:speed -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/rich-codec-review/rich-codec-speed` | `0` | **59/59 passed** in 872ms, 0 leaks, 0 bad frees (`.raven/rich-codec-review/odin-test-speed.log`) |
| Odin tests (`-disable-assert`, strict mem) | `mise exec -- odin test odin/rich_codec -disable-assert -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/rich-codec-review/rich-codec-noassert` | `0` | **59/59 passed** in 12.602s, 0 leaks, 0 bad frees (`.raven/rich-codec-review/odin-test-noassert.log`) |
| Odin tests (`-o:speed -vet -disable-assert`) | `mise exec -- odin test odin/rich_codec -o:speed -vet -disable-assert -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/rich-codec-review/rich-codec-speed-noassert` | `0` | **59/59 passed** in 619ms, 0 leaks, 0 bad frees (`.raven/rich-codec-review/odin-test-speed-noassert.log`) |
| Rust differential codec parity | `mise exec -- python -B tests/codec_oracle/check.py` | `0` | Matched `1,054` accepted + `125` rejected cases, live edit/arrow/undo/redo/save/reopen, Rust reopen, and `4` explicit number-budget rejections in both `-o:none` and `-o:speed` (`.raven/rich-codec-review/parity-rich-codec.log`) |
| Rust binary32 10k differential | Compiled Rust `.raven/codec-oracle/reference` vs `.raven/codec-oracle/odin-codec-speed` on `10,000` finite f32 values (all 255 exponents × 13 edge mantissas × both signs + seed `202612` random) | `0` | `0` differences across `10,000` binary32 values (`.raven/rich-codec-review/f32-diff.log`) |
| Rust binary32 exact-tie differential | Compiled Rust vs Odin on `1,580` true Dragon4 shortest-digit midpoint ties (both signs, even & odd trailing digits) | `0` | `0` differences across `1,580` exact ties (confirms ties-away-from-zero matches Rust `f32::Display`) |
| Lean proofs & axiom audit | `mise exec -- .raven/raven lean prove odin/rich_codec/proofs/Codec.lean` | `0` | `axiom audit ok: odin/rich_codec/proofs/Codec.lean (62 declarations, 41 theorems, only propext/Classical.choice/Quot.sound)` (`.raven/rich-codec-review/lean.log`) |
| Quint typecheck | `mise exec -- .raven/raven quint check odin/rich_codec/codec.qnt` | `0` | Clean (`.raven/rich-codec-review/quint-check.log`) |
| Quint invariant simulation | `mise exec -- quint run odin/rich_codec/codec.qnt --invariant=safe --max-samples=500 --max-steps=60 --seed=12345` | `0` | `[ok] No violation found` across `500x60` traces (`max=61, min=61, average=61.00`) (`.raven/rich-codec-review/quint-run-500.log`) |
| Quint directed `_run` witnesses | `mise exec -- quint test odin/rich_codec/codec.qnt --match '_run$' --backend typescript --seed=12345 --out-itf '.raven/rich-codec-review/traces/{test}.itf.json'` | `0` | **16/16 passing** in 33ms (`.raven/rich-codec-review/quint-test-runs.log`) |
| Quint `_refusal` witnesses | `mise exec -- quint test odin/rich_codec/codec.qnt --match '_refusal$' --backend typescript --seed=12345` | `0` | **2/2 passing** (`restore_without_document_refusal`, `encode_without_document_refusal`) in 4ms (`.raven/rich-codec-review/quint-refusal.log`) |
| Replay build (debug & speed, `-vet-packages:main`) | `odin build odin/rich_codec/replay {-debug,-o:speed} -vet -vet-packages:main -out:.raven/rich-codec-review/rich-codec-replay-{debug,speed}` | `0` | Clean builds (`.raven/rich-codec-review/replay-build-{debug,speed}.log`) |
| Replay build (scoped `-vet-packages:main,rich_codec`) | `mise exec -- odin build odin/rich_codec/replay -debug -vet -vet-packages:main,rich_codec -out:.raven/rich-codec-review/rich-codec-replay-vet-both` | `0` | Clean across both `main` and `rich_codec` (`.raven/rich-codec-review/replay-build-vet-both.log`) |
| Replay build (unscoped `-vet`, diagnostic) | `mise exec -- odin build odin/rich_codec/replay -debug -vet -out:.raven/rich-codec-review/rich-codec-replay-allvet` | `1` | `0` diagnostics in `odin/rich_codec` or `replay`; fails only on 4 pre-existing `-vet` diagnostics in `vendor/raven/quint-odin/{replay,contract,itf}.odin` (`.raven/rich-codec-review/replay-build-allvet.log`) |
| Directed witness ITF replay (debug & speed) | `.raven/rich-codec-review/rich-codec-replay-{debug,speed} .raven/rich-codec-review/traces/*_run.itf.json` | `0` | `Replayed 16 traces (emaki_rich_codec) leaks=0 bad_frees=0` in both modes (`.raven/rich-codec-review/replay-runs-{debug,speed}.log`) |
| Quint random replay (`safe`) | `RAVEN_RUNNER=odin/rich_codec/replay mise exec -- .raven/raven quint test odin/rich_codec/codec.qnt safe 100 60 12345` | `0` | `Replayed 100 traces (emaki_rich_codec) leaks=0 bad_frees=0` across `6,100` states (`.raven/traces.6684906507`, `.raven/rich-codec-review/raven-quint-test.log`, `.raven/rich-codec-review/trace-stats.log`) |

---

## Independent audit summary

### 1. Frozen public API, imports & functional parity (`codec.odin`, `scan.odin`, `number.odin`, `decode.odin`, `encode.odin`)
- **Public surface & dependencies:** All 5 frozen public types (`Error`, `Persist_Error`, `Doc_View`, `Doc_Envelope`, `Encoded`) and all 8 frozen public procedures (`decode`, `view`, `restore_store`, `destroy`, `encode`, `json`, `encoded_destroy`, `error_message`) match `design.md:32-69` verbatim. Production imports only `base:runtime`, `core:slice`, `core:unicode/utf8`, `../rich`, and `../drawing` with zero duplicated sibling types and zero external dependencies. (Non-frozen internal/limit constants exported in `codec.odin` are noted in **Low #1**.)
- **Scanner & UTF-8 (`scan.odin`, `codec.odin:285-299`):**
  - `decode` enforces `MAX_INPUT` (`64 MiB`) first, then locates the first invalid UTF-8 sequence via `first_invalid_utf8` (valid `U+FFFD` has width 3 and is accepted; overlongs, raw UTF-8 surrogates, `> U+10FFFF`, and truncated sequences return `w <= 1` and report their exact starting byte).
  - `parse_document` uses an iterative `[MAX_DEPTH]Frame` stack (`128` inclusive open containers, rejected before push) and flat `Token` array (`MAX_VALUES = 1_000_000` counting values + object keys, `MAX_NUMBER = 1024` bytes per number lexeme including ignored values).
  - Whitespace (`' '`, `'\t'`, `'\r'`, `'\n'`), lowercase literals, strict RFC 8259 numbers, escape sequences, surrogate pair validation (`0xD800..=0xDBFF` followed by `\u` + `0xDC00..=0xDFFF`, advancing over `\` before checking `u` on `expected low surrogate`, advancing over one bad escape byte before `invalid escape`), and first-failure syntax messages/byte offsets match `rich/json.rs` identically.
- **Exact numeric algorithms (`number.odin`):**
  - `parse_u64`/`parse_i64` use checked decimal accumulation (`v > (limit - d) / 10`), reject `-0`/fractions/exponents for unsigned, handle `min(i64)` (`-2^63`) directly without UB, and format via unsigned div/mod 10 with separate sign.
  - `parse_f32_bits` converts arbitrary in-budget (`<= 1024`-byte) decimal lexemes directly to nearest binary32 (ties to even) using 128-limb (`4,096`-bit) exact bignum comparisons without any `f64` intermediate. Worst-case admitted lexeme (e.g. `1017`-digit mantissa at `adj = -46`, `b = 10^1062` ~ `3,528` bits + `150`-bit shift or `25`-bit multiplier = `<= 3,553` bits = `112` limbs) stays well within `128` limbs; `EXP_SATURATE = 1_000_000_000 >> MAX_NUMBER = 1024` cannot cancel with digit length; underflow preserves `-0` and rounding to `>= 2^128` returns `.Overflow`.
  - `format_f32_bits` implements Burger-Dybvig/Dragon4 shortest fixed-decimal formatting with asymmetric power-of-two lower boundary (`m == 2^23 && expf > 1`), exact Loop A/B scale adjustment, `-0` preservation, and ties away from zero (`2*r >= s -> d + 1`). Confirmed byte-identical to Rust `f32::Display` across `10,000` finite binary32 values (every exponent `0..254`) and `1,580` exact midpoint ties (`0` differences). Output buffer `[64]u8` safely bounds max possible length (~`53` bytes for subnormals, `40` bytes for `-F32_MAX`).
- **Schema read order, records & canonical encoding (`decode.odin`, `encode.odin`):**
  - `find_fields` scans objects in document order using allocation-free `string_equals` (handling escaped key spellings via `unescape` into a `[32]u8` stack buffer with length guard `len(raw) <= 6 * len(name)`), keeping the last occurrence per key and ignoring unknown keys while every token in the document is syntax-checked first.
  - Read order and exact error messages match `persist.rs` and `persist_canvas.rs` for root (`format`, `spans`, `blocks`, `elements`, `docFormat`, `language`, `text`, `canvases`), spans, blocks (all rows validated before sort-based last-row-per-line ascending collapse), elements (media -> display -> metrics presence -> id -> anchor -> metrics object/fields; earliest duplicate vs `u64::MAX` exhaustion precedence over completed prefix preserved via `identity_error`), and canvases (camera -> shapes -> id -> title -> `drawing.canvas_restore`, with `.Canvas` numeric flavors `expected unsigned integer` / `expected number` / `number out of range` and `error_message` rendering `invalid canvas: DuplicateId(N)`).
  - Wire-only rich anomalies (reversed/out-of-bounds spans, missing/shared `U+FFFC` anchors) decode and re-encode losslessly; `restore_store` delegates to `rich.store_restore` as a separate transaction.
  - `encode` validates UTF-8, enum tags, nil variants, strictly ascending block lines, unique element IDs `< max(u64)`, and initialized canvases (`drawing.next_shape_id(c) != 0`), maps non-finite `f32` lanes to `0` while keeping `-0`, counts exact bytes and JSON values+keys (`MAX_OUTPUT`, `MAX_VALUES`) in pass 1, and writes root fixed order + nested `BTreeMap` lexical order into an exact allocation in pass 2.

### 2. Ownership, transactional safety & allocator isolation
- `decode` and `encode` stage all allocations privately (`p.tokens` freed on exit, `tmp: Doc_Store` cleaned up via `free_store` on any failure, scratch canvas `items` and `title` freed via `defer` after `drawing.canvas_restore` deep-copies them) and swap into `dst` only after the last fallible step and input read, destroying the prior owner with its own stored `allocator`.
- Self-borrowed inputs (e.g., decoding `view(&doc).text` into `&doc`), aliasing/poisoning of source buffers, independent destruction order of `Doc_Envelope`, `Encoded`, and restored `rich.Rich_Store`, and cross-allocator replacement all behave cleanly.
- Verified with `ODIN_TEST_FAIL_ON_BAD_MEMORY=true`, tracking-allocator OOM sweeps across every allocation ordinal of `decode` and `encode`, and `116` Quint replay traces (`0` leaks, `0` bad frees).

### 3. Lean proof correspondence (`proofs/Codec.lean`)
- Pure core Lean (`62` declarations, `41` theorems, `0` `sorry`/`admit`, standard axioms only; audited via `.raven/raven lean prove`).
- All proved definitions align directly with the Odin code: `parseStep`/`parseDigits_sound` (`number.odin:180-203`), `i64MagnitudeOk`/`i64_range` (`number.odin:207-223`), `roundQ` nearest-even (`number.odin:454-460`), `lookup` last-key-wins (`decode.odin:235-249`), and inclusive budget constants (`codec.odin:33-37`).
- Unproved portions of `design.md:302-317` are candidly disclosed in `Codec.lean:25-30` and `implementation.md:77-82` and covered by native + compiled-Rust differential tests (see **Low #3**).

### 4. Quint model & replay (`codec.qnt`, `replay/main.odin`)
- `codec.qnt` defines `init`, `step`, `safe` (checking bounds, OOM-iff-injected, valid source names, and per-op transactional preservation via `pdoc`/`penc`), `16` `_run` witnesses, and `2` `_refusal` witnesses.
- `replay/main.odin` strictly decodes exact fields, dispatches only production `rich_codec` + `rich.store_init/destroy` calls with a real `Fail_State` allocator, observes live envelopes independently by re-encoding `view(&s.doc)` and matching canonical bytes, and asserts `same_image` byte equality of the destination header on every failed `decode`/`encode`.
- Across `100x60` random replay (`6,100` states, `.raven/rich-codec-review/trace-stats.log`), all actions and all 8 sources are thoroughly exercised (`decode`: 1,300 across all 11 `(src, inj)` pairs, `encode`: 264, `restore`: 271, `destroy_doc`: 2,106, `destroy_enc`: 2,059; `errs`: `None` 5,036, `Out_Of_Memory` 467, `Schema` 238, `Syntax` 142, `Limit_Exceeded` 114, `Invalid_Utf8` 103) with `leaks=0 bad_frees=0`. (Model narrowness vs `design.md` wishlist is noted in **Low #4**.)

### 5. Native tests (`codec_test.odin`, `independent_test.odin`)
- `41` core tests (`codec_test.odin`) + `18` independent tests (`independent_test.odin`) = `59` tests, all passing cleanly across debug, speed, and `-disable-assert` builds with strict memory tracking.
- Covers all Rust baseline tests (`persist_round_trip_rich_and_canvas`, `json_surrogate_and_escaped_strings`, `json_rejects_invalid_syntax_with_offsets`), all 4 media and 6 shape variants, all 32 C0 controls, escaped keys/tags, surrogate pairs, every syntax/schema/identity diagnostic and precedence case, 20,000-case `core:strconv` differential parse/print checks + shortest-digit check, 150 generated bit-exact round trips, all truncated prefixes and 9-byte hostile mutations of `CANON` and `ALL_DOC`, live `rich` store export/restore, all 5 resource budgets, and tracking-allocator OOM sweeps + cross-allocator replacement. Minor polish items are noted in **Low #5**.

---

## Actionable findings

### High (blocking)

None.

### Medium (blocking)

None.

### Low (non-blocking)

1. **Non-frozen constants exported in public package namespace (`odin/rich_codec/codec.odin:33-39, 62-69`)**
   - **Detail:** `MAX_INPUT`, `MAX_OUTPUT`, `MAX_DEPTH`, `MAX_VALUES`, `MAX_NUMBER`, `FORMAT_TAG`, `DUPLICATE_PREFIX`, `EXHAUSTED_MESSAGE`, and `MSG_{INVALID_UTF8,LIMIT,OVERFLOW,INVALID_DATA,OOM}` are declared without `@(private)`, so they leak outside the frozen API in `design.md:32-69` (neither `replay/main.odin` nor `tests/codec_oracle/main.odin` imports them; only same-package tests reference them).
   - **Action:** Mark `FORMAT_TAG`, `DUPLICATE_PREFIX`, `EXHAUSTED_MESSAGE`, and `MSG_*` as `@(private)` in `odin/rich_codec/codec.odin`, and either mark `MAX_*` as `@(private)` or add them to the frozen API block in `design.md` if external callers are intended to rely on them.

2. **Stale "not run" status, misnamed refusal runs, and unscoped `-vet` replay command in docs (`odin/rich_codec/{design.md,implementation.md,tests.md}`)**
   - **Detail:**
     - `implementation.md:8-16` and `tests.md:6-15` still state that no compile, test, proof, or replay has been executed.
     - `implementation.md:97-98` lists `restore_without_document_run` and `encode_without_document_run`, whereas `codec.qnt:208-209` names them `restore_without_document_refusal` and `encode_without_document_refusal` (which `mise.toml:534` runs via `--match '_refusal$'`).
     - `design.md:374,376`, `implementation.md:121,123`, and `tests.md:128` show `odin build odin/rich_codec/replay ... -vet` without `-vet-packages:main,rich_codec`, which fails on 4 pre-existing `-vet` diagnostics in `vendor/raven/quint-odin` (`-vet -vet-packages:main,rich_codec` builds cleanly).
   - **Action:** Update verification status in `implementation.md` and `tests.md`, fix the two `_refusal` names in `implementation.md:97-98`, and use `-vet -vet-packages:main,rich_codec` in the documented replay build commands.

3. **Lean proof scope & signed-`int` bound precision (`odin/rich_codec/proofs/Codec.lean:38-102, 201-208`)**
   - **Detail:** As transparently noted in `Codec.lean:25-30` and `implementation.md:77-82`, several algorithms listed in `design.md:302-317` are tested rather than proved in Lean (`parseDigits` completeness / integer print-parse inverse, binary32 scaled comparison / limb bounds / shortest-candidate minimality / round-trip, surrogate split/join and `unescape(escape(s)) = s`, scanner progress, last-line normalization idempotence, sort-based duplicate selection). Additionally, `parseStep`/`parseDigits` hardcode `max(u64)` rather than parameterizing over `limit`, and `escape_no_overflow`/`output_guard` prove `< 2^64` (`u64`) rather than `< 2^63` (Odin signed `int`, which still holds trivially since `6 * 67_108_864 + 2 = 402_653_186 << 2^63`).
   - **Action:** Optionally tighten `escape_no_overflow`/`output_guard` to `< 9223372036854775808`, parameterize `parseStep`/`parseDigits` over `limit` with completeness, and add core Lean lemmas for surrogate split/join and last-line normalization idempotence.

4. **Narrow Quint model fixtures & omitted `decode_saved` / rich-restore observations (`odin/rich_codec/codec.qnt`, `odin/rich_codec/replay/main.odin`)**
   - **Detail:** As noted in `implementation.md:103-107`, `codec.qnt` exercises two empty-collection documents (`min` and `one`), omits a "decode saved output" step, and `replay/main.odin`'s `restore` action does not observe non-empty `rich.next_id`, `Unloaded` video playback, empty canvas history, or rejected wire-only restore preserving a prior store (all covered in `codec_test.odin:833-873` and `independent_test.odin:915-961`).
   - **Action:** Optionally add a richer fixture (with a video element, sparse canvas shapes, and a wire-only bad-anchor variant) plus a `decode_saved` transition to `codec.qnt` and `replay/main.odin`.

5. **Minor native test polish (`odin/rich_codec/codec_test.odin:929,939, 1030-1055, 1205-1229`)**
   - **Detail:**
     - `failed_decode_preserves_the_live_document` (`codec_test.odin:929,939`) captures `bytes_before := raw_data(json(&enc))`, re-encodes into `&enc` inside the loop, and discards `bytes_before` (`_ = bytes_before`) instead of asserting a preserved `Encoded` stays byte-and-pointer identical across failed `decode`.
     - `encode_maps_non_finite_lanes_to_zero_and_keeps_signed_zero` (`codec_test.odin:1030-1055`) exercises NaN/±Inf on `Rich_Element.metrics` and `Rich_Span.{font_size,color}`, but not on `Block_Layout` or `Canvas_Doc.camera` lanes (all share `w_f32`).
     - `export_budgets` (`codec_test.odin:1205-1229`) tests 60 MiB pass vs 240 MiB fail rather than the exact inclusive `MAX_OUTPUT` (`67,108,864`) vs `MAX_OUTPUT + 1` (`67,108,865`) byte boundary.
   - **Action:** Optionally assert `bytes_before` on an unmodified `Encoded` in `failed_decode_preserves_the_live_document`, include non-finite `Block_Layout`/`Canvas_Camera` lanes, and test the exact `MAX_OUTPUT` / `MAX_OUTPUT + 1` export boundary.
