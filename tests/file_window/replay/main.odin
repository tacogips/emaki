#+build darwin
package main

// Real replay of tests/file_window/file_window.qnt ITF traces against hidden native
// windows. Only the decoded inputs (op, iv, ifi, ich) drive the implementation, through
// the same menu items, text client and close requests as a human launch. Observables are
// read from the native control and title, the engine baseline and independent disk reads.

import "core:mem"
import "core:os"
import "core:strings"
import "core:sys/posix"
import ed "../../../odin/editor"
import fe "../../../odin/file_editor"
import fw "../../../odin/file_window"
import q "../../../vendor/raven/quint-odin"
import fx "../../file_editor/fixture"

VARS := []string{"op", "iv", "ifi", "ich", "s"}
S_FIELDS := []string {
	"live", "base", "bound", "da", "db", "dc", "sa", "sb", "sc", "seen", "prompts", "writes", "kind", "err",
	"phase", "releases", "dirty",
}

VERSIONS := [4]string{"", "one\n", "two\n", "日本語 ✓ 🎉\n"}
NAMES := [4]string{"", "A.txt", "B.txt", "C.txt"}

Action :: struct {
	op:           string,
	iv, ifi, ich: int,
}

Obs :: struct {
	live, base, bound, da, db, dc, prompts, writes, kind, err, phase, releases: int,
	dirty: bool,
}

Expected :: struct {
	st: Obs,
}

decode_action :: proc(row: q.Record, a: mem.Allocator) -> (r: Action, err: q.Decode_Error) {
	q.require_exact_fields(row, VARS) or_return
	r.op = q.expect_string(q.field_value(row, "op")) or_return
	r.iv = q.expect_int(q.field_value(row, "iv"), int) or_return
	r.ifi = q.expect_int(q.field_value(row, "ifi"), int) or_return
	r.ich = q.expect_int(q.field_value(row, "ich"), int) or_return
	return r, nil
}

decode_expected :: proc(row: q.Record, a: mem.Allocator) -> (r: Expected, err: q.Decode_Error) {
	rec := q.expect_record(q.field_value(row, "s")) or_return
	q.require_exact_fields(rec, S_FIELDS) or_return
	st: Obs
	st.live = q.expect_int(q.field_value(rec, "live"), int) or_return
	st.base = q.expect_int(q.field_value(rec, "base"), int) or_return
	st.bound = q.expect_int(q.field_value(rec, "bound"), int) or_return
	st.da = q.expect_int(q.field_value(rec, "da"), int) or_return
	st.db = q.expect_int(q.field_value(rec, "db"), int) or_return
	st.dc = q.expect_int(q.field_value(rec, "dc"), int) or_return
	// Stamps are model-internal. They are decoded strictly and judged only by behavior.
	q.expect_int(q.field_value(rec, "sa"), int) or_return
	q.expect_int(q.field_value(rec, "sb"), int) or_return
	q.expect_int(q.field_value(rec, "sc"), int) or_return
	q.expect_int(q.field_value(rec, "seen"), int) or_return
	st.prompts = q.expect_int(q.field_value(rec, "prompts"), int) or_return
	st.writes = q.expect_int(q.field_value(rec, "writes"), int) or_return
	st.kind = q.expect_int(q.field_value(rec, "kind"), int) or_return
	st.err = q.expect_int(q.field_value(rec, "err"), int) or_return
	st.phase = q.expect_int(q.field_value(rec, "phase"), int) or_return
	st.releases = q.expect_int(q.field_value(rec, "releases"), int) or_return
	st.dirty = q.expect_bool(q.field_value(rec, "dirty")) or_return
	r.st = st
	return r, nil
}

State :: struct {
	root:    string,
	w:       fw.File_Window,
	// Decisions for the current action and the dialogs it showed.
	pick:    int,
	choice:  int,
	prompts: int,
	// Independent write observation: the inode behind each name.
	inodes:  [3]posix.ino_t,
	writes:  int,
	kind:    int,
	err:     int,
}

