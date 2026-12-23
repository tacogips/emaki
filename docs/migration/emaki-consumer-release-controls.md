# Consumer release regression controls

Pending independent Neon design approval. Source edits are deferred to
implementation; this document records the verified defects on the current
integrated candidate, the invariants they must satisfy, the minimal scoped
repairs, and the verification gate owned by the verification step.

## Scope and constraints

Only the following files are in scope for this repair:

- `docs/migration/emaki-consumer-release-controls.md`
- `odin/workspace_host/pane.odin`
- `odin/workspace_host/consumer/lasso_test.odin`
- `odin/workspace_host/consumer/lasso_chrome_test.odin`
- `odin/workspace_host/consumer/reload_test.odin`

Constraints across all repairs:

- Preserve all unrelated production code, package boundaries, pinned submodules,
  vendored sources, task wiring (`mise.toml`), test declarations (all 41 tests
  in `odin/workspace_host/consumer`), fixtures, negative controls, and seeds
  unchanged.
- Never fix a failure by skipping checks, weakening invariants, increasing
  retries, changing seeds, or treating errors as passing.
- Strengthen coverage in place while retaining all 41 existing `@(test)` names
  and assertions.
- Keep clean ownership with zero leaks or invalid frees
  (`ODIN_TEST_FAIL_ON_BAD_MEMORY=true`), offline under `.raven` and private run
  directories per `AGENTS.md`.

## Current candidate inspection and root causes

All three root causes behind the five observed runtime failures (failing
identically in `-o:none` and `-o:speed` runs of `odin/workspace_host/consumer`)
were inspected on the current integrated candidate and confirmed present.

### 1. Genuine production defect: Document pane focus never synced to `doc_host`

- **Observed failures (2 of 5)**:
  - `reload_keeps_selection_and_search_of_surviving_entries`
    (`odin/workspace_host/consumer/reload_test.odin:74`)
  - `reload_refusals_leave_the_pane_and_version_untouched`
    (`odin/workspace_host/consumer/reload_test.odin:147`)
- **Verified current root cause**:
  - `pane_focus` (`odin/workspace_host/pane.odin:386-419`) updates `b.focused`
    and handles `.Diagram`, `.Reader`, `.Catalog`, `.Scans`, `.Code`, and
    `.Rich`, but never dispatches `doc_host.Focus(active)` to `&b.doc_host`
    (embedded via `using shown: ^Doc_Pair` on `Pane_Box`, line 145).
  - `document_host.dispatch` (`odin/document_host/host.odin:920-922`) drops
    `Key_Input` when `!s.focused`, so `reload_select` arrow-key input produces
    no selection.
  - `native_doc.stage_host` (`odin/document_host/native/viewer_refresh.odin:65-67`)
    preserves live `doc_host` focus across `reload_document` replacements, so
    once `pane_focus` synchronizes `doc_host.Focus(active)`, focus survives
    live reloads automatically.
- **Invariant (a)**:
  For every live Document pane, `doc_host.snapshot(&b.doc_host).focused` equals
  `b.focused` across focus gain, `reload_document`, and blur, without extra
  allocations or callbacks.
- **Minimal repair**:
  - In `odin/workspace_host/pane.odin` inside `pane_focus`, dispatch
    `_ = doc_host.dispatch(&b.doc_host, doc_host.Focus(active))` whenever
    `b.kind == .Document && b.doc_ready && b.shown != nil && !b.dead`.
  - In `odin/workspace_host/consumer/reload_test.odin`, strengthen existing
    reload tests in place with regression assertions checking Document focus
    sync on focus gain (`b.focused` and `doc_host.snapshot(&b.doc_host).focused`
    both `true`), preservation across `reload_document`, and clearing on blur
    (focusing another pane sets both `false`).

### 2. Genuine minor layout defect: Chrome `hint_at` collapses when Lasso button clips off-screen

