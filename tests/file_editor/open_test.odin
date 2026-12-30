#+test
#+build darwin
package file_editor_tests

import "base:runtime"
import "core:strings"
import "core:testing"
import ed "../../odin/editor"
import fe "../../odin/file_editor"
import hl "../../odin/highlight"
import fx "fixture"

restart :: proc(t: ^testing.T, w: ^World, argv: []string) -> bool {
	if w.up {
		fe.session_destroy(&w.s)
		w.up = false
	}
	return start(t, w, argv)
}

// Expected values come from the pinned Rust tests (cli_arguments, round_trip, utf8_round_trip,
// invalid_utf8, missing_file) and the launch checks of scripts/smoke.mjs, not from the code.
@(test)
initial_selection_follows_the_original_cli_rules :: proc(t: ^testing.T) {
	w: World
	if !world_begin(t, &w) {return}
	defer world_end(&w)
	fx.mkdir(w.root, "rel")
	fx.put(w.root, "rel/x.txt", "hello\nworld\n")
	fx.put(w.root, "x.txt", "root\n")
	fx.put(w.root, "a.txt", "a\n")
	fx.put(w.root, "b.txt", "b\n")
	fx.put(w.root, "bad.bin", "\xff\xfe\x41")

	if !restart(t, &w, {"bin", "rel/x.txt"}) {return}
	rel, bound := fe.session_path(&w.s)
	testing.expect(t, bound)
	testing.expect_value(t, rel, "rel/x.txt")
	testing.expect_value(t, text_of(&w), "hello\nworld\n")
	testing.expect_value(t, fe.session_initial_path(&w.s), path_of(&w, "rel/x.txt"))
	testing.expect_value(t, fe.session_title(&w.s), "x.txt — emaki")
	testing.expect(t, !fe.session_dirty(&w.s))
	testing.expect_value(t, fx.calls(&w.f), "") // the CLI selection is the grant, no dialog

	if !restart(t, &w, {"bin", path_of(&w, "a.txt")}) {return}
	testing.expect_value(t, fe.session_initial_path(&w.s), path_of(&w, "a.txt"))
	testing.expect_value(t, text_of(&w), "a\n")

	if !restart(t, &w, {"bin", "--flag", "x.txt"}) {return}
	testing.expect_value(t, text_of(&w), "root\n")

	if !restart(t, &w, {"bin"}) {return}
	testing.expect_value(t, fe.session_initial_path(&w.s), "")
	_, bound = fe.session_path(&w.s)
	testing.expect(t, !bound)
	testing.expect_value(t, fe.session_title(&w.s), "Untitled — emaki")
	testing.expect(t, !fe.session_dirty(&w.s))

	if !restart(t, &w, {"bin", "-x", "--y"}) {return}
	testing.expect_value(t, fe.session_initial_path(&w.s), "")

	if !restart(t, &w, {"bin", "a.txt", "b.txt"}) {return}
	testing.expect_value(t, text_of(&w), "a\n")
	testing.expect_value(t, fe.session_generation(&w.s), u64(2)) // only the first was opened

	// Exactly a versus b: a grant for one path never opens another.
	rel, _ = fe.session_path(&w.s)
	testing.expect_value(t, rel, "a.txt")

	if !restart(t, &w, {"bin", "missing.txt"}) {return}
	testing.expect_value(t, fe.session_startup_error(&w.s), fe.Error.Not_Found)
	_, bound = fe.session_path(&w.s)
	testing.expect(t, !bound)
	testing.expect_value(t, text_of(&w), "")
	// The session stays usable after a failed startup.
	w.f.open_pick = fx.pick(path_of(&w, "a.txt"))
	out := fe.dispatch(&w.s, fe.Cmd_Open{})
	expect_outcome(t, out, .Done)
	testing.expect_value(t, text_of(&w), "a\n")

	if !restart(t, &w, {"bin", "bad.bin"}) {return}
	testing.expect_value(t, fe.session_startup_error(&w.s), fe.Error.Invalid_Utf8)
	testing.expect_value(t, text_of(&w), "")

	if !restart(t, &w, {"bin", "/etc/hosts"}) {return}
	testing.expect_value(t, fe.session_startup_error(&w.s), fe.Error.Not_Permitted)
}

Fidelity :: struct {
	name: string,
	data: string,
}

