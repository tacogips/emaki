#+build darwin
package main

import "core:fmt"
import "core:os"
import "core:strings"
import p "core:sys/posix"
import codec "../../odin/rich_codec"
import editor "../../odin/rich_editor"
import typeface "../../odin/typography"
import window "../../vendor/gekko/window"

TITLE :: "Emaki   ·   ⌘↩ Save a copy"

App :: struct {
	panel: editor.Panel,
	directory: string,
	toolbar: ^Toolbar, // window run only; too large for a stack
}

// The panel starts below the toolbar.
viewport :: proc(user: rawptr, metrics: window.Metrics, active: bool) -> editor.Viewport {
	v := editor.reading_viewport(nil, metrics, active)
	v.focused = active
	app := (^App)(user)
	top := toolbar_height(app.toolbar, metrics.width) if app != nil else 0
	if top > v.bounds.y {
		cut := min(top - v.bounds.y, v.bounds.height)
		v.bounds.y += cut
		v.bounds.height -= cut
		v.clip.y += cut
		v.clip.height = max(v.clip.height - cut, 0)
	}
	return v
}

// Writes at most len(data) bytes; a negative result leaves the reason in errno.
Writer :: #type proc(fd: p.FD, data: string) -> int

file_write :: proc(fd: p.FD, data: string) -> int {
	return int(p.write(fd, raw_data(data), uint(len(data))))
}

// Stage privately in the selected directory. The final name is published
// only after a complete write. link refuses to replace an existing snapshot.
publish :: proc(directory, data: string, write: Writer = file_write) -> (path: string, ok: bool) {
	pattern := fmt.tprintf("%s/.emaki-XXXXXX", directory)
	name, err := strings.clone_to_cstring(pattern, context.temp_allocator)
	if err != nil {return}
	fd := p.mkstemp(name)
	if fd < 0 {return}
	defer _ = p.unlink(name)
	defer if fd >= 0 {_ = p.close(fd)}
	for bytes := data; len(bytes) > 0; {
		n := write(fd, bytes)
		if n < 0 && p.errno() == .EINTR {continue}
		if n <= 0 {return}
		bytes = bytes[n:]
	}
	if p.fsync(fd) != .OK {return}
	closed := p.close(fd)
	fd = -1
	if closed != .OK {return}
	staged := string(name)
	final := fmt.tprintf("%s/emaki-%s.json", directory, staged[len(staged)-6:])
	target, e := strings.clone_to_cstring(final, context.temp_allocator)
	if e != nil || p.link(name, target) != .OK {return}
	return final, true
}

save :: proc(app: ^App) -> (string, bool) {
	data: codec.Encoded
	defer codec.encoded_destroy(&data)
	if editor.save_document(&app.panel, &data) != .None {return "", false}
	return publish(app.directory, codec.json(&data))
}

notify :: proc(user: rawptr, result: editor.Result) {
	if !result.submitted {return}
	path, saved := save((^App)(user))
	if saved {
		fmt.println(path)
	} else {
		fmt.eprintln("Could not save. Finish text composition and check the output directory.")
	}
}

load :: proc(panel: ^editor.Panel, path: string) -> bool {
	name, e := strings.clone_to_cstring(path, context.temp_allocator)
	if e != nil {return false}
	fd := p.open(name, {.CLOEXEC, .NONBLOCK, .NOFOLLOW})
	if fd < 0 {return false}
	defer _ = p.close(fd)
	st: p.stat_t
	if p.fstat(fd, &st) != .OK || transmute(u16)st.st_mode & 0o170000 != 0o100000 ||
	   st.st_size <= 0 || st.st_size > codec.MAX_INPUT {return false}
	data := make([]u8, int(st.st_size))
	defer delete(data)
	for rest := data; len(rest) > 0; {
		n := p.read(fd, raw_data(rest), uint(len(rest)))
		if n <= 0 {return false}
		rest = rest[int(n):]
	}
	extra: u8
	return p.read(fd, &extra, 1) == 0 && editor.load_document(panel, string(data)) == .None
}

start :: proc(app: ^App) -> bool {
	font, status := typeface.named_font("Helvetica")
	if status != .Ok {return false}
	style := editor.Style{
		font = {family=font, size=18, weight=400, line_height=26},
		font_key=1, wrap=true, cursor=.Bar,
		foreground={0.10,0.12,0.16,1}, caret={0.05,0.25,0.75,1},
		composition={0.12,0.35,0.90,1},
	}
	return editor.init(&app.panel, "", nil, style) == .None
}

run :: proc(args: []string) -> bool {
	if len(args) < 1 || len(args) > 2 || !os.is_dir(args[0]) {
		fmt.eprintln("usage: emaki-editor OUTPUT_DIRECTORY [DOCUMENT.json]")
		return false
	}
	app := new(App)
	app.directory = args[0]
	if !start(app) {free(app); return false}
	if len(args) == 2 && !load(&app.panel, args[1]) {
		fmt.eprintln("Unable to load the rich document")
		_ = editor.destroy(&app.panel)
		free(app)
		return false
	}
	app.toolbar = new(Toolbar)
	result, e := editor.run_chrome_window(&app.panel,
		{title=TITLE, width=820, height=720, activate=true},
		{user=app, viewport=viewport, notify=notify},
		chrome(app.toolbar))
	if !window.result_ok(result) || e == .GPU {return false}
	if editor.destroy(&app.panel) != .None {return false}
	free(app.toolbar)
	free(app)
	return e == .None
}

main :: proc() {
	if !run(os.args[1:]) {os.exit(1)}
}
