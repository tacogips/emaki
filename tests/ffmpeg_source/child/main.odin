#+build darwin
package main

// Local stand-in for ffmpeg and ffprobe in process behavior tests. The input
// "video" is a small script: a mode line followed by an optional payload.
// It records <script>.pid and <script>.argv, and writes <script>.ready once it
// has reached the state a test waits for.

import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:time"

foreign import libc "system:System"

@(default_calling_convention = "c")
foreign libc {
	@(link_name = "write")
	c_write :: proc(fd: i32, buf: rawptr, n: uint) -> int ---
	@(link_name = "close")
	c_close :: proc(fd: i32) -> i32 ---
	@(link_name = "getpid")
	c_getpid :: proc() -> i32 ---
}

script_path: string

emit :: proc(fd: i32, data: []u8) {
	off := 0
	for off < len(data) {
		// Signed first. The loop condition proves it positive before the cast.
		remaining: int = len(data) - off
		n := c_write(fd, raw_data(data[off:]), uint(remaining))
		if n <= 0 {
			os.exit(90)
		}
		off += n
	}
}

note :: proc(suffix, text: string) {
	_ = os.write_entire_file_from_string(fmt.tprintf("%s.%s", script_path, suffix), text)
}

ready :: proc() {
	note("ready", "1")
}

stall :: proc() {
	ready()
	for {
		time.sleep(time.Second)
	}
}

number :: proc(fields: []string, i: int) -> int {
	if i >= len(fields) {
		os.exit(91)
	}
	v, ok := strconv.parse_int(fields[i])
	if !ok {
		os.exit(91)
	}
	return v
}

frame :: proc(w, h, slot: int) -> []u8 {
	bytes := make([]u8, w * h * 4)
	for i in 0 ..< len(bytes) {
		bytes[i] = u8(slot + 1)
	}
	return bytes
}

main :: proc() {
	probing := false
	start := 0
	for arg, i in os.args {
		if arg == "-i" && i + 1 < len(os.args) {
			script_path = os.args[i + 1]
		}
		if arg == "-show_entries" {
			probing = true
		}
		key :: "trim=start_frame="
		if at := strings.index(arg, key); at >= 0 {
			rest := arg[at + len(key):]
			end := strings.index_byte(rest, ',')
			if end >= 0 {
				rest = rest[:end]
			}
			v, ok := strconv.parse_int(rest)
			if !ok {
				os.exit(92)
			}
			start = v
		}
	}
	data, err := os.read_entire_file_from_path(script_path, context.allocator)
	if err != nil {
		os.exit(93)
	}
	text := string(data)
	line, payload := text, ""
	if nl := strings.index_byte(text, '\n'); nl >= 0 {
		line, payload = text[:nl], text[nl + 1:]
	}
	fields := strings.fields(line)
	if len(fields) == 0 {
		os.exit(94)
	}
	note("pid", fmt.tprintf("%d", c_getpid()))
	argv := strings.builder_make()
	for arg in os.args[1:] {
		strings.write_string(&argv, arg)
		strings.write_byte(&argv, '\n')
	}
	note("argv", strings.to_string(argv))
	out := transmute([]u8)payload

	switch fields[0] {
	case "probe":
		emit(1, out)
	case "probefail":
		emit(1, out)
		os.exit(1)
	case "frames":
		// frames TOTAL PARTIAL EXIT W H
		total, partial, code := number(fields, 1), number(fields, 2), number(fields, 3)
		w, h := number(fields, 4), number(fields, 5)
		for slot := start; slot < total; slot += 1 {
			emit(1, frame(w, h, slot))
		}
		if partial > 0 {
			short := [1]u8{7}
			emit(1, short[:])
		}
		os.exit(code)
	case "fragment":
		// fragment TOTAL W H
		total, w, h := number(fields, 1), number(fields, 2), number(fields, 3)
		for slot := start; slot < total; slot += 1 {
			bytes := frame(w, h, slot)
			for at := 0; at < len(bytes); at += 3 {
				emit(1, bytes[at:min(at + 3, len(bytes))])
				time.sleep(100 * time.Microsecond)
			}
		}
	case "flood":
		noise := make([]u8, 4096)
		for _ in 0 ..< 1024 {
			emit(2, noise)
		}
		emit(1, frame(2, 2, start))
	case "hold":
		bytes, err := make([]u8, 64 * 1024 * 1024)
		if err != nil {os.exit(96)}
		for i := 0; i < len(bytes); i += 4096 {
			bytes[i] = 1
		}
		emit(2, bytes)
		stall()
	case "stall", "probestall":
		stall()
	case "partialstall":
		short := [3]u8{1, 2, 3}
		emit(1, short[:])
		stall()
	case "framestall":
		emit(1, frame(2, 2, start))
		stall()
	case "full":
		bytes := frame(64, 64, start)
		emit(1, bytes)
		emit(1, bytes)
		ready()
		for {
			emit(1, bytes)
		}
	case "trickle":
		ready()
		one := [1]u8{9}
		for {
			emit(1, one[:])
			time.sleep(20 * time.Millisecond)
		}
	case "closestall":
		c_close(1)
		stall()
	case "closeexit":
		c_close(1)
		time.sleep(100 * time.Millisecond)
	case "session":
		// A valid probe answer whose decoder never produces output.
		if probing {
			answer := `{"streams":[{"width":2,"height":2,"avg_frame_rate":"10/1","duration":"1.000"}]}`
			emit(1, transmute([]u8)answer)
		} else {
			stall()
		}
	case:
		os.exit(95)
	}
}