@(test)
bytes_survive_open_edit_and_save_exactly :: proc(t: ^testing.T) {
	w: World
	if !world_begin(t, &w) {return}
	defer world_end(&w)
	cases := []Fidelity {
		{"empty", ""},
		{"lf", "hello\nworld\n"},
		{"japanese", "日本語 ✓ 🎉\n"},
		{"nul", "a\x00b"},
		{"bom", "\xEF\xBB\xBFx"},
		{"crlf", "a\r\nb\r\n"},
		{"no final newline", "tail"},
	}
	for c in cases {
		fx.put(w.root, "f.txt", c.data)
		if !restart(t, &w, {"bin", "f.txt"}) {return}
		testing.expect_value(t, fe.session_startup_error(&w.s), fe.Error.None)
		testing.expectf(t, text_of(&w) == c.data, "%s: opened text differs", c.name)
		testing.expectf(t, !fe.session_dirty(&w.s), "%s: opening must be clean", c.name)
		append_text(t, &w, "Z")
		out := fe.dispatch(&w.s, fe.Cmd_Save{})
		expect_outcome(t, out, .Done)
		want := strings.concatenate({c.data, "Z"}, context.temp_allocator)
		testing.expectf(t, disk(&w, "f.txt") == want, "%s: saved bytes differ", c.name)
		testing.expectf(t, !fe.session_dirty(&w.s), "%s: save must read clean", c.name)
	}
	// A scalar truncated by the end of the file is refused and nothing is opened.
	fx.put(w.root, "trunc.txt", "\xE6\x97")
	if !restart(t, &w, {"bin", "trunc.txt"}) {return}
	testing.expect_value(t, fe.session_startup_error(&w.s), fe.Error.Invalid_Utf8)
	// An invalid write never reaches the document or the disk.
	e := fe.session_engine(&w.s)
	applied, err := ed.engine_insert_text(e, "\xff")
	testing.expect(t, !applied && err == .Invalid_Utf8)
	testing.expect_value(t, text_of(&w), "")
}

@(test)
size_and_path_limits_are_exact :: proc(t: ^testing.T) {
	w: World
	if !world_begin(t, &w) {return}
	defer world_end(&w)
	if !start(t, &w) {return}
	// 256 MiB opens the size check, one more byte is refused before any allocation.
	testing.expect(t, fx.put_sparse(w.root, "huge.txt", (1 << 28) + 1))
	w.f.open_pick = fx.pick(path_of(&w, "huge.txt"))
	expect_outcome(t, fe.dispatch(&w.s, fe.Cmd_Open{}), .Failed, .Too_Large)
	leaf200 := strings.repeat("a", 200, context.temp_allocator)
	leaf201 := strings.repeat("a", 201, context.temp_allocator)
	w.f.open_pick = fx.pick(path_of(&w, leaf200))
	expect_outcome(t, fe.dispatch(&w.s, fe.Cmd_Open{}), .Failed, .Not_Found) // valid shape
	w.f.open_pick = fx.pick(path_of(&w, leaf201))
	expect_outcome(t, fe.dispatch(&w.s, fe.Cmd_Open{}), .Failed, .Invalid_Path)
	long := strings.concatenate({w.root, "/", strings.repeat("d/", 600, context.temp_allocator), "f"}, context.temp_allocator)
	w.f.open_pick = fx.pick(long)
	expect_outcome(t, fe.dispatch(&w.s, fe.Cmd_Open{}), .Failed, .Invalid_Path)
	testing.expect_value(t, fe.session_generation(&w.s), u64(1))
}

