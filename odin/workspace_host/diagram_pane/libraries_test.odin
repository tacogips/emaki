#+build darwin
#+test
package workspace_diagram

import "core:mem"
import "core:strings"
import "core:testing"
import cat "../../diagram_catalog"
import edit "../../diagram_edit"
import input "../../diagram_input"
import watch "../../diagram_watch"

@(private)
Library_File :: struct {
	content, next: string,
	reads, switch_after: int,
	missing: bool,
}

@(private)
library_read :: proc(data: rawptr, path: string, limit: u64, allocator: mem.Allocator) -> ([]u8, watch.Ident, watch.Read_Status) {
	// lifetime: each test keeps the reader state alive until the pane is destroyed.
	file := (^Library_File)(data)
	file.reads += 1
	if file.missing {return nil, {}, .Missing}
	content := file.content
	if file.reads == file.switch_after {file.content = file.next}
	if u64(len(content)) > limit {return nil, {}, .Too_Large}
	id := watch.Ident{dev = 1, ino = 1, size = i64(len(content))}
	if content == "" {return nil, id, .Ok}
	bytes, err := make([]u8, len(content), allocator)
	if err != nil {return nil, {}, .Allocation}
	copy(bytes, content)
	return bytes, id, .Ok
}

@(private)
library_shape :: proc(t: ^testing.T, id: string) -> string {
	source := cat.BUILTIN_FLOWCHART_JSONL
	rest := source[strings.index_byte(source, '\n') + 1:]
	line := rest[:strings.index_byte(rest, '\n') + 1]
	result, replaced := strings.replace(line, "flowchart/rect", id, 1, context.temp_allocator)
	testing.expect(t, replaced)
	return result
}

@(private)
library_fixture :: proc(t: ^testing.T, p: ^Pane, file: ^Library_File) -> bool {
	return testing.expect(t, init(p, BATCH, 1, libraries = {"shapes.jsonl"}, reader = {data = file, read = library_read}))
}

@(test)
own_shapes_appear :: proc(t: ^testing.T) {
	file := Library_File{content = library_shape(t, "custom/rect")}
	p: Pane
	defer destroy(&p)
	if !library_fixture(t, &p, &file) {return}
	testing.expect_value(t, len(cat.view(active_catalog(&p)).shapes), len(cat.view(&p.catalog.catalog).shapes) + 1)
	testing.expect(t, cat.get(active_catalog(&p), "custom/rect") != nil)
	testing.expect_value(t, libraries_warning(&p), "")
}

@(test)
bad_file_keeps_the_old :: proc(t: ^testing.T) {
	file := Library_File{content = library_shape(t, "custom/rect")}
	p: Pane
	defer destroy(&p)
	if !library_fixture(t, &p, &file) {return}
	active, epoch, slot := p.active, p.catalog_epoch, p.slot
	snapshot := edit.snapshot(&p.session)
	history := edit.history_info(&p.session, false)
	file.content = "{broken"
	testing.expect_value(t, libraries_poll(&p, 1, true), Library_Outcome.Failed)
	testing.expect(t, p.active == active && p.catalog_epoch == epoch && p.slot == slot)
	testing.expect(t, edit.snapshot(&p.session).doc == snapshot.doc && edit.generation(&p.session) == snapshot.generation)
	testing.expect_value(t, edit.history_info(&p.session, false), history)
	testing.expect(t, libraries_warning(&p) != "")
}

@(test)
changed_during_verify_is_rejected :: proc(t: ^testing.T) {
	file := Library_File{content = library_shape(t, "custom/rect")}
	p: Pane
	defer destroy(&p)
	if !library_fixture(t, &p, &file) {return}
	active, generation := p.active, edit.generation(&p.session)
	file.content = library_shape(t, "custom/fresh")
	file.next = library_shape(t, "custom/other")
	file.switch_after = file.reads + 1
	testing.expect_value(t, libraries_poll(&p, 1, true), Library_Outcome.Rejected)
	testing.expect(t, p.active == active && edit.generation(&p.session) == generation)
	testing.expect(t, libraries_warning(&p) != "")
}

@(test)
draft_defers_the_poll :: proc(t: ^testing.T) {
	file := Library_File{content = library_shape(t, "custom/rect")}
	p: Pane
	defer destroy(&p)
	if !library_fixture(t, &p, &file) {return}
	p.ctrl.draft.active = true
	reads := file.reads
	testing.expect_value(t, libraries_poll(&p, 1, true), Library_Outcome.Skipped)
	testing.expect_value(t, file.reads, reads)
	testing.expect(t, p.ctrl.draft.active)
}

@(test)
removed_tool_selects :: proc(t: ^testing.T) {
	file := Library_File{content = library_shape(t, "custom/rect")}
	p: Pane
	defer destroy(&p)
	if !library_fixture(t, &p, &file) {return}
	i, ok := cat.find_index(p.active, "custom/rect")
	if !testing.expect(t, ok) {return}
	p.shape_index = i
	if applied, _ := set_tool(&p, .Insert); !testing.expect(t, applied) {return}
	file.content = ""
	testing.expect_value(t, libraries_poll(&p, 1, true), Library_Outcome.Committed)
	testing.expect_value(t, p.ctrl.tool, input.Tool_Kind.Select)
	testing.expect(t, cat.get(p.active, "custom/rect") == nil)
	testing.expect_value(t, p.catalog_epoch, u64(2))
}

@(test)
missing_file_starts_builtin :: proc(t: ^testing.T) {
	file := Library_File{missing = true}
	p: Pane
	defer destroy(&p)
	if !library_fixture(t, &p, &file) {return}
	testing.expect(t, p.active == &p.catalog.catalog && libraries_warning(&p) != "")
	file.missing, file.content = false, library_shape(t, "custom/rect")
	testing.expect_value(t, libraries_poll(&p, 1, true), Library_Outcome.Committed)
	testing.expect(t, cat.get(p.active, "custom/rect") != nil && libraries_warning(&p) == "")
}
