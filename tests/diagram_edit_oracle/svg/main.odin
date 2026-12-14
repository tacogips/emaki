package main

import "core:fmt"
import "core:os"
import catalog "../../../odin/diagram_catalog"
import codec "../../../odin/diagram_io"
import edit "../../../odin/diagram_edit"
import presenter "../../../odin/diagram_presenter"
import svg "../../../odin/diagram_svg"

main :: proc() {
	a := context.allocator
	lib: catalog.Load_Result
	if !catalog.load_builtin(&lib, a) {panic("builtin catalog failed")}
	defer catalog.load_result_destroy(&lib)
	view := catalog.view(&lib.catalog)
	presentation: presenter.Presenter
	if presenter.presenter_init(&presentation, a) != .Ok {panic("presenter init")}
	defer presenter.presenter_destroy(&presentation)
	for file, index in os.args[1:] {
		bytes, err := os.read_entire_file(file, a)
		assert(err == nil)
		defer delete(bytes)
		p: codec.Parse_Result
		codec.parse_doc_jsonl(string(bytes), &p, a)
		defer codec.parse_result_destroy(&p)
		if !p.ok {fmt.panicf("%s line %d: %s", file, p.err.line, p.err.message)}
		s: edit.Session
		if edit.session_init(&s, &p.doc.doc, view, a) != .Ok {fmt.panicf("session %s", file)}
		defer edit.session_destroy(&s)
		src := presenter.Source{
			session = &s, catalog = &lib.catalog, session_epoch = u64(index + 1), catalog_epoch = 1,
		}
		params := presenter.Frame_Params{svg_background = "#fbfafa"}
		bundle: presenter.Bundle
		if presenter.presenter_assemble(&presentation, src, params, &bundle) != .Ok || bundle.reused {
			fmt.panicf("stale presentation on document replacement: %s", file)
		}
		version := bundle.revision
		if presenter.presenter_assemble(&presentation, src, params, &bundle) != .Ok ||
		   !bundle.reused || version != bundle.revision {
			fmt.panicf("unexpected metadata rebuild: %s", file)
		}
		out, status := svg.export_svg(bundle.snapshot, bundle.options, a)
		defer svg.svg_destroy(&out)
		if status != .Ok {fmt.panicf("export %s: %v", file, status)}
		fmt.println(string(out.bytes))
	}
}
