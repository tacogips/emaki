#+test
#+build darwin
package recovery

import "base:runtime"
import "core:fmt"
import "core:os"
import "core:sys/posix"
import "core:strings"
import "core:testing"

@(private)
test_root :: proc(t: ^testing.T) -> (string, bool) {
	dir := os.get_env("RAVEN_RUN_DIR", context.temp_allocator)
	if dir == "" do dir = os.get_env("TMPDIR", context.temp_allocator)
	if !testing.expect(t, dir != "", "a private test directory is required") do return "", false
	root, err := os.make_directory_temp(dir, "recovery-XXXXXX", context.temp_allocator)
	return root, testing.expect_value(t, err, nil)
}

@(test)
store_generation_race :: proc(t: ^testing.T) {
	root, ok := test_root(t)
	if !ok do return
	defer os.remove_all(root)
	seed, first, second, observer: Store
	defer close(&observer)
	defer close(&second)
	defer close(&first)
	defer close(&seed)
	key := Key{"text", document_random(), true}
	if !testing.expect_value(t, open(&seed, root, "recovery"), Error.None) do return
	ref: Ref
	if !testing.expect_value(t, keep(&seed, key, {committed = "original"}, &ref), Error.None) do return
	close(&seed)
	if !testing.expect_value(t, open(&first, root, "recovery"), Error.None) do return
	if !testing.expect_value(t, open(&second, root, "recovery"), Error.None) do return
	if !testing.expect_value(t, open(&observer, root, "recovery"), Error.None) do return
	other := ref
	p, err := publish_begin(&first, key, {committed = "first", generation = 2}, ref)
	if !testing.expect_value(t, err, Error.None) do return
	waiting, blocked := publish_begin(&second, key, {committed = "older", generation = 1}, other)
	if blocked == .None do _ = publish_end(&second, &waiting, &other, false)
	testing.expect_value(t, blocked, Error.Busy)
	testing.expect_value(t, publish_end(&first, &p, &ref), Error.None)
	testing.expect_value(t, keep(&second, key, {committed = "older", generation = 1}, &other), Error.None)
	testing.expect(t, ref.name != other.name, "a stale writer must get a new record")
	found, hidden_err := find(&observer, "text", nil, 2)
	testing.expect_value(t, hidden_err, Error.None)
	testing.expect_value(t, found.total, 0)
	found_destroy(&found)
	close(&first)
	close(&second)
	visible, visible_err := find(&observer, "text", nil, 2)
	defer found_destroy(&visible)
	testing.expect_value(t, visible_err, Error.None)
	if !testing.expect_value(t, len(visible.records), 2) do return
	body_a, body_b := visible.records[0].committed, visible.records[1].committed
	testing.expect(t, body_a == "first" && body_b == "older" || body_b == "first" && body_a == "older")
}

@(test)
store_empty_corrupt_and_permissions :: proc(t: ^testing.T) {
	root, ok := test_root(t)
	if !ok do return
	defer os.remove_all(root)
	s: Store
	defer close(&s)
	mask := posix.umask(transmute(posix.mode_t)u16(0o777))
	opened := open(&s, root, "Emaki/recovery")
	_ = posix.umask(mask)
	if !testing.expect_value(t, opened, Error.None) do return
	ref: Ref
	key := Key{"text", document_random(), false}
	if !testing.expect_value(t, keep(&s, key, {base = digest("old")}, &ref), Error.None) do return
	name := fmt.tprintf("%s/Emaki/recovery/%s", root, string(ref.name[:ref.len]))
	abandon(&s)
	if !testing.expect_value(t, open(&s, root, "Emaki/recovery"), Error.None) do return
	found, err := find(&s, "text", key.document, 1)
	defer found_destroy(&found)
	testing.expect_value(t, err, Error.None)
	if !testing.expect_value(t, len(found.records), 1) do return
	testing.expect_value(t, found.records[0].committed, "")
	testing.expect_value(t, found.records[0].base, digest("old"))

	cname, alloc_err := strings.clone_to_cstring(name)
	if !testing.expect_value(t, alloc_err, nil) do return
	defer delete(cname)
	fd := posix.open(cname, {.WRONLY, .NOFOLLOW})
	if !testing.expect(t, fd >= 0) do return
	altered: u8 = 'X'
	testing.expect_value(t, posix.write(fd, &altered, 1), 1)
	testing.expect_value(t, posix.close(fd), posix.result.OK)
	bad, scan_err := find(&s, "text", key.document, 1)
	defer found_destroy(&bad)
	testing.expect_value(t, scan_err, Error.None)
	testing.expect_value(t, len(bad.records), 0)
	testing.expect_value(t, bad.damaged, 1)
}

