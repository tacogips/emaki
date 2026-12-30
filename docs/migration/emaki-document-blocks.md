# Document blocks: images, video, canvas and registered elements without callbacks

Slice `emaki-document-blocks`. Base `2077cb88`. Rows 132 (`document_view/blocks.rs`) and the
failure part of 156 (`media/view.rs`) of ODIN-PARITY.md.

Status: design, revised after the first design review (section 15). Nothing here was compiled or run; every statement about current code comes from
reading it at the base commit. Rust evidence is `git show e5101573~1:crates/emaki-gpui/src/kit/…`.

## 1. Verified gap

| Behaviour in Rust | Odin today |
|---|---|
| `document_view/blocks.rs`: the view draws every element itself | `run_viewer` creates its Surface without providers (`odin/document_host/native/viewer.odin:161`, staged copy `viewer_refresh.odin:295`). Every element is a magenta rectangle (`providers.odin:56`, `:99`, `:172`, `:211`). |
| Image by path, else `Image unavailable: {alt}` | `Block_Owner` (`native/blocks.odin:1-19`) draws only bytes the caller supplies, and names video, custom and canvas as "NOT implemented here". A missing key is magenta, without text. |
| Video: frame, else poster by path, else `Video`; plus the reason when unavailable; Play/Pause | No document path exists. In the editor a failed movie shows a red mark only (`odin/editor_video/paint.odin:60` onward); the reason exists as `mp.error_text` (`odin/media_playback/source.odin:27`) and is not shown. Posters must be preloaded (`odin/editor_video/poster.odin:13`) and the one production user passes none (`odin/workspace_host/video/mount.odin`). |
| Canvas by `canvas_id`, read-only; empty canvas with the element title when absent | Drawing exists only inside the editor (`odin/rich_editor/blocks.odin:541` onward), private to that package. |
| Registered element or placeholder text | Same: only `draw_custom` in `odin/rich_editor/blocks.odin`. |
| A bad element never hurts its neighbours | A provider that returns `.Failed` aborts the frame (`providers.odin:81`, `:214`), and the viewer then closes. |

The `emaki-rich-blocks` slice, on the main line since `4579f163`, owns the loader `odin/rich_media`
and `odin/rich_images/pictures.odin` with their tests, model and task. This slice only uses them. It
also labelled a failed movie in the *editor* with its file name, not with the reason. The failure
part of slice 10 is this slice's work, and its text replaces that label (section 5.1).

## 2. User journey

```odin
b: blocks.Blocks
if blocks.open(&b, {roots = {"/srv/notes"}, registry = &registry, allocator = context.allocator}) != .None {return}
control: native.Viewer_Source
result := blocks.run_viewer(&control, &b, {version = 1, typed = source}, canvases, {title = "Notes", width = 800, height = 600})
_ = blocks.close(&b)
```

1. The window opens. Text is readable at once; pictures show `Loading image…`, then the picture.
2. A picture that is missing, refused or broken shows `Image unavailable: <alt>` and the reason.
3. A video shows its poster, or the text `Video`. Play starts it, the same place pauses it, the
   strip seeks. A failed video keeps the poster and shows the reason.
4. A canvas is drawn read-only and can be zoomed with − and +.
5. A registered element is drawn by its renderer; anything else reads `Unsupported element: <kind>`.
6. Scrolling a video away stops its decoder. Scrolling back shows it paused where it was.
7. Replacing the document or closing the window stops all work and releases it.

