#+build darwin
package page_images

// deck_darwin.odin: an ordered, immutable set of encoded images exposed as a concurrent
// page.Page_Source, with replaceable OCR text snapshots.
//
// Lifetime: the host stops new calls and joins in-flight readers, writers and renderers
// before deck_destroy. Leases acquired earlier stay valid until released: each snapshot is
// reference counted and frees itself with its own stored allocator. The deck mutex guards
// only the slot pointers; building, freeing and every foreign call happen outside it.

import "base:runtime"
import "core:sync"
import "../page"

@(private)
Page_Entry :: struct {
	path:   string, // owned copy, never normalized
	bytes:  []u8, // owned encoded file contents, read once at open
	width:  u32, // displayed (orientation applied)
	height: u32,
	slot:   ^Snapshot, // nil = no OCR; guarded by the deck mutex
}

@(private)
Deck_State :: struct {
	allocator: runtime.Allocator,
	mutex:     sync.Mutex,
	pages:     []Page_Entry,
	id:        u64,
}

// A unique handle. The zero value is invalid.
Deck :: struct {
	state: ^Deck_State,
}

@(private)
state_free :: proc(st: ^Deck_State) {
	a := st.allocator
	for &p in st.pages {
		snapshot_drop(p.slot)
		p.slot = nil
		delete(p.bytes, a)
		delete(p.path, a)
	}
	delete(st.pages, a)
	free(st, a)
}

// Open an ordered deck. Paths are borrowed for the call only. Duplicate paths are allowed
// and an empty list is a valid empty deck.
deck_open :: proc(paths: []string, allocator := context.allocator) -> (deck: Deck, err: Error) {
	if len(paths) > MAX_PAGES {
		return {}, error_res(.Overflow)
	}
	total := u64(0)
	for p, i in paths {
		if len(p) == 0 {
			return {}, error_status(.Invalid_Path, i)
		}
		for j in 0 ..< len(p) {
			if p[j] == 0 {
				return {}, error_status(.Invalid_Path, i)
			}
		}
		if len(p) > MAX_PATH_BYTES || !capacity_ok(total, u64(len(p)), MAX_PATHS_TOTAL) {
			return {}, error_res(.Overflow, i)
		}
		total += u64(len(p))
	}
	st, se := new(Deck_State, allocator)
	if se != .None {
		return {}, error_res(page.resource_from_alloc(se))
	}
	st.allocator = allocator
	pages, pe := make([]Page_Entry, len(paths), allocator)
	if pe != .None {
		free(st, allocator)
		return {}, error_res(page.resource_from_alloc(pe))
	}
	st.pages = pages
	st.id = path_key(paths)
	encoded := u64(0)
	for p, i in paths {
		clone, cres := clone_text(p, allocator)
		if cres != .None {
			state_free(st)
			return {}, error_res(cres, i)
		}
		st.pages[i].path = clone
		data, rerr := read_file(p, MAX_ENCODED_TOTAL - encoded, allocator)
		if !error_is_ok(rerr) {
			state_free(st)
			e := rerr
			e.index = i
			return {}, e
		}
		st.pages[i].bytes = data
		encoded += u64(len(data))
		w, h, perr := probe_image(data)
		if !error_is_ok(perr) {
			state_free(st)
			e := perr
			e.index = i
			return {}, e
		}
		st.pages[i].width = w
		st.pages[i].height = h
	}
	return Deck{state = st}, error_ok()
}

// Release the deck. Detaches slot references; leases that are still held keep their
// snapshots alive. Tolerates a zero handle and clears it.
deck_destroy :: proc(deck: ^Deck) {
	if deck.state != nil {
		state_free(deck.state)
	}
	deck^ = {}
}

// Stable path-derived identity (a key, not a content hash).
deck_id :: proc(deck: Deck) -> u64 {
	if deck.state == nil {
		return 0
	}
	return deck.state.id
}

