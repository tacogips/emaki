#+build darwin
#+test
package main

import "core:os"
import p "core:sys/posix"
import "base:runtime"
import "core:fmt"
import "core:testing"
import codec "../../odin/rich_codec"
import editor "../../odin/rich_editor"

@(test)
save_reopen :: proc(t: ^testing.T) {
	base := test_root()
	if !testing.expect(t, base != "") {return}
	dir, e := os.make_directory_temp(base, "snapshots-*", context.temp_allocator)
	if !testing.expect(t, e == nil) {return}
	defer testing.expect(t, os.remove(dir) == nil)
	a := App{directory=dir}
	if !testing.expect(t, start(&a)) {return}
	defer testing.expect_value(t, editor.destroy(&a.panel), editor.Error.None)
	panel := &a.panel
	v := viewport(nil, {width=820,height=720,scale=2,pixel_w=1640,pixel_h=1440,revision=1}, true)
	if !testing.expect_value(t, editor.configure(panel, v, panel.style).err, editor.Error.None) {return}
	text := "Emaki 日本語🍵"
	for ev in ([]editor.Event{
		{kind=.Insert, text=text},
		{kind=.Key, key="a", mods={.Command}},
		{kind=.Key, key="b", mods={.Command}},
		{kind=.Key, key="X", mods={.Command,.Shift}},
	}) {
		result := editor.dispatch(panel, ev)
		if !testing.expect(t, result.handled && result.err == .None) {return}
	}
	state := editor.state(panel)
	submit := editor.dispatch(panel, {kind=.Key, key="enter", mods={.Command}})
	if !testing.expect(t, submit.submitted) {return}
	notify(&a, submit)
	entries, read_err := os.read_directory_by_path(dir, -1, context.allocator)
	if !testing.expect(t, read_err == nil) {return}
	defer os.file_info_slice_delete(entries, context.allocator)
	if !testing.expect_value(t, len(entries), 1) {return}
	first := fmt.tprintf("%s/%s", dir, entries[0].name)
	defer testing.expect(t, os.remove(first) == nil)
	testing.expect_value(t, editor.state(panel).generation, state.generation)
	testing.expect_value(t, editor.state(panel).history, state.history)
	before, after: codec.Encoded
	defer codec.encoded_destroy(&before)
	defer codec.encoded_destroy(&after)
	if !testing.expect_value(t, editor.save_document(panel, &before), editor.Error.None) {return}
	testing.expect(t, editor.dispatch(panel, {kind=.Mark, text="変換中"}).handled)
	testing.expect_value(t, editor.save_document(panel, &before), editor.Error.Busy)
	_, wrote := save(&a)
	testing.expect(t, !wrote)
	testing.expect(t, editor.dispatch(panel, {kind=.Cancel}).handled)
	testing.expect(t, editor.dispatch(panel, {kind=.Key,key="z",mods={.Command}}).changed)
	// An allocation failure after undo must keep the previous, differently
	// formatted encoding intact. Compare it with the reopened first copy below.
	testing.expect_value(t, editor.save_document(panel, &before, runtime.Allocator{procedure=reject_allocation}), editor.Error.Allocation)
	second, saved := save(&a)
	if !testing.expect(t, saved && first != second) {return}
	defer testing.expect(t, os.remove(second) == nil)

	b: App
	if !testing.expect(t, start(&b)) {return}
	defer testing.expect_value(t, editor.destroy(&b.panel), editor.Error.None)
	if !testing.expect(t, load(&b.panel, first)) {return}
	content := editor.state(&b.panel).content
	testing.expect_value(t, content.text, text)
	testing.expect(t, len(content.spans) == 2 && content.spans[0].bold.value && content.spans[1].strike.value)
	testing.expect_value(t, editor.save_document(&b.panel, &after), editor.Error.None)
	testing.expect_value(t, codec.json(&before), codec.json(&after))
	if !testing.expect(t, load(&b.panel, second)) {return}
	testing.expect_value(t, len(editor.state(&b.panel).content.spans), 1)
	bad, made := publish(dir, "{")
	if !testing.expect(t, made) {return}
	defer testing.expect(t, os.remove(bad) == nil)
	testing.expect(t, !load(&b.panel, bad))
	testing.expect_value(t, editor.state(&b.panel).content.text, text)
	testing.expect_value(t, len(editor.state(&b.panel).content.spans), 1)
}