In the Rich editor (`editor_video`, mounted by the workspace's `--video`) a failed movie shows its
reason above the control strip, and a poster is opened from its path when it is in an allowed folder.

## 3. Invariants

- **I1 One owner.** `Blocks` owns every image, poster, player, canvas copy, custom raster and
  drawing frame. The Surface borrows the hooks; providers borrow `Blocks` for one call.
- **I2 No hidden decoder.** After every `begin`, a Live player belongs to an element in the
  Surface's published visible slots. At most `MAX_PLAYERS` (2, as `viewer_blocks.MAX_VIDEOS`)
  players are Live or Draining.
- **I3 Release once, in every order.** Removal, scroll, replacement, detach and close move a
  player Live → Draining → Free. Free is reached only after `join_ready` and `join_destroy`.
- **I4 GPU before renderer.** All textures, painters and drawing frames of a Surface are released
  in its detach, before its renderer can go away.
- **I5 Old results stay old.** State is bound to (Surface, host lifetime, source epoch). A
  different triple drops all of it before anything is drawn.
- **I5a Committed canvases survive.** Canvases of a committed update are lost only to a later
  committed update, `attach` or `close`; never to a refused one, drawn or not.
- **I6 Confined reads.** In `Blocks`, a document string reaches `open` or AVFoundation only as a path
  that `access.check` returned; in `editor_video` the same holds for posters: under a configured root, no `..`, no symbolic link below the root, a
  regular file. No roots means no reads.
- **I7 Never blank.** Every failure that a document can cause ends in text (or a plain panel when
  even text cannot be made) and `.Drawn`. `.Failed` is only for a device or encoder failure.
- **I8 Idle is idle.** No timer runs unless a load, probe, decode, drain or playback is in progress.

## 4. Packages and API

Dependencies point downwards only:

```
odin/document_blocks            darwin; owner, providers, run_viewer
 ├ odin/document_host/native    + block_hooks.odin (new), knows nothing of the owner
 ├ odin/document_blocks/players portable; pure decisions, modelled in Quint
 ├ odin/media_access            path decision portable, file check darwin
 ├ odin/media_label             darwin; draws one line of text with Gekko
 ├ odin/rich_media, odin/rich_images     loader and texture set (shared with rich-blocks)
 ├ odin/media_playback, …/platform, odin/editor_video/decisions
 └ odin/drawing, odin/drawing_view, odin/element_host

odin/editor_video               existing; adds media_access, media_label, rich_media, rich_images (types)
```

`media_access` and `media_label` stand outside `document_blocks` because `editor_video` uses them too.
Neither may import `editor_video`, `rich_editor` or `document_host`.

`odin/document_host/check.py:505` holds an exact dependency list for `native`. Native must
therefore import nothing new; this is why the owner is a separate package.

### 4.1 `odin/document_host/native/block_hooks.odin` (new)

```odin
// All calls are synchronous on the main thread. user outlives the Surface's detach.
Block_Hooks :: struct {
	user:      rawptr,
	providers: Providers, // providers.user is ignored; user above is installed
	begin:     proc(user: rawptr, s: ^Surface),  // before each encode, no draw outstanding
	detach:    proc(user: rawptr, s: ^Surface),  // GPU objects of s must be released now; last call for s
	press:     proc(user: rawptr, s: ^Surface, x, y: f64) -> bool, // true consumes the press
	turn:      proc(user: rawptr) -> (redraw, again: bool),
}

// .Bad_Input when s is not ready, begin/detach/press/turn is nil, s already has hooks, any
// provider or a preview provider. Call it between surface_init and surface_attach.
surface_set_blocks :: proc(s: ^Surface, hooks: Block_Hooks) -> Error
```

`Surface` gets one field `blocks: Block_Hooks`. A Surface without hooks behaves as before,
including the magenta placeholder and its tests.

`surface_detach` calls `detach` after its Busy check, whether or not `surface_attach` ever ran, then
clears `s.blocks`. A detached Surface therefore holds no pointer to the owner. To attach it again,
the embedder calls `blocks.attach` again. A second `surface_detach` or `surface_destroy` calls nothing.

`run_viewer`, `run_viewer_refreshable` and `viewer_run` get a last parameter
`blocks: Block_Hooks = {}`. With hooks, an update that carries a preview provider is refused with
the existing `.Unsupported` outcome (`Bad_Config` at startup).

### 4.2 `odin/document_blocks`

```odin
MAX_ROOTS :: 8

Error :: enum u8 {None, Invalid, Busy, Root, Out_Of_Memory, Registry, Thread}

Token_Painter :: struct { // draws element_host Token results; nil draw shows the label
	user: rawptr,
	draw: proc(user: rawptr, request: ^native.Block_Request, token: u64) -> bool,
}

Config :: struct {
	roots:     []string,          // absolute directories; copied. The first resolves relative paths
	registry:  ^eh.Registry,      // borrowed until close; nil: all custom elements show a label
	tokens:    Token_Painter,
	source:    mp.Source,         // zero: platform.source(.Software). Must yield RGBA frames
	labeled:   proc(user: rawptr, id: u64, text: string), // optional; text valid for the call
	label_user: rawptr,
	allocator: runtime.Allocator, // must be safe to use from several threads
}

Blocks :: struct {/* private fields; zero value is closed; stable address from open to close */}

open  :: proc(b: ^Blocks, config: Config) -> Error // leaves b zero on error
close :: proc(b: ^Blocks) -> Error                 // .Busy: attached, bound, in run_viewer, or a decoder did not join; retry

// For an embedder that owns a Surface. Call between surface_init and surface_attach.
// The canvases are deep-copied. .Busy while another Surface is attached or run_viewer is active.
// An error leaves b unattached and s without hooks.
attach :: proc(b: ^Blocks, s: ^native.Surface, canvases: []drawing.Canvas_Doc) -> Error
hooks  :: proc(b: ^Blocks) -> native.Block_Hooks

run_viewer :: proc(control: ^native.Viewer_Source, b: ^Blocks, initial: native.Viewer_Update,
	canvases: []drawing.Canvas_Doc, window: win.Config, sink: dh.Copy_Sink = {},
	strokes: native.Lasso_Sink = {}, retain_lasso := false,
	driver: native.Unattended_Driver = {}) -> native.Viewer_Result

// Copies the canvases into a local set, then calls native.replace_source. .Committed installs the
// set in b; any other outcome frees the local set and changes nothing in b. A failed copy returns
// .Out_Of_Memory without calling native.
replace_source :: proc(control: ^native.Viewer_Source, b: ^Blocks, update: native.Viewer_Update,
	canvases: []drawing.Canvas_Doc) -> (native.Replace_Outcome, u64)

refresh :: proc(b: ^Blocks, id: u64) // forget a cached custom raster; the next draw asks again

Stats :: struct {live, draining, textures, drawings, requests: int, starts, joins, uploads, released: u64}
stats :: proc(b: ^Blocks) -> Stats
```

### 4.3 `odin/document_blocks/players` (portable, pure)

```odin
MAX_PLAYERS :: 2
Phase  :: enum u8 {Free, Live, Draining}
Player :: struct {phase: Phase, epoch, element: u64}
Pool   :: struct {players: [MAX_PLAYERS]Player, epoch, wanted: u64, closing: bool}
Effect :: enum u8 {None, Start, Dispose}

// A new epoch: every Live player is disposed, wanted is cleared.
replace   :: proc(p: ^Pool, epoch: u64) -> [MAX_PLAYERS]Effect
// playable: visible videos that have not failed, in document order.
reconcile :: proc(p: ^Pool, playable: []u64) -> [MAX_PLAYERS]Effect
want      :: proc(p: ^Pool, element: u64)          // the user pressed a video without a player
fail      :: proc(p: ^Pool, i: int) -> Effect      // Live → Draining
drained   :: proc(p: ^Pool, i: int) -> bool        // Draining → Free; false in other phases
shut      :: proc(p: ^Pool) -> [MAX_PLAYERS]Effect // no start after this
```

`reconcile`: (1) forget `wanted` when it is not in `playable`; (2) dispose each Live player whose
element is not in `playable`; (3) if `wanted` has no player and there is no Free player, dispose
the Live player with the lowest index, unless a player is already Draining; (4) give each Free
player to `wanted`, then to the first playable element without a player. Never start while
closing, never give one element two players. Clear `wanted` when it is Live. A Live player that
stays visible is never replaced except in (3).

### 4.4 `odin/media_access`

```odin
Refusal :: enum u8 {None, Empty, Too_Long, Invalid, Parent, Outside, No_Root,
	Not_Found, Link, Not_A_File, Unreadable, Out_Of_Memory}
Root  :: struct {given, real: string} // owned; both absolute without a trailing slash
Roots :: struct {items: [8]Root, count: int, allocator: runtime.Allocator}

roots_init    :: proc(r: ^Roots, paths: []string, allocator: runtime.Allocator) -> Refusal
roots_destroy :: proc(r: ^Roots)
// Pure. Which root, and the components below it joined by '/'.
place :: proc(r: ^Roots, src: string, allocator: runtime.Allocator) -> (root: int, rest: string, why: Refusal)
// place, then walk the file system. Returns real + "/" + rest. Any thread; r is read only.
check :: proc(r: ^Roots, src: string, allocator: runtime.Allocator) -> (path: string, why: Refusal)
text  :: proc(r: Refusal) -> string // static, e.g. "outside the allowed folders"
```

Rules of `place`: more than 4096 bytes is `Too_Long`; NUL or invalid UTF-8 is `Invalid`; empty is
`Empty`; empty and `.` components are dropped; any `..` is `Parent`, even if it would stay inside;
nothing left is `Not_A_File`. A relative path uses root 0. An absolute path must have the `given`
or `real` form of a root as a component prefix (`/a/bc` is not below `/a/b`), else `Outside`.
URLs need no special case: `https://x/y` is a relative path that does not exist.

`check` opens `real` with `O_DIRECTORY|O_CLOEXEC`, then each component with `openat` and
`O_NOFOLLOW|O_CLOEXEC|O_NONBLOCK` (plus `O_DIRECTORY` for all but the last), and requires a regular
file by `fstat`. `ELOOP` is `Link`; `ENOENT` and `ENOTDIR` are `Not_Found`, except that `ENOTDIR`
for a component which `fstatat` reports as a link is `Link`. Everything comes from
`core:sys/posix`; no new foreign binding.

**Known limit.** The image loader and AVFoundation open the returned path by name. A local process
that swaps a component between check and open can defeat the check. An untrusted *document* cannot
do that. Closing it needs a loader that takes a descriptor (rich_media) and is left open.

### 4.5 `odin/media_label`

```odin
SIZE :: 14.0
LINE :: 18.0
// One line at the top of row, 4 points in, clipped to row and draw.clip. Restores the scissor to
// draw.clip_px. painter must be bound to draw.renderer. false: nothing was drawn, enc is usable.
line :: proc(painter: ^gtext.Painter, enc: ^gpu.Encoder, draw: ^rp.Media_Draw, str: string,
	row: gpu.Rect, color: [4]f32, allocator: runtime.Allocator) -> bool
```

It is the only new copy of the five Gekko calls in `rich_editor/blocks.odin:578`, and goes away with G2.

### 4.6 `odin/editor_video` and its callers

```odin
// Two trailing parameters are the only API change. posters (preloaded) keeps its meaning and wins.
// Roots are copied. None: no poster is read from disk, as today. An unusable root is .Invalid.
attach :: proc(h: ^Host, p: ^re.Panel, allocator: runtime.Allocator, source := mp.Source{},
	output := mp.Output{}, posters: []Preloaded_Poster = nil, poster_roots: []string = nil) -> re.Error

// Media_Observer.draw_video in rich_editor/panel.odin. Text and images need the target texture,
// which Media_Request lacks and Media_Draw has. The draw is borrowed for the call.
draw_video: proc(user: rawptr, enc: ^gpu.Encoder, draw: ^rp.Media_Draw, layout: u64) -> bool

// decisions/caption.odin: portable, no imports. Rows of 18 points, from the bottom of the content up:
// reason, then title. A row that does not fit is empty; the reason comes first.
caption_rows  :: proc(content: Control_Rect, title, reason: bool) -> (title_row, reason_row: Control_Rect)
// decisions/key.odin: the folder of a local path; "" for a file directly below "/".
poster_folder :: proc(movie: string) -> string

// workspace_host/video/mount.odin
attach :: proc(m: ^Mount, panel: ^re.Panel, allocator: runtime.Allocator, poster_roots: []string = nil) -> bool
```

`video_pane.odin` passes `poster_folder(cfg.video)` as the only root, or none when it is empty. If
`media_access.roots_init` refuses that folder, `wv.attach` attaches without roots, so the movie still
opens. Rust opened any poster path; here a document can only name one beside the movie the user chose.

## 5. Behaviour of the owner

### Frame

`begin(s)`, with no draw outstanding on `s`:

1. If (s, `host.lifetime`, source epoch) differs from the bound triple, drop the old state and bind
   the new one. If a staged canvas set is present it becomes current here, never earlier, and the
   old one is freed. The staged set is a `Maybe`, because an empty list is a valid replacement.
2. Retire all drawing frames (`frame_done`, `frame_destroy`). This is safe because the previous
   command is terminal or was discarded: that is what `s.draw.sequence == 0` means.
3. On a new binding, report all custom keys, including those off screen, to the registry with a
   counter that only grows.
4. Read visible ids from `s.pub_raw`. Drop image requests, rasters, and textures of elements that left.
5. Reconcile players. Apply Dispose before Start.
6. `ri.begin_view`; for each visible source call `ri.cached`, else `ri.reuse` for a second element
   with the same source, else poll the loader and `ri.adopt` the result.

`begin` may fail internally only by recording a reason for one element.

### Kinds

- **Image.** Text `Loading image…`; on failure `Image unavailable: <alt>` and on the next line the
  reason (`access.text` or `ri.reason_text`). The reason is sticky until the document is replaced.
  The picture is centred with its aspect ratio kept, clipped to the slot.
- **Video.** Picture area: frame, else poster, else the text `Video`. Posters use the image path,
  keyed by source, so a poster and an image with the same source share one texture. A failed poster
  counts as no poster. If unavailable, the reason (`mp.error_text`, or `access.text` for a refused
  path) is drawn on a dark band above the control strip, with `Video` in the row above it when there
  is no poster (`decisions.caption_rows`, shared with the editor). The strip is
  `editor_video/decisions`: 20 points high, 24-point toggle, none below 48×32. It is shown when
  playback is possible: the clip is known and has not failed.
- **Canvas.** A copy of the document's canvas with that id, else an empty one with the element's
  title. Above the body a 24-point bar holds − and + (each 24 wide, at the right), which call
  `drawing.set_zoom(zoom ∓ 0.2)`, clamped to 0.2…4. The camera belongs to `Blocks`; the caller's
  document is never written. Two elements with one canvas id share the camera, as in Rust.
- **Custom.** `eh.render_element` at the slot size in pixels. `Pdf` is uploaded once per
  (id, width, height) and kept while visible. `Token` goes to `Config.tokens`. `Placeholder` and
  every error give `placeholder_label`. `Empty` draws a plain panel. No registry gives
  `Unsupported element: <kind>`.

Text is 14/18 points, one `gtext` line per source line, control characters replaced by spaces, at
most 512 bytes a line and as many lines as the slot shows. Longer text is clipped, never wrapped.

### Player

A player owns a one-element `Rich_Store`, a `Session` and at most one texture. `Start` binds the
session (this probes the file); the first frame is shown only after Play or a seek, as in Rust.
`turn` pumps it, and on a new display stamp acquires the frame, uploads it with
`gimg.upload_rgba8`, releases the old texture and then the frame. A frame that is not RGBA is the
failure `.Unsupported`.

`Dispose` stores the shown position in the element's record, calls `mp.dispose` and releases the
texture. `turn` calls `join_ready`, then `join_destroy`, then `store_destroy`, then `drained`. A
returning element seeks to its stored position, paused. A third visible video shows its poster and
an enabled Play; pressing it calls `want` and starts when it gets a player.

The session gets a wrapped source: `ctx` is `&b.guard`, and both `probe` and `open` run
`access.check` on the worker immediately before they call the real source. The guard and the roots
do not change while any player is not Free.

### Pointer

`press` looks in `s.pub_raw`/`s.pub_clip` for the slot under the point. A hit on an enabled
toggle, strip, − or + is consumed. Everything else keeps the current behaviour: a click selects
the element. Shift-click always selects.

### Wake-up

`turn` returns `again` while a request is pending, a session is probing, decoding or playing, or a
player drains. The viewer then arms one 8 ms one-shot timer; when it fires it calls `turn`,
requests a display if `redraw`, and re-arms only if `again`. In unattended mode `viewer_service`
calls `turn` instead and no timer exists. `viewer_draw` and `viewer_pointer` arm it after their work.

### 5.1 The Rich editor

`draw_video` paints, in this order: matte, preloaded thumbnail or loaded poster, title and reason,
controls. The strip and the red mark stay as they are.

- **Failure.** When the resident is `.Failed`, one text of two rows in light letters on a dark band:
  `Video unavailable: <file name>` in the title row and below it `mp.error_text(s.failure)` in the
  reason row. Content lower than 36 points shows only the reason. The name is there with a poster
  or a frame too. It is the last path component, at most 255 bytes, cut at a rune boundary; a name
  that cannot be shaped, such as one with a line break, leaves its row without words. `refresh` and
  `start` always set `s.failure` before that state.
- **Title.** `Video`, without a band, when the resident has not failed and neither a poster nor a
  decoded frame (`s.visual.stamp`) exists.
- **Poster by path.** `start` first looks for a preloaded entry. Otherwise, with roots and a non-empty
  poster, it calls `media_access.check` and keeps the returned path in the resident. The Host's one
  `rich_media.Loader` opens at the first accepted path. `turn` polls it while `can_publish` and
  reports `changed` for a result. `needs_turn` is true while a poster is loading, in state `.Live` and
  `.Failed` alike; the mount's `working` already asks it. The picture is kept as a bitmap and
  uploaded at the first draw, fitted with `media_layout.contain` into the content area. It is not
  drawn once a decoded frame exists. A refused or broken poster counts as no poster. Two residents
  with one path may load it twice.
- **Painters.** One text and one image painter in the Host, made at the first text or poster draw and
  bound to `draw.renderer`. Another renderer drops both and the textures first; the bitmaps stay, so
  the poster is uploaded again. A label or poster that cannot be painted is left out: `draw_video`
  still returns true.
- **One owner of the text.** `editor_video` alone paints a failure. The `video_failed` and
  `video_user` fields of `rich_editor.Block_Config`, their branch in `ordered_media` and
  `kit_video_failed` of the workspace, which painted `Video unavailable: <file>` over the slot, are
  removed. `rich_editor.file_name` is public for this caller. A failed movie that is not the mounted
  element shows its text too. `label_videos` stays: it serves a panel without an observer.

Movies in the editor are not confined: that is today's behaviour and the user's own choice of file.

## 6. Ownership and failure paths

| Resource | Owner | Released |
|---|---|---|
| Decoded bitmap and image or poster texture | `ri.Set` in `Blocks` | eviction, new binding, detach |
| Loader worker and requests | `rich_media.Loader` in `Blocks` | request: `drop` when it leaves the view; worker: `close` joins |
| Session, its two threads, frames | `Player` | Dispose, then join in `turn` or `close` |
| Frame texture | `Player` | next frame, Dispose, detach |
| Canvas copies: local | the `replace_source` or `attach` call | any outcome but success; on success moved to staged |
| Canvas copies: staged | `Blocks` | moved to current by `begin`; next committed set; close |
| Canvas copies: current | `Blocks` | the `begin` that promotes a staged set, after its drawing frames; close |
| `drawing_view.Frame` | drawing slot in `Blocks` | next `begin`, detach |
| Editor poster path, request, bitmap | `Resident` | request: `drop` in `revoke`; all: when the resident drains |
| Editor poster texture | `Resident` | the same, `release_renderer`, change of renderer |
| Editor text and image painter | `editor_video.Host` | `release_renderer` for their renderer, change of renderer, `close` |
| Editor loader, poster roots | `editor_video.Host` | `close`, when all residents are Free |
| Text sprites | local to the draw | after encoding; the command buffer retains them |
| Registry host | `Blocks` | `close`; the registry's routes are frozen until then |

- **Refused replacement.** Only the local copies are freed. `b.staged`, `b.current` and the bound
  state are untouched. Native commits synchronously and accepts another call before the next draw,
  so `b.staged` can hold the canvases of a committed document that was not drawn yet.
- **Committed replacement.** Native destroys the old Surface (detach releases its GPU objects). The
  local set then replaces an unconsumed `b.staged`, which nothing has drawn, and the next `begin`
  sees a new triple. `b.current` is not freed here: if native could not release the old Surface it
  still returns `.Committed`, and drawing frames may point into it.
- **Detach.** `Blocks` keeps three separate facts: `attached` (Surface given to `attach`), `bound`
  (the triple of the last `begin`) and `running` (inside `run_viewer`). `detach(s)` releases the GPU
  state and clears `bound` if `s` is the bound Surface, and clears `attached` if `s` is the attached
  one, even when no `begin` ever ran. For any other Surface, such as a discarded staged one, it does
  nothing. `close` is `.Busy` while one of the three is set.
- **`run_viewer`** refuses with `Bad_Config` when `b` is closed, attached or running. It clears
  `running` only when the result is `safe`; otherwise native still holds a Surface that may use `b`.
- **Detach while drawing** cannot happen: `surface_detach` returns `Busy` first.
- **Close during a probe, decode, drain or image load.** `shut`, dispose all, `join_destroy` each
  (bounded by `mp.JOIN_TIMEOUT_MS`), then close the loader, then roots and registry host. A join
  that times out returns `.Busy` and keeps everything a thread can still reach.
- **Out of memory** while preparing one block shows a plain panel in that block only.
- **`open` fails half-way:** release in reverse order, `b` is zero again.
- **Editor renderer.** The renderer must outlive the poster texture and the painters, as it must
  outlive the bridge today: call `release_renderer` before destroying it. That call also releases
  them when no bridge exists, after its Busy checks. The command buffer retains what it uses.
- **Editor close.** `begin_close` and `revoke` drop poster requests. When every resident is Free,
  `close` joins the loader (at most one read and decode), releases painters and roots, detaches the
  observer and clears the Host. A repeated call after an observer error finds them already released.
- **`surface_encode` fails:** drawing frames stay pinned until the next `begin` or `detach`.

## 7. Files

New:

- `odin/document_host/native/block_hooks.odin`: hooks, `surface_set_blocks`, viewer timer.
- `odin/document_blocks/{blocks,view,images,video,canvas,custom,label}.odin`: owner and API;
  binding and `begin`; images and posters; players; canvases; registered elements; text.
- `odin/document_blocks/players/{players.odin,players_test.odin,players.qnt,replay/main.odin}`
- `odin/media_access/{place.odin,check_darwin.odin,place_test.odin,check_test.odin,proofs/Access.lean}`
- `odin/media_label/label.odin`
- `odin/editor_video/{failure.odin,poster_path.odin,failure_test.odin}`: caption and painters; path
  posters; tests
- `odin/editor_video/decisions/{caption.odin,caption_test.odin}`
- `odin/document_blocks/blocks_test.odin`, `tests/document_blocks/{main_test.odin,controls.py}`

Changed, call lines only:

- `editor_video/paint.odin`: signature; one call each for poster and caption. `bindings.odin`: Host
  and Resident fields, parameter, calls in `attach`, `start`, `revoke`, `drain`, `close`.
  `visual.odin`: `needs_turn`, `turn`. `region.odin`: `release_renderer`.
  `decisions/key.odin`: `poster_folder`.
- `rich_editor/panel.odin` and `draw.odin`, `workspace_host/video_pane.odin`: the observer signature
  and its two calls. `workspace_host/video/mount.odin` and `video_pane.odin`: the poster root.
- Argument lists only in `editor_video/bindings_test.odin` and `pdf_bridge/bridge_test.odin`.

- `native/surface.odin`: field; `begin` in `surface_encode` and `surface_encode_view` after the
  argument checks when `s.draw.sequence == 0`; `detach` after the Busy check in `surface_detach`;
  outside `if s.attached`, followed by `s.blocks = {}`;
  `press` in `surface_pointer` on an unshifted Down before the media-slot test (on true clear
  `has_anchor` and return `{consumed = true, redraw = true}`).
- `native/published.odin`: `begin` in `surface_encode_published`, same rule.
- `native/viewer.odin`, `viewer_refresh.odin`, `viewer_silent.odin`: the parameter; hooks and
  `fit = true` before `surface_attach` in `viewer_init` and `replace_stage`; timer stop in
  `viewer_quiesce`; `turn` in `viewer_service`.
- `mise.toml`, `ODIN-PARITY.md`, `ODIN-PACKAGES.md`.

Used unchanged from the main line: `odin/rich_media`, `odin/rich_images`.

Removed after the merge: the second failure text in `rich_editor/{blocks,draw}.odin` and
`workspace_host/rich_tools.odin` (section 5.1). `workspace_host/consumer/rich_tools_test.odin` checks
the new text.

Not touched: `document_pdf`, `viewer_blocks`, `video_pass`, and the rest of `rich_editor` and `workspace_host`.

## 8. Formal work

**Quint, `players.qnt`.** The pool is a state machine with replacement, scrolling, failure, user
demand and close in any order. State: two players, epoch, wanted, closing, the last playable list,
and per player the count of starts and joins. Actions: `replace`, `reconcile` (any subset of four
elements, in order), `want`, `fail`, `drained`, `shut`. Invariant `safe`:

- after `reconcile`, every Live element is playable and of the current epoch;
- no element has two Live players;
- after `replace` or `shut`, nothing is Live; after `shut`, nothing starts;
- for each player `starts - joins` is 1 when it is Live or Draining and 0 when Free.

Directed tests: `scrollAway`, `returnWhileDraining`, `replaceWhileLive`, `wantEvictsOne`,
`failDoesNotRestart`, `closeWhileDraining`. The replay runs the real `players` procedures.

**Lean, `Access.lean`.** Model of `place` on component lists: `clean` drops empty and `.`
components and refuses `..`. Prove: an accepted list contains no empty, `.` or `..` component;
walking it from `root`, where `..` pops, ends at `root ++ accepted`, so the root is a prefix of the
result; and prefix matching on components accepts `src` only if `src = root ++ rest`. `main` in the same
file prints at least 60 rows `roots, src, refusal, root index, rest`; `place_test.odin` compares every
row and checks the row count. The file-system walk is not proved; tests cover it.

The attachment and canvas sets are not modelled: they are three flags and one move per call, and
`attach_without_draw` and `commit_then_refuse` run every branch on the real code.

Nothing else needs a model: `media_playback`, `rich_media`, `drawing_view` and `element_host`
already have theirs, and native allows one outstanding draw.

## 9. Acceptance tests

Expectations are computed from the fixture or copied from the Rust source, never from the
implementation. Pixels come from offscreen readback at 1x and 2x; windows are unattended and hidden.

`odin/document_blocks/players` (4): `eviction_order`, `sticky_while_visible`, `shut_is_final`,
`drained_only_from_draining`.

`odin/media_access` (3)

- `vectors`: all Lean rows.
- `walk`: under `TMPDIR`, with a secret file beside the root: plain file accepted; `../secret`
  `Parent`; link to the secret `Link`; linked directory `Link`; directory and FIFO `Not_A_File`
  (and no hang); missing `Not_Found`; root given through a link accepted.
- `no_roots`: every path is `No_Root`.

`odin/document_blocks` (13)

| Test | Independent expectation |
|---|---|
| `image_pixels` | 2×1 PNG, red then blue, in a 40×40 slot: by aspect ratio 40×20 centred, so (10,20) red, (30,20) blue, (20,4) background |
| `image_fallback_text` | exact `Image unavailable: Cat` as in `blocks.rs`, then the reason, for missing, linked, outside and non-image files; text pixels in the slot; the good image beside them is still drawn |
| `video_plays_and_stops` | clip from `fixture_gen.write_clip` with a quadrant table chosen in the test: after a seek the four quadrant centres match the table within H.264 tolerance 12; after scrolling away `live == 0`, then `draining == 0`, `starts == joins`; back in view it is paused at the stored slot |
| `video_failure_reason` | source whose probe returns `.Unsupported`: `unsupported video` in the text and the poster's solid green in the picture area; without a poster `Video` and the reason; no strip |
| `video_refused_path` | movie outside the root: the wrapped source is never called; reason `outside the allowed folders` |
| `third_video_waits` | three visible videos: two starts; pressing the third disposes the first and starts the third |
| `canvas_document` | one red rectangle 10…30 in world units, camera zoom 1: red at its centre below the bar, not at the mirrored point; after + zoom is 1.2, so the centre 20 moves to 24; the caller's camera is unchanged |
| `canvas_missing_is_empty` | grid only, no error text |
| `custom_results` | Pdf raster of a known colour, one render for two frames, a second after `refresh`; token painter gets the registry's token; missing kind reads `Unsupported element: chart`; every registry error gives text |
| `nothing_blanks` | one document with a failure of each kind and one good image: frame completes, sentinel text line and good image are present |
| `allocation_failures` | fail the n-th main-thread allocation for n = 1… until a frame succeeds without a fault: each frame encodes, close leaves no memory |
| `release_orders` | replace, detach and close, each during image load, probe, decode, drain and an unsettled drawing: at the end `live`, `draining`, `textures`, `drawings` and `requests` are 0 and `starts == joins` |
| `attach_without_draw` | attach, then `surface_destroy` without an encode: `close` returns `.None` and no memory is left; before the destroy it returns `.Busy`; after `surface_detach` the Surface has no hooks and can be attached again; destroying an unrelated Surface changes nothing |

`tests/document_blocks` (4), hidden viewer with a driver

- `viewer_shows_blocks`: only the public API; all four kinds; no forbidden AppKit call
  (`win.unattended_forbidden_count()` unchanged).
- `viewer_replaces_canvases`: a refused update keeps the old canvas colour, a committed one shows
  the new one.
- `commit_then_refuse`: in one driver callback, so without a draw between: version 2 with a green
  canvas is `.Committed`, then version 1 with a blue one is `.Stale`; the next frame is green. The
  same with two commits: the second colour shows. Then a commit with an empty list: an empty canvas.
- `viewer_closes_while_decoding`: `safe`, and `close` returns `.None`.

`odin/editor_video` (5 new, run by `test:inline-video`, which runs the whole package), through a real
panel, `encode_capture` and readback

- `failed_movie_shows_its_reason`: a source whose probe returns `.Unsupported`, at 1x and 2x. The
  reason is exactly `unsupported video`; light text pixels lie in the 18 points above the strip and none
  there while the movie is still probing; the red mark is still drawn. The row above holds
  `Video unavailable: movie.mov` with and without a poster, and there is no text above it. While
  probing, title `Video` without a poster.
- `poster_loaded_from_path`: the 2×1 red and blue PNG in an allowed folder, no preloaded entry:
  first `Video`, after service red left and blue right of the centre, matte above and below. Again
  with a failing movie: poster and reason together. A preloaded entry for the same path wins.
- `poster_outside_is_not_read`: outside path, link, `..`, and no roots: title `Video`, and the
  loader was never opened.
- `poster_release_orders`: undo, reload, `retry`, `release_renderer` and `close`, each while the poster
  loads and after it was drawn: `close` ends with `.None`, no memory is left, and after
  `release_renderer` a second renderer shows the poster again.
- `caption_failure_keeps_frame`: text and poster allocations fail: the frame still encodes and the
  neighbouring text is there.

`odin/editor_video/decisions` (2 new): `caption_rows_fit` (contents 17, 18, 35, 36 and 100 high) and
`poster_folder_cases` (`/a/b.mov` → `/a`, `/b.mov` → empty). `tests/workspace_host/video/native`
`failure_script` gets one more check: the mounted Host has exactly the movie's folder as root.

One run of `release_orders`, `viewer_closes_while_decoding` and `poster_release_orders` with the thread sanitizer.

**Mutation controls** (`controls.py`, each in an isolated copy; the clean copy must pass and the
mutant must fail in the named test):

1. `follow-links`: remove `.NOFOLLOW` in `check_darwin.odin` → `walk`.
2. `allow-parent`: accept `..` in `place.odin` → `vectors`.
3. `keep-offscreen`: skip step 2 of `reconcile` → `video_plays_and_stops`, and the Quint replay.
4. `blank-frame`: return `.Failed` for a failed image → `nothing_blanks`.
5. `silent-failure`: omit the reason → `video_failure_reason`.
6. `leak-texture`: keep the frame texture on Dispose → `release_orders`.
7. `drop-committed`: free `b.staged` on a refused replacement → `commit_then_refuse`.
8. `detach-bound-only`: do not clear `attached` in `detach` → `attach_without_draw`.
9. `editor-silent`: draw no reason in `editor_video/failure.odin` → `failed_movie_shows_its_reason`.
10. `editor-unconfined`: load the document's poster string instead of the checked path →
    `poster_outside_is_not_read`.
11. `editor-nameless`: return an empty file name for a failed movie → `failed_movie_shows_its_reason`.

`main.rich_movie_mounts_on_insert` (`verify:rich-blocks`) checks the text of a missing movie in the
workspace Rich pane: failure `.Path`, words in both rows, none above them.

## 10. The mise task

Add `"verify:document-blocks"` to `[tasks.test]` `depends`, and:

```toml
[tasks."verify:document-blocks"]
description = "Verify document images, video, canvases and registered elements, path confinement, player model and mutation controls"
depends = ["builds:prepare", "build:port-raven"]
env = { MTL_DEBUG_LAYER = "1" }
shell = ".raven/raven builds run -- sh -e -c"
run = '''
set -eu
d="$RAVEN_RUN_DIR"
p=odin/document_blocks
a=odin/media_access
deps=.agents/skills/odin-package-design/scripts/deps.py
python3 -B "$deps" "$p" --require odin/document_host/native --require odin/rich_media --require odin/media_playback --forbid odin/rich_editor --forbid odin/workspace_host --forbid vendor/gekko/gputest --forbid-tests-under odin
python3 -B "$deps" "$p/players" --forbid odin/document_host --forbid odin/media_playback --forbid vendor/gekko --forbid-tests-under odin
python3 -B "$deps" odin/media_label --forbid odin/editor_video --forbid odin/rich_editor --forbid odin/document_host --forbid-tests-under odin
python3 -B "$deps" "$a" --forbid odin/document_host --forbid odin/media_playback --forbid vendor/gekko --forbid-tests-under odin
.raven/raven lean prove "$a/proofs/Access.lean"
mise exec -- lean --run "$a/proofs/Access.lean" >"$d/access.tsv"
test "$(wc -l <"$d/access.tsv")" -ge 60
q=$p/players/players.qnt
.raven/raven quint check "$q"
mkdir -p "$d/traces"
quint test "$q" --match 'Test$' --backend rust --seed=12345 --out-itf "$d/traces/{test}.itf.json"
for name in scrollAway returnWhileDraining replaceWhileLive wantEvictsOne failDoesNotRestart closeWhileDraining; do
  test -s "$d/traces/${name}Test.itf.json"
done
RAVEN_RUNNER="$p/players/replay" .raven/raven quint replay "$d/traces"/*.itf.json
RAVEN_RUNNER="$p/players/replay" .raven/raven quint test "$q" safe 100 60 12345
export DOCUMENT_BLOCKS_VECTORS="$d/access.tsv"
suite() {
  count=$1; log=$2; binary=$3; package=$4; tests=$5; shift 5
  if ! odin build "$package" -build-mode:test "$@" -out:"$binary" >"$log" 2>&1; then cat "$log"; exit 1; fi
  if ! "$binary" -tests:"$tests" >>"$log" 2>&1; then cat "$log"; exit 1; fi
  cat "$log"
  grep -Eq "Finished $count tests? in" "$log"
}
players=document_blocks_players.eviction_order,document_blocks_players.sticky_while_visible,document_blocks_players.shut_is_final,document_blocks_players.drained_only_from_draining
access=media_access.vectors,media_access.walk,media_access.no_roots
owner=document_blocks.image_pixels,document_blocks.image_fallback_text,document_blocks.video_plays_and_stops,document_blocks.video_failure_reason,document_blocks.video_refused_path,document_blocks.third_video_waits,document_blocks.canvas_document,document_blocks.canvas_missing_is_empty,document_blocks.custom_results,document_blocks.nothing_blanks,document_blocks.allocation_failures,document_blocks.release_orders,document_blocks.attach_without_draw
viewer=document_blocks_tests.viewer_shows_blocks,document_blocks_tests.viewer_replaces_canvases,document_blocks_tests.commit_then_refuse,document_blocks_tests.viewer_closes_while_decoding
modes=$(python3 -B scripts/check_modes.py)
for mode in $modes; do
  set -- -collection:emaki=odin -vet -o:$mode -define:ODIN_TEST_THREADS=1 -define:ODIN_TEST_RANDOM_SEED=12345 -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true
  suite 4 "$d/players-$mode.log" "$d/players-$mode" "$p/players" "$players" "$@"
  suite 3 "$d/access-$mode.log" "$d/access-$mode" "$a" "$access" "$@"
  suite 13 "$d/owner-$mode.log" "$d/owner-$mode" "$p" "$owner" "$@"
  suite 4 "$d/viewer-$mode.log" "$d/viewer-$mode" tests/document_blocks "$viewer" "$@" -define:ODIN_TEST_INLINE=true
done
set -- -collection:emaki=odin -debug -o:none -sanitize:thread -define:ODIN_TEST_THREADS=1 -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true
suite 1 "$d/owner-thread.log" "$d/owner-thread" "$p" document_blocks.release_orders "$@"
suite 1 "$d/viewer-thread.log" "$d/viewer-thread" tests/document_blocks document_blocks_tests.viewer_closes_while_decoding "$@" -define:ODIN_TEST_INLINE=true
suite 1 "$d/editor-thread.log" "$d/editor-thread" odin/editor_video editor_video.poster_release_orders "$@" -define:ODIN_TEST_INLINE=true
python3 -B tests/document_blocks/controls.py "$d/controls" "$d/traces"
'''
```

The proof file also holds `main`, so `lean --run` needs no module path. `controls.py` takes its mode from `scripts/check_modes.py`.

## 11. Implementation steps

1. Done by the merge: `odin/rich_media` and `odin/rich_images/pictures.odin` come from the main line.
2. Write `players` and its tests, then `players.qnt` and the replay. Use `odin/viewer_blocks/replay`
   as the pattern. Run the model before going on.
3. Write `Access.lean` with its `main`, then `place.odin`, then `check_darwin.odin` and the tests.
4. Add `block_hooks.odin` and the call lines in native. Run `verify:document-host` and
   `verify:viewer-blocks`; both must pass without a change to their expectations.
5. Write `blocks.odin`, `view.odin` and `label.odin`: open, close, attach, binding, text for every
   kind. `nothing_blanks` can pass from here on.
6. Add images and posters.
7. Add video with the guarded source. Name the owner of each pointer in a `// lifetime:` comment.
   Never hold a pointer into a growing array across a call.
8. Add canvases, then registered elements.
   Then the editor part, in this order: the observer signature (type check), `caption.odin`,
   `failure.odin` with its test, `poster_path.odin` with its tests, the workspace root. Run
   `test:inline-video` and `verify:workspace-video` before going on.
9. Add `run_viewer`, `replace_source` and the viewer timer; then `tests/document_blocks`.
10. Add the mise task and its place in `depends`, then `controls.py`.
11. Add `document_blocks`, `document_blocks/players`, `media_access` and `media_label` to `ODIN-PACKAGES.md`. Update ODIN-PARITY rows as in section 12.
12. Run the type check, `check.py --base 2077cb88…`, `verify:document-host`, `verify:viewer-blocks`,
    `test:inline-video`, `verify:workspace-video`, `test:rich-editor`, `verify:packages`, `verify:suite-tasks`, `verify:check-modes`,
    `verify:safety`, `verify:document-blocks`. Report each with exit status and log path.

Stop and report instead of guessing if native needs an import outside its list, or if a check of an
existing task has to change.

## 12. Parity rows

- **132** gets links to the package, tests and this design, and the text of what works. It stays
  **open** for one item: Rust pans a read-only canvas with the middle button, and the Gekko window
  hooks deliver only the primary button (gap G1).
- **156**: both gaps of the audit are closed, in documents and in the Rich editor: the reason as text
  and a poster by path, checked in `test:inline-video` and `verify:document-blocks`. Say so, and
  that posters open only below an allowed folder, which is stricter than Rust. The row stays **open**
  for what it already names and this slice does not check: reloading one element ID with another
  source at Ended, and native host review. A movie inserted in a Rich pane without the `--video`
  option has no poster root, so its poster is not read; the row says so.

## 13. Gekko gaps

- **G1 Middle button.** `window.Hooks.pointer` has no button (`vendor/gekko/window/types.odin:98`);
  only the lower-level `responder_input` decodes it. Needed: `button` in `Pointer`, delivered for
  other-mouse events.
- **G2 Draw one line of text.** Needed: `text.draw_line(painter, enc, target, logical, pixels, str,
  size, color, origin, clip)`. Until then `odin/media_label` repeats the five Gekko calls of
  `rich_editor/blocks.odin` `draw_label_line`. Bukko calls `text.line_init` directly in at least
  `canvas_view`, `library_window` and `reader_window`.
- **G3 Open below a directory without links.** Similar code in `odin/document_file/file.odin:400`,
  `odin/file_editor/files_darwin.odin`, Bukko's `demo`, `chat_attachments` and
  `workspace_schema/access`, and now `odin/media_access`. Not low-level graphics, but one shared package would do.
- **G4 Not a gap, not used:** `window.Waker` could replace the 8 ms timer if `media_playback` and
  `rich_media` could signal it. Both would need a new callback.
- Duplicated inside Emaki: the play and pause marks in `editor_video/paint.odin` and here (private
  there); label, canvas and raster drawing in `rich_editor/blocks.odin` and here.

## 14. Left open

- Containers other than MOV and MP4: with the owner.
- The workspace Document pane and `document_pdf` do not use `Blocks` yet; `attach` is what they need.
- Editor posters outside the folder of the `--video` movie; movies in the editor are not confined.
- Middle-button pan (G1), the check-to-open race (section 4.4), direct native frames without a copy,
  VoiceOver for blocks.
- A visible video beyond the second needs a click to get a player.

## 15. Answers to the first design review

All three findings were checked against the code and are right.

1. **Editor failure part.** `editor_video/paint.odin:31` draws only a mark and `poster.odin:13` takes only
   preloaded cells. Added in sections 4.6, 5.1, 6, 7, 9 and 12. `draw_video` had no target texture,
   and both `gtext.emit_draws` and `gimg.emit_draws` need one, so the observer signature changes. The
   review's `access.text` case does not occur there: only posters are confined in the editor, and a
   refused poster counts as none.
2. **Replacement before a draw.** `viewer_refresh.odin` `replace_stage` commits synchronously, and
   `viewer_source.admit` does not wait for a draw. Copies are now local until `.Committed` (4.2, 6).
   They are staged, not promoted at once, because `.Committed` is also returned when the old Surface
   could not be released.
3. **Attach without a draw.** `attached` and `bound` are now separate (6). `surface_detach` also clears
   the Surface's hooks: otherwise `close` could succeed while a Surface that can be attached again
   still pointed at `b`.
