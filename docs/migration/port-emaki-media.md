# Video formats beyond MOV and MP4, through an installed ffmpeg

Base `fd5ab4d7`. Owner decision 2026-12-28. The joined run passed the FFmpeg source regression suite and the fallback runtime baseline. Default host adoption remains open.
## 1. What exists and what is missing

| Fact | Where |
| --- | --- |
| A complete ffmpeg provider exists: no shell, fixed argv, own process group, null stdin and stderr, 10 s per call, 64 KiB probe output, 64 MiB frame, 1,000,000 frames or 64 GiB, kill and reap on close | `odin/ffmpeg_source/source.odin:151,245`, `sys_darwin.odin:304` (`child_terminate`) |
| It reads Matroska only (`-f matroska`) and wants both tool paths from the caller | `source.odin:175,291`, `source.odin:41` |
| It always decodes from the first frame (`trim=start_frame=S`). With the 10 s limit a resume deep inside a long film fails | `source.odin:282` |
| It ignores rotation, does not limit the memory of the child, and refuses files over 1 GiB | `probe.odin` `resolve_info`, `sys_darwin.odin:72` |
| No shipped code imports it: only its tests, `tests/ffmpeg_source` and the export witness do | `odin/workspace_host/consumer/export_witness_test.odin:25` |
| `document_blocks` and `editor_video` use `platform.source`, which is AVFoundation only, but both already accept an injected `mp.Source` | `document_blocks/blocks.odin:43,196`, `editor_video/bindings.odin:77` |
| The workspace mount passes no source and has no parameter for one | `workspace_host/video/mount.odin` `attach` |
| Both readers already draw `mp.error_text` of a failed player. No text names a missing program | `document_blocks/label.odin:197`, `editor_video/failure.odin:91,117`, `media_playback/source.odin:27` |
| `video_source` already takes RGBA frames (`Software_Copy`). It needs no change | `video_source/bridge.odin` `import_current` |
| Bukko has no video code: a search of its Odin files for `media_playback`, `document_blocks`, `editor_video` and `ffmpeg` finds nothing. It will reach this through `document_blocks` | read-only checkout |

Rust reference: `git show 6937479572a8e8fa83aecd514469fa73a44d409d:crates/emaki-gpui/src/kit/media/mod.rs`. It ran `ffmpeg` and
`ffprobe` from `PATH` for every file, without a format list, limit or time bound, and had `BinaryMissing`. Here AVFoundation stays
first, the tools come from fixed folders, and the missing program is a typed error. The rate rule follows Rust. Common mode adds preroll and starts the filter grid at zero.

Checked on the command line with ffmpeg 9.0.2 and the environment of the provider (facts about ffmpeg, not tests of our code):
- `-max_alloc`, `-threads`, `-max_pixels`, `-protocol_whitelist` and `-format_whitelist` are accepted by both tools.
- With the list of section 3, MKV, WebM, AVI, TS, MPG, FLV, WMV and VP9 in MP4 probe with exit 0. A concat script, an HLS playlist and a PNG named `.mkv` exit 1.
- Slot 300 to the end at 10 Hz is byte-identical when decoded from zero and with `-ss 20`, for seven files and a file with a 3 s gap.
- A picture track that starts 0.7 s late agrees between both ways only with `fps=...:start_time=0`.
- A start past the end gives no bytes and exit 0. ffprobe reports `rotation`; ffmpeg turns the picture itself before `scale`.

## 2. Journey

A document names `talk.mkv`. AVFoundation refuses it, the worker probes it with ffprobe, and the block shows the first frame and the
usual controls. Without ffmpeg the block shows **"ffmpeg not found: needed for this video"**. An MP4 that macOS reads never starts a tool.

