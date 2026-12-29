package workspace_options

import "core:os"
import "core:strings"
import "core:unicode/utf8"
import watch "emaki:diagram_watch"
import video "emaki:editor_video/decisions"

Mode :: enum {Interactive, Offscreen, Smoke}
Options :: struct {
	mode: Mode,
	path, focus, video, images: string,
	vim, wrap: bool,
	libraries: [watch.MAX_PATHS]string, // borrowed from argv
	library_count: int,
}

// Byte for byte equality without case, for ASCII names only, as Rust's
// eq_ignore_ascii_case.
equal_ascii_fold :: proc(a, b: string) -> bool {
	if len(a) != len(b) {return false}
	for i in 0 ..< len(a) {
		x, y := a[i], b[i]
		if x >= 0x80 || y >= 0x80 {return false}
		if x >= 'A' && x <= 'Z' {x += 32}
		if y >= 'A' && y <= 'Z' {y += 32}
		if x != y {return false}
	}
	return true
}

// A local MOV or MP4 name, absolute or relative to the working directory. A
// name with a scheme stays refused. The caller checks the file itself.
movie_path :: proc(path: string) -> bool {
	if len(path) > 0 && path[0] != '/' {
		if strings.contains(path, "://") {return false}
		absolute, err := strings.concatenate({"/", path}, context.temp_allocator)
		return err == nil && absolute_movie(absolute)
	}
	return absolute_movie(path)
}

@(private)
absolute_movie :: proc(path: string) -> bool {
	if !video.supported_key(path, false, "") || len(path) < 4 {return false}
	suffix := path[len(path)-4:]
	return strings.equal_fold(suffix, ".mov") || strings.equal_fold(suffix, ".mp4")
}

// Borrow argv. The caller resolves the exact title against live panes.
parse :: proc(args: []string) -> (opts: Options, ok: bool) {
	literal, explicit_vim := false, false
	for i := 0; i < len(args); i += 1 {
		arg := args[i]
		if len(arg) == 0 || !utf8.valid_string(arg) {return}
		if !literal {
			switch arg {
			case "--":
				if i+1 >= len(args) {return}
				literal = true
				continue
			case "--vim":
				if explicit_vim {return}
				explicit_vim, opts.vim = true, true
				continue
			case "--wrap":
				if opts.wrap {return}
				opts.wrap = true
				continue
			case "--focus":
				i += 1
				if opts.focus != "" || i >= len(args) {return}
				title := args[i]
				if title == "" || strings.has_prefix(title, "-") || !utf8.valid_string(title) {return}
				opts.focus = "Draw" if equal_ascii_fold(title, "Canvas") else title
				continue
			case "--video":
				i += 1
				if opts.video != "" || i >= len(args) {return}
				value := args[i]
				if strings.has_prefix(value, "-") || !movie_path(value) {return}
				opts.video = value
				continue
			case "--library":
				i += 1
				if i >= len(args) || opts.library_count == len(opts.libraries) {return}
				value := args[i]
				if value == "" || strings.has_prefix(value, "-") || watch.validate_path(value) != .None {return}
				opts.libraries[opts.library_count] = value
				opts.library_count += 1
				continue
			case "--images":
				i += 1
				if opts.images != "" || i >= len(args) {return}
				dir := args[i]
				if dir == "" || strings.has_prefix(dir, "-") || !utf8.valid_string(dir) {return}
				opts.images = dir
				continue
			case "--smoke", "--offscreen":
				if opts.mode != .Interactive {return}
				opts.mode = .Smoke if arg == "--smoke" else .Offscreen
				continue
			case:
				if strings.has_prefix(arg, "-") {return}
			}
		}
		if opts.path != "" {return}
		opts.path = arg
	}
	// Smoke scripts fix the pane contents.
	if opts.video != "" && opts.mode == .Smoke {return}
	return opts, true
}

MAX_BYTES :: 16 * 1024 * 1024
Read_Error :: enum {None, Read, Too_Large, Encoding, Buffer}

// Caller owns scratch and the returned text aliases it. Read through EOF
// or the first byte over budget without a separate file-size check.
read_source :: proc(path: string, scratch: []u8) -> (string, Read_Error) {
	if len(scratch) < MAX_BYTES+1 {return "", .Buffer}
	f, err := os.open(path)
	if err != nil {return "", .Read}
	defer os.close(f)
	n, read_err := os.read_full(f, scratch[:MAX_BYTES+1])
	if read_err != nil && read_err != .EOF {return "", .Read}
	if n > MAX_BYTES {return "", .Too_Large}
	text := string(scratch[:n])
	if !utf8.valid_string(text) {return "", .Encoding}
	return text, .None
}
