#+build darwin
#+test
package main

import "core:os"
import "base:runtime"
import "core:fmt"
import "core:testing"
import codec "../../odin/rich_codec"
import editor "../../odin/rich_editor"

@(test)
save_reopen :: proc(t: ^testing.T) {
	dir, e := os.make_directory_temp(".raven", "snapshots-*", context.temp_allocator)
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
