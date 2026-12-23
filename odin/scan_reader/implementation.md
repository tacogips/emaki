# Scans directory reader: implementation record

This records what was written against the approved design. No command has been run by the author of these edits. Every claim below describes code and checks that exist in the tree, not an observed pass. The coordinator owns `git diff --check HEAD` and `mise run --jobs 1 verify:scan-reader`.

## Layout

* `odin/scan_reader/order.odin` holds the pure decisions: `last_dot`, `is_image_name`, `stem_len`, `joined_len`, `sidecar_len`, `admit`, `rank` and `path_less`.
* `odin/scan_reader/native_darwin.odin` holds the private libc bindings and test-only descriptor counters.
* `odin/scan_reader/scan_darwin.odin` holds `open`, `source`, `close`, the warning sink and the bounded sidecar read.
* `odin/scan_reader/proofs/Verified.lean` and `Oracle.lean` hold the proofs and the rows that the Odin tests recompute.
* `odin/scan_reader/scan.qnt` and `replay/main.odin` hold the session model and its typed replay.
* `tests/scan_reader/scan_test.odin` holds the external Odin tests. `tests/scan_reader/check.py` is the gate.
* Workspace wiring: `Kind.Scans`, `Config.scans`, a second `Book` owner, `reading.init_reader`, `decision.page_step` and `decision.can_close_scans`, the `--images DIR` switch in `consumer/options` and `consumer/scans.odin`.
* `verify:scan-reader` is the only task added to `mise.toml`. It is not part of the `test` aggregate.

## Behavior

* `--images DIR` is the only way to request scans. A positional directory is still a Code file path.
* Candidates are regular files directly inside DIR. Symlinks, directories, FIFOs and sockets are skipped without being opened. An entry of unknown kind is checked with `lstat`.
* The final extension must be png, jpg, jpeg or webp with ASCII case folding. A leading dot or a trailing dot never starts an extension.
* Order is raw path bytes. The result is opened once with `page_images.deck_open`, which owns image reads and limits.
* The sidecar is the image path with its last extension replaced by `.ocr.json`. A missing sidecar is silent. Other problems warn once per sidecar path and leave the page without a layer. Parse or attach allocation failure is fatal.
* A failed open prints one of `emaki: no page images found in DIR` or `emaki: cannot open page images: ...` and the consumer exits with status 1 before any window or other source starts. A usage error exits with 2.

## Deviations and decisions

* `step_page` and `can_close_scans` live in `workspace_host/decision` because the host book key path and the replay must call one decision. The Reader uses the same `page_step`, which keeps its previous clamping.
* A bad sidecar that several pages share is skipped for later pages. An attachment refusal is page specific, so later pages with the same stem are still tried, and only the first refusal warns.
* `Config.scans` is separate from `Config.book`. The workspace never owns or reopens it.
* `MAX_PANES` is 8. The existing Reader and Catalog adjacency rules are unchanged.
* The existing parse test that rejected `--images` was changed to cover the new switch. No other existing test was edited.

## Gaps

* Nothing has been compiled or run. Expect compiler, Lean elaboration and Quint typecheck errors on the first run, and fix them from the logs.
* Pointer selection, `Command-C` through an in-memory clipboard and missing-text behavior in the Scans pane are not exercised. The offscreen driver checks keys, page index and displayed color only. OCR text is checked through the page source in the package tests and the replay.
* The combined Scans plus PDF case checks that both readers draw. It does not prove independent selection state.
* Hide, refocus, visibility and busy retirement are checked through the model and the pure close decision, not through a live host with outstanding GPU frames.
* The enumeration failure, the allocation failures and the descriptor counts use injected faults or counters. The native `readdir` failure path has no native evidence.
* A file name with invalid UTF-8 cannot be created on APFS, so invalid UTF-8 is checked in sidecar bytes only. Path limits above Darwin `PATH_MAX` are arithmetic evidence only.
* An image that vanishes between enumeration and read is not tested.
* The workspace Quint model, its replay and `tests/workspace_*.py` were not extended for the eighth pane or the Scans kind. They were not re-run by the author.
* There is no generated adapter, so adapter drift has no check. The replay is hand written and compared field by field.
* The Lean model abstracts `slice.sort_by`. It proves the page-number properties of the order and the image-name rules, and the tests compare the observed sort with them.
