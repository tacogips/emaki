#+build darwin
#+test
package reading

import "core:testing"
import demo "../consumer/demo"
import pdf "../../pdf_source"
import rd "../../pdf_reader"
import cv "../../catalog_view"

@(test)
catalog_and_reader_share_one_live_document :: proc(t: ^testing.T) {
	doc, err, res := demo.open()
	if !testing.expect(t, err == .None && res == .None) {return}
	defer pdf.close(&doc)
	p: Pair
	src := pdf.page_source(doc)
	testing.expect(t, !init(&p, {}, nil))
	if !testing.expect(t, init(&p, src, nil)) {return}
	defer testing.expect(t, close(&p))
	testing.expect(t, !init(&p, src, nil))
	target := rd.Frame_Params{logical = {248, 504}, pixels = {248, 504}, clip = {0, 0, 248, 504}}
	testing.expect(t, cv.set_viewport(p.catalog, {0,0,248,504}, target) == .None)
	testing.expect(t, !activate(&p, cv.key(p.catalog, .Right, true).event))
	testing.expect_value(t, p.reader.cur, u32(0))
	event := cv.key(p.catalog, .Enter, true).event
	testing.expect(t, activate(&p, event))
	testing.expect_value(t, p.reader.cur, u32(1))
	for i in 0..<4 {
		bad := event
		switch i {
		case 0: bad.owner = nil
		case 1: bad.source_id += 1
		case 2: bad.page = 5
		case 3: bad.generation += 1
		}
		testing.expect(t, !activate(&p, bad))
		testing.expect_value(t, p.reader.cur, u32(1))
	}
	frame, e := cv.prepare(p.catalog, nil)
	if !testing.expect(t, e == .None) {return}
	testing.expect(t, rd.reader_set_bounds(&p.reader, true, {0,0,248,504}) == .None)
	ticket, status := rd.reader_prepare(&p.reader, nil, target)
	if !testing.expect(t, status == .None) {
		rd.frame_abort(frame)
		return
	}
	testing.expect(t, !close(&p))
	testing.expect(t, rd.frame_abort(frame))
	testing.expect(t, !close(&p))
	testing.expect(t, rd.ticket_abort(ticket))
	testing.expect(t, close(&p))
	testing.expect(t, !activate(&p, event))
	if !testing.expect(t, init(&p, src, nil)) {return}
	testing.expect(t, !activate(&p, event))
	testing.expect_value(t, p.reader.cur, u32(0))
}
