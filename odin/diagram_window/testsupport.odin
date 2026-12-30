#+build darwin
package emaki_diagram_window

// Fixture opener shared by the package tests and the replay drivers.

// A headless host over JSONL text with valid metrics delivered through the resize hook.
host_make_open :: proc(source: string, read_only: bool) -> (h: ^Host, ok: bool) {
	made, err := host_make(read_only)
	if err != nil {
		return nil, false
	}
	if !host_open_document(made, source, "test") {
		host_free(made)
		return nil, false
	}
	host_resize(nil, made, HEADLESS_METRICS)
	return made, true
}