- **Verified current root cause**:
  - `paint_chrome` (`odin/workspace_host/pane.odin:662-666`) computes `hint_at`
    from `lasso_button(b)` only when `!dec.rect_empty(button)`.
  - `lasso_button(b)` (`odin/workspace_host/lasso_control.odin:61-65`) intersects
    `lasso_button_frame(b)` with `b.chrome` and `b.placement.clip`. Once a
    panned pane clips the Lasso button completely off-screen, `button` is empty
    and `paint_chrome` drops the button width from `hint_at`, shifting the
    gesture hint / feedback left instead of preserving the unclipped pane chrome
    layout described at `odin/workspace_host/pane.odin:648-649`.
- **Invariant (b)**:
  Chrome `hint_at` for lasso-offered panes (`lasso_offered(b)`) always clears
  `lasso_button_frame(b)` (`max(hint_at, frame.x + frame.w + CHROME_GAP)`)
  regardless of horizontal clipping, while `paint_lasso_button` still paints
  only the non-empty clipped `lasso_button(b)`.
- **Minimal repair**:
  - In `odin/workspace_host/pane.odin` `paint_chrome`, check `if lasso_offered(b)`
    and advance `hint_at` from `frame := lasso_button_frame(b)` unconditionally;
    then paint the button only when `button := lasso_button(b); !dec.rect_empty(button)`.
  - In `odin/workspace_host/consumer/lasso_chrome_test.odin`
    `lasso_chrome_offers_nothing_when_panned_out`, compare the visible chrome
    pixels against the unclipped `chrome_probe` pixels shifted by
    `int(p.chrome_x - code.chrome.x)` so any horizontal shift of the hint text
    when the button clips out is caught as a pixel regression.

### 3. Fixture and contract errors in consumer lasso tests

- **Observed failures (3 of 5)**:
  - `lasso_button_at_1x` (`odin/workspace_host/consumer/lasso_test.odin:39`)
  - `lasso_button_at_2x` (`odin/workspace_host/consumer/lasso_test.odin:42`)
  - `lasso_chrome_crops_with_a_panned_pane`
    (`odin/workspace_host/consumer/lasso_chrome_test.odin:99`)
- **Independent contract verification**:
  - `lasso.extract` (`odin/lasso/extract.odin:216`) always expands each hit
    block span through `expand_valid` (`odin/lasso/sentence.odin:28-53`),
    widening to whole sentences delimited by `.`, `!`, `?`, `。`, `！`, `？`,
    and `\n`, without trimming whitespace.
  - `lasso_project_rich` (`odin/workspace_host/lasso.odin:326-399`) projects
    `rich_layout` clipped visual runs (`Geom_Run`) via `rl.snapshot_to_targets`
    and `ll.convert`; each logical line is one block and each contiguous shaped
    run is one `lasso.Target`.
  - In `strip_window/routing.odin:105-134`, a primary click on an unfocused
    pane calls `ctl.open_pane(&h.ctl, hit.id)`, advancing the controller epoch
    and starting a pan; subsequent pointer events sent without settling the
    strip frame are dropped as `.Stale`.
- **Verified fixture defects**:
  1. `odin/workspace_host/consumer/lasso_test.odin`:
     - `LASSO_SAMPLE :: "A\U0001F600é かな Z\nsecond row"` (line 27) has no
       sentence terminators on row 0, yet `wants[0]` (line 140) expects
       sub-sentence extraction `[1, 12)` (`"\U0001F600é かな"`). Byte `12` is
       also mid-rune inside `'な'` (`[11, 14)`). The same hardcoded `[1, 12)`
       appears in `lasso_button_keeps_consumer_attachment` (line 340).
     - `wants[1]` (line 141) targets Rich block 2 (`"観察したこと"` from
       `inputs.odin:70`, a single `[0, 18)` `Geom_Run` with no `'。'`) with
       sub-run, sub-sentence span `[0, 6)` (`"観察"`), so `stroke_corners`
       finds no target and `lasso.extract` would expand to the full block.
  2. `odin/workspace_host/consumer/lasso_chrome_test.odin`:
     - `lasso_chrome_crops_with_a_panned_pane` (lines 133-141) sends three
       pointer sequences (`tokens 1, 2, 3`) against unfocused cropped `Code`
       without re-settling `LASSO_DOCUMENT` focus between probes. Probe 1
       triggers `ctl.open_pane` and bumps `c.epoch`, so probes 2 and 3 drop as
       `.Stale`. Probe 2 also never verified `code.lasso.pressed` after `.Down`
       at `inside`.
