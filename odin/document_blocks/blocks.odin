#+build darwin
// Package document_blocks draws every element of a read-only document without callbacks:
// images and posters from allowed folders, video, canvases and registered elements, with
// readable text where one cannot be shown. Blocks owns every image, poster, player, canvas
// copy, custom raster and drawing frame; a Surface only borrows the hooks. Main thread
// only, except for the loader worker and the playback session threads.
package document_blocks

import "base:runtime"
import "core:strings"
import pl "./players"
import native "../document_host/native"
import dh "../document_host"
import d "../drawing"
import dv "../drawing_view"
import eh "../element_host"
import fb "../ffmpeg_source/fallback"
import ma "../media_access"
import mp "../media_playback"
import "../media_playback/platform"
import ri "../rich_images"
import rm "../rich_media"
import win "../../vendor/gekko/window"
import gpu "../../vendor/gekko/gpu"
import gimg "../../vendor/gekko/images"
import paths "../../vendor/gekko/paths"
import rich "../rich"
import gtext "../../vendor/gekko/text"

MAX_ROOTS :: ma.MAX_ROOTS

Error :: enum u8 {None, Invalid, Busy, Root, Out_Of_Memory, Registry, Thread}

// Draws element_host Token results; a nil draw shows the label.
Token_Painter :: struct {
	user: rawptr,
	draw: proc(user: rawptr, request: ^native.Block_Request, token: u64) -> bool,
}

Config :: struct {
	roots:      []string,     // absolute directories; copied. The first resolves relative paths
	registry:   ^eh.Registry, // borrowed until close; nil: all custom elements show a label
	tokens:     Token_Painter,
	source:     mp.Source, // zero: platform and FFmpeg in software mode. Must yield RGBA frames
	labeled:    proc(user: rawptr, id: u64, text: string), // optional; text valid for the call
	label_user: rawptr,
	allocator:  runtime.Allocator, // must be safe to use from several threads
}

// The wrapped video source: a document path reaches the real source only after
// media_access accepted it on the worker.
@(private)
Guard :: struct {
	source:    mp.Source,
	roots:     ^ma.Roots, // unchanged while any player is not Free
	allocator: runtime.Allocator,
}

@(private)
Canvas_Set :: [dynamic]^d.Canvas_Doc

// One picture source, shared by images and posters with the same document string.
@(private)
Source :: struct {
	src:       string, // owned
	path:      string, // owned; accepted by media_access
	key:       u64,
	refusal:   ma.Refusal,
	reason:    ri.Reason,
	requested: bool, // the loader holds a request
	ready:     bool, // bitmap below waits for adoption
	slot:      u64, // ri slot id of this view, zero when not drawn
	seen:      bool,
	bitmap:    Bitmap,
}

@(private)
Video_Record :: struct {
	id:       u64,
	src:      string, // owned
	refusal:  ma.Refusal,
	failure:  mp.Error,
	position: u64, // shown slot when the player was disposed
	visible:  bool,
}

@(private)
Player :: struct {
	element:     u64,
	store_ready: bool,
	initialized: bool,
	store:       rich.Rich_Store, // lifetime: owns the element the session is bound to
	session:     mp.Session,
	texture:     ^gpu.Texture,
	width:       int,
	height:      int,
	resume:      bool, // seek to the recorded position once the clip is known
	resume_slot: u64,
	state:       u8, // last seen playback state, for redraw
	position:    u64,
}

@(private)
Drawing :: struct {
	frame:      dv.Frame,
	submission: dv.Submission,
}

@(private)
Raster :: struct {
	id:                 u64,
	width, height:      u32,
	crop_x, crop_y:     u32,
	bm_width, bm_height: u32,
	texture:            ^gpu.Texture,
}

// Zero value is closed. Keep the address stable from open to close.
Blocks :: struct {
	self:      ^Blocks,
	allocator: runtime.Allocator,
	roots:     ma.Roots,
	registry:  ^eh.Registry,
	host:      eh.Host,
	has_host:  bool,
	reported:  bool,
	rev:       u64,
	tokens:    Token_Painter,
	labeled:   proc(user: rawptr, id: u64, text: string),
	label_user: rawptr,
	movies:    fb.Fallback,
	guard:     Guard,
	guarded:   mp.Source,
	loader:    rm.Loader,

	attached:  ^native.Surface, // given to attach, borrowed
	surface:   ^native.Surface, // bound by the last begin, borrowed
	bound:     bool,
	lifetime:  u64,
	epoch:     u64,
	running:   bool,

	pan: Canvas_Pan,
	current:   Canvas_Set,
	staged:    Maybe(Canvas_Set),

	sources:   [dynamic]^Source,
	keys:      u64,
	images:    ri.Set,
	videos:    [dynamic]^Video_Record,
	pool:      pl.Pool,
	players:   [pl.MAX_PLAYERS]Player,
	drawings:  [dynamic]^Drawing,
	rasters:   [dynamic]Raster,

	renderer:  ^gpu.Renderer, // of the three lazy painters
	text:      gtext.Painter,
	paths:     paths.Painter,
	pixels:    gimg.Painter,

	starts, joins, uploads, released: u64,
}

