#+build darwin
#+test
package ffmpeg_source

import "core:fmt"
import "core:os"
import "core:testing"
import mp "../media_playback"

@(test)
test_find_tools :: proc(t: ^testing.T) {
	work := env(t, "FFMPEG_SOURCE_WORK")
	a := fmt.tprintf("%s/discovery-a", work)
	b := fmt.tprintf("%s/discovery-b", work)
	testing.expect(t, os.make_directory(a) == nil)
	testing.expect(t, os.make_directory(b) == nil)
	folders := []string{"relative", a, b}
	tools: Tools
	testing.expect_value(t, find_in(&tools, folders), mp.Error.Missing_FFmpeg)
	testing.expect_value(t, tools, Tools{})

	f := fmt.tprintf("%s/ffmpeg", a)
	target := fmt.tprintf("%s/ffmpeg-real", b)
	shim := fmt.tprintf("%s/mise", b)
	exe := proc(t: ^testing.T, path, bytes: string) {
		testing.expect(t, os.write_entire_file_from_string(path, bytes) == nil)
		testing.expect(t, set_mode(path, {.IRUSR, .IWUSR, .IXUSR}))
	}
	mach :: "\xcf\xfa\xed\xfe"
	exe(t, f, "#!/bin/sh\n")
	testing.expect_value(t, find_in(&tools, folders), mp.Error.Missing_FFmpeg)
	exe(t, f, mach)
	testing.expect(t, set_mode(f, {.IRUSR, .IWUSR}))
	testing.expect_value(t, find_in(&tools, folders), mp.Error.Missing_FFmpeg)
	testing.expect(t, os.remove(f) == nil)
	testing.expect(t, os.make_directory(f) == nil)
	testing.expect_value(t, find_in(&tools, folders), mp.Error.Missing_FFmpeg)
	testing.expect(t, os.remove(f) == nil)
	exe(t, shim, mach)
	testing.expect(t, link_file(shim, f))
	testing.expect_value(t, find_in(&tools, folders), mp.Error.Missing_FFmpeg)
	testing.expect(t, os.remove(f) == nil)
	exe(t, target, mach)
	testing.expect(t, link_file(target, f))
	testing.expect_value(t, find_in(&tools, folders), mp.Error.Missing_FFprobe)
	testing.expect_value(t, tools, Tools{})

	unresolved := fmt.tprintf("%s/ffmpeg", b)
	probe := fmt.tprintf("%s/ffprobe", b)
	testing.expect(t, link_file(target, unresolved))
	exe(t, probe, mach)
	testing.expect_value(t, find_in(&tools, folders), mp.Error.None)
	testing.expect_value(t, string(tools.ffmpeg[:tools.ffmpeg_len]), unresolved)
	testing.expect_value(t, string(tools.ffprobe[:tools.ffprobe_len]), probe)
}

@(test)
test_seek_plan :: proc(t: ^testing.T) {
	for tc in ([?]struct{slot: u64, rate: u32, seconds, skip: u64}{
		{0, 10, 0, 0}, {199, 10, 0, 199}, {200, 10, 10, 100},
		{300, 10, 20, 100}, {305, 10, 20, 105}, {u64(max(i64)), 1, u64(max(i64)) - 10, 10},
	}) {
		seconds, skip := seek_plan(tc.slot, tc.rate)
		testing.expect_value(t, seconds, tc.seconds)
		testing.expect_value(t, skip, tc.skip)
	}
}

@(test)
test_rotation_probe :: proc(t: ^testing.T) {
	for tc in ([?]struct{side_data: string, turns: bool}{
		{`,"side_data_list":[{"rotation":90}]`, true},
		{`,"side_data_list":[{"rotation":-90}]`, true},
		{`,"side_data_list":[{},{"rotation":270},{"rotation":0}]`, true},
		{`,"side_data_list":[{"rotation":-270}]`, true},
		{`,"side_data_list":[{"rotation":0}]`, false},
		{`,"side_data_list":[{"rotation":180}]`, false},
		{`,"side_data_list":[{"rotation":"x"}]`, false},
		{`,"side_data_list":[{}]`, false},
		{"", false},
	}) {
		json := document(fmt.tprintf(`"width":64,"height":48,"duration":"1"%s`, tc.side_data))
		info, e := resolve_info(json, {}, .Common)
		testing.expect_value(t, e, mp.Error.None)
		testing.expect_value(t, info.w, u32(48 if tc.turns else 64))
		testing.expect_value(t, info.h, u32(64 if tc.turns else 48))
		legacy, old_err := resolve_info(json, {})
		testing.expect_value(t, old_err, mp.Error.None)
		testing.expect_value(t, legacy.w, u32(64))
		testing.expect_value(t, legacy.h, u32(48))
	}
}

