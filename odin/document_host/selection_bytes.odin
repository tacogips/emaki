package document_host

import "../document"
import dv "../document_view"

// Preserve selection direction and exact byte boundaries for rich layout.
// No platform UTF-16 conversion or substring search is needed.
selection_bytes :: proc(h: ^Host) -> (document.Selection, bool) {
	if h == nil || h.s == nil {
		return {}, false
	}
	return dv.selection(&h.s.view)
}