@(test)
confinement_rejects_every_alias_and_special_file :: proc(t: ^testing.T) {
	w: World
	if !world_begin(t, &w) {return}
	defer world_end(&w)
	if !start(t, &w) {return}
	fx.put(w.root, "a.txt", "a\n")
	fx.mkdir(w.root, "real")
	fx.put(w.root, "real/f.txt", "f\n")
	fx.mkdir(w.root, "dir")
	testing.expect(t, fx.symlink(w.root, "a.txt", "link.txt"))
	testing.expect(t, fx.symlink(w.root, "real", "alias"))
	testing.expect(t, fx.fifo(w.root, "pipe"))
	sibling := strings.concatenate({w.root, "x/a.txt"}, context.temp_allocator)
	Reject :: struct {
		path: string,
		err:  fe.Error,
	}
	rejects := []Reject {
		{"/etc/hosts", .Not_Permitted},
		{sibling, .Not_Permitted}, // prefix lookalike
		{w.root, .Not_Permitted},
		{"a.txt", .Invalid_Path}, // relative picker result
		{strings.concatenate({w.root, "/real/../a.txt"}, context.temp_allocator), .Invalid_Path},
		{strings.concatenate({w.root, "/./a.txt"}, context.temp_allocator), .Invalid_Path},
		{strings.concatenate({w.root, "//a.txt"}, context.temp_allocator), .Invalid_Path},
		{strings.concatenate({w.root, "/dir/"}, context.temp_allocator), .Invalid_Path},
		{strings.concatenate({w.root, "/a\x00.txt"}, context.temp_allocator), .Invalid_Path},
		{"", .Invalid_Path},
		{path_of(&w, "link.txt"), .Symlink},
		{path_of(&w, "alias/f.txt"), .Alias},
		{path_of(&w, "dir"), .Not_Regular},
		{path_of(&w, "pipe"), .Not_Regular},
		{path_of(&w, "missing.txt"), .Not_Found},
		{path_of(&w, "nodir/f.txt"), .Not_Found},
	}
	before := snap(&w)
	for r in rejects {
		w.f.open_pick = fx.pick(r.path)
		out := fe.dispatch(&w.s, fe.Cmd_Open{})
		testing.expectf(t, out.kind == .Failed && out.err == r.err, "%q gave %v/%v want %v", r.path, out.kind, out.err, r.err)
		expect_snap(t, &w, before)
	}
	testing.expect_value(t, disk(&w, "a.txt"), "a\n")
	testing.expect_value(t, disk(&w, "real/f.txt"), "f\n")
}

@(test)
dirty_guard_precedes_pickers_and_path_confirmation :: proc(t: ^testing.T) {
	w: World
	if !world_begin(t, &w) {return}
	defer world_end(&w)
	fx.put(w.root, "a.txt", "a\n")
	fx.put(w.root, "other.txt", "other\n")
	if !restart(t, &w, {"bin", "a.txt"}) {return}
	append_text(t, &w, "dirty")
	dirty_state := snap(&w)
	testing.expect(t, dirty_state.dirty)
	testing.expect_value(t, fe.session_title(&w.s), "a.txt • — emaki")

	// :e with a declined discard never reaches the path confirmation.
	w.f.discard = .Decline
	out := fe.dispatch(&w.s, fe.Cmd_Open_Named{path = "other.txt"})
	expect_outcome(t, out, .Vetoed)
	testing.expect_value(t, fx.calls(&w.f), "confirm_discard")
	expect_snap(t, &w, dirty_state)

	// A failing or missing guard also vetoes.
	fx.clear_log(&w.f)
	w.f.discard = .Failed
	out = fe.dispatch(&w.s, fe.Cmd_New{})
	expect_outcome(t, out, .Vetoed, .Callback_Failed)
	expect_snap(t, &w, dirty_state)

	// Consent to discard but decline the path: still nothing changes and nothing is read.
	fx.clear_log(&w.f)
	w.f.discard = .Accept
	w.f.open_ok = .Decline
	out = fe.dispatch(&w.s, fe.Cmd_Open_Named{path = "other.txt"})
	expect_outcome(t, out, .Cancelled)
	testing.expect_value(t, fx.calls(&w.f), strings.concatenate({"confirm_discard,confirm_open:", path_of(&w, "other.txt")}, context.temp_allocator))
	expect_snap(t, &w, dirty_state)

	// Both accepted: the full resolved path was shown and the document is replaced.
	fx.clear_log(&w.f)
	w.f.open_ok = .Accept
	out = fe.dispatch(&w.s, fe.Cmd_Open_Named{path = "other.txt"})
	expect_outcome(t, out, .Done)
	testing.expect_value(t, text_of(&w), "other\n")
	testing.expect(t, !fe.session_dirty(&w.s))
	testing.expect_value(t, fe.session_generation(&w.s), u64(3))
	// The old document cannot be reached through undo.
	e := fe.session_engine(&w.s)
	applied, _ := ed.engine_undo(e)
	testing.expect(t, !applied)

	// New and forced close.
	append_text(t, &w, "x")
	fx.clear_log(&w.f)
	out = fe.dispatch(&w.s, fe.Cmd_Close{force = true})
	testing.expect(t, out.kind == .Done && out.close == .Approved)
	testing.expect_value(t, fx.count(&w.f, "confirm_discard"), 0)
	expect_outcome(t, fe.dispatch(&w.s, fe.Cmd_New{}), .Failed, .Closed)
}