- **Invariant (c)**:
  Editable lasso preserves verified sentence-expansion and `rich_layout`
  run-target semantics at 1x and 2x without leaking pane-owned results, and
  cropped-button hit-testing exercises real settled `.Down`/`.Up` transitions.
- **Minimal repairs**:
  - In `odin/workspace_host/consumer/lasso_test.odin`:
    - Give `LASSO_SAMPLE` explicit sentence terminators on row 0, e.g.
      `"A.\U0001F600é かな。Z\nsecond row"`, so the UTF-8 sentence
      `"\U0001F600é かな。"` sits strictly between terminator cutoffs (`'.'`
      before `"A."` and `'。'` before `"Z"`, plus `'\n'` before `"second row"`).
    - Derive all `want` byte spans (`from`, `to`) dynamically from the text via
      string lookup (`strings.index` / `len`) with zero hardcoded byte offsets,
      including in `lasso_button_keeps_consumer_attachment`.
    - Stroke an interior span of sentence 2 in `Code` (verifying sentence
      expansion to `"\U0001F600é かな。"` while excluding both neighbouring
      sentences `"A."` and `"Z"` and row 1 `"second row"`), and target the full
      Rich block 2 (`"観察したこと"`, `[0, uint(len("観察したこと")))`) while
      excluding neighbouring Rich blocks (`"Field notes"`, `"Next visit — résumé"`).
    - Retain the previous un-terminated Code sample
      (`"A\U0001F600é かな Z\nsecond row"`) and Rich block (`"観察したこと"`) as
      separate expected-expansion checks in place (verifying via
      `lasso.expand_sentence` that hitting the interior UTF-8 span without
      terminators expands to the full line/block, while the terminated sample
      stops at both sentence-terminator boundaries).
  - In `odin/workspace_host/consumer/lasso_chrome_test.odin`:
    - In `lasso_chrome_crops_with_a_panned_pane`, re-focus `LASSO_DOCUMENT` via
      `stage_focus(t, s, LASSO_DOCUMENT)` between the three cropped-button
      probes so each probe starts from a settled cropped `Code` pane.
    - Assert `code.lasso.pressed` immediately after `.Down` at `inside` on both
      the release-outside probe (token 2) and the arming click probe (token 3),
      and assert `!code.lasso.pressed` after each `.Up`.

## Verification plan (owned by verification step)

After independent Neon design approval and implementation of the four scoped
source files:

1. **Hygiene and scope**:
   - `git diff --check HEAD`
   - Scoped inventory, test-declaration preservation (`>= 41` and all prior
     `@(test)` names retained), `mise.toml` invariance, submodule pin, and
     `scripts/check_odin_parity.py` checks.
2. **Consumer suite in checked and optimized modes**:
   - Run `odin test odin/workspace_host/consumer -thread-count:2 -vet -collection:emaki=odin -define:ODIN_TEST_INLINE=true -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -define:ODIN_TEST_THREADS=1`
     in both `-o:none` and `-o:speed`, writing binaries and logs under a
     private `.raven/combined-consumer.*` directory.
   - Confirm `41/41` tests pass in both modes with zero memory leaks or invalid
     frees.
3. **Independent Neon re-review**:
   - Review the implemented diff against the real release failures, invariants
     (a)-(c), test coverage, absence of hardcoding, and readability.
   - The full `test:workspace-host` gate follows at integration.