## 3. Rules
1. **Order.** The primary source is always asked first. Only `Unsupported, Probe, Open, Decode, Metadata, Discontinuity, Truncated, No_Frames` lead to ffmpeg. `Path, Cancelled, Overflow, Allocation, Protocol, Invalid_Element` and the two new errors are final.
2. **One stream, one grid.** ffmpeg gets the same `Info` and start slot, so slots and times do not change. A primary stream may be replaced only while it has delivered nothing. After the first frame its failure is final.
3. **Missing tool.** If rule 1 asks for ffmpeg and it was not found, the result is `Missing_FFmpeg` or `Missing_FFprobe`, never the first error.
4. **Confinement.** Every probe and open passes `media_access.check` against the folders given at `init`. Both routes get only the checked path. A filesystem refusal is `.Path`. Allocation failure is `.Allocation`. No folder is an error at `init`; a host that allows every local file says so with `"/"`. The known limit of `media_access` (a local process that swaps a path after the check) remains.
5. **Tools.** The first folder that holds both programs wins: the folders of the host, then `/opt/homebrew/bin`, `/usr/local/bin`, `/opt/local/bin`. No `PATH`, no environment. A program is an executable regular file whose resolved name starts with `ffmpeg` or `ffprobe` (a version manager shim resolves to another name) and that begins with a Mach-O magic, so no script and no shell runs. The unresolved path is kept, so an upgrade does not break it.
6. **Formats** (`Input.Common`): `-format_whitelist matroska,avi,mov,mpegts,mpeg,flv,ogg,asf` instead of `-f matroska`. No playlist, concat, image or device reader.
7. **Limits** (`Input.Common`): file 8 GiB; `-max_alloc 268435456`, `-threads 2`, `-max_pixels 16777216` before `-i`; footprint of the child at most 1 GiB, polled at least 20 ms apart while waiting, then killed with `.Overflow`. macOS has no hard limit for a child, so it can be exceeded between two polls. Time, output and frame limits stay.
8. **Seek** (`Input.Common`): `seek_plan(slot, rate)` gives `seconds = 0, skip = slot` below 20 s, else `seconds = slot/rate - 10, skip = slot - seconds*rate`. With `seconds > 0` add `-ss SECONDS` before `-i`. The filter is always `fps=R:round=up:start_time=0,trim=start_frame=SKIP,...`. Pixels equal a decode from zero unless a picture stands still for more than 10 s; then the slots before the next picture show that next one. Accepted and documented.
9. **Rotation** (`Input.Common`): probe also asks `stream_side_data=rotation`. For ±90 and ±270 width and height swap. Absent or malformed means 0.
10. `Input.Matroska` is the zero value and keeps argv, limits and results exactly. Existing callers and `verify:ffmpeg-source` see no change.

## 4. Packages and public API

```
odin/media_playback            two errors and their text; no new import
odin/ffmpeg_source             Input, find; imports as now
odin/ffmpeg_source/fallback    new; ffmpeg_source, media_playback, media_playback/platform, media_access
```
The composite is its own package because `ffmpeg_source` must not reach AVFoundation and `platform` must not reach ffmpeg (`tests/ffmpeg_source/check.py` `dependencies`).

```odin
// media_playback: appended after Invalid_Element
Missing_FFmpeg,  // "ffmpeg not found: needed for this video"
Missing_FFprobe, // "ffprobe not found: needed for this video"

// ffmpeg_source
Input :: enum u8 {Matroska, Common}
source :: proc(p: ^Provider, ffmpeg_path, ffprobe_path: string, a: runtime.Allocator, input := Input.Matroska) -> (mp.Source, mp.Error)
Tools :: struct {ffmpeg, ffprobe: [mp.MAX_PATH_BYTES]u8, ffmpeg_len, ffprobe_len: int}
// Missing_FFmpeg when no folder has it, Missing_FFprobe when no folder has both. t is zero then. Relative folders are skipped.
find :: proc(t: ^Tools, folders: []string = nil) -> mp.Error

// ffmpeg_source/fallback, package ffmpeg_fallback
Error :: enum u8 {None, Invalid, Folder, Out_Of_Memory}
Config :: struct {
	folders:      []string,      // 1 to media_access.MAX_ROOTS absolute directories; copied
	tool_folders: []string,      // searched before the usual ones; read only during init
	mode:         platform.Mode, // zero: RGBA only, which document_blocks needs
	primary:      mp.Source,     // zero: platform.source(mode)
	allocator:    runtime.Allocator, // thread safe
}
Fallback :: struct {...}         // stays at one address; unchanged between init and destroy
init    :: proc(f: ^Fallback, config: Config) -> Error // a missing tool is not an error
source  :: proc(f: ^Fallback) -> mp.Source             // borrows f; zero before init
missing :: proc(f: ^Fallback) -> mp.Error              // None, Missing_FFmpeg or Missing_FFprobe
destroy :: proc(f: ^Fallback)                          // clears f; safe on zero
```

