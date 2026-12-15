#+build darwin
#+test
package rich_editor

// Independent differential and boundary tests. The oracles below are written from the rules in
// design.md and share no code with offsets.odin or rich_commands: they walk runes with the
// language's own string iteration and enumerate every request exhaustively on small corpora.

import "core:strings"
import "core:testing"
import rc "../rich_commands"

DIFF_CORPUS :: [?]string{"", "a", "😀", "A😀日", "éx", "\n\n", "日本\n😀😀x\n", "\n日", "x\n"}

// Every scalar boundary as (byte offset, unit offset), counted by plain rune iteration.
Boundary :: struct {
	byte_off, unit_off: uint,
}

oracle_boundaries :: proc(text: string) -> []Boundary {
	out := make([dynamic]Boundary, 0, len(text) + 1, context.temp_allocator)
	units: uint
	for r, i in text {
		append(&out, Boundary{uint(i), units})
		units += 2 if r >= 0x10000 else 1
	}
	append(&out, Boundary{uint(len(text)), units})
	return out[:]
}

oracle_is_unit_boundary :: proc(bs: []Boundary, u: uint) -> bool {
	for b in bs {
		if b.unit_off == u {
			return true
		}
	}
	return false
}

// Greatest boundary whose unit offset is at or below the request.
oracle_floor_units :: proc(bs: []Boundary, u: uint) -> Boundary {
	best := bs[0]
	for b in bs {
		if b.unit_off <= u {
			best = b
		}
	}
	return best
}

// Greatest boundary whose byte offset is at or below the request.
oracle_floor_bytes :: proc(bs: []Boundary, off: uint) -> Boundary {
	best := bs[0]
	for b in bs {
		if b.byte_off <= off {
			best = b
		}
	}
	return best
}

@(test)
native_range_exhaustive_differential :: proc(tt: ^testing.T) {
	for text in DIFF_CORPUS {
		bs := oracle_boundaries(text)
		total := bs[len(bs) - 1].unit_off
		for loc in uint(0) ..= total + 2 {
			for length in uint(0) ..= total + 3 {
				end := loc + length
				want: Range_Error
				switch {
				case end > total:
					want = .Bounds
				case !oracle_is_unit_boundary(bs, loc) || !oracle_is_unit_boundary(bs, end):
					want = .Cut
				}
				got, err := checked_native_range(text, loc, length)
				if !testing.expectf(tt, err == want, "text %q loc %d len %d: got %v want %v", text, loc, length, err, want) {
					return
				}
				if want == .None {
					testing.expect_value(tt, got, rc.UTF16_Range{loc, end})
				}
			}
		}
	}
}

@(test)
native_range_arithmetic_extremes :: proc(tt: ^testing.T) {
	text := "A😀日"
	// NSNotFound wins over every length, including one that would wrap.
	for length in ([?]uint{0, 1, max(uint)}) {
		_, err := checked_native_range(text, NOT_FOUND, length)
		testing.expect_value(tt, err, Range_Error.Missing)
	}
	// Exactly representable neighbours of the wrap edge.
	_, err := checked_native_range(text, max(uint), 0)
	testing.expect_value(tt, err, Range_Error.Bounds)
	_, err = checked_native_range(text, max(uint), 1)
	testing.expect_value(tt, err, Range_Error.Wrap)
	_, err = checked_native_range(text, 0, max(uint))
	testing.expect_value(tt, err, Range_Error.Bounds)
	_, err = checked_native_range(text, 1, max(uint))
	testing.expect_value(tt, err, Range_Error.Wrap)
	// An empty request at the end is valid.
	r, err2 := checked_native_range(text, 4, 0)
	testing.expect_value(tt, err2, Range_Error.None)
	testing.expect_value(tt, r, rc.UTF16_Range{4, 4})
}

