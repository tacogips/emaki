#+build darwin
package ffmpeg_source

import "core:strings"
import "core:sys/posix"
import mp "../media_playback"

Tools :: struct {
	ffmpeg, ffprobe:         [mp.MAX_PATH_BYTES]u8,
	ffmpeg_len, ffprobe_len: int,
}

// Search host folders first, then well-known install folders. Both tools
// must come from the same folder. The returned paths retain symlink names.
find :: proc(t: ^Tools, folders: []string = nil) -> mp.Error {
	if t == nil {return .Protocol}
	first := find_in(t, folders)
	if first == .None {return .None}
	usual := [?]string{"/opt/homebrew/bin", "/usr/local/bin", "/opt/local/bin"}
	second := find_in(t, usual[:])
	if second == .Missing_FFmpeg {return first}
	return second
}

@(private)
find_in :: proc(t: ^Tools, folders: []string) -> mp.Error {
	t^ = {}
	err := mp.Error.Missing_FFmpeg
	for folder in folders {
		candidate: Tools
		candidate.ffmpeg_len = find_tool(&candidate.ffmpeg, folder, "ffmpeg")
		if candidate.ffmpeg_len == 0 {continue}
		err = .Missing_FFprobe
		candidate.ffprobe_len = find_tool(&candidate.ffprobe, folder, "ffprobe")
		if candidate.ffprobe_len != 0 {
			t^ = candidate
			return .None
		}
	}
	return err
}

@(private = "file")
find_tool :: proc(output: ^[mp.MAX_PATH_BYTES]u8, folder, name: string) -> int {
	if len(folder) == 0 || folder[0] != '/' || len(folder) > len(output) - 1 - len(name) {
		return 0
	}
	n := copy(output[:], folder)
	if folder[len(folder) - 1] != '/' {
		output[n] = '/'
		n += 1
	}
	n += copy(output[n:], name)
	path := string(output[:n])
	buf, resolved: [PATH_BUF]u8
	c, ok := cpath(&buf, path)
	if !ok {return 0}
	real := posix.realpath(c, raw_data(resolved[:]))
	if real == nil {return 0}
	target := string(real)
	base := target[strings.last_index_byte(target, '/') + 1:]
	if !strings.has_prefix(base, name) || !mach_executable(target) {
		return 0
	}
	return n
}

@(private)
mach_executable :: proc(path: string) -> bool {
	if !tool_path_ok(path) {return false}
	buf: [PATH_BUF]u8
	c, ok := cpath(&buf, path)
	if !ok {return false}
	fd := posix.open(c, {.CLOEXEC, .NONBLOCK})
	if fd < 0 {return false}
	magic: [4]u8
	got := 0
	for got < len(magic) {
		n := c_read(i32(fd), raw_data(magic[got:]), uint(len(magic) - got))
		if n < 0 && c_errno()^ == EINTR {continue}
		if n <= 0 {break}
		got += n
	}
	if posix.close(fd) != .OK || got != len(magic) {return false}
	return magic == [4]u8{0xcf, 0xfa, 0xed, 0xfe} ||
	       magic == [4]u8{0xca, 0xfe, 0xba, 0xbe} ||
	       magic == [4]u8{0xca, 0xfe, 0xba, 0xbf}
}