@(test)
picker_cancel_failure_and_missing_callbacks_do_nothing :: proc(t: ^testing.T) {
	w: World
	if !world_begin(t, &w) {return}
	defer world_end(&w)
	fx.put(w.root, "a.txt", "a\n")
	if !restart(t, &w, {"bin", "a.txt"}) {return}
	before := snap(&w)
	w.f.open_pick = fx.cancelled()
	expect_outcome(t, fe.dispatch(&w.s, fe.Cmd_Open{}), .Cancelled)
	testing.expect_value(t, fx.calls(&w.f), "pick_open")
	w.f.open_pick = fe.Pick{status = .Failed}
	expect_outcome(t, fe.dispatch(&w.s, fe.Cmd_Open{}), .Failed, .Callback_Failed)
	expect_snap(t, &w, before)

	// A session with no callbacks at all fails closed.
	fe.session_destroy(&w.s)
	w.up = false
	cfg := fe.Config {
		root = w.root,
		cwd  = w.root,
	}
	testing.expect_value(t, fe.session_init(&w.s, cfg), fe.Error.None)
	w.up = true
	expect_outcome(t, fe.dispatch(&w.s, fe.Cmd_Open{}), .Failed, .Callback_Missing)
	expect_outcome(t, fe.dispatch(&w.s, fe.Cmd_Open_Named{path = "a.txt"}), .Failed, .Callback_Missing)
	append_text(t, &w, "d")
	expect_outcome(t, fe.dispatch(&w.s, fe.Cmd_New{}), .Vetoed, .Callback_Missing)
	expect_outcome(t, fe.dispatch(&w.s, fe.Cmd_Save{}), .Failed, .Callback_Missing)
	testing.expect_value(t, text_of(&w), "d")
}

@(test)
unknown_suffix_is_plaintext_and_known_suffixes_select_a_language :: proc(t: ^testing.T) {
	w: World
	if !world_begin(t, &w) {return}
	defer world_end(&w)
	fx.put(w.root, "hello.ts", "const a = 1;\n")
	fx.put(w.root, "notes.unknownext", "x")
	fx.put(w.root, "m.md", "# t\n")
	if !start(t, &w) {return}
	Lang :: struct {
		name: string,
		want: hl.Language_Id,
	}
	for c in ([]Lang{{"hello.ts", .TypeScript}, {"notes.unknownext", .PlainText}, {"m.md", .Markdown}}) {
		w.f.open_pick = fx.pick(path_of(&w, c.name))
		expect_outcome(t, fe.dispatch(&w.s, fe.Cmd_Open{}), .Done)
		testing.expect_value(t, ed.engine_language(fe.session_engine(&w.s)), c.want)
		testing.expect_value(t, fe.session_title(&w.s), strings.concatenate({c.name, " — emaki"}, context.temp_allocator))
	}
	testing.expect_value(t, text_of(&w), "# t\n")
}

@(test)
sparse_titles_publish_every_change_in_order :: proc(t: ^testing.T) {
	w: World
	if !world_begin(t, &w) {return}
	defer world_end(&w)
	fx.put(w.root, "a.txt", "a\n")
	if !start(t, &w) {return}
	testing.expect_value(t, len(w.f.titles), 1)
	testing.expect_value(t, w.f.titles[0], "Untitled — emaki")
	w.f.open_pick = fx.pick(path_of(&w, "a.txt"))
	fe.dispatch(&w.s, fe.Cmd_Open{})
	append_text(t, &w, "x")
	fe.dispatch(&w.s, fe.Cmd_Save{})
	want := []string{"Untitled — emaki", "a.txt — emaki", "a.txt • — emaki", "a.txt — emaki"}
	testing.expect_value(t, len(w.f.titles), len(want))
	for title, i in want {
		if i < len(w.f.titles) {
			testing.expect_value(t, w.f.titles[i], title)
		}
	}
	// A failing title callback is surfaced apart from the operation outcome.
	w.f.title_ok = false
	append_text(t, &w, "y")
	testing.expect(t, fe.session_title_failed(&w.s))
	testing.expect(t, fe.session_dirty(&w.s))
}

// A working directory that ends in a slash, including the filesystem root, must join
// a relative argument with exactly one separator. Confinement stays strict.
// Test only: refuses the allocation with ordinal fail_at.
Refusing :: struct {
	backing:        runtime.Allocator,
	count, fail_at: int,
}

