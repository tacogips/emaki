#+build darwin
package emaki_diagram_window

// Construction helpers for headless hosts, shared by the package tests and the replay
// driver. A headless host runs the production hooks, lifecycle and document owners with no
// AppKit window and (unless the caller adds a renderer) no Metal resources.

import window "../../vendor/gekko/window"

HEADLESS_METRICS :: window.Metrics {
	width    = 400,
	height   = 300,
	scale    = 1,
	pixel_w  = 400,
	pixel_h  = 300,
	revision = 1,
}

// A fresh Host with no owners. The caller opens a document and later calls host_destroy
// and free.
host_make :: proc(read_only: bool) -> ^Host {
	h := new(Host)
	h.ctx = context
	h.allocator = context.allocator
	h.headless = true
	h.quiet = true
	h.read_only = read_only
	h.fs.dirfd = -1
	return h
}

// A headless host over JSONL text with valid metrics delivered through the resize hook.
host_make_open :: proc(source: string, read_only: bool) -> (h: ^Host, ok: bool) {
	h = host_make(read_only)
	if !host_open_document(h, source, "test") {
		host_destroy(h)
		free(h, h.allocator)
		return nil, false
	}
	host_resize(nil, h, HEADLESS_METRICS)
	return h, true
}

host_free :: proc(h: ^Host) {
	host_destroy(h)
	free(h, h.allocator)
}
