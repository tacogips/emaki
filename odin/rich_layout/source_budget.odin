#+build darwin
package rich_layout

import tc "../text_cache"

SOURCE_CACHE_MIN :: 2 * 1024 * 1024
SOURCE_CACHE_MAX :: 64 * 1024 * 1024
SOURCE_CACHE_PER_BYTE :: 384

source_budget :: proc "contextless" (bytes: int) -> u64 {
	if bytes > SOURCE_CACHE_MAX / SOURCE_CACHE_PER_BYTE {return SOURCE_CACHE_MAX}
	return u64(max(SOURCE_CACHE_MIN, max(bytes, 0) * SOURCE_CACHE_PER_BYTE))
}

// Grows an enabled cache in a live workspace.
workspace_raise_budget :: proc(w: ^Workspace, budget: u64) {
	if w != nil && w.ready {tc.raise_budget(&w.cache, budget)}
}
