package main

import "core:fmt"
import "core:os"
import "core:strings"
import d "../../odin/drawing"
import g "../../odin/drawing_input"
import docpkg "../../odin/document"
import rich "../../odin/rich"
import codec "../../odin/rich_codec"

// Exercise a live text and canvas edit with independently owned mutable
// stores. The decoded envelope supplies only read-only views.
edit_and_save :: proc(src: string) {
	env: codec.Doc_Envelope
	defer codec.destroy(&env)
	assert(codec.decode(&env, src).code == .None)
	v := codec.view(&env)
	store: rich.Rich_Store
	rich.store_init(&store)
	defer rich.store_destroy(&store)
	assert(codec.restore_store(&store, &env) == .None)
	text: docpkg.Document
	assert(docpkg.document_init(&text, v.text) == .None)
	defer docpkg.document_destroy(&text)
	applied, edit_err := rich.apply_edit(&store, &text, {0, 0, "追記😀"})
	assert(applied && edit_err == .None)
	assert(len(v.canvases) == 1)
	source := &v.canvases[0]
	live: [1]d.Canvas_Doc
	c := &live[0]
	err, _ := d.canvas_restore(c, source.id, source.title, source.camera, d.shapes(source))
	assert(err == .None)
	defer d.canvas_destroy(c)
	ctrl: g.Controller
	assert(g.init(&ctrl, c, true) == .None)
	defer g.destroy(&ctrl)
	assert(g.dispatch(&ctrl, g.Set_Bounds{{true, {{8,16},{100,100}}}}).err == .None)
	assert(g.dispatch(&ctrl, g.Set_Tool{.Arrow}).err == .None)
	assert(g.dispatch(&ctrl, g.Down{.Left,{20,28}}).err == .None)
	token := g.state(&ctrl).left
	assert(.Changed in g.dispatch(&ctrl, g.Up{.Left,token,{50,43}}).events)
	assert(.Changed in g.dispatch(&ctrl, g.Toolbar{.Undo}).events)
	assert(.Changed in g.dispatch(&ctrl, g.Toolbar{.Redo}).events)
	v.text = docpkg.document_text(&text)
	v.spans, v.blocks, v.elements = rich.spans(&store), rich.blocks(&store), rich.elements(&store)
	v.canvases = live[:]
	saved: codec.Encoded
	defer codec.encoded_destroy(&saved)
	assert(codec.encode(&saved, v).code == .None)
	assert(codec.decode(&env, codec.json(&saved)).code == .None)
	fmt.printfln("ok\t%s", codec.json(&saved))
}

main :: proc() {
	assert(len(os.args) == 2 || len(os.args) == 3)
	data, err := os.read_entire_file(os.args[1], context.allocator)
	assert(err == nil)
	defer delete(data)
	lines := strings.split(string(data), "\n")
	defer delete(lines)
	assert(len(lines) > 1 && lines[len(lines)-1] == "")

	if len(os.args) == 3 {
		assert(os.args[2] == "--edit")
		edit_and_save(lines[0])
		return
	}

	doc: codec.Doc_Envelope
	defer codec.destroy(&doc)
	saved, probe: codec.Encoded
	defer codec.encoded_destroy(&saved)
	defer codec.encoded_destroy(&probe)
	for line, i in lines[:len(lines)-1] {
		status := codec.decode(&doc, line)
		if status.code == .None {
			assert(codec.encode(&saved, codec.view(&doc)).code == .None)
			fmt.printfln("ok\t%s", codec.json(&saved))
		} else {
			// A bad input must leave the previous successful decode intact.
			assert(i > 0)
			assert(codec.encode(&probe, codec.view(&doc)).code == .None)
			assert(codec.json(&saved) == codec.json(&probe))
			buf: [64]u8
			fmt.printfln("error\t%d\t%s", status.offset, codec.error_message(status, &buf))
		}
	}
}
