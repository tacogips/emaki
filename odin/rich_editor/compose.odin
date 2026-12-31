#+build darwin
package rich_editor

// IME composition over an isolated preview owner.
//
// Gekko cancel restores the original text, while rc.unmark_text retains it and rc.replace_ime
// would record every update as its own history entry. The committed owner is therefore never
// touched while composing: marks are applied to a preview built from the committed text and
// store. Acceptance replaces the original interval by the final payload once (one undoable
// edit), cancellation discards the preview. This is a deliberate difference from the
// per-update history of the Rust host.
//
// `comp.ins` is the whole inserted interval of the preview (the replacement of `comp.orig`);
// the preview's own mark may be a sub-range of it after an explicit replacement inside the
// interval, exactly like the mark of a gekko/ime session.

import "core:strings"
import rc "../rich_commands"
import document "../document"

@(private)
begin_preview :: proc(p: ^Panel) -> Error {
	if e := rc.init(&p.preview, rc.text(&p.cmds), &p.cmds.store, p.allocator); e != .None {
		return command_error(e)
	}
	rc.set_selection(&p.preview, rc.selection(&p.cmds))
	return .None
}

// cancel_preview drops the preview and reports the boundary. The committed owner was never
// touched, so this restores the original exactly.
@(private)
cancel_preview :: proc(p: ^Panel, r: ^Result) {
	discard_preview(p)
	// selection_changed is left to the callers' directed endpoint comparison: a cancel that
	// restores the very same endpoints reports no selection change.
	r.input_changed = true
	r.redraw = true
	p.reveal = true
}

// finish_at ends the active composition with the replacement committed once and a caret at the
// preview offset `at`, the endpoint gekko/ime reports after an empty mark.
@(private)
finish_at :: proc(p: ^Panel, r: ^Result, at: uint) -> Error {
	caret := p.comp.orig.from + (at - p.comp.ins.from)
	if err := accept_composition(p, r, false); err != .None {
		return err
	}
	rc.set_selection(&p.cmds, document.selection_cursor(caret))
	return .None
}

// commit_payload replaces `orig` of the committed owner by `payload` in one history edit.
// A refused unmark keeps the original and its preview available for retry.
@(private)
commit_payload :: proc(
	p: ^Panel,
	payload: string,
	orig: document.Range,
	psel: document.Selection,
	keep_selection: bool,
	r: ^Result,
	take := false, // `payload` is already allocated in p.allocator and is released here
) -> Error {
	// The payload may alias the preview text that is about to be freed: copy first.
	owned := payload
	if !take {
		cloned, aerr := strings.clone(payload, p.allocator)
		if aerr != nil {
			return .Allocation
		}
		owned = cloned
	}
	defer delete(owned, p.allocator)
	base := rc.text(&p.cmds)
	if base[orig.from:orig.to] == owned {
		cancel_preview(p, r)
		if keep_selection {rc.set_selection(&p.cmds, document.selection_cursor(orig.to))}
		return .None
	}
	target := rc.Optional_Range{true, rc.bytes_range_to_utf16(base, orig)}
	applied, err := rc.replace_ime(&p.cmds, target, owned, .Commit)
	if err != .None || !applied {
		if take {cancel_preview(p, r)}
		return command_error(err) if err != .None else .Command
	}
	cancel_preview(p, r)
	if keep_selection {
		rc.set_selection(&p.cmds, psel)
	}
	r.changed = true
	return .None
}

// accept_composition replaces the original interval of the committed owner by the preview
// payload in one history edit. The preview survives a refusal.
@(private)
accept_composition :: proc(p: ^Panel, r: ^Result, keep_selection: bool) -> Error {
	if !p.comp.active {
		return .None
	}
	ptext := rc.text(&p.preview)
	psel := rc.selection(&p.preview)
	return commit_payload(p, ptext[p.comp.ins.from:p.comp.ins.to], p.comp.orig, psel, keep_selection, r)
}

@(private)
start_mark :: proc(p: ^Panel, ev: Event, r: ^Result) -> Error {
	text := rc.text(&p.cmds)
	requested := ev.target.value if ev.target.present else rc.selected_text_range(&p.cmds)
	b := rc.utf16_range_to_bytes(text, requested)
	a := b.from
	e := max(b.to, a)
	if a == e && len(ev.text) == 0 {
		// An empty mark of an empty interval composes nothing; an explicit target still places
		// the caret at its start like the gekko session does.
		if ev.target.present {
			want := document.selection_cursor(a)
			if rc.selection(&p.cmds) != want {
				rc.set_selection(&p.cmds, want)
				p.has_pref = false
				r.selection_changed = true
				r.redraw = true
				p.reveal = true
			}
		}
		return .None
	}
	if err := begin_preview(p); err != .None {
		return err
	}
	applied, err := rc.replace_ime(&p.preview, rc.Optional_Range{true, requested}, ev.text, .Mark, ev.relative)
	if err != .None || !applied {
		rc.destroy(&p.preview)
		return command_error(err) if err != .None else .Command
	}
	p.comp = Composition {
		active = true,
		orig   = document.Range{a, e},
		ins    = document.Range{a, a + uint(len(ev.text))},
	}
	p.serial += 1
	r.input_changed = true
	r.selection_changed = true
	r.redraw = true
	p.reveal = true
	if len(ev.text) == 0 {
		return finish_at(p, r, a)
	}
	return .None
}

