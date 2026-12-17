#+test
package decisions_consumer

import "core:testing"
import decisions "../../decisions"

// Expected results come from the reviewed key policy, not the implementation.
@(test)
external_key_policy :: proc(t: ^testing.T) {
 cases := []struct {src: string, present: bool, poster: string, ok: bool}{
  {"/movie.mov", false, "relative", true},
  {"/movie.mov", true, "", true},
  {"/movie.mov", true, "/poster.png", true},
  {"/movie.mov", true, "//poster", false},
  {"/movie.mov", true, "/poster://bad", false},
  {"/movie.mov", true, "/bad\x00poster", false},
  {"/movie.mov", true, "/\xff", false},
  {"/MOVIE.M3u8", false, "", false},
  {"/movie.m3U", false, "", false},
  {"/movie.m3u8.mov", false, "", true},
  {"/movie.mov", true, "/poster.M3U8", true},
  {"//movie.mov", false, "", false},
  {"/movie://bad", false, "", false},
  {"/", false, "", true},
 }
 for c in cases {
  testing.expect_value(t, decisions.supported_key(c.src, c.present, c.poster), c.ok)
 }
 path: [4097]u8
 for &b in path { b = 'x' }
 path[0] = '/'
 testing.expect(t, decisions.supported_key(string(path[:4096]), true, string(path[:4096])))
 testing.expect(t, !decisions.supported_key(string(path[:]), false, ""))
 testing.expect(t, !decisions.supported_key("/movie.mov", true, string(path[:])))
 testing.expect(t, decisions.supported_key("/movie.mov", false, string(path[:])))
}

@(test)
key_identity :: proc(t: ^testing.T) {
	testing.expect(t, decisions.same_key("/a", false, "ignored", "/a", false, "different"))
	testing.expect(t, !decisions.same_key("/a", false, "", "/a", true, ""))
	testing.expect(t, decisions.same_key("/a", true, "", "/a", true, ""))
	testing.expect(t, !decisions.same_key("/a", true, "/p", "/a", true, "/q"))
	testing.expect(t, !decisions.same_key("/a", true, "/p", "/b", true, "/p"))
}

// Each row names an identity class independently of the comparison code.
@(test)
key_identity_classes :: proc(t: ^testing.T) {
	cases := []struct {src: string, present: bool, poster: string, class: int}{
		{"/a", false, "", 0},
		{"/a", false, "/ignored", 0},
		{"/a", true, "", 1},
		{"/a", true, "/p", 2},
		{"/a", true, "/q", 3},
		{"/b", false, "", 4},
		{"/b", true, "", 5},
	}
	for a in cases {
		for b in cases {
			testing.expect_value(t, decisions.same_key(a.src, a.present, a.poster, b.src, b.present, b.poster), a.class == b.class)
		}
	}
}
