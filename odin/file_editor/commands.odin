package file_editor

// Vim keys, pasted prompt text and Ex commands. The engine reports an Ex command as a
// name and its arguments exactly as the Vim prompt split them. A trailing bang is part
// of the name there, so it is split off privately here. Neither vim nor editor changes.

import "core:strings"
import "core:unicode/utf8"
import ed "../editor"

@(private)
split_bang :: proc(name: string) -> (base: string, bang: bool) {
	if len(name) > 1 && name[len(name) - 1] == '!' {
		return name[:len(name) - 1], true
	}
	return name, false
}

@(private)
run_vim_key :: proc(s: ^Session, key: string, ctrl: bool) -> Outcome {
	consumed, ex, has_ex, err := ed.engine_handle_vim_key(s.engine, key, ctrl)
	if err != .None {
		return failed(.Invalid_Utf8 if err == .Invalid_Utf8 else .Engine)
	}
	if has_ex {
		// The strings borrow controller storage that a document replacement frees.
		name, nerr := strings.clone(ex.name, s.allocator)
		if nerr != nil {
			return failed(.Allocation)
		}
		defer delete(name, s.allocator)
		args, aerr := strings.clone(ex.args, s.allocator)
		if aerr != nil {
			return failed(.Allocation)
		}
		defer delete(args, s.allocator)
		return run_ex(s, name, args)
	}
	return Outcome{kind = .Handled if consumed else .Ignored, status = s.status}
}

// run_paste delivers pasted text. An open Vim prompt receives one single-rune key per
// scalar in order, because the prompt accepts nothing larger.
@(private)
run_paste :: proc(s: ^Session, text: string) -> Outcome {
	if !utf8.valid_string(text) {
		return failed(.Invalid_Utf8)
	}
	if ed.engine_vim_enabled(s.engine) {
		snap, _ := ed.engine_vim_snapshot(s.engine)
		if snap.has_prompt {
			for r in text {
				buf, n := utf8.encode_rune(r)
				_, _, has_ex, err := ed.engine_handle_vim_key(s.engine, string(buf[:n]), false)
				if err != .None {
					return failed(.Engine)
				}
				if has_ex {
					return failed(.Engine) // a single scalar cannot submit a prompt
				}
			}
			return done("Pasted")
		}
		if !ed.engine_allows_text_input(s.engine) {
			return Outcome{kind = .Ignored, status = s.status}
		}
	}
	if ed.engine_is_read_only(s.engine) {
		return failed(.Read_Only)
	}
	if _, err := ed.engine_paste_text(s.engine, text); err != .None {
		return failed(.Engine)
	}
	return done("Pasted")
}

@(private)
run_ex :: proc(s: ^Session, raw_name, args: string) -> Outcome {
	name, bang := split_bang(raw_name)
	switch name {
	case "w", "write":
		if bang {
			return Outcome{kind = .Unsupported, status = "Unsupported Ex command"}
		}
		if len(args) == 0 {
			return run_save(s, .Save, "")
		}
		return run_save(s, .Save_As, basename(args))
	case "saveas", "sav":
		if bang || len(args) == 0 {
			return Outcome{kind = .Unsupported, status = "Unsupported Ex command"}
		}
		return run_save(s, .Save_As, basename(args))
	case "wq", "x":
		if s.pending.active {
			return failed(.Busy)
		}
		out := run_save(s, .Save_As, basename(args)) if len(args) > 0 else run_save(s, .Save, "")
		if out.kind == .Done && !ed.engine_is_dirty(s.engine) {
			s.closed = true
			out.close = .Approved
		}
		return out
	case "q", "quit":
		return run_close(s, bang)
	case "e", "edit":
		if s.pending.active {
			return failed(.Busy)
		}
		if len(args) > 0 {
			return run_open_named(s, args)
		}
		return run_open(s)
	}
	return Outcome{kind = .Unsupported, status = "Unsupported Ex command"}
}
