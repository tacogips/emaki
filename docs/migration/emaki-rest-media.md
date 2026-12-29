# Movies play as in Rust

Design of slice `emaki-rest-media`, base `c32585cd`. Rust paths are below `crates/emaki-gpui/src`.

## 1. Gap found in the code

| Behaviour | Rust | Odin now |
| --- | --- | --- |
| Containers | `kit/media/mod.rs`: `ffmpeg` from `PATH`, any file | Only AVFoundation. `workspace_host/video/mount.odin:98` passes no source and `editor_video/bindings.odin:80` then takes `platform.source()`. `document_blocks/blocks.odin:197` does the same. `ffmpeg_source/fallback` has no user outside its tests |
| `--video` | `main.rs`: any path | `consumer/options/options.odin:41` admits only `.mov` and `.mp4` |
| Several movies | `kit/rich_editor/blocks.rs`: one view per element, no bound | `editor_video` decodes two (`bindings.odin:53`), but the mount appends one region, that of `Mount.element` (`mount.odin:293`, `video_pane.odin:75`). A third movie is a dark box without words |
| Example | plays | label with a hint (`examples/rich_editor/tools.odin:22,64`) |
| End, then another file under the same ID | new view | written (`invalidate`, `revoke`, `start`), but no test reads its pixels |

Already present, not built again: end state, restart, seek, pause, failure text, posters (`editor_video/panel_binding_test.odin`, `failure_test.odin`); routing, missing program and limits of the fallback; two players in a document, where a press moves a player to a waiting movie (`document_blocks/players`). The file sheet has no type filter, so it can already choose an MKV.

## 2. What the reader gets

1. MKV, WebM, AVI and the other containers of the `Common` profile play in the workspace Rich pane, with `--video`, in the example and in every document shown through `document_blocks`. AVFoundation is tried first.
2. Without FFmpeg the slot says `Video unavailable: NAME` and `ffmpeg not found: needed for this video` (or `ffprobe`). MOV and MP4 that AVFoundation reads still play.
3. Up to **4** movies in view of one editor show moving pictures together. A further one says `Video: plays when another leaves the view`. A document keeps its bound of 2 and its press rule.
4. A movie whose path cannot be used (relative, playlist) says `Video unavailable: NAME` and `invalid video path`, not an empty box.
5. The example plays movies in its own window.

FFmpeg rules stay those of `odin/ffmpeg_source/design.md` and its README: `ff.find` searches `/opt/homebrew/bin`, `/usr/local/bin`, `/opt/local/bin` once per initialization, and both programs come from one folder. They start by absolute path with fixed arguments and a two-entry environment, no shell, `-protocol_whitelist file`. 10 s for a probe or a read, 2 s to reap, 8 GiB file, 64 MiB frame, child ended above 1 GiB. Four decoding children can therefore reach about 4 GiB; a paused movie has none.

Differences from Rust, on purpose: `PATH` is not searched (a program found there is not trusted); 4 movies instead of no bound (threads, children); a playlist name stays refused (it can name other files).

## 3. Invariants

- **I1** A decoder source outlives every session made from it: the owner of the sessions owns the `Fallback` and destroys it only after `editor_video.close` or `join_all` succeeded.
- **I2** One window command carries one *batch*: at most one region per movie. The batch is appended, retired and polled as a whole. If one receipt in it is unusable, the command is never submitted.
- **I3** Every receipt is reported exactly once and polled until it is terminal, also after close, undo or reload.
- **I4** Playback advances only when no capture and no batch is outstanding, for all movies together. More movies cause no more captures.
- **I5** Documents stay inside their roots. The editor opens the local file its user or document names, as today through AVFoundation.
- **I6** No movie failure ends a window, changes text, selection or history, or stops saving.

I2 keeps `workspace_host/video/decisions`, `mount.qnt` and `Verified.lean` unchanged: their `region` now means the batch, `receipt` means any receipt, `eligible` means all receipts, `Poll.ok` means all polled. No new Lean or Quint file.

## 4. Packages and API

**`ffmpeg_source/fallback`**: `Config.any_local: bool`. With it `folders` must be empty (else `.Invalid`), no roots are made, and `checked_path` returns an owned copy of a path that is absolute, 1 to 4096 bytes, valid UTF-8 and without NUL, else `.Path`. Links are followed, as AVFoundation does now. The rooted mode cannot serve the editor: it refuses every link below `/`, for example `/tmp`. Everything else is unchanged.

**`editor_video/decisions`**: `MAX_RESIDENTS :: 4` replaces each literal 2 in `reconcile.odin` and `selection.odin`; `plan.admit` is filled with -1 in a loop.

