package main

import "core:os"
import m "../../../markup"
import t "../.."

main :: proc() {
	if len(os.args) != 3 do os.exit(2)
	doc, err := m.parse("x", context.allocator, .Typst)
	if err != .None do os.exit(2)
	defer m.destroy(&doc)
	cfg := t.Config{compiler = os.args[1], scratch_root = os.args[2]}
	res, _ := t.render(&cfg, &doc, 0, context.allocator, context.allocator)
	m.result_destroy(&res)
}