prompted :: proc(st: ^State, code: int) {
	st.prompts = st.prompts * 10 + code
}

picked :: proc(st: ^State) -> fe.Pick {
	if st.pick == 0 {
		return fx.cancelled()
	}
	return fx.pick(fx.join(st.root, NAMES[st.pick], context.temp_allocator))
}

choice_of :: proc(st: ^State) -> fe.Choice {
	return .Accept if st.choice == 1 else .Decline
}

pick_open :: proc(user: rawptr) -> fe.Pick {
	st := (^State)(user)
	prompted(st, 2)
	return picked(st)
}

pick_save :: proc(user: rawptr, suggested: string) -> fe.Pick {
	st := (^State)(user)
	prompted(st, 3)
	return picked(st)
}

confirm_open :: proc(user: rawptr, path: string) -> fe.Choice {
	return .Accept
}

confirm_save :: proc(user: rawptr, path: string) -> fe.Choice {
	prompted((^State)(user), 4)
	return .Accept
}

confirm_overwrite :: proc(user: rawptr, path: string) -> fe.Choice {
	st := (^State)(user)
	prompted(st, 5)
	return choice_of(st)
}

confirm_discard :: proc(user: rawptr) -> fe.Choice {
	st := (^State)(user)
	prompted(st, 1)
	return choice_of(st)
}

// The caller's stack buffer owns the returned path.
fixture_path :: proc(buf: []u8, root: string, name := "") -> cstring {
	if len(root) >= len(buf) {
		return nil
	}
	if name != "" && len(name) >= len(buf) - len(root) - 1 {
		return nil
	}
	n := copy(buf, root)
	if name != "" {
		buf[n] = '/'
		n += 1 + copy(buf[n + 1:], name)
	}
	buf[n] = 0
	return cstring(raw_data(buf))
}

inode_snapshot :: proc(root: string) -> ([3]posix.ino_t, bool) {
	buf: [1100]u8
	path := fixture_path(buf[:], root)
	if path == nil {
		return {}, false
	}
	// lifetime: this call owns the directory stream until closedir.
	dir := posix.opendir(path)
	if dir == nil {
		return {}, false
	}
	inodes: [3]posix.ino_t
	ok := true
	for {
		posix.set_errno(nil)
		// lifetime: dir owns entry until the next read or close.
		entry := posix.readdir(dir)
		if entry == nil {
			if posix.errno() == .EINTR {
				continue
			}
			ok = posix.errno() == nil
			break
		}
		name := string(cstring(raw_data(entry.d_name[:])))
		for _, i in inodes {
			if name == NAMES[i + 1] {
				inodes[i] = entry.d_ino
				break
			}
		}
	}
	closed := posix.closedir(dir) == .OK
	return inodes, ok && closed
}

open_window :: proc(st: ^State) -> bool {
	// lifetime: the driver owns st until cleanup releases the window and its callbacks.
	options := fw.Options {
		root = st.root,
		argv = {"file-window", "A.txt"},
		hidden = true,
		choices = fw.Choices {
			user = st,
			pick_open = pick_open,
			pick_save = pick_save,
			confirm_open_path = confirm_open,
			confirm_save_path = confirm_save,
			confirm_overwrite = confirm_overwrite,
			confirm_discard = confirm_discard,
		},
	}
	return fw.window_open(&st.w, options) == .None && fw.window_attached(&st.w)
}

apply_init :: proc(st: ^State, a: Action) -> bool {
	if a.op != "init" || a.iv != 0 || a.ifi != 0 || a.ich != 0 {
		return false
	}
	root, ok := fx.make_root()
	if !ok {
		return false
	}
	st.root = root
	if !fx.put(root, NAMES[1], VERSIONS[1]) || !fx.put(root, NAMES[2], VERSIONS[2]) {
		return false
	}
	inodes, observed := inode_snapshot(st.root)
	if !observed {
		return false
	}
	st.inodes = inodes
	return open_window(st)
}