@(test)
conversions_floor_like_the_oracle :: proc(tt: ^testing.T) {
	for text in DIFF_CORPUS {
		bs := oracle_boundaries(text)
		total := bs[len(bs) - 1].unit_off
		for u in uint(0) ..= total + 3 {
			want := oracle_floor_units(bs, u)
			got := rc.utf16_to_byte(text, u)
			testing.expectf(tt, got == want.byte_off, "text %q units %d: byte %d want %d", text, u, got, want.byte_off)
		}
		for b in uint(0) ..= uint(len(text)) + 3 {
			want := oracle_floor_bytes(bs, b)
			got := rc.byte_to_utf16(text, b)
			testing.expectf(tt, got == want.unit_off, "text %q byte %d: units %d want %d", text, b, got, want.unit_off)
		}
		// Idempotent endpoint normalisation: converting a normalised value changes nothing.
		for u in uint(0) ..= total + 3 {
			once := rc.byte_to_utf16(text, rc.utf16_to_byte(text, u))
			twice := rc.byte_to_utf16(text, rc.utf16_to_byte(text, once))
			testing.expect_value(tt, twice, once)
		}
		testing.expect_value(tt, rc.utf16_to_byte(text, max(uint)), uint(len(text)))
		testing.expect_value(tt, rc.byte_to_utf16(text, max(uint)), total)
		testing.expect_value(tt, utf16_length(text), total)
	}
}

// The line containing byte `h`, found by scanning for LF independently of project().
oracle_line :: proc(text: string, head: uint) -> (from, to: uint) {
	h := min(head, uint(len(text)))
	for h > 0 && h < uint(len(text)) && (text[h] & 0xC0) == 0x80 {
		h -= 1
	}
	from, to = h, h
	for i := int(h) - 1; i >= 0; i -= 1 {
		if text[i] == '\n' {
			break
		}
		from = uint(i)
	}
	for i := int(h); i < len(text); i += 1 {
		if text[i] == '\n' {
			break
		}
		to = uint(i) + 1
	}
	return
}

@(test)
projection_matches_line_oracle_for_every_head :: proc(tt: ^testing.T) {
	for text in DIFF_CORPUS {
		bs := oracle_boundaries(text)
		for head in uint(0) ..= uint(len(text)) + 2 {
			p := project(text, head)
			wf, wt := oracle_line(text, head)
			if !testing.expectf(tt, p.from == wf && p.to == wt, "text %q head %d: [%d,%d) want [%d,%d)", text, head, p.from, p.to, wf, wt) {
				return
			}
			testing.expect_value(tt, p.base, p.from)
			testing.expect(tt, !strings.contains_rune(projection_text(text, p), '\n'), "segment has no LF")
			testing.expect(tt, oracle_floor_bytes(bs, p.from).byte_off == p.from, "from is a scalar boundary")
			testing.expect(tt, oracle_floor_bytes(bs, p.to).byte_off == p.to, "to is a scalar boundary")
			// Every representable offset round trips; every other one is rejected.
			for off in uint(0) ..= uint(len(text)) + 1 {
				local, ok := document_to_local(p, off)
				testing.expect_value(tt, ok, off >= p.from && off <= p.to)
				if ok {
					back, ok2 := local_to_document(p, local)
					testing.expect(tt, ok2 && back == off, "inverse")
				}
			}
		}
	}
}

@(test)
projection_window_clamps_on_scalar_boundaries :: proc(tt: ^testing.T) {
	text := strings.repeat("日", 60000) // 180000 bytes, one line
	defer delete(text)
	for head in ([?]uint{0, 3, 90000, 90001, 90002, 179999, 180000}) {
		p := project(text, head)
		testing.expectf(tt, p.to - p.from <= 2 * PROJECTION_WINDOW, "head %d: window %d", head, p.to - p.from)
		testing.expectf(tt, p.from % 3 == 0 && p.to % 3 == 0, "head %d: cuts %d %d", head, p.from, p.to)
		floored := head - head % 3
		testing.expectf(tt, p.from <= floored && floored <= p.to, "head %d inside [%d,%d)", head, p.from, p.to)
		// The projected text must be valid UTF-8 made only of whole scalars.
		seg := projection_text(text, p)
		for r in seg {
			if !testing.expect(tt, r == '日', "whole scalars only") {
				break
			}
		}
		testing.expect_value(tt, uint(len(seg)) % 3, 0)
	}
}