@(test)
store_refuses_links_and_foreign_modes :: proc(t: ^testing.T) {
	root, ok := test_root(t)
	if !ok do return
	defer os.remove_all(root)
	store: Store
	defer close(&store)
	if !testing.expect_value(t, open(&store, root, "records"), Error.None) do return
	key := Key{"text", document_random(), true}
	ref: Ref
	if !testing.expect_value(t, keep(&store, key, {committed = "private"}, &ref), Error.None) do return
	close(&store)
	rec := fmt.tprintf("%s/records/%s", root, string(ref.name[:ref.len]))
	external := fmt.tprintf("%s/external", root)
	rec_c, err := strings.clone_to_cstring(rec, context.temp_allocator)
	external_c, err2 := strings.clone_to_cstring(external, context.temp_allocator)
	if !testing.expect(t, err == nil && err2 == nil) do return
	if !testing.expect_value(t, posix.link(rec_c, external_c), posix.result.OK) do return
	if !testing.expect_value(t, open(&store, root, "records"), Error.None) do return
	for mode in 0..<3 {
		if mode == 1 {
			if !testing.expect_value(t, posix.unlink(rec_c), posix.result.OK) do return
			if !testing.expect_value(t, posix.symlink(external_c, rec_c), posix.result.OK) do return
		}
		if mode == 2 {
			if !testing.expect_value(t, posix.unlink(rec_c), posix.result.OK) do return
			if !testing.expect_value(t, posix.rename(external_c, rec_c), 0) do return
			if !testing.expect_value(t, posix.chmod(rec_c, transmute(posix.mode_t)u16(0o644)), posix.result.OK) do return
		}
		found, e := find(&store, "text", nil, 1)
		defer found_destroy(&found)
		testing.expect_value(t, e, Error.None)
		testing.expect_value(t, found.total, 0)
		testing.expect_value(t, found.damaged, 1)
	}
	close(&store)
	lock, lock_err := strings.clone_to_cstring(fmt.tprintf("%s/records/lock", root), context.temp_allocator)
	if !testing.expect_value(t, lock_err, nil) do return
	if !testing.expect_value(t, posix.unlink(lock), posix.result.OK) do return
	if !testing.expect_value(t, posix.symlink(rec_c, lock), posix.result.OK) do return
	testing.expect_value(t, open(&store, root, "records"), Error.Unsafe)
	directory, dir_err := strings.clone_to_cstring(fmt.tprintf("%s/alias", root), context.temp_allocator)
	if !testing.expect_value(t, dir_err, nil) do return
	if !testing.expect_value(t, posix.symlink("records", directory), posix.result.OK) do return
	testing.expect_value(t, open(&store, root, "alias"), Error.Unsafe)
}

@(private)
Failing_Allocation :: struct {
	backing: runtime.Allocator,
	count, fail: int,
}

@(private)
fail_allocation :: proc(data: rawptr, mode: runtime.Allocator_Mode, size, alignment: int,
                        old_memory: rawptr, old_size: int, loc := #caller_location) -> ([]byte, runtime.Allocator_Error) {
	state := (^Failing_Allocation)(data)
	#partial switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		state.count += 1
		if state.count == state.fail do return nil, .Out_Of_Memory
	}
	return state.backing.procedure(state.backing.data, mode, size, alignment, old_memory, old_size, loc)
}

@(test)
store_allocation_failure_preserves_record :: proc(t: ^testing.T) {
	root, ok := test_root(t)
	if !ok do return
	defer os.remove_all(root)
	fault := Failing_Allocation{backing = context.allocator}
	allocator := runtime.Allocator{fail_allocation, &fault}
	store: Store
	defer close(&store)
	key := Key{"text", digest("new document"), false}
	if !testing.expect_value(t, open(&store, root, "records", allocator), Error.None) do return
	ref: Ref
	if !testing.expect_value(t, keep(&store, key, {committed = "original"}, &ref), Error.None) do return
	prior := ref
	fault.fail, fault.count = 1, 0
	testing.expect_value(t, keep(&store, key, {committed = "later"}, &ref), Error.Memory)
	testing.expect_value(t, ref, prior)
	close(&store)
	if !testing.expect_value(t, open(&store, root, "records"), Error.None) do return
	for i in 1..=3 {
		fault.fail, fault.count = i, 0
		found, err := find(&store, "text", key.document, 1, allocator)
		defer found_destroy(&found)
		if i <= 2 {
			testing.expect_value(t, err, Error.Memory)
			testing.expect_value(t, len(found.records), 0)
		} else if testing.expect_value(t, err, Error.None) && testing.expect_value(t, len(found.records), 1) {
			testing.expect_value(t, found.records[0].committed, "original")
		}
	}
}
