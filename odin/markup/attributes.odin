package markup

// Djot attribute sets: `{.class #id key=value key="value" %comment%}`. The sets
// themselves are not shown. Only the id of a set before a heading is used.
// proofs/Verified.lean proves that at any byte at most three scans started at
// different braces are still alive, so rejected sets cost linear work in total.

Attr_State :: enum u8 {Start, Space, Comment, Name_First, Name, Key, Value_First, Quoted, Escape, Rest, Done, Invalid}

@(private)
attr_name :: #force_inline proc "contextless" (c: u8) -> bool {
	return (c >= '0' && c <= '9') || (c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') || c == ':' || c == '_' || c == '-'
}

// One step of the recognizer. Done and Invalid are final.
attr_step :: proc "contextless" (s: Attr_State, c: u8) -> Attr_State {
	space := c == ' ' || (c >= '\t' && c <= '\r' && c != '\v')
	switch s {
	case .Start:
		return .Space if c == '{' else .Invalid
	case .Space:
		switch {
		case c == '}': return .Done
		case c == '.' || c == '#': return .Name_First
		case c == '%': return .Comment
		case attr_name(c): return .Key
		case space: return .Space
		}
	case .Comment:
		return .Space if c == '%' else .Done if c == '}' else .Comment
	case .Name_First:
		return .Name if attr_name(c) else .Invalid
	case .Name:
		return .Name if attr_name(c) else .Space if space else .Done if c == '}' else .Invalid
	case .Key:
		return .Key if attr_name(c) else .Value_First if c == '=' else .Invalid
	case .Value_First:
		return .Name if attr_name(c) else .Quoted if c == '"' else .Invalid
	case .Quoted:
		return .Space if c == '"' else .Rest if c == '\n' else .Escape if c == '\\' else .Quoted
	case .Escape:
		return .Rest if c == '\n' else .Quoted
	case .Rest: // after a line break a backslash is ordinary
		return .Space if c == '"' else .Rest
	case .Done, .Invalid:
	}
	return .Invalid
}

// The end of the adjacent valid sets that start at `from`, or `from`. `empty`
// tells that they hold no element at all.
@(private)
attr_sets :: proc(p: ^Parser, s: string, from: int) -> (end: int, empty: bool) {
	end, empty = from, true
	for end < len(s) && s[end] == '{' {
		state := Attr_State.Start
		some := false
		j := end
		for j < len(s) && state != .Done && state != .Invalid {
			state = attr_step(state, s[j])
			some ||= state == .Name_First || state == .Key || state == .Comment
			j += 1
		}
		p.st.stats.probes += j - end
		if state != .Done {
			return
		}
		end, empty = j, empty && !some
	}
	return
}

// Whether a trimmed line is exactly one set.
@(private)
attr_line :: proc(p: ^Parser, s: string) -> bool {
	state := Attr_State.Start
	j := 0
	for j < len(s) && state != .Done && state != .Invalid {
		state = attr_step(state, s[j])
		j += 1
	}
	p.st.stats.probes += j
	return state == .Done && j == len(s)
}

// The raw value of the last id in one valid set.
@(private)
attr_id :: proc "contextless" (s: string) -> (id: string, ok: bool) {
	state := Attr_State.Start
	key, lo := 0, 0
	want := false
	for i in 0 ..< len(s) {
		next := attr_step(state, s[i])
		#partial switch state {
		case .Space:
			key, lo = i, i + 1
			want = s[i] == '#'
		case .Key:
			if s[i] == '=' {
				want = s[key:i] == "id"
			}
		case .Value_First:
			lo = i + 1 if s[i] == '"' else i
		case .Name, .Quoted, .Rest:
			if want && (next == .Space || next == .Done) {
				id, ok = s[lo:i], true
			}
		}
		state = next
	}
	return
}

// Attribute lines waiting for the next block. The position belongs to a block
// that directly follows in the same container. The id lasts until a blank line
// or any block that is not a heading or a definition, as in jotdown.
@(private)
Pending :: struct {
	on:       bool,
	qd:       int,
	lo, line: int,
	id:       string,
	has_id:   bool,
}

@(private)
attributes_line :: proc(p: ^Parser, ln: Line, ind, qd, open_lo: int, text: string) {
	flush_group(p)
	pop_frames(p, ind)
	if !p.attrs.on || p.attrs.qd != qd {
		p.attrs.on, p.attrs.qd, p.attrs.lo, p.attrs.line = true, qd, open_lo, ln.no
	}
	if id, ok := attr_id(text); ok {
		p.attrs.id, p.attrs.has_id = id, true
	}
}

// Start of the block at (lo, line), moved to its attribute lines.
@(private)
attr_start :: proc(p: ^Parser, qd, lo, line: int) -> (int, int) {
	if p.attrs.on && p.attrs.qd == qd {
		return p.attrs.lo, p.attrs.line
	}
	return lo, line
}

@(private)
forget_id :: proc(p: ^Parser) {
	p.attrs.id, p.attrs.has_id = "", false
}