// Select-all then replace, against the oracle concatenation. Covers every corpus entry as both
// the original and the replacement, so prefix/suffix and surrogate arithmetic are exercised.
@(test)
replace_all_matches_oracle_and_undo_restores :: proc(tt: ^testing.T) {
	for original in DIFF_CORPUS {
		for replacement in ([?]string{"", "x", "😀", "日本\n"}) {
			f: Fixture
			if !fixture_init(tt, &f, original) {return}
			dispatch(&f.p, key("a", {.Command}))
			a, h := endpoints(&f)
			testing.expect_value(tt, a, 0)
			testing.expect_value(tt, h, uint(len(original)))
			r := dispatch(&f.p, Event{kind = .Insert, text = replacement})
			testing.expect_value(tt, r.err, Error.None)
			testing.expectf(tt, panel_text(&f) == replacement, "%q -> %q got %q", original, replacement, panel_text(&f))
			testing.expect_value(tt, length_utf16(&f.p), utf16_length(replacement))
			_, head := endpoints(&f)
			testing.expect_value(tt, head, uint(len(replacement)))
			// Undo (bounded) restores the original; redo restores the replacement.
			for _ in 0 ..< 3 {
				dispatch(&f.p, key("z", {.Command}))
			}
			testing.expectf(tt, panel_text(&f) == original, "undo of %q -> %q gave %q", original, replacement, panel_text(&f))
			for _ in 0 ..< 3 {
				dispatch(&f.p, key("z", {.Command, .Shift}))
			}
			if original != replacement {
				testing.expectf(tt, panel_text(&f) == replacement, "redo of %q -> %q gave %q", original, replacement, panel_text(&f))
			}
			fixture_destroy(tt, &f)
		}
	}
}

// Boundary behaviour of directional deletion at both document edges, over every corpus text.
@(test)
edge_deletion_never_changes_text_at_limits :: proc(tt: ^testing.T) {
	for text in DIFF_CORPUS {
		f: Fixture
		if !fixture_init(tt, &f, text) {return}
		set_sel(&f, 0, 0)
		r := dispatch(&f.p, key("backspace"))
		testing.expect_value(tt, r.err, Error.None)
		testing.expectf(tt, panel_text(&f) == text, "backspace at start of %q changed text", text)
		set_sel(&f, uint(len(text)), uint(len(text)))
		r = dispatch(&f.p, key("delete"))
		testing.expect_value(tt, r.err, Error.None)
		testing.expectf(tt, panel_text(&f) == text, "delete at end of %q changed text", text)
		fixture_destroy(tt, &f)
	}
}

// Moving the head with an out-of-range native-style selection never leaves a non-boundary.
@(test)
selection_events_clamp_to_scalar_boundaries :: proc(tt: ^testing.T) {
	text := "A😀日"
	bs := oracle_boundaries(text)
	f: Fixture
	if !fixture_init(tt, &f, text) {return}
	defer fixture_destroy(tt, &f)
	for from in uint(0) ..= 6 {
		for to in uint(0) ..= 6 {
			r := dispatch(&f.p, Event{kind = .Select, target = rc.Optional_Range{true, rc.UTF16_Range{from, to}}})
			testing.expect_value(tt, r.err, Error.None)
			a, h := endpoints(&f)
			testing.expectf(tt, oracle_floor_bytes(bs, a).byte_off == a, "anchor %d for (%d,%d)", a, from, to)
			testing.expectf(tt, oracle_floor_bytes(bs, h).byte_off == h, "head %d for (%d,%d)", h, from, to)
			// Direction is preserved: reversed requests stay reversed unless both floor together.
			wa := oracle_floor_units(bs, from).byte_off
			wh := oracle_floor_units(bs, to).byte_off
			testing.expectf(tt, a == wa && h == wh, "(%d,%d) -> (%d,%d) want (%d,%d)", from, to, a, h, wa, wh)
		}
	}
}