// Publish a text layer for a page from a recognition result. The view is only borrowed.
// A failed attachment leaves the slot and every lease untouched.
deck_attach_ocr :: proc(deck: Deck, index: u32, view: Ocr_View) -> Error {
	st := deck.state
	if st == nil {
		return error_status(.Invalid_Deck)
	}
	if int(index) >= len(st.pages) {
		return error_status(.Bad_Page, int(index))
	}
	if e := ocr_validate(view); !error_is_ok(e) {
		return e
	}
	entry := &st.pages[index]
	if view.page_width != entry.width || view.page_height != entry.height {
		return error_status(.Dimension_Mismatch, int(index))
	}
	snap, res := snapshot_build(view, st.allocator)
	if res != .None {
		return error_res(res, int(index))
	}
	sync.mutex_lock(&st.mutex)
	old := entry.slot
	entry.slot = snap
	sync.mutex_unlock(&st.mutex)
	snapshot_drop(old)
	return error_ok()
}

// ---------------------------------------------------------------------------
// Page_Source callbacks

@(private)
deck_table := page.Page_Source_Table {
	source_id     = cb_source_id,
	page_count    = cb_page_count,
	page_meta     = cb_page_meta,
	text_layer    = cb_text_layer,
	image_regions = cb_image_regions,
	render        = cb_render,
}

// A borrowed source over the deck. A zero deck yields a zero source (nil table).
deck_source :: proc(deck: Deck) -> page.Page_Source {
	if deck.state == nil {
		return {}
	}
	return page.Page_Source{state = deck.state, table = &deck_table}
}

@(private = "file")
cb_source_id :: proc(state: rawptr) -> u64 {
	return (^Deck_State)(state).id
}

@(private = "file")
cb_page_count :: proc(state: rawptr) -> u32 {
	return u32(len((^Deck_State)(state).pages))
}

@(private = "file")
cb_page_meta :: proc(state: rawptr, p: u32) -> (page.Page_Meta, bool) {
	st := (^Deck_State)(state)
	if int(p) >= len(st.pages) {
		return {}, false
	}
	entry := &st.pages[p]
	sync.mutex_lock(&st.mutex)
	has := entry.slot != nil
	sync.mutex_unlock(&st.mutex)
	return page.Page_Meta{width = f32(entry.width), height = f32(entry.height), kind = page.source_kind_scanned(has)}, true
}

@(private = "file")
cb_text_layer :: proc(state: rawptr, p: u32, _: runtime.Allocator) -> (page.Text_Layer_Lease, bool, page.Resource_Error) {
	st := (^Deck_State)(state)
	if int(p) >= len(st.pages) {
		return {}, false, .None
	}
	entry := &st.pages[p]
	sync.mutex_lock(&st.mutex)
	snap := entry.slot
	retained := true
	if snap != nil {
		retained = refs_retain(&snap.refs) // before unlocking: the slot still holds its reference
	}
	sync.mutex_unlock(&st.mutex)
	if snap == nil {
		return {}, false, .None
	}
	if !retained {
		return {}, false, .Overflow
	}
	return snapshot_lease(snap), true, .None
}

@(private = "file")
cb_image_regions :: proc(_: rawptr, _: u32, _: runtime.Allocator) -> (page.Image_Region_Lease, page.Resource_Error) {
	return {}, .None
}

@(private = "file")
cb_render :: proc(state: rawptr, p, w, h: u32, cancel: ^page.Cancel_Token, allocator: runtime.Allocator) -> (page.Rgba_Bitmap, page.Render_Error, page.Resource_Error) {
	st := (^Deck_State)(state)
	valid := int(p) < len(st.pages)
	bytes: []u8
	dw, dh: u32
	if valid {
		bytes = st.pages[p].bytes
		dw = st.pages[p].width
		dh = st.pages[p].height
	}
	return render_page(bytes, dw, dh, valid, w, h, cancel, allocator)
}