**Ownership.** `Fallback` owns the roots and the `Provider`. After `init` it is only read, except the atomic counters of the provider, so several sessions may share it. It must outlive every session made from its source, and the allocator must outlive the last frame. A wrapped stream owns its state, a copy of the checked path and exactly one inner stream.

**Failure.** `init` leaves `f` zero on error. If the state of a wrapped stream cannot be allocated, the primary stream is closed and open returns `.Allocation`. On a replacement the order is: release a frame attached to the failed item, close the primary stream, clear it, open ffmpeg. If that open fails, one `Failure` is returned, then `EOF`, and `close` has nothing left to close.

**What callers must do.**
- `document_blocks`: `fb.init(&f, {folders = roots, allocator = a})`, then `Config.source = fb.source(&f)`. Close the blocks until done, then `fb.destroy(&f)`. Bukko does the same.
- `editor_video`: `attach(..., source = fb.source(&f))` with `mode = .Prefer_Native`.
- `workspace_host/video.attach` accepts an optional `source` and passes it through on both attach paths. The host owns the fallback through session shutdown.
- A tool installed later is seen only after a new `init`.

## 5. Tests

`odin/ffmpeg_source/find_test.odin`, with files made in the work folder:
- `test_find_tools`: pair in the second folder found; ffmpeg alone gives `Missing_FFprobe`; nothing gives `Missing_FFmpeg`; a `#!/bin/sh` file, a file without execute permission, a directory and a link named `ffmpeg` to a Mach-O file `mise` are refused; a link to `x/ffmpeg` is accepted and the link path is returned. To keep installed tools out, test the private `find_in(t, folders)`.
- `test_seek_plan`: `(0,10)=(0,0)`, `(199,10)=(0,199)`, `(200,10)=(10,100)`, `(300,10)=(20,100)`, `(305,10)=(20,105)`, `(max(i64),1)=(max(i64)-10,10)`.
- `test_rotation_probe`: literal JSON with 64x48 and 90, -90, 270 gives 48x64; 0, 180, absent, `[{}]` and `"x"` give 64x48.
- `test_common_argv`: the complete argv of a probe, of open at slot 0 and at slot 300, written out by hand from section 3.
- `test_memory_limit`: the test child holds 64 MiB (new mode `hold`), the private limit is 16 MiB: `.Overflow`, child reaped, counters balanced.

`odin/ffmpeg_source/fallback/fallback_test.odin`, with fake sources that count calls:
- `routes_by_error`: every `mp.Error` against the list of rule 1.
- `replaces_before_first_frame`: a primary that fails its first `next` gives the frame of the second source at the same slot; one close each. `keeps_failure_after_first_frame`: no second open.
- `names_missing_program`: `Missing_FFmpeg`, exact text, for a refused probe, open and first read; a primary that works is unaffected.
- `confines_paths`: outside, `..`, link and missing file give `.Path` and no source is called. `init_refuses`: no folder, relative folder, no allocator.
- `cancel_is_final`, `allocation_failures`: refuse allocation 1, 2, ... of `init` and open; nothing leaks.
- `plays_real_files`: real tools and the platform primary, `clip.mkv`, `.webm`, `.avi`, `.flv`, each ten frames 64x48 at 10 Hz: the session reaches `Idle`, plays and ends at slot 9; the MKV pixels equal a raw file made by ffmpeg without our filters.
- `seeks_far`: `late.mkv` (40 s, video starts at 0.7 s): frame 300 opened directly equals frame 300 of a read from zero. `refuses_playlists`: concat text named `.mkv` and HLS text named `.ts` give `.Probe`, behind a primary that always refuses.

Mutation controls, each in an isolated copy, each must fail in the named test: (a) remove `.Unsupported, .Probe` from the route list: `plays_real_files`; (b) return the first error when the tool is missing: `names_missing_program`; (c) drop `:start_time=0`: `seeks_far`; (d) drop `-format_whitelist` and its value: `refuses_playlists`.