Stats :: struct {
	live, draining, textures, drawings, requests: int,
	starts, joins, uploads, released:            u64,
}

stats :: proc(b: ^Blocks) -> Stats {
	if b == nil || b.self != b {return {}}
	s := Stats{starts = b.starts, joins = b.joins, uploads = b.uploads + b.images.uploads, released = b.released}
	for x in b.pool.players {
		#partial switch x.phase {
		case .Live:
			s.live += 1
		case .Draining:
			s.draining += 1
		}
	}
	for &p in b.players {
		if p.texture != nil {s.textures += 1}
	}
	for r in b.rasters {
		if r.texture != nil {s.textures += 1}
	}
	for &item in b.images.items {
		if item.texture != nil {s.textures += 1}
	}
	s.drawings = len(b.drawings)
	c := rm.counts(&b.loader)
	s.requests = c.queued + c.loading + c.ready
	return s
}

// Leaves b zero on error.
open :: proc(b: ^Blocks, config: Config) -> Error {
	if b == nil || b.self != nil {return .Invalid}
	if config.allocator.procedure == nil {return .Invalid}
	source := config.source
	if source == {} {source = platform.source(.Software)}
	if !mp.source_valid(source) {return .Invalid}
	b^ = {
		allocator = config.allocator,
		registry  = config.registry,
		tokens    = config.tokens,
		labeled   = config.labeled,
		label_user = config.label_user,
	}
	switch ma.roots_init(&b.roots, config.roots, config.allocator) {
	case .None:
	case .Out_Of_Memory:
		b^ = {}
		return .Out_Of_Memory
	case .Empty, .Too_Long, .Invalid, .Parent, .Outside, .No_Root, .Not_Found, .Link, .Not_A_File, .Unreadable:
		b^ = {}
		return .Root
	}
	if config.source == {} && len(config.roots) > 0 {
		switch fb.init(&b.movies, {folders = config.roots, mode = .Software, allocator = config.allocator}) {
		case .None:
			// lifetime: b owns movies until all guarded sessions have joined.
			source = fb.source(&b.movies)
		case .Out_Of_Memory:
			ma.roots_destroy(&b.roots)
			b^ = {}
			return .Out_Of_Memory
		case .Invalid, .Folder:
			// The existing document guard still confines native playback.
		}
	}
	if b.registry != nil {
		host, e := eh.open(b.registry)
		if e != .None {
			fb.destroy(&b.movies)
			ma.roots_destroy(&b.roots)
			b^ = {}
			return .Out_Of_Memory if e == .Out_Of_Memory else .Registry
		}
		b.host, b.has_host = host, true
	}
	if !rm.open(&b.loader, config.allocator) {
		if b.has_host {_ = eh.release(b.registry, b.host)}
		fb.destroy(&b.movies)
		ma.roots_destroy(&b.roots)
		b^ = {}
		return .Thread
	}
	// lifetime: guard and roots live in b until every player is Free
	b.guard = {source, &b.roots, config.allocator}
	b.guarded = {&b.guard, guard_probe, guard_open}
	a := config.allocator
	b.current.allocator = a
	b.sources.allocator = a
	b.videos.allocator = a
	b.drawings.allocator = a
	b.rasters.allocator = a
	b.self = b
	return .None
}

// .Busy: attached, bound, in run_viewer, or a decoder did not join; retry.
close :: proc(b: ^Blocks) -> Error {
	if b == nil || b.self == nil {return .None}
	if b.self != b {return .Invalid}
	if b.attached != nil || b.bound || b.running {return .Busy}
	effects := pl.shut(&b.pool)
	apply(b, effects)
	if !join_all(b) {return .Busy}
	fb.destroy(&b.movies)
	drop_view(b)
	rm.close(&b.loader)
	release_gpu(b)
	free_canvases(b, &b.current)
	if staged, ok := b.staged.?; ok {
		staged := staged
		free_canvases(b, &staged)
		delete(staged)
		b.staged = nil
	}
	delete(b.current)
	delete(b.sources)
	delete(b.videos)
	delete(b.drawings)
	delete(b.rasters)
	if b.has_host {
		e := eh.release(b.registry, b.host)
		assert(e == .None || e == .Stale || e == .Closed)
	}
	ma.roots_destroy(&b.roots)
	b^ = {}
	return .None
}

@(private)
free_canvases :: proc(b: ^Blocks, set: ^Canvas_Set) {
	for c in set {
		d.canvas_destroy(c)
		free(c, b.allocator)
	}
	clear(set)
}