common_child :: proc(t: ^testing.T, p: ^Provider) -> mp.Source {
	child := env(t, "FFMPEG_SOURCE_CHILD")
	src, e := source(p, child, child, context.allocator, .Common)
	testing.expect_value(t, e, mp.Error.None)
	return src
}

@(test)
test_common_argv :: proc(t: ^testing.T) {
	p: Provider
	src := common_child(t, &p)
	path := script(t, "common-probe", fmt.tprintf("probe\n%s", VALID_PROBE))
	_, e := src.probe(src.ctx, path, {}, nil)
	testing.expect_value(t, e, mp.Error.None)
	expect_argv(t, path, {
		"-v", "error", "-protocol_whitelist", "file",
		"-format_whitelist", "matroska,avi,mov,mpegts,mpeg,flv,ogg,asf",
		"-max_alloc", "268435456", "-threads", "2", "-max_pixels", "16777216",
		"-select_streams", "v:0", "-show_entries",
		"stream=width,height,avg_frame_rate,duration:format=duration:stream_side_data=rotation",
		"-of", "json", "-i", path,
	})
	expect_reaped(t, path)

	for slot in ([?]u64{0, 300}) {
		decode := script(t, fmt.tprintf("common-open-%d", slot), "frames 0 0 0 2 2\n")
		stream := open_stream(t, src, decode, small_info(), slot)
		expect_terminal(t, stream, .EOF, .None)
		stream.close(stream.ctx)
		if slot == 0 {
			expect_argv(t, decode, {
				"-nostdin", "-v", "error", "-protocol_whitelist", "file",
				"-format_whitelist", "matroska,avi,mov,mpegts,mpeg,flv,ogg,asf",
				"-max_alloc", "268435456", "-threads", "2", "-max_pixels", "16777216",
				"-i", decode, "-map", "0:v:0", "-an", "-vf",
				"fps=10:round=up:start_time=0,trim=start_frame=0,setpts=PTS-STARTPTS,scale=2:2",
				"-fps_mode", "cfr", "-f", "rawvideo", "-pix_fmt", "rgba", "pipe:1",
			})
		} else {
			expect_argv(t, decode, {
				"-nostdin", "-v", "error", "-protocol_whitelist", "file",
				"-format_whitelist", "matroska,avi,mov,mpegts,mpeg,flv,ogg,asf",
				"-max_alloc", "268435456", "-threads", "2", "-max_pixels", "16777216",
				"-ss", "20", "-i", decode, "-map", "0:v:0", "-an", "-vf",
				"fps=10:round=up:start_time=0,trim=start_frame=100,setpts=PTS-STARTPTS,scale=2:2",
				"-fps_mode", "cfr", "-f", "rawvideo", "-pix_fmt", "rgba", "pipe:1",
			})
		}
		expect_reaped(t, decode)
	}
	balanced(t, &p)
}

@(test)
test_memory_limit :: proc(t: ^testing.T) {
	p: Provider
	src := common_child(t, &p)
	p.memory_limit = 16 * 1024 * 1024
	probe := script(t, "memory-probe", "hold\n")
	_, e := src.probe(src.ctx, probe, {}, nil)
	testing.expect_value(t, e, mp.Error.Overflow)
	expect_reaped(t, probe)
	decode := script(t, "memory-decode", "hold\n")
	stream := open_stream(t, src, decode, small_info(), 0)
	expect_terminal(t, stream, .Failure, .Overflow)
	stream.close(stream.ctx)
	expect_reaped(t, decode)
	balanced(t, &p)
}