refusing_proc :: proc(
	data: rawptr, mode: runtime.Allocator_Mode, size, alignment: int, old_memory: rawptr, old_size: int, loc := #caller_location,
) -> ([]byte, runtime.Allocator_Error) {
	r := (^Refusing)(data)
	#partial switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		r.count += 1
		if r.count == r.fail_at {return nil, .Out_Of_Memory}
	}
	return r.backing.procedure(r.backing.data, mode, size, alignment, old_memory, old_size, loc)
}

@(test)
relative_names_join_the_working_directory_with_one_separator :: proc(t: ^testing.T) {
	testing.expect(t, relative_names_run(t, context.temp_allocator), "setup: a path was not built")
}

@(test)
relative_names_setup_stops_at_each_refused_path :: proc(t: ^testing.T) {
	for k in 1 ..= 3 {
		r := Refusing{backing = context.temp_allocator, fail_at = k}
		testing.expectf(t, !relative_names_run(t, {refusing_proc, &r}), "path %d was refused but the run continued", k)
		testing.expect_value(t, r.count, k)
	}
	testing.expect(t, relative_names_run(t, context.temp_allocator))
}

// False when a path could not be built; nothing is opened with a missing path.
relative_names_run :: proc(t: ^testing.T, storage: runtime.Allocator) -> (built: bool) {
	w: World
	if !world_begin(t, &w) {return false}
	defer world_end(&w)
	fx.mkdir(w.root, "rel")
	fx.put(w.root, "rel/x.txt", "hello\nworld\n")
	want := path_of(&w, "rel/x.txt")
	slashed, slashed_error := strings.concatenate({w.root, "/"}, storage)
	if slashed_error != nil {return false}
	from_top, top_error := strings.concatenate({w.root[1:], "/rel/x.txt"}, storage)
	if top_error != nil {return false}
	doubled, doubled_error := strings.concatenate({w.root[1:], "/rel//x.txt"}, storage)
	if doubled_error != nil {return false}
	cases := []struct {cwd, arg: string} {{w.root, "rel/x.txt"}, {slashed, "rel/x.txt"}, {"/", from_top}}
	for c in cases {
		for named in ([]bool{false, true}) {
			cfg := fe.Config {root = w.root, cwd = c.cwd, host = fx.host_of(&w.f)}
			if !named {cfg.argv = {"bin", c.arg}}
			if !testing.expect_value(t, fe.session_init(&w.s, cfg), fe.Error.None) {return false}
			w.up = true
			if named {
				expect_outcome(t, fe.dispatch(&w.s, fe.Cmd_Open_Named{path = c.arg}), .Done)
			} else {
				testing.expect_value(t, fe.session_startup_error(&w.s), fe.Error.None)
				testing.expect_value(t, fe.session_initial_path(&w.s), want)
			}
			rel, bound := fe.session_path(&w.s)
			testing.expectf(t, bound && rel == "rel/x.txt", "cwd %q named %v bound %v %q", c.cwd, named, bound, rel)
			testing.expect_value(t, text_of(&w), "hello\nworld\n")
			fe.session_destroy(&w.s)
			w.up = false
		}
	}
	rejected := []struct {cwd, arg: string, err: fe.Error} {
		{w.root, "rel//x.txt", .Invalid_Path},
		{slashed, "/rel/x.txt", .Not_Permitted},
		{slashed, "rel/../rel/x.txt", .Invalid_Path},
		{slashed, "./rel/x.txt", .Invalid_Path},
		{"/", doubled, .Invalid_Path},
		{"/", "etc/hosts", .Not_Permitted},
	}
	for c in rejected {
		cfg := fe.Config {root = w.root, cwd = c.cwd, host = fx.host_of(&w.f)}
		if !testing.expect_value(t, fe.session_init(&w.s, cfg), fe.Error.None) {return false}
		w.up = true
		out := fe.dispatch(&w.s, fe.Cmd_Open_Named{path = c.arg})
		testing.expectf(t, out.kind == .Failed && out.err == c.err, "cwd %q arg %q: %v %v", c.cwd, c.arg, out.kind, out.err)
		_, bound := fe.session_path(&w.s)
		testing.expect(t, !bound)
		fe.session_destroy(&w.s)
		w.up = false
	}
	return true
}
