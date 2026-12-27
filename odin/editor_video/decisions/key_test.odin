#+test
package editor_video_decisions

import "core:testing"

@(test)
key_paths :: proc(t: ^testing.T) {
	cases := []string{"", "relative", "//server/a", "/a://b", "/a\x00b", "/\xff"}
	for p in cases {
		testing.expect(t, !local_path(p))
	}
	testing.expect(t, local_path("/"))
	testing.expect(t, local_path("/tmp/a.mov"))
	testing.expect(t, !supported_key("/a.M3U8", false, ""))
	testing.expect(t, !supported_key("/a.m3u", false, ""))
	testing.expect(t, supported_key("/a.mov", false, "bad"))
	testing.expect(t, supported_key("/a.mov", true, ""))
	testing.expect(t, !supported_key("/a.mov", true, "bad"))
	testing.expect(t, supported_key("/a.mov", true, "/a.m3u"))
	path: [MAX_PATH_BYTES+1]u8
	for &c in path {c = 'a'}
	path[0] = '/'
	testing.expect(t, local_path(string(path[:MAX_PATH_BYTES])))
	testing.expect(t, !local_path(string(path[:])))
}

@(test)
poster_folder_cases :: proc(t: ^testing.T) {
	testing.expect_value(t, poster_folder("/a/b.mov"), "/a")
	testing.expect_value(t, poster_folder("/a/c d/b.mov"), "/a/c d")
	testing.expect_value(t, poster_folder("/b.mov"), "")
	testing.expect_value(t, poster_folder("b.mov"), "")
	testing.expect_value(t, poster_folder(""), "")
}