**`editor_video`**:
```odin
MAX_MOVIES :: d.MAX_RESIDENTS                                           // residents, keys, selected, requests, elements
visible :: proc(h: ^Host, out: ^[MAX_MOVIES]Binding) -> []Binding       // Live and laid out; borrows out
failure_of :: proc(h: ^Host, id: u64) -> (mp.Error, bool)               // false unless the element failed
```
`draw_video` with no resident draws one of the texts of section 2 through `caption_line`: the path text if the key is unsupported, the waiting text if all slots have a layout, else nothing (a slot is still draining).

**`workspace_host/video`** (`Mount`): owns `movies: fb.Fallback`. `attach` with a zero source runs `fb.init(&m.movies, {any_local = true, mode = .Prefer_Native, allocator = allocator})`; on failure it reports once and uses the platform source. An explicit source is used as given. New file `regions.odin`:
```odin
Area :: struct {id: u64, box: Box}
areas :: proc(m: ^Mount, out: ^[ev.MAX_MOVIES]Area) -> []Area           // movies with a current placement
append_regions :: proc(m: ^Mount, renderer: ^gpu.Renderer, cmd: ^gpu.Command, target: ^gpu.Target,
                       show: []u64, slot: int, incarnation: u64) -> bool // true: abandon the command
```
`append_regions` replaces `append_region`, and `regions: [ev.MAX_MOVIES]Region` with `Region :: struct {handle: ev.Region_Handle, stage: enum u8 {None, Appended, Submitted, Reported}}` replaces `handle`. `Mount.element`, `placement`, `candidate`, `control_slot` and `failed` stay as observation of one movie for drivers and tests.

**`rich_editor`**: new file `window_movies.odin` and a zero-default field `movies: Window_Movies` in `Window_Chrome` (`window_chrome.odin`):
```odin
Window_Movies :: struct { // all procedures or none; main thread; panel not busy
	user:    rawptr,
	gate:    proc(user: rawptr, p: ^Panel, r: ^gm.Renderer, tp: ^gtext.Painter) -> bool, // true: defer the draw
	append:  proc(user: rawptr, r: ^gm.Renderer, cmd: ^gm.Command, target: ^gm.Target) -> bool, // true: abandon
	retired: proc(user: rawptr, submitted, success: bool), // once per draw that was appended
}
```
A chrome window has one frame in flight (`Frames.single`), so a retirement needs no identity.

**`document_blocks`**: `Blocks.movies: fb.Fallback`. A zero `Config.source` with at least one root initializes it with `folders = config.roots`, `mode = .Software`; the existing guard stays in front. Zero source without roots keeps the platform source (nothing can be read). An explicit source is unchanged.

**`consumer/options`**: `movie_path` admits every local name `supported_key` admits, without a suffix rule. The file decides, as in Rust. `movie_readable` still refuses a missing file, a folder, a final link and a remote volume.

Imports added: `workspace_host/video` and `document_blocks` → `ffmpeg_source/fallback`; `examples/rich_editor` → `workspace_host/video`. No cycle: the fallback imports only `media_access`, `media_playback` and its platform.

## 5. Failure and ownership

- `Mount.attach`: fallback, then observer; a failed observer destroys the fallback. `Mount.close`: batch, capture, renderer parts, `ev.close`, then `fb.destroy`. `document_blocks.open` unwinds the fallback on each later error; `.Out_Of_Memory` maps to itself, any other fallback error to the platform source. `close` destroys it after `join_all` and before the roots.
- One movie without a receipt (setup refused) keeps its matte; the others of the batch are shown.
- A discarded command reports `.Discarded` for each region; `Busy` keeps the stage and the next service retries only regions not yet reported.
- Example: `Toolbar.close` runs after the frames drained. It closes the mount first (`close_wait`, 5 s), then tools, blocks, loader. If the mount cannot close, the program prints a message and exits with 1, as `consumer/video.odin` does, because live work borrows the renderer. The window is already closing then, and its README says that closing discards unsaved text.
- A mount that cannot attach in the example leaves the present label, with the hint `Playback could not start`.

## 6. Instructions

