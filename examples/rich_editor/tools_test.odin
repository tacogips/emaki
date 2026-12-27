#+test
#+build darwin
package main

// What the toolbar inserts survives a save, and a document written by the Rust codec
// comes back byte for byte.

import "core:strings"
import "core:testing"
import codec "../../odin/rich_codec"
import rich "../../odin/rich"
import editor "../../odin/rich_editor"

// Written by tests/rich_blocks/rust_document.py, which runs the Rust codec of
// 6937479572a8e8fa83aecd514469fa73a44d409d through tests/codec_oracle/reference.rs:
//   python3 -B tests/rich_blocks/rust_document.py WORK_DIRECTORY
RUST_DOCUMENT :: string(#load("../../tests/rich_blocks/rust-document.json", []u8))

@(private = "file")
saved :: proc(t: ^testing.T, app: ^App) -> string {
	out: codec.Encoded
	defer codec.encoded_destroy(&out)
	testing.expect_value(t, editor.save_document(&app.panel, &out), editor.Error.None)
	return strings.clone(codec.json(&out), context.temp_allocator)
}

@(test)
saved_blocks_reopen :: proc(t: ^testing.T) {
	app, other: App
	if !testing.expect(t, start(&app)) {return}
	defer editor.destroy(&app.panel)
	edits := [?]editor.Event {
		{kind = .Insert, text = "first line"},
		{kind = .Align, align = .Center},
		{kind = .Insert_Element, media = rich.Image{src = "/pictures/photo.png", alt = "photo.png"}},
		{kind = .Insert_Element, media = rich.Video{src = "/movies/clip.mov"}},
	}
	for edit in edits {testing.expect_value(t, editor.edit(&app.panel, edit).err, editor.Error.None)}
	testing.expect_value(t, editor.insert_drawing(&app.panel, "Drawing").err, editor.Error.None)
	first := saved(t, &app)
	for wanted in ([]string{`"align":"center"`, `"src":"/pictures/photo.png"`, `"src":"/movies/clip.mov"`, `"kind":"canvas"`}) {
		testing.expectf(t, strings.contains(first, wanted), "missing %s", wanted)
	}
	if !testing.expect(t, start(&other)) {return}
	defer editor.destroy(&other.panel)
	testing.expect_value(t, editor.load_document(&other.panel, first), editor.Error.None)
	testing.expect_value(t, saved(t, &other), first)
}

@(test)
rust_document_round_trip :: proc(t: ^testing.T) {
	app: App
	if !testing.expect(t, start(&app)) {return}
	defer editor.destroy(&app.panel)
	if !testing.expect_value(t, editor.load_document(&app.panel, RUST_DOCUMENT), editor.Error.None) {return}
	testing.expect_value(t, saved(t, &app), RUST_DOCUMENT)
	// Attached blocks change neither the order nor the bytes.
	blocks: editor.Blocks
	config := editor.Block_Config{label_videos = true}
	if !testing.expect_value(t, editor.attach_blocks(&app.panel, &blocks, config), editor.Error.None) {return}
	testing.expect_value(t, saved(t, &app), RUST_DOCUMENT)
	testing.expect_value(t, editor.close_blocks(&app.panel), editor.Error.None)
}
