package rich_commands

// In-memory canvas pool and JSON persistence. The pool keeps live canvases
// beside the rich store; save writes only canvases that a current Canvas
// element references, in pool order, and load installs every decoded drawing.

import "base:runtime"
import document "../document"
import rich "../rich"
import codec "../rich_codec"
import drawing "../drawing"

@(private)
persist_error :: proc(code: codec.Error) -> codec.Persist_Error {
	msg: string
	switch code {
	case .None:
		msg = ""
	case .Syntax, .Schema:
		msg = "invalid document"
	case .Invalid_Utf8:
		msg = codec.MSG_INVALID_UTF8
	case .Invalid_Data:
		msg = codec.MSG_INVALID_DATA
	case .Limit_Exceeded:
		msg = codec.MSG_LIMIT
	case .Overflow:
		msg = codec.MSG_OVERFLOW
	case .Out_Of_Memory:
		msg = codec.MSG_OOM
	}
	return codec.Persist_Error{code = code, message = msg}
}

@(private)
persist_from_error :: proc(e: Error) -> codec.Persist_Error {
	switch e {
	case .None:
		return persist_error(.None)
	case .Invalid_Utf8:
		return persist_error(.Invalid_Utf8)
	case .Invalid_Data, .Id_Exhausted:
		return persist_error(.Invalid_Data)
	case .Overflow:
		return persist_error(.Overflow)
	case .Out_Of_Memory:
		return persist_error(.Out_Of_Memory)
	}
	return persist_error(.Invalid_Data)
}

// Deep-restores ID, title, camera and ordered shapes (not tool state or edit
// history) into a zero destination.
@(private)
restore_canvas :: proc(dst: ^drawing.Canvas_Doc, src: ^drawing.Canvas_Doc, allocator: runtime.Allocator) -> Error {
	derr, _ := drawing.canvas_restore(dst, src.id, src.title, src.camera, drawing.shapes(src), allocator)
	return from_drawing(derr)
}

// append_canvas adds a deep copy of the supplied drawing to the pool. Repeated
// canvas IDs are kept in insertion order. The pool is never purged by undo,
// redo, anchor removal or save, and attachment has no command history.
append_canvas :: proc(c: ^Rich_Commands, canvas: ^drawing.Canvas_Doc) -> Error {
	check(c)
	copy_doc: drawing.Canvas_Doc
	if e := restore_canvas(&copy_doc, canvas, c.allocator); e != .None {
		return e
	}
	if rerr := reserve(&c.pool, len(c.pool) + 1); rerr != nil {
		drawing.canvas_destroy(&copy_doc)
		return .Out_Of_Memory
	}
	append(&c.pool, copy_doc)
	return .None
}

// Work of the save paths, in element, pool and canvas visits and index operations. Tests bound it.
@(thread_local)
save_work: int

note_save_work :: proc "contextless" () {
	when ODIN_TEST {save_work += 1}
}

// The canvas ids that some element references, indexed once for a save. The caller deletes the
// map, which is empty and unallocated on failure.
referenced_canvases :: proc(elements: []rich.Rich_Element, allocator: runtime.Allocator) -> (ids: map[u64]bool, ok: bool) {
	ids.allocator = allocator
	for item in elements {
		note_save_work()
		if media, is_canvas := item.media.(rich.Canvas); is_canvas {
			note_save_work()
			// Reserving does not keep a map from growing, so every insertion is checked.
			if _, value, _, err := runtime.map_entry(&ids, media.canvas_id); err != nil {
				delete(ids)
				return {}, false
			} else {
				value^ = true
			}
		}
	}
	return ids, true
}

// load_json decodes into a temporary envelope, restores a fresh store and fresh
// owned drawings, then commits text, store, pool, selection, composition,
// revision and both histories together as at init. Codec errors are returned
// verbatim; later validation failures map to .Invalid_Data and resource errors
// to their codec equivalents. The controller is unchanged on any error.
load_json :: proc(c: ^Rich_Commands, input: string) -> codec.Persist_Error {
	check(c)
	env: codec.Doc_Envelope
	defer codec.destroy(&env)
	if perr := codec.decode(&env, input, c.allocator); perr.code != .None {
		return perr
	}
	wire := codec.view(&env)

	fresh_doc: document.Document
	defer document.document_destroy(&fresh_doc)
	if e := document.document_init(&fresh_doc, wire.text, c.allocator); e != .None {
		return persist_from_error(from_doc(e))
	}
	fresh_store: rich.Rich_Store
	defer rich.store_destroy(&fresh_store)
	rich.store_init(&fresh_store, c.allocator)
	if e := codec.restore_store(&fresh_store, &env); e != .None {
		return persist_from_error(from_rich(e))
	}
	fresh_pool, merr := make([dynamic]drawing.Canvas_Doc, 0, len(wire.canvases), c.allocator)
	if merr != nil {
		return persist_error(.Out_Of_Memory)
	}
	defer destroy_pool(&fresh_pool)
	for i in 0 ..< len(wire.canvases) {
		item: drawing.Canvas_Doc
		if e := restore_canvas(&item, &wire.canvases[i], c.allocator); e != .None {
			return persist_from_error(e)
		}
		append(&fresh_pool, item)
	}
	fresh_core: document.History
	defer document.history_destroy(&fresh_core)
	document.history_init(&fresh_core, document.history_budget(&c.core), c.allocator)

	// Commit: nothing below can fail. The deferred destroys release the old
	// state, which now lives in the temporaries.
	document.document_swap_contents(&c.doc, &fresh_doc)
	c.store, fresh_store = fresh_store, c.store
	c.pool, fresh_pool = fresh_pool, c.pool
	c.core, fresh_core = fresh_core, c.core
	clear_stack(&c.undos)
	clear_stack(&c.redos)
	c.selection = {}
	c.mark = {}
	c.revision = 0
	return persist_error(.None)
}

// to_json encodes the current text and store with doc_format "rich" and no
// language. Each pool row appears once, in pool order, iff some current Canvas
// element references its ID. dst (zero or live) is replaced only on success;
// release it with codec.encoded_destroy. No per-edit serialization exists:
// this is the only encoder call.
to_json :: proc(c: ^Rich_Commands, dst: ^codec.Encoded, allocator := context.allocator) -> codec.Persist_Error {
	check(c)
	picked, merr := make([dynamic]drawing.Canvas_Doc, 0, len(c.pool), allocator)
	if merr != nil {
		return persist_error(.Out_Of_Memory)
	}
	defer delete(picked) // frees only the borrowed header array
	referenced, ok := referenced_canvases(rich.elements(&c.store), allocator)
	if !ok {
		return persist_error(.Out_Of_Memory)
	}
	defer delete(referenced)
	for &item in c.pool {
		note_save_work()
		note_save_work()
		if item.id in referenced {
			append(&picked, item) // within the capacity reserved above
		}
	}
	view := codec.Doc_View {
		doc_format = "rich",
		text       = document.document_text(&c.doc),
		spans      = rich.spans(&c.store),
		blocks     = rich.blocks(&c.store),
		elements   = rich.elements(&c.store),
		canvases   = picked[:],
	}
	return codec.encode(dst, view, allocator)
}
