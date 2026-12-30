# AVFoundation with a local FFmpeg fallback

Initialize a fallback at a stable address and inject its source into the
reader. The default mode uses software RGBA, as required by document blocks.

```odin
import fb "path/to/odin/ffmpeg_source/fallback"

decoder: fb.Fallback
err := fb.init(&decoder, {folders = media_roots, allocator = allocator})
if err != .None { /* report configuration failure before opening the reader */ }
src := fb.source(&decoder)
```

Pass `src` as `document_blocks.Config.source` or the `source` argument to
`editor_video.attach`. For the editor, `mode = .Prefer_Native` also allows
native frames from AVFoundation. An injected primary may be used in place
of AVFoundation. The reader must close all sessions before calling
`fb.destroy(&decoder)`. The allocator is thread safe and must also outlive
any frames held beyond close.

Document hosts use `folders` to confine both decoders. The fallback rejects
links below those roots and inherits the check-to-open race of `media_access`
if a local process can replace filenames. An editor that already gives users
access to arbitrary local paths may set `any_local = true` and leave `folders`
empty. This mode accepts absolute local paths and follows links, including
links in parent directories.

Tool discovery runs at initialization from trusted `tool_folders` and
standard install directories. Call
`fb.missing` to inspect discovery without opening a file. A new initialization
picks up tools installed after the previous one.

AVFoundation is tried first. A format, decode or metadata refusal can route to
FFmpeg. A stream can switch only before its first frame and retains the same
dimensions, rate and start slot. If the fallback is needed and a program is
missing, the reader receives the static error naming `ffmpeg` or `ffprobe`.

See the [provider limits](../README.md#inputs-and-limits) for the admitted
formats and seek behavior.
