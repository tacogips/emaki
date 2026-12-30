# ffmpeg_source

An opt-in `media_playback.Source` for local video. The default profile reads Matroska; the Common profile accepts additional containers. It runs `ffmpeg` and `ffprobe` executables that the operator already has installed. It links no FFmpeg library. Darwin only. The platform default is unchanged.

## Use

Pass absolute paths. For discovery use `ff.find` with trusted installation folders. It also searches the standard Homebrew and MacPorts bin directories for an executable Mach-O pair. Use [fallback](fallback/README.md) for an AVFoundation-first, confined source.

```odin
import ff "path/to/odin/ffmpeg_source"
import mp "path/to/odin/media_playback"

provider: ff.Provider // keep unchanged and address-stable
src, err := ff.source(&provider, ffmpeg_path, ffprobe_path, a)
if err != .None {return err}
if e := mp.session_init(&session, src, output, a); e != .None {return e}
return mp.bind(&session, &store, video_id)
```

The caller owns session teardown after `session_init`, including when `bind` fails. Keep `provider` and the thread-safe allocator `a` alive until `join_destroy` returns and the last frame is released. Release each frame with `mp.release_frame`. A frame stays valid after the next read and after close.

A complete program is in `tests/ffmpeg_source/consumer/main.odin`.

## Inputs and limits

* The Matroska profile accepts absolute paths to regular files from 1 byte to 1 GiB and forces the Matroska demuxer.
* Pass `.Common` as the last argument to `source` for Matroska, WebM, AVI, MOV, MP4, MPEG transport and program streams, FLV, Ogg, and ASF, subject to the installed codecs. Both profiles whitelist the file protocol. Common mode admits files up to 8 GiB, caps individual decoder allocations at 256 MiB and input frames at 16,777,216 pixels, and requests two decoder threads. It samples the child footprint while waiting and terminates the stream above 1 GiB. Usage can exceed that bound between samples.
* Common mode probes orientation and lets FFmpeg rotate before scaling. Seeks from 20 s onward decode with at least 10 s of preroll. If a picture spans more than the preroll, the resumed slots until the next picture can show that next picture instead.
* A frame is at most 64 MiB. A stream delivers at most 1,000,000 frames or 64 GiB.
* Probe output is at most 64 KiB and 16 containers deep.
* Each probe and each read has a 10 s deadline. A killed child has 2 s to be reaped.

A missed reap deadline or a status consumed by other code increments `ff.stats(&provider).unresolved`. That is a lifecycle failure. `close` cannot return it, so a host that needs to detect it reads the counter.

## Assumptions

The tools and the selected installation directories must be trusted. Common mode signals the group before reaping the leader, including on natural exit. The video does not change while it is in use and lives on responsive storage. The host does not ignore `SIGCHLD` or wait on children it did not start. Descriptors get close-on-exec just after `pipe`, so a concurrent spawn elsewhere in the host that does not close other descriptors could inherit one and delay end of output.

## Differences from the Rust provider

* The source uses explicit paths and a local demuxer profile.
* Errors are `media_playback.Error` values. No stderr text or exit code is kept.
* Malformed duration tails are rejected. Slot overflow is an error instead of a repeated maximum slot.
* A decoder that stalls fails after the deadline.

## Verification

```sh
mise run --jobs 1 verify:ffmpeg-source
```

The task needs local `ffmpeg` and `ffprobe` with FFV1 and PCM S16LE. It runs unoptimized checks and adds optimized builds during the release check. Binaries and logs stay under `.raven`.

The task refuses to start unless `.raven` is the configured Raven placement and holds an executable `raven`. Odin, Quint and Lean come from mise at the versions pinned in `mise.toml`. The Rust evaluator that the installed Quint names must already be cached. The gate runs with a private `HOME`.

Coverage has these gaps.

* The Lean theorems cover rate arithmetic. They do not cover parsing, processes or pixels.
* The Quint model covers one stream over a scripted decoder. It has no probe, timeout or concurrent cancellation.
* Typed replay files are generated in an isolated copy on each run and are not checked in. The codegen check there cannot detect drift from an earlier revision.
* The reap deadline failure, a failed pipe or spawn setup and the 1,000,000 frame bound at full scale are not exercised. Tests lower the per-stream cap and check the cap arithmetic separately.
* Pixel results depend on the installed FFmpeg build. Only the version on the verifying host is exercised.