// splice_payload builds the new payload when an explicit replacement lies inside the interval.
// The result is allocated in the panel allocator with a checked allocation; the caller owns it.
@(private)
splice_payload :: proc(p: ^Panel, ta, te: uint, value: string) -> (string, Error) {
	ptext := rc.text(&p.preview)
	cur := ptext[p.comp.ins.from:p.comp.ins.to]
	ia := ta - p.comp.ins.from
	ie := te - p.comp.ins.from
	joined, err := strings.concatenate({cur[:ia], value, cur[ie:]}, p.allocator)
	if err != nil {
		return "", .Allocation
	}
	return joined, .None
}

// replacement_bytes resolves an event target (explicit, else the active mark, else the
// selection) in the preview document, flooring interior positions.
@(private)
replacement_bytes :: proc(p: ^Panel, target: rc.Optional_Range) -> (ta, te: uint) {
	pt := rc.text(&p.preview)
	units: rc.UTF16_Range
	if target.present {
		units = target.value
	} else if m := rc.marked_text_range(&p.preview); m.present {
		units = m.value
	} else {
		sel := rc.selection(&p.preview)
		return document.selection_from(sel), document.selection_to(sel)
	}
	tb := rc.utf16_range_to_bytes(pt, units)
	return tb.from, max(tb.to, tb.from)
}

@(private)
inside_interval :: proc(p: ^Panel, ta, te: uint) -> bool {
	return ta >= p.comp.ins.from && te <= p.comp.ins.to
}

// A mark inside the inserted interval, explicit or implicit (the active mark): apply it to the
// preview so the preview mark tracks only the new text, as in gekko/ime, while `ins` stays the
// whole replacement of the original interval. An empty payload ends the composition.
@(private)
mark_inside :: proc(p: ^Panel, ta, te: uint, ev: Event, r: ^Result) -> Error {
	n := uint(len(ev.text))
	if n == 0 && ta == te {
		return finish_at(p, r, ta)
	}
	units := rc.bytes_range_to_utf16(rc.text(&p.preview), document.Range{ta, te})
	applied, err := rc.replace_ime(&p.preview, rc.Optional_Range{true, units}, ev.text, .Mark, ev.relative)
	if err != .None || !applied {
		return command_error(err) if err != .None else .Command
	}
	p.comp.ins.to = p.comp.ins.to - (te - ta) + n
	r.input_changed = true
	r.selection_changed = true
	r.redraw = true
	p.reveal = true
	if n == 0 {
		return finish_at(p, r, ta)
	}
	return .None
}

@(private)
ime_mark :: proc(p: ^Panel, ev: Event, r: ^Result) -> Error {
	if p.comp.active {
		ta, te := replacement_bytes(p, ev.target)
		if inside_interval(p, ta, te) {
			return mark_inside(p, ta, te, ev, r)
		}
		// Beyond the interval: end the old composition first, then apply the request in the
		// now-current document.
		if err := accept_composition(p, r, true); err != .None {
			return err
		}
	}
	return start_mark(p, ev, r)
}

@(private)
ime_commit :: proc(p: ^Panel, ev: Event, r: ^Result) -> Error {
	if p.comp.active {
		ta, te := replacement_bytes(p, ev.target)
		if inside_interval(p, ta, te) {
			// The final payload replaces the whole original interval exactly once.
			payload, serr := splice_payload(p, ta, te, ev.text)
			if serr != .None {
				cancel_preview(p, r) // the original document is kept
				return serr
			}
			// The caret follows the inserted text, as the gekko session places it.
			caret := p.comp.orig.from + (ta - p.comp.ins.from) + uint(len(ev.text))
			if err := commit_payload(p, payload, p.comp.orig, rc.selection(&p.preview), false, r, true); err != .None {
				return err
			}
			rc.set_selection(&p.cmds, document.selection_cursor(caret))
			return .None
		}
		if err := accept_composition(p, r, true); err != .None {
			return err
		}
	}
	applied, err := rc.replace_ime(&p.cmds, ev.target, ev.text, .Commit)
	if err != .None {
		return command_error(err)
	}
	if applied {
		r.changed = true
		r.input_changed = true
		r.selection_changed = true
		p.reveal = true
	}
	return .None if applied else .Command
}

@(private)
ime_cancel :: proc(p: ^Panel, r: ^Result) {
	if !p.comp.active {
		return
	}
	cancel_preview(p, r)
}