// A deep copy of the caller's canvases. Empty on failure.
@(private)
copy_canvases :: proc(b: ^Blocks, canvases: []d.Canvas_Doc) -> (out: Canvas_Set, ok: bool) {
	set := Canvas_Set{}
	set.allocator = b.allocator
	if reserve(&set, len(canvases)) != nil {return {}, false}
	for &source in canvases {
		c, err := new(d.Canvas_Doc, b.allocator)
		if err != nil {
			free_canvases(b, &set)
			delete(set)
			return {}, false
		}
		e, _ := d.canvas_restore(c, source.id, source.title, source.camera, d.shapes(&source), b.allocator)
		if e != .None {
			free(c, b.allocator)
			free_canvases(b, &set)
			delete(set)
			return {}, false
		}
		append(&set, c) // reserved above
	}
	return set, true
}

@(private)
install_staged :: proc(b: ^Blocks, set: Canvas_Set) {
	if old, ok := b.staged.?; ok {
		old := old
		free_canvases(b, &old)
		delete(old)
	}
	b.staged = set
}

// For an embedder that owns a Surface. Call between surface_init and surface_attach.
// The canvases are deep-copied. .Busy while another Surface is attached or run_viewer is
// active. An error leaves b unattached and s without hooks.
attach :: proc(b: ^Blocks, s: ^native.Surface, canvases: []d.Canvas_Doc) -> Error {
	if b == nil || b.self != b || s == nil {return .Invalid}
	if b.running || (b.attached != nil && b.attached != s) {return .Busy}
	set, ok := copy_canvases(b, canvases)
	if !ok {return .Out_Of_Memory}
	if native.surface_set_blocks(s, hooks(b)) != .None {
		free_canvases(b, &set)
		delete(set)
		return .Invalid
	}
	b.attached = s
	install_staged(b, set)
	return .None
}

hooks :: proc(b: ^Blocks) -> native.Block_Hooks {
	return {
		user = b,
		providers = {image = image_provider, video = video_provider, canvas = canvas_provider, custom = custom_provider},
		begin = hook_begin,
		detach = hook_detach,
		press = hook_press,
		pan = hook_pan, pinch = hook_pinch,
		turn = hook_turn,
	}
}

run_viewer :: proc(control: ^native.Viewer_Source, b: ^Blocks, initial: native.Viewer_Update,
                   canvases: []d.Canvas_Doc, window: win.Config, sink: dh.Copy_Sink = {},
                   strokes: native.Lasso_Sink = {}, retain_lasso := false,
                   driver: native.Unattended_Driver = {}) -> native.Viewer_Result {
	if control == nil {return {safe = true, window = {failure = .Bad_Config}}}
	return run_viewer_with(control, b, initial, canvases, window,
	                       {sink = sink, strokes = strokes, retain_lasso = retain_lasso, driver = driver})
}

run_viewer_with :: proc(control: ^native.Viewer_Source, b: ^Blocks, initial: native.Viewer_Update,
                        canvases: []d.Canvas_Doc, window: win.Config, o: native.Viewer_Options) -> native.Viewer_Result {
	refused: native.Viewer_Result
	refused.safe = true
	refused.window.failure = .Bad_Config
	if b == nil || b.self != b || b.running || b.attached != nil || o.blocks != {} {return refused}
	set, ok := copy_canvases(b, canvases)
	if !ok {return refused}
	install_staged(b, set)
	b.running = true
	options := o
	options.blocks = hooks(b)
	result := native.run_viewer_with(control, initial, window, options)
	// An unsafe result means native still holds a Surface that may use b.
	if result.safe {b.running = false}
	return result
}

// Canvases reach b only with a .Committed update; any other outcome changes nothing in b.
replace_source :: proc(control: ^native.Viewer_Source, b: ^Blocks, update: native.Viewer_Update,
                       canvases: []d.Canvas_Doc) -> (native.Replace_Outcome, u64) {
	if b == nil || b.self != b {return .Bad_Control, 0}
	set, ok := copy_canvases(b, canvases)
	if !ok {return .Out_Of_Memory, 0}
	outcome, version := native.replace_source(control, update)
	if outcome == .Committed {
		install_staged(b, set)
	} else {
		free_canvases(b, &set)
		delete(set)
	}
	return outcome, version
}

// Forget a cached custom raster; the next draw asks again.
refresh :: proc(b: ^Blocks, id: u64) {
	if b == nil || b.self != b {return}
	for i := len(b.rasters) - 1; i >= 0; i -= 1 {
		if b.rasters[i].id == id {drop_raster(b, i)}
	}
}

@(private)
clone :: proc(b: ^Blocks, s: string) -> (string, bool) {
	out, err := strings.clone(s, b.allocator)
	return out, err == nil
}
