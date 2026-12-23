#+test
#+build darwin
package typeset

// Scratch cleanup must not depend on the bounded Dir_List capacity. These tests
// use the real filesystem, so they are limited to macOS.

import "core:strings"
import "core:testing"

@(test)
remove_tree_handles_more_entries_and_longer_names_than_a_listing_holds :: proc(t: ^testing.T) {
	cfg, ok := real_config(t)
	if !ok {
		return
	}
	dir := strings.concatenate({cfg.scratch_root, "/ts-wide-cleanup"})
	defer delete(dir)
	made, _ := fs_mkdir(dir)
	testing.expect(t, made, "fixture directory")
	if !made {
		return
	}
	sub := strings.concatenate({dir, "/out"})
	defer delete(sub)
	subok, _ := fs_mkdir(sub)
	testing.expect(t, subok, "fixture subdirectory")
	for i in 0 ..< LIST_CAP + 6 {
		name := strings.builder_make()
		defer strings.builder_destroy(&name)
		strings.write_string(&name, sub)
		strings.write_string(&name, "/page-")
		strings.write_int(&name, i)
		testing.expect(t, fs_write_new(strings.to_string(name), []u8{1}), "plant file")
	}
	long := strings.concatenate({dir, "/", strings.repeat("n", NAME_CAP + 12, context.temp_allocator)})
	defer delete(long)
	testing.expect(t, fs_write_new(long, []u8{2}), "plant long name")
	probe: Dir_List
	fs_list(sub, &probe)
	testing.expect(t, probe.overflow, "fixture must exceed the listing capacity")
	testing.expect(t, fs_remove_tree(dir), "cleanup must succeed beyond the listing caps")
	kind, _, _ := fs_kind(dir)
	testing.expect_value(t, kind, Entry_Kind.Missing)
	testing.expect(t, stats_balanced(stats_snapshot()))
}

@(test)
remove_tree_is_idempotent_on_a_missing_path :: proc(t: ^testing.T) {
	cfg, ok := real_config(t)
	if !ok {
		return
	}
	dir := strings.concatenate({cfg.scratch_root, "/ts-never-made"})
	defer delete(dir)
	testing.expect(t, fs_remove_tree(dir))
}

@(test)
remove_tree_leaves_siblings_and_link_targets_untouched :: proc(t: ^testing.T) {
	cfg, ok := real_config(t)
	if !ok {
		return
	}
	link :: proc(t: ^testing.T, target, path: string) {
		a, b: [PATH_CAP]u8
		tc, tok := cpath(&a, target)
		pc, pok := cpath(&b, path)
		testing.expect(t, tok && pok && c_symlink(tc, pc) == 0, "plant link")
		kind, _, _ := fs_kind(path)
		testing.expect_value(t, kind, Entry_Kind.Other)
	}
	at :: proc(dir, name: string) -> string {
		return strings.concatenate({dir, "/", name}, context.temp_allocator)
	}
	root := at(cfg.scratch_root, "ts-link-cleanup")
	keep, victim := at(root, "keep"), at(root, "victim")
	nested := at(victim, "out")
	for dir in ([]string{root, keep, victim, nested}) {
		made, _ := fs_mkdir(dir)
		testing.expect(t, made, "fixture directory")
		if !made {
			return
		}
	}
	defer fs_remove_tree(root)
	// a sibling sharing the removed name as a prefix
	sentinel, sibling := at(keep, "sentinel"), at(root, "victim-sibling")
	testing.expect(t, fs_write_new(sentinel, []u8{7}))
	testing.expect(t, fs_write_new(sibling, []u8{9}))
	link(t, keep, at(victim, "dir-link"))
	link(t, sentinel, at(victim, "file-link"))
	link(t, keep, at(nested, "dir-link"))

	testing.expect(t, fs_remove_tree(victim))
	testing.expect(t, fs_remove_tree(victim), "a repeated cleanup succeeds")
	gone, _, _ := fs_kind(victim)
	testing.expect_value(t, gone, Entry_Kind.Missing)
	kept, _, _ := fs_kind(keep)
	testing.expect_value(t, kept, Entry_Kind.Directory)
	for file, i in ([]string{sentinel, sibling}) {
		data, err := fs_read_regular(file, 1, context.allocator)
		defer delete(data)
		testing.expect_value(t, err, Read_Error.None)
		testing.expect(t, len(data) == 1 && data[0] == (7 if i == 0 else 9), "content survives")
	}
	testing.expect(t, stats_balanced(stats_snapshot()))
}