1. `ffmpeg_source/fallback/fallback.odin`: add `any_local`; keep the literal lines that `tests/ffmpeg_fallback/check.py` `CONTROLS` replaces. Test `any_local_opens_through_links` and refusals in `fallback_test.odin`. README: a paragraph on when a host may use it.
2. `editor_video/decisions`: constant and loops. Tests: in `reconcile_test.odin` mark slots 2 and 3 `.Draining` where the old case means "full"; add `four_fit_a_fifth_waits`. `selection_test.odin` expects `{2,3,4}` with count 3.
3. `editor_video/bindings.odin`: arrays and `count == MAX_MOVIES`; add `visible` and `failure_of`. `paint.odin`, `failure.odin`: the texts without a resident. Do not change the lines named in `tests/document_blocks/controls.py`.
4. `workspace_host/video/mount.odin`: fallback, and `gate`: `shown` = any `visible` binding, `current` = each of them has a placement. Failed movies are not in `visible`, so they cause no capture. `service` reports `ev.failure_of` through `mp.error_text`: `video: ffmpeg not found: needed for this video`. Copy the text at once; it is static.
5. `regions.odin`: `areas`, `append_regions`, `retire`, `settle`. Order in append: `observe`; step `.Append` with `current = len(areas) > 0`, `clear = len(show) > 0`; encode each shown movie; after the last encode ask `can_submit` for every receipt; one `.Encoded` step. `refuse_receipt` applies to the first receipt. In settle: report each `Appended` region, one `.Retire` step when all are reported; poll each, set a finished one to `None`, one `.Poll` step when all are done with `eligible` = all publishable. `counts.regions` and `counts.published` count single regions.
6. `workspace_host/video_pane.odin` `video_append`: `video_covered` per area, uncovered IDs to `append_regions`. Nothing else in the workspace changes.
7. `options.odin`, `options_test.odin` (`/a.avi`, `a.avi`, `/mov` accepted; `.m3u`, `.m3u8`, scheme, `//host`, NUL still refused), usage text unchanged.
8. `document_blocks/blocks.odin` as in section 4. The present tests inject a source and keep their texts; add `default_source_names_missing_or_plays`.
9. `rich_editor/window_movies.odin`: type, validity check (called in `run_chrome_window`), and three small procedures `movies_defer`, `movies_append`, `movies_retired` that do nothing for a zero value. In `window.odin`, one line each: `host_draw` after `layout` and before `frames_reserve` (gate: `return window.defer_frame(w)`); `host_draw` after a successful `host_encode` and before `frames_encoded` (append; on abandon: `abort_slot`, `chrome.retired`, `movies_retired(false,false)`, release the block, `frames_cancel`, `frames.deferred = true`, defer); the failed `frames_encoded` branch; `retire_slot` before the state is cleared (`submitted` = state OK or ERR, `success` = OK); `service_body` skips its own `service_media` when `movies.gate` is set, because the mount decides when playback advances (I4). Keep the anchor that `tests/reading_session/check.py:342` replaces.
10. `examples/rich_editor/tools.odin`: `movies: wv.Mount` in `Toolbar`; `open` attaches it after `attach_blocks`; `service` adds `wv.service` and `wv.wake` to `redraw`; `pending` adds `wv.needs_service`; `append` shows all `areas` with slot 0 and a counter as incarnation; `retired` passes the same pair. Remove `VIDEO_HINT`. Update its README.
11. The offscreen driver of `workspace_host/consumer/video.odin` presses Play only after the strip has stopped moving. A movie can be ready while the strip still scrolls to its pane, and then its controls lie outside the window, where nobody can press them. The native probe `tests/workspace_host/video/native` judges playback by the stamps of the regions that were published, recorded as each region retires. The clock includes the time to open the file, so on a busy machine the one second movie can publish frame 0 and be at its last frame one turn later; polling the current placement misses that.
12. Notes, not edits: lines for `mise.toml`, `ODIN-PACKAGES.md` (editor and documents now use the fallback), `ODIN-PARITY.md` rows, and the shared lines of step 9.
12. Update `tests/workspace_host/video/check.py`: `clip.with_suffix(".avi")` moves from the exit 2 list to the "cannot open video" list with exit 1.

## 7. Tests

- **T1** `editor_video/reload_test.odin` `ended_movie_reloads_another_file`. Two generated clips of ten frames, 100 ms apart: A as in `panel_binding_test.odin`, B with the four quadrant colours in reverse order and marker `{90, 20*i, 40}`. Play A to its end (slot 9, progress 90 %). Save, replace the path in the JSON, load. Expect the same ID, a new incarnation, the old binding refused, history of a load, no decoded stamp and position 0 before any press. The strip shows Play and no cyan. Seek to the left edge and expect Ready with slot 0, B's quadrants and marker green 0, again no cyan. Rust restores Ready when a seek from Ready presents its frame. Colours come from the declared table.
- **T2** `workspace_host/video` `two_movies_one_command`: two clips of different colours; one capture, one command, both colours read back in their own boxes, `published` rises by 2. Abandon: two discards, none left. One covered: only the other is drawn.
- **T3** decisions: four fit, a fifth waits, and enters when one drains.
- **T4** `editor_video` `movie_without_a_player_says_why`: five movies, and one relative path; words are read in the slots.
- **T5** fallback and options tests of steps 1 and 7; `document_blocks` plays an MKV with a zero source.
- **T6** `examples/rich_editor/movie_test.odin`: drives the three callbacks with a `gputest` command, reads the movie colour; a saved copy made while the movie plays equals one made before.
- **T7** `rich_editor` `movies_retire_once`: completed, failed, never submitted and refused completion block give `(true,true)`, `(true,false)`, `(false,false)`, `(false,false)`, once each.
- **T8** `tests/emaki_rest_media/check.py`: FFmpeg makes 1 s, 10 Hz clips (MKV FFV1, WebM VP9, AVI MPEG-4) whose grey is `20 + 24*i`; `workspace --offscreen --video` must report a played grey from that table and `20 + 24*5` after the middle seek, tolerance 16. A text file named `.mkv` must exit 1.