reject_allocation :: proc(data: rawptr, mode: runtime.Allocator_Mode, size, alignment: int,
                          old_memory: rawptr, old_size: int, loc := #caller_location) -> ([]byte, runtime.Allocator_Error) {
	#partial switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		return nil, .Out_Of_Memory
	}
	return nil, nil
}

// Each step is one write call: a negative count fails with `errno`, otherwise at most
// `count` bytes reach the file. Only publish_retries_interrupted_writes uses the script.
Write_Step :: struct {
	count: int,
	errno: p.Errno,
}

write_script: struct {
	steps: []Write_Step,
	next:  int,
	asked: [8]int,
}

scripted_write :: proc(fd: p.FD, data: string) -> int {
	if write_script.next >= len(write_script.steps) {
		p.set_errno(.EIO)
		return -1
	}
	step := write_script.steps[write_script.next]
	write_script.asked[write_script.next] = len(data)
	write_script.next += 1
	p.set_errno(step.errno)
	if step.count <= 0 {return step.count}
	return file_write(fd, data[:min(step.count, len(data))])
}

@(test)
publish_retries_interrupted_writes :: proc(t: ^testing.T) {
	base := test_root()
	if !testing.expect(t, base != "") {return}
	dir, e := os.make_directory_temp(base, "writes-*", context.temp_allocator)
	if !testing.expect(t, e == nil) {return}
	defer testing.expect(t, os.remove(dir) == nil)
	data := "Emaki 日本語🍵 snapshot"
	n := len(data)
	write_script = {steps = {{-1, .EINTR}, {3, .NONE}, {-1, .EINTR}, {n, .NONE}}}
	path, ok := publish(dir, data, scripted_write)
	testing.expect_value(t, write_script.next, 4)
	testing.expect_value(t, write_script.asked, [8]int{n, n, n - 3, n - 3, 0, 0, 0, 0})
	if testing.expect(t, ok) {
		got, err := os.read_entire_file(path, context.allocator)
		defer delete(got)
		testing.expect(t, err == nil)
		testing.expect_value(t, string(got), data)
		testing.expect(t, os.remove(path) == nil)
	}
	// Zero progress is not an interruption even with a stale EINTR, and a hard
	// error is final. Neither leaves a published or staged copy.
	for steps in ([][]Write_Step{{{3, .NONE}, {0, .EINTR}}, {{3, .NONE}, {-1, .EIO}}, {{-1, .EINTR}, {-1, .EIO}}}) {
		write_script = {steps = steps}
		_, published := publish(dir, data, scripted_write)
		testing.expect(t, !published)
		testing.expect_value(t, write_script.next, len(steps))
		entries, err := os.read_directory_by_path(dir, -1, context.allocator)
		testing.expect(t, err == nil)
		testing.expect_value(t, len(entries), 0)
		os.file_info_slice_delete(entries, context.allocator)
	}
}

// The returned path belongs to the test's temporary allocator.
@(private = "file")
test_root :: proc() -> string {
	dir := os.get_env("RAVEN_OUTPUT_DIR", context.temp_allocator)
	if dir == "" {
		system, err := os.temp_directory(context.temp_allocator)
		if err != nil {return ""}
		dir = system
	}
	// Resolve links before handing the fixture to the no-follow file APIs.
	root, err := os.get_absolute_path(dir, context.temp_allocator)
	return "" if err != nil else root
}