// Inputs an operation does not use must be zero, so a malformed step is rejected.
inputs_ok :: proc(a: Action) -> bool {
	if a.iv < 0 || a.iv > 3 || a.ifi < 0 || a.ifi > 3 || a.ich < 0 || a.ich > 1 {
		return false
	}
	switch a.op {
	case "edit":
		return a.ifi == 0 && a.ich == 0
	case "ext":
		return a.ifi > 0 && a.ich == 0
	case "new", "close":
		return a.iv == 0 && a.ifi == 0
	case "open", "save", "saveas":
		return a.iv == 0
	case "complete", "restart":
		return a.iv == 0 && a.ifi == 0 && a.ich == 0
	}
	return false
}

kind_code :: proc(k: fe.Outcome_Kind) -> int {
	#partial switch k {
	case .Done:
		return 0
	case .Cancelled:
		return 1
	case .Vetoed:
		return 2
	case .Failed:
		return 3
	}
	return 9
}

err_code :: proc(e: fe.Error) -> int {
	#partial switch e {
	case .None:
		return 0
	case .Changed:
		return 2
	case .Not_Found:
		return 6
	}
	return 99
}

command :: proc(st: ^State, which: fw.Command) -> bool {
	if !fw.window_invoke(&st.w, which) {
		return false
	}
	fw.window_pump(&st.w, false)
	st.kind = kind_code(st.w.last.kind)
	st.err = err_code(st.w.last.err)
	return true
}

apply_step :: proc(st: ^State, a: Action) -> bool {
	if !st.w.opened || !inputs_ok(a) {
		return false
	}
	st.pick, st.choice, st.prompts, st.kind, st.err = a.ifi, a.ich, 0, 0, 0
	switch a.op {
	case "edit":
		fw.window_select_all(&st.w)
		fw.window_insert(&st.w, VERSIONS[a.iv])
	case "ext":
		if !fx.put(st.root, NAMES[a.ifi], VERSIONS[a.iv]) {
			return false
		}
	case "new":
		if !command(st, .New) {
			return false
		}
	case "open":
		if !command(st, .Open) {
			return false
		}
	case "save":
		if !command(st, .Save) {
			return false
		}
	case "saveas":
		if !command(st, .Save_As) {
			return false
		}
	case "close":
		if !command(st, .Close) {
			return false
		}
	case "complete":
		if fw.window_destroy(&st.w) != .None {
			return false
		}
	case "restart":
		if st.w.phase != .Released || !open_window(st) {
			return false
		}
	}
	inodes, observed := inode_snapshot(st.root)
	if !observed {
		return false
	}
	// An external put is the only operation in this step. Attribute its target
	// to the fixture before counting editor writes, and still check other names.
	if a.op == "ext" {
		st.inodes[a.ifi - 1] = inodes[a.ifi - 1]
	}
	for now, i in inodes {
		if now != st.inodes[i] {
			st.writes += 1
			st.inodes[i] = now
		}
	}
	return true
}

// version_of maps text back to its model version, or 99 for text the model never writes.
version_of :: proc(text: string) -> int {
	for v, i in VERSIONS {
		if v == text {
			return i
		}
	}
	return 99
}

disk_version :: proc(st: ^State, name: string) -> (int, bool) {
	buf: [1100]u8
	path := fixture_path(buf[:], st.root, name)
	if path == nil {
		return 99, false
	}
	fd := posix.open(path, {.NOFOLLOW, .NONBLOCK})
	for fd < 0 && posix.errno() == .EINTR {
		fd = posix.open(path, {.NOFOLLOW, .NONBLOCK})
	}
	if fd < 0 {
		if posix.errno() == .ENOENT {
			return -1, true
		}
		return 99, false
	}
	// One extra byte distinguishes a valid version from longer contents.
	bytes: [len("日本語 ✓ 🎉\n") + 1]u8
	used := 0
	version := 99
	for used < len(bytes) {
		n := posix.read(fd, raw_data(bytes[used:]), uint(len(bytes) - used))
		if n < 0 {
			if posix.errno() == .EINTR {
				continue
			}
			break
		}
		if n == 0 {
			version = version_of(string(bytes[:used]))
			break
		}
		used += int(n)
	}
	closed := posix.close(fd) == .OK
	return version, closed && version != 99
}

