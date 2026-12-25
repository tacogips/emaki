#+build darwin
package rich_layout

// Surface publication over a Plan (layout.rs SurfaceState invalidate, frame
// and is_current, and the revision-checked block_text of the code and rich
// editors). The counter and flag live on the Plan. Successful builds and
// candidate publication share the checked commit. See frame-design.md.

import "core:strings"

// Frame owns its targets independently of the Plan that produced it. Holding
// one gives no authority to read current text.
Frame :: struct {
	revision:  u64,
	targets:   []Target,
	allocator: A,
}

// invalidate revokes freshness without freeing data, resetting the counter or
// evicting shapes. view stays readable. Only a successful publication restores it.
invalidate :: proc(p: ^Plan) {
	if p != nil {
		p.invalidated = true
	}
}

// current_revision returns the published stamp if the plan is current for
// `live`.
current_revision :: proc(p: ^Plan, live: Inputs) -> (u64, bool) {
	if !is_current(p, live) {
		return 0, false
	}
	return p.revision, true
}

is_revision_current :: proc(p: ^Plan, revision: u64, live: Inputs) -> bool {
	return is_current(p, live) && p.revision == revision
}

// next_line returns the end of the logical line starting at `from`, excluding
// LF, and whether another line follows (an LF at the end adds an empty line).
@(private)
next_line :: proc(text: string, from: uint) -> (to: uint, more: bool) {
	if found := strings.index_byte(text[from:], '\n'); found >= 0 {
		return from + uint(found), true
	}
	return uint(len(text)), false
}

// plan_frame lists the targets of the current publication. A block is a
// logical line: its id is the zero-based line index and run bytes are relative
// to the line start. Absence is not an error and a current plan may have no
// targets. Release a present frame with frame_destroy.
plan_frame :: proc(p: ^Plan, live: Inputs, a: A) -> (out: Frame, present: bool, err: Error) {
	if a.procedure == nil {
		return {}, false, .Invalid_Data
	}
	if !is_current(p, live) {
		return {}, false, .None
	}
	published := p.data.view
	// lifetime: the retained table belongs to the plan and is only read here.
	blocks := p.data.measures.lines[:]
	// lifetime: an uncached or synthetic plan has no table; this one is local.
	scanned: []Block_Ref
	defer free_slice(scanned, a)
	if !p.data.measures.complete {
		scanned_ok: bool
		scanned, scanned_ok = alloc_slice(Block_Ref, strings.count(published.text, "\n") + 1, a)
		if !scanned_ok {
			return {}, false, .Out_Of_Memory
		}
		from: uint
		for &block, line in scanned {
			block = Block_Ref{u64(line), from}
			to, _ := next_line(published.text, from)
			when ODIN_TEST {p.audit_scanned += int(to - from) + 1}
			from = to + 1
		}
		blocks = scanned
	}
	targets, target_err := snapshot_to_targets(published.visible, published.media, blocks, a)
	if target_err != .None {
		return {}, false, target_err
	}
	return Frame{p.revision, targets, a}, true, .None
}

frame_destroy :: proc(f: ^Frame) {
	if f == nil {
		return
	}
	free_slice(f.targets, f.allocator)
	f^ = {}
}

// line_text returns line `id` without its LF if `revision` is still current.
// The string borrows the Plan like view does.
line_text :: proc(p: ^Plan, live: Inputs, revision: u64, id: u64) -> (string, bool) {
	if !is_revision_current(p, revision, live) {
		return "", false
	}
	body := p.data.view.text
	if m := &p.data.measures; m.complete {
		if id >= u64(len(m.lines)) {
			return "", false
		}
		index := int(id)
		to := uint(len(body))
		if index + 1 < len(m.lines) {
			to = m.lines[index + 1].start - 1
		}
		return body[m.lines[index].start:to], true
	}
	from, line: uint
	for {
		to, more := next_line(body, from)
		when ODIN_TEST {p.audit_scanned += int(to - from) + 1}
		if u64(line) == id {
			return body[from:to], true
		}
		if !more {
			return "", false
		}
		from = to + 1
		line += 1
	}
}

// revision_ime_bounds is the surface-local ime_bounds of a byte range for one
// publication. Window origin and UTF-16 conversion stay in ime_bounds_window.
revision_ime_bounds :: proc(p: ^Plan, live: Inputs, revision: u64, bytes: R) -> (IRect, bool) {
	if !is_revision_current(p, revision, live) {
		return {}, false
	}
	return ime_bounds(p.data.ime_rows[:], p.data.view.inputs.viewport, bytes)
}
