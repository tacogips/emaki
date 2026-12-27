package editor_video_decisions

import "core:unicode/utf8"

// Absent posters ignore their payload; present empty posters remain valid keys.
MAX_PATH_BYTES :: 4096

local_path :: proc(path: string) -> bool {
	if len(path) == 0 || len(path) > MAX_PATH_BYTES || !utf8.valid_string(path) {return false}
	if path[0] != '/' || (len(path) > 1 && path[1] == '/') {return false}
	for i in 0 ..< len(path) {
		if path[i] == 0 || (i + 2 < len(path) && path[i] == ':' && path[i+1] == '/' && path[i+2] == '/') {return false}
	}
	return true
}

@(private)
suffix_fold :: proc(s, suffix: string) -> bool {
	if len(s) < len(suffix) {return false}
	for i in 0 ..< len(suffix) {
		c := s[len(s)-len(suffix)+i]
		if c >= 'A' && c <= 'Z' {c += 'a' - 'A'}
		if c != suffix[i] {return false}
	}
	return true
}

supported_key :: proc(src: string, poster_present: bool, poster: string) -> bool {
	if !local_path(src) || suffix_fold(src, ".m3u") || suffix_fold(src, ".m3u8") {return false}
	return !poster_present || len(poster) == 0 || local_path(poster)
}

// Key identity includes poster presence: an absent poster and a present empty
// poster are distinct, while bytes supplied for an absent poster are ignored.
same_key :: proc(a_src: string, a_poster_present: bool, a_poster: string, b_src: string, b_poster_present: bool, b_poster: string) -> bool {
	return a_src == b_src && a_poster_present == b_poster_present &&
		(!a_poster_present || a_poster == b_poster)
}

// The folder of a local path; "" for a file directly below "/" and for a path that has
// no folder.
poster_folder :: proc(movie: string) -> string {
	if !local_path(movie) {return ""}
	for i := len(movie) - 1; i > 0; i -= 1 {
		if movie[i] == '/' {return movie[:i]}
	}
	return ""
}