compare :: proc(st: ^State, want: Expected, diffs: ^[dynamic]q.Field_Diff) -> bool {
	w := want.st
	ok := true
	fields := [3]string{"s.da", "s.db", "s.dc"}
	for expected, i in ([3]int{w.da, w.db, w.dc}) {
		actual, observed := disk_version(st, NAMES[i + 1])
		ok = q.check_field(diffs, fields[i], expected, actual) && observed && ok
	}
	ok = q.check_field(diffs, "s.prompts", w.prompts, st.prompts) && ok
	ok = q.check_field(diffs, "s.writes", w.writes, st.writes) && ok
	ok = q.check_field(diffs, "s.kind", w.kind, st.kind) && ok
	ok = q.check_field(diffs, "s.err", w.err, st.err) && ok
	ok = q.check_field(diffs, "s.phase", w.phase, int(st.w.phase)) && ok
	ok = q.check_field(diffs, "s.releases", w.releases, st.w.releases) && ok
	ok = q.check_field(diffs, "window.unseen", true, fw.window_unseen(&st.w)) && ok
	if st.w.phase == .Released {
		// No control, title or engine exists to observe.
		return q.check_field(diffs, "window.handles_clear", true, fw.window_handles_clear(&st.w)) && ok
	}
	e := fe.session_engine(&st.w.session)
	text := fw.window_text(&st.w)
	ok = q.check_field(diffs, "s.live", w.live, version_of(text)) && ok
	ok = q.check_field(diffs, "engine.live", w.live, version_of(ed.engine_text(e))) && ok
	ok = q.check_field(diffs, "s.base", w.base, version_of(ed.engine_clean_baseline(e))) && ok
	ok = q.check_field(diffs, "s.dirty", w.dirty, fe.session_dirty(&st.w.session)) && ok
	rel, bound := fe.session_path(&st.w.session)
	actual := 0
	if bound {
		actual = 99
		for name, i in NAMES {
			if i > 0 && name == rel {
				actual = i
			}
		}
	}
	ok = q.check_field(diffs, "s.bound", w.bound, actual) && ok
	name := "Untitled" if w.bound <= 0 || w.bound > 3 else NAMES[w.bound]
	title, title_err := strings.concatenate({name, " •" if w.dirty else "", " — emaki"}, context.temp_allocator)
	if title_err != nil {
		return false
	}
	ok = q.check_field(diffs, "title", title, fw.window_title(&st.w)) && ok
	return ok
}

action_name :: proc(a: Action) -> string {
	return a.op
}

cleanup :: proc(st: ^State) {
	if st.w.opened {
		if st.w.phase == .Live {
			st.choice, st.prompts = 1, 0
			fw.window_unmark(&st.w)
			if !fw.window_invoke(&st.w, .Close) {
				panic("file-window replay cleanup could not request close")
			}
		}
		if fw.window_destroy(&st.w) != .None {
			panic("file-window replay cleanup could not destroy the window")
		}
	}
	if len(st.root) > 0 {
		fx.remove_tree(st.root)
		delete(st.root)
	}
}

driver :: proc() -> q.Driver(State, Expected, Action) {
	return q.Driver(State, Expected, Action) {
		name = "file_window",
		decode_action = decode_action,
		decode_expected = decode_expected,
		apply_init = apply_init,
		apply_step = apply_step,
		compare = compare,
		action_name = action_name,
		cleanup = cleanup,
	}
}

main :: proc() {
	os.exit(q.run_cli(driver()))
}
