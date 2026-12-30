#+build darwin
package emaki_diagram_window

// Headless construction of a host. A headless host runs the production hooks, lifecycle
// and document owners with no AppKit window and (unless the caller adds a renderer) no
// Metal resources. The JSONL command driver, the replay drivers and the tests use it.

import "base:runtime"
import window "../../vendor/gekko/window"

HEADLESS_METRICS :: window.Metrics {
	width    = 400,
	height   = 300,
	scale    = 1,
	pixel_w  = 400,
	pixel_h  = 300,
	revision = 1,
}

// A fresh Host with no owners, or an error with nothing allocated. The caller owns the
// result, opens a document into it and releases it with host_free, also after a failed or
// partial open. The Host keeps a stable address and remembers allocator for that release.
host_make :: proc(read_only: bool, allocator := context.allocator) -> (h: ^Host, err: runtime.Allocator_Error) {
	made := new(Host, allocator) or_return
	if made == nil {
		return nil, .Out_Of_Memory
	}
	made.ctx = context
	made.ctx.allocator = allocator
	made.allocator = allocator
	made.headless = true
	made.quiet = true
	made.read_only = read_only
	made.fs.dirfd = -1
	return made, nil
}

// Destroys the owners and releases the Host made by host_make, unless it is pinned.
host_free :: proc(h: ^Host) {
	// A pinned Host stays allocated: a completion block still points into it. Its owner
	// releases it, with this call, after every obligation has settled.
	if h.leaked {
		return
	}
	host_destroy(h)
	if h.leaked {
		return
	}
	free(h, h.allocator)
}