Mutation controls, each in a private copy, each must fail in the named test: **M1** stop `append_regions` after the first movie (T2). **M2** give the mount the platform source instead of the fallback (T8, MKV). **M3** keep `visual` in `revoke` and `start` from the old resident (T1). **M4** let `can_submit` be asked only for the last receipt (T2, abandon case).

## 8. Task

```toml
[tasks."verify:emaki-rest-media"]
description = "Verify movies: MKV, WebM and AVI in the workspace, several pictures at once, reload after the end, the example, and mutation controls"
depends = ["builds:prepare", "build:port-raven"]
env = { MTL_DEBUG_LAYER = "1" }
shell = ".raven/raven builds run -- sh -e -c"
run = '''
set -eu
deps=.agents/skills/odin-package-design/scripts/deps.py
python -B "$deps" odin/workspace_host/video --require odin/ffmpeg_source/fallback --forbid odin/media_playback/fixture_gen --forbid vendor/gekko/gputest
python -B "$deps" odin/document_blocks --require odin/ffmpeg_source/fallback --forbid odin/rich_editor --forbid odin/workspace_host --forbid vendor/gekko/gputest --forbid-tests-under odin
python -B "$deps" odin/media_playback/platform --forbid odin/ffmpeg_source --forbid-tests-under odin
python -B tests/emaki_rest_media/check.py "$RAVEN_RUN_DIR/emaki-rest-media"
'''
```
The task is in `[tasks.test] depends`. The check takes its modes from `scripts/check_modes.py`, builds each test package once per mode with up to two concurrent builds, and selects tests at run time. Native tests and mutation controls run in sequence. The check finds `ffmpeg` and `ffprobe` as `tests/ffmpeg_fallback/check.py` does and fails if they are missing.

## 9. Open, and Gekko gaps

- No Emaki program opens `document_blocks`; the workspace Document pane does not use it. A host that adopts it needs no movie code. The document packages belong to `emaki-rest-panes`.
- The example gives the mount no poster folder: a movie with a poster shows the title `Video` until its first picture.
- FFmpeg installed while the program runs is found at the next start.
- Gekko gaps: none needed here. The one-line text helper (`media_label`, gap G2 of an earlier slice) is still open.

## 10. Implementation round

Host wiring, batched presentation, the example, and tests T1–T8 are written. The chrome delegates abandonment cleanup to its movie hook helper. Each submitted region records its intermediate disposition so a retry cannot repeat a successful report. With no placements, the draw gate owns capture and redraw demand. The existing batch decision model and proof still govern capture, retirement and publication.

`verify:emaki-rest-media` passed all ten debug tests, the MKV, WebM and AVI readbacks, and the invalid MKV exit check. All four faults were rejected with the expected evidence. The batch decision proof passed, and the Odin replay matched ten directed and 100 sampled Quint traces. The workspace Document pane still needs a host that installs `document_blocks` hooks. Visible windows, human interaction and a real input method remain outside the automated coverage.

The full workspace video task passed the native offscreen and Cocoa probes and all 26 consumer invocations after the native probe began observing published frame stamps. The consumer driver waits for the strip to rest before pressing Play. The full inline video and FFmpeg fallback tasks passed. The earlier movie reload and two-movie stalls did not recur in 27 and 60 repeats, respectively.

Before the publication observer was added, the native offscreen probe separately hit its five-second first-frame deadline in three of fourteen runs under heavy load. The cause remains open. The probe reports the playback session on timeout, and the deadline stays at five seconds.

A later media run timed out while the stale-visual mutant was opening the first clip. Four focused clean runs passed, and four runs of the same mutant reached the required reload assertion. The cause of the open delay and the causes of the two earlier stalls remain unknown.