No Lean or Quint: the seek rule is one division covered by the table, the wrapped stream has three states, and the process model `stream.qnt` is unchanged.

## 6. Task

```toml
[tasks."verify:emaki-media"]
description = "Verify video formats beyond MOV and MP4 through an installed ffmpeg: routing, missing program, confinement, limits, seeks and mutation controls"
depends = ["builds:prepare", "build:port-raven", "verify:ffmpeg-source"]
env = { RAVEN_KEEP_TEST_SCRATCH = "1" }
shell = ".raven/raven builds run -- sh -e -c"
run = '''
set -eu
deps=.agents/skills/odin-package-design/scripts/deps.py
python -B "$deps" odin/ffmpeg_source/fallback --require odin/ffmpeg_source --require odin/media_access --require odin/media_playback/platform --forbid odin/document_blocks --forbid odin/editor_video --forbid vendor/gekko/gpu --forbid-tests-under odin
python -B "$deps" odin/media_playback/platform --forbid odin/ffmpeg_source --forbid-tests-under odin
python -B tests/ffmpeg_fallback/check.py "$RAVEN_RUN_DIR/emaki-media"
'''
```
`mise run test` reaches this task through `[tasks.test]`.

## 7. Instructions
1. `media_playback/source.odin`: append the two errors and their text. Update `formats.md` under “Choosing a decoder”.
2. `ffmpeg_source/find.odin`: `Tools`, `find`, private `find_in`. Resolve with `posix.realpath`, read four bytes: `CF FA ED FE`, `CA FE BA BE` or `CA FE BA BF`.
3. `ffmpeg_source/common.odin`: the format list, limits, `seek_plan`, and helpers that push the shared input arguments.
4. `source.odin`: parameter `input`; `Provider` gains `input`, `size_limit` and `memory_limit` (0: none). Keep the text `"%s,%s,setpts=PTS-STARTPTS,scale=%d:%d", fps, trim,` exactly once: a control of `verify:ffmpeg-source` replaces it. Only the strings `fps` and `trim` differ by input.
5. `sys_darwin.odin`: `video_path_ok(path, limit := VIDEO_LIMIT)`; `child_footprint` through `proc_pid_rusage` (layout in `typeset/sys_darwin.odin:717-736`); `ARG_COUNT` 40. A failed footprint read is ignored if the child cannot be sampled. Common mode signals the group before reaping, including after natural exit.
6. `decide.odin`: `Read_Facts.over_memory`, tested after a complete frame and before a read error, gives `.Overflow`. In `probe_read` check it beside `probe_decision`, whose signature stays.
7. `probe.odin`: capture `rotation` from the first object of `side_data_list` that has one, and swap in `resolve_info` before the layout check.
8. `ffmpeg_source/fallback/fallback.odin`: section 4. Call `mp.output_valid` first, so that a bad output never reads as a missing program. Return the ffmpeg stream itself when the primary open fails; wrap only a primary stream.
9. The tests of section 5, mode `hold` in `tests/ffmpeg_source/child/main.odin` and the five new names in `TESTS` of `tests/ffmpeg_source/check.py`.
10. `tests/ffmpeg_fallback/check.py`: load `tests/ffmpeg_source/check.py` for `real_program` and `ONE_TEST_PASSED`, make the fixtures, run the tests in every mode of `scripts/check_modes.py` with `ODIN_TEST_FAIL_ON_BAD_MEMORY=true`, then the controls. A missing tool, codec or test fails.
11. READMEs of both packages. Notes: the task lines, the parity text for row 154, an `ODIN-PACKAGES.md` paragraph, the "Shared lines", and which behaviour each test proves. Run typecheck.py after each edit and the safety check at the end. Build nothing.

## 8. Left open
- Non-square pixels are drawn as square ones, as in Rust. Sound is not played on either route. A refused file is offered to AVFoundation again at each seek.
- The tools are not in a sandbox. `typeset/confine.odin` shows how; it needs read access to the libraries of each package manager. Recommended next.
- **Gekko gaps:** no new media primitive is needed. Bukko currently has no equivalent video decoder to deduplicate. Emaki has overlapping child footprint and lifecycle code in `typeset`, `ffmpeg_source` and `terminal/process` (STRUCT-027). Gekko already owns the spawn attributes.
