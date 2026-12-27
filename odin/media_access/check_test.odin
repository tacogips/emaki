#+build darwin
#+test
package media_access

import "core:fmt"
import "core:os"
import "core:strings"
import px "core:sys/posix"
import "core:testing"

@(private = "file")
write :: proc(path: string) -> bool {
	return os.write_entire_file(path, "data") == nil
}

@(private = "file")
link :: proc(target, path: string) -> bool {
	return px.symlink(strings.clone_to_cstring(target, context.temp_allocator), strings.clone_to_cstring(path, context.temp_allocator)) == .OK
}

@(private = "file")
tree :: proc(t: ^testing.T) -> (dir: string, ok: bool) {
	base := os.get_env("TMPDIR", context.temp_allocator)
	if !testing.expect(t, base != "", "TMPDIR") {return}
	made, err := os.make_directory_temp(base, "access-*", context.temp_allocator)
	if !testing.expect(t, err == nil, "temporary directory") {return}
	dir = made
	root := fmt.tprintf("%s/root", dir)
	ok = os.make_directory(root) == nil && os.make_directory(fmt.tprintf("%s/sub", root)) == nil &&
		write(fmt.tprintf("%s/plain.png", root)) && write(fmt.tprintf("%s/sub/inner.png", root)) &&
		write(fmt.tprintf("%s/secret", dir)) &&
		link(fmt.tprintf("%s/secret", dir), fmt.tprintf("%s/leak", root)) &&
		link(dir, fmt.tprintf("%s/out", root)) &&
		link(root, fmt.tprintf("%s/alias", dir)) &&
		px.mkfifo(strings.clone_to_cstring(fmt.tprintf("%s/pipe", root), context.temp_allocator), {.IRUSR, .IWUSR}) == .OK
	testing.expect(t, ok, "fixture tree")
	return
}

@(private = "file")
expect_check :: proc(t: ^testing.T, r: ^Roots, src: string, want: Refusal, at := #caller_location) {
	path, why := check(r, src, context.allocator)
	testing.expect_value(t, why, want, loc = at)
	if why == .None {
		testing.expect(t, os.exists(path), "accepted path exists", loc = at)
	} else {
		testing.expect_value(t, path, "", loc = at)
	}
	delete(path, context.allocator)
}

@(test)
walk :: proc(t: ^testing.T) {
	dir, ok := tree(t)
	if !ok {return}
	defer os.remove_all(dir)
	root := fmt.tprintf("%s/root", dir)
	r: Roots
	if !testing.expect_value(t, roots_init(&r, {root}, context.allocator), Refusal.None) {return}
	defer roots_destroy(&r)
	expect_check(t, &r, "plain.png", .None)
	expect_check(t, &r, fmt.tprintf("%s/plain.png", root), .None)
	expect_check(t, &r, "./sub//inner.png", .None)
	expect_check(t, &r, "../secret", .Parent)
	expect_check(t, &r, "sub/../../secret", .Parent)
	expect_check(t, &r, fmt.tprintf("%s/secret", dir), .Outside)
	expect_check(t, &r, "leak", .Link)
	expect_check(t, &r, "out/secret", .Link)
	expect_check(t, &r, "sub", .Not_A_File)
	expect_check(t, &r, "pipe", .Not_A_File)
	expect_check(t, &r, "missing.png", .Not_Found)
	expect_check(t, &r, "plain.png/below", .Not_Found)
	// A root given through a link is accepted and resolved.
	alias: Roots
	if !testing.expect_value(t, roots_init(&alias, {fmt.tprintf("%s/alias", dir)}, context.allocator), Refusal.None) {return}
	defer roots_destroy(&alias)
	expect_check(t, &alias, "plain.png", .None)
	expect_check(t, &alias, fmt.tprintf("%s/alias/plain.png", dir), .None)
	expect_check(t, &alias, "leak", .Link)
}

@(test)
no_roots :: proc(t: ^testing.T) {
	r: Roots
	testing.expect_value(t, roots_init(&r, nil, context.allocator), Refusal.None)
	defer roots_destroy(&r)
	for src in ([]string{"", "a.png", "/etc/hosts", "../x", "https://x/y"}) {
		expect_check(t, &r, src, .No_Root)
	}
	bad: Roots
	testing.expect_value(t, roots_init(&bad, {"relative"}, context.allocator), Refusal.Invalid)
	testing.expect_value(t, bad.count, 0)
}
