#+build darwin
#+test
package pdf_source

import "base:runtime"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:thread"
import "core:time"
import page "../page"
import fx "fixture"

range_place :: proc(t: ^testing.T, text, query: string, loc := #caller_location) -> page.Text_Place {
	i := strings.index(text, query)
	if !testing.expectf(t, i >= 0, "expected %q in %q", query, text, loc = loc) do return {}
	return {text = text, start = uint(i), end = uint(i + len(query))}
}

// Owned by the test.
range_copy :: proc(t: ^testing.T, s: Source) -> string {
	value, has, err := extract_page_text(s, 0)
	testing.expect(t, has && err == .None)
	return value
}

range_x :: proc(t: ^testing.T, r: page.Norm_Rect, lo, hi: int, loc := #caller_location) {
	testing.expectf(t, abs(int(r.x0)-lo) <= 1 && abs(int(r.x1)-hi) <= 1,
		"wanted x %d..%d, got %v", lo, hi, r, loc = loc)
}

range_row :: proc(t: ^testing.T, r: page.Norm_Rect, baseline: f64, loc := #caller_location) {
	top := (800 - baseline - 24) * 12.5
	bottom := (800 - baseline + 8) * 12.5
	testing.expectf(t, f64(r.y0) >= top-1 && f64(r.y1) <= bottom+1 &&
		f64(r.y0) <= (800-baseline-8)*12.5+1 && f64(r.y1) >= (800-baseline)*12.5-1,
		"box %v does not cover the baseline and x-height at y %g within the line pitch", r, baseline, loc = loc)
}

@(test)
range_lines_and_columns :: proc(t: ^testing.T) {
	data := fx.text_page(fx.WRAPPED_CONTENT, 0, {}, false)
	defer delete(data)
	s := open_ok(t, data)
	defer close(&s)
	text := range_copy(t, s)
	defer delete(text)
	out: [4]page.Norm_Rect
	n, status, err := page.page_source_text_boxes(page_source(s), 0, range_place(t, text, "epsilon\ncontinues"), out[:])
	testing.expectf(t, n == 2 && status == .Ok && err == .None, "wrapped hit: %d %v %v", n, status, err)
	// 16pt Helvetica: prefix 11117 AFM units, epsilon 3168, continues 4280.
	range_x(t, out[0], 3964, 4810)
	range_x(t, out[1], 1000, 2142)
	range_row(t, out[0], 700)
	range_row(t, out[1], 676)
	n, status, err = page.page_source_text_boxes(page_source(s), 0, range_place(t, text, "beta gamma"), out[:])
	testing.expect(t, n == 1 && status == .Ok && err == .None)
	range_row(t, out[0], 700)

	gutter := fx.text_page(fx.GUTTER_CONTENT, 0, {}, false)
	defer delete(gutter)
	g := open_ok(t, gutter)
	defer close(&g)
	copy := range_copy(t, g)
	defer delete(copy)
	n, status, err = page.page_source_text_boxes(page_source(g), 0, range_place(t, copy, "left right"), out[:])
	testing.expectf(t, n == 2 && status == .Ok && err == .None, "gutter: %d %v %v", n, status, err)
	// left is 1334 AFM units from x=60, right is 1945 units from x=160.
	range_x(t, out[0], 1000, 1356)
	range_x(t, out[1], 2666, 3186)
	range_row(t, out[0], 700)
	range_row(t, out[1], 700)
}

@(test)
range_block_runs :: proc(t: ^testing.T) {
	data := fx.text_page(fx.GUTTER_CONTENT, 0, {}, false)
	defer delete(data)
	s := open_ok(t, data)
	defer close(&s)
	view := page_source(s)
	lease, has, res := page.page_source_text_layer(view, 0)
	defer page.text_layer_lease_release(&lease)
	bi := block_with_prefix(lease.layer, "left")
	if !testing.expect(t, has && res == .None && bi >= 0) do return
	b := lease.layer.blocks[bi]
	testing.expect_value(t, b.text, "left more")
	out: [4]page.Norm_Rect
	n, status, err := page.page_source_text_boxes(view, 0, {.Block, b.id, b.text, 0, 9}, out[:])
	testing.expectf(t, n == 2 && status == .Ok && err == .None, "block hit: %d %v %v", n, status, err)
	// more is 2278 AFM units from x=60. No box extends into the right column.
	range_x(t, out[0], 1000, 1356)
	range_x(t, out[1], 1000, 1608)
	range_row(t, out[0], 700)
	range_row(t, out[1], 676)
}

@(test)
range_rotated_and_cropped :: proc(t: ^testing.T) {
	for rotation in ([?]int{90, 180, 270}) {
		data := fx.text_page(fx.WRAPPED_CONTENT, rotation, {}, false)
		defer delete(data)
		s := open_ok(t, data)
		defer close(&s)
		txt := range_copy(t, s)
		defer delete(txt)
		out: [2]page.Norm_Rect
		n, status, err := page.page_source_text_boxes(page_source(s), 0, range_place(t, txt, "epsilon"), out[:])
		testing.expect(t, n == 1 && status == .Ok && err == .None)
		// From page x=237.872..288.560 at baseline 700 on 600 x 800:
		// (y,x), (600-x,y), (800-y,600-x), in top-left display points.
		r := out[0]
		switch rotation {
		case 90:
			range_x(t, {r.y0, 0, r.y1, 0}, 3964, 4810)
			range_row(t, {0, 10000-r.x1, 0, 10000-r.x0}, 700)
		case 180:
			range_x(t, r, 5190, 6036)
			range_row(t, {0, 10000-r.y1, 0, 10000-r.y0}, 700)
		case 270:
			range_x(t, {r.y0, 0, r.y1, 0}, 5190, 6036)
			range_row(t, {0, r.x0, 0, r.x1}, 700)
		}
	}

	data := fx.text_page(fx.WRAPPED_CONTENT, 0, {30, 600, 160, 704}, true)
	defer delete(data)
	s := open_ok(t, data)
	defer close(&s)
	txt := range_copy(t, s)
	defer delete(txt)
	out: [2]page.Norm_Rect
	n, status, err := page.page_source_text_boxes(page_source(s), 0, range_place(t, txt, "gam"), out[:])
	testing.expect(t, n == 1 && status == .Ok && err == .None)
	// Prefix "Alpha beta " is 5059 AFM units: (140.944 - 30) / 130. End clipped at crop edge.
	range_x(t, out[0], 8534, 10000)
	_, status, err = page.page_source_text_boxes(page_source(s), 0, range_place(t, WRAP_TEXT, "gam"), out[:])
	testing.expect(t, status == .Text_Differs && err == .None)
}

RANGE_JAPANESE_MAP :: "3 beginbfchar\n<0001> <65E5>\n<0002> <672C>\n<0003> <8A9E>\nendbfchar"
RANGE_VERTICAL :: "BT /F1 24 Tf 500 700 Td <00010002000300010002> Tj ET"

@(test)
range_vertical_and_sideways :: proc(t: ^testing.T) {
	data := fx.range_cid(RANGE_VERTICAL, "Identity-V", RANGE_JAPANESE_MAP)
	defer delete(data)
	s := open_ok(t, data)
	defer close(&s)
	txt := range_copy(t, s)
	defer delete(txt)
	out: [4]page.Norm_Rect
	// Identity-V, origin (500, 700), 24pt advance. Characters two through four span
	// x=488..512 and y=604..676, before top-left normalization.
	want := page.Norm_Rect{8133, 1550, 8534, 2450}
	n, status, err := page.page_source_text_boxes(page_source(s), 0, range_place(t, txt, "本語日"), out[:])
	testing.expectf(t, n == 1 && status == .Ok && err == .None, "vertical page: %d %v %v", n, status, err)
	testing.expect_value(t, out[0], want)
	lease, has, lres := page.page_source_text_layer(page_source(s), 0)
	defer page.text_layer_lease_release(&lease)
	bi := block_with_prefix(lease.layer, "日")
	if testing.expectf(t, has && lres == .None && bi >= 0, "vertical layer: %d %v", len(lease.layer.blocks), lres) {
		b := lease.layer.blocks[bi]
		hit := range_place(t, b.text, "本語日")
		hit.of, hit.block = .Block, b.id
		n, status, err = page.page_source_text_boxes(page_source(s), 0, hit, out[:])
		testing.expectf(t, n == 1 && status == .Ok && err == .None, "vertical block %q: %d %v %v", b.text, n, status, err)
		testing.expect_value(t, out[0], want)
	}
	two := fx.range_cid(RANGE_VERTICAL+"\nBT /F1 24 Tf 450 700 Td <000300020001> Tj ET", "Identity-V", RANGE_JAPANESE_MAP)
	defer delete(two)
	v := open_ok(t, two)
	defer close(&v)
	copy := range_copy(t, v)
	defer delete(copy)
	n, status, err = page.page_source_text_boxes(page_source(v), 0, {text = copy, end = uint(len(copy))}, out[:])
	testing.expectf(t, n == 2 && status == .Ok && err == .None, "two vertical lines: %q %d %v %v", copy, n, status, err)

	turned := fx.text_page("BT /F1 16 Tf 0 1 -1 0 100 100 Tm (Alpha beta gamma delta epsilon) Tj ET", 0, {}, false)
	defer delete(turned)
	h := open_ok(t, turned)
	defer close(&h)
	copy_turned := range_copy(t, h)
	defer delete(copy_turned)
	n, status, err = page.page_source_text_boxes(page_source(h), 0, range_place(t, copy_turned, "beta gamma"), out[:])
	testing.expect(t, n == 1 && status == .Ok && err == .None)
	// Helvetica prefix "Alpha " is 2835 units and "beta gamma" 5558 units,
	// along positive page y from 100. Normalize y in reverse on 800pt media.
	range_x(t, {out[0].y0, 0, out[0].y1, 0}, 7071, 8183)
}

@(test)
range_ligature_hyphen_repeat :: proc(t: ^testing.T) {
	data := fx.range_cid("BT /F1 24 Tf 60 700 Td <000100020003> Tj ET", "Identity-H",
		"3 beginbfchar\n<0001> <006F0066>\n<0002> <006600690063>\n<0003> <0065>\nendbfchar")
	defer delete(data)
	s := open_ok(t, data)
	defer close(&s)
	out: [4]page.Norm_Rect
	for q, i in ([?]string{"i", "ffi"}) {
		n, status, err := page.page_source_text_boxes(page_source(s), 0, range_place(t, "office", q), out[:])
		testing.expectf(t, n == 1 && status == .Ok && err == .None, "ligature %s: %d %v %v", q, n, status, err)
		// Each code advances 24pt from x=60, so the partial glyph covers a whole cell.
		range_x(t, out[0], 1400 if i == 0 else 1000, 1800)
	}

	lines := fx.text_page("BT /F1 16 Tf 60 700 Td (exam-) Tj 0 -24 Td (ple) Tj ET", 0, {}, false)
	defer delete(lines)
	h := open_ok(t, lines)
	defer close(&h)
	for copy in ([?]string{"exam-\nple", " exam-\r\n\r\nple "}) {
		n, status, err := page.page_source_text_boxes(page_source(h), 0, {text = copy, end = uint(len(copy))}, out[:])
		testing.expect(t, n == 2 && status == .Ok && err == .None)
		range_row(t, out[0], 700)
		range_row(t, out[1], 676)
	}
	n, status, err := page.page_source_text_boxes(page_source(h), 0, {text = "example", end = 7}, out[:])
	testing.expect(t, n == 0 && status == .Text_Differs && err == .None)

	repeated := fx.text_page("BT /F1 16 Tf 60 700 Td (echo) Tj 0 -100 Td (echo) Tj ET", 0, {}, false)
	defer delete(repeated)
	r := open_ok(t, repeated)
	defer close(&r)
	n, status, err = page.page_source_text_boxes(page_source(r), 0, {text = "echo\necho", start = 5, end = 9}, out[:])
	testing.expect(t, n == 1 && status == .Ok && err == .None)
	range_row(t, out[0], 600)
}

@(test)
range_refusals :: proc(t: ^testing.T) {
	data := fx.one_line(0, FULL_CROP, false, "Lean")
	defer delete(data)
	s := open_ok(t, data)
	defer close(&s)
	Case :: struct {index: u32, place: page.Text_Place, status: page.Boxes_Status}
	for c in ([?]Case{
		{0, {text = "Lean"}, .Empty}, {1, {text = " ", end = 1}, .Empty},
		{1, {text = "Lean", start = 2, end = 1}, .Bad_Range},
		{0, {text = "Lean", end = 5}, .Bad_Range}, {0, {text = "日", start = 1, end = 3}, .Bad_Range},
		{1, {text = "Lean", end = 4}, .Bad_Page}, {max(u32), {text = "Lean", end = 4}, .Bad_Page},
		{0, {.Block, 42, "Lean", 0, 4}, .Text_Differs},
		{0, {text = "lean", end = 4}, .Text_Differs},
		{0, {text = "Leanx", end = 4}, .Text_Differs},
		{0, {text = "Lea", end = 3}, .Text_Differs},
	}) {
		n, status, err := page.page_source_text_boxes(page_source(s), c.index, c.place, nil)
		testing.expectf(t, n == 0 && status == c.status && err == .None, "%v: got %d %v %v", c, n, status, err)
	}
	blank := fx.shapes(0, FULL_CROP, false)
	defer delete(blank)
	b := open_ok(t, blank)
	defer close(&b)
	n, status, err := page.page_source_text_boxes(page_source(b), 0, {.Block, 42, "Lean", 0, 4}, nil)
	testing.expect(t, n == 0 && status == .No_Text && err == .None)
	n, status, err = page.page_source_text_boxes({}, 1, {text = "Lean", end = 5}, nil)
	testing.expect(t, n == 0 && status == .Unsupported && err == .None)
}

@(thread_local)
range_hook_count: int

@(thread_local)
range_hook_token: page.Cancel_Token

range_cancel_second :: proc() {
	range_hook_count += 1
	if range_hook_count == 2 do page.cancel_token_cancel(range_hook_token)
}

@(test)
range_cancel_and_limit :: proc(t: ^testing.T) {
	data := fx.text_page("BT /F1 16 Tf 60 700 Td (one) Tj 0 -24 Td (two) Tj 0 -24 Td (three) Tj ET", 0, {}, false)
	defer delete(data)
	s := open_ok(t, data)
	defer close(&s)
	view := page_source(s)
	out := [4]page.Norm_Rect{{1, 2, 3, 4}, {1, 2, 3, 4}, {1, 2, 3, 4}, {1, 2, 3, 4}}
	place := page.Text_Place{text = "one\ntwo\nthree", end = 7}
	for limit in 0 ..= 3 {
		n, status, err := page.page_source_text_boxes(view, 0, place, out[:limit])
		testing.expectf(t, n == min(limit, 2) && status == (.More if limit < 2 else .Ok) && err == .None,
			"limit %d: got %d %v %v", limit, n, status, err)
		testing.expect_value(t, out[limit], page.Norm_Rect{1, 2, 3, 4})
		if n >= 1 do range_row(t, out[0], 700)
		if n >= 2 do range_row(t, out[1], 676)
	}

	first, fres := page.cancel_token_create()
	if !testing.expect_value(t, fres, page.Resource_Error.None) do return
	defer page.cancel_token_release(&first)
	page.cancel_token_cancel(first)
	n, status, err := page.page_source_text_boxes(view, max(u32), {}, out[:], &first)
	testing.expect(t, n == 0 && status == .Cancelled && err == .None)

	token, tres := page.cancel_token_create()
	if !testing.expect_value(t, tres, page.Resource_Error.None) do return
	defer page.cancel_token_release(&token)
	range_hook_token, range_hook_count = token, 0
	hooks.range_step = range_cancel_second
	// Block cuts remain separate across line breaks, making the second selection
	// happen after the first result has been produced.
	n, status, err = page.page_source_text_boxes(view, 0, {.Block, 0, "one two three", 0, 13}, out[:], &token)
	hooks.range_step = nil
	range_hook_token = {}
	testing.expectf(t, n == 0 && status == .Cancelled && err == .None, "mid-selection cancel: %d %v %v", n, status, err)
	testing.expect_value(t, range_hook_count, 2)

	wait_token, wres := page.cancel_token_create()
	if !testing.expect_value(t, wres, page.Resource_Error.None) do return
	defer page.cancel_token_release(&wait_token)
	Job :: struct {
		ready: sync.Wait_Group,
		source: page.Page_Source,
		token: page.Cancel_Token,
		n: int,
		status: page.Boxes_Status,
		err: page.Resource_Error,
	}
	// lifetime: this test owns job, the source, and wait_token until thread.destroy joins.
	job := Job{source = view, token = wait_token}
	st := state_of(s.state)
	sync.mutex_lock(&st.kit_mu)
	sync.wait_group_add(&job.ready, 1)
	Worker_Data :: struct {
		// lifetime: job is owned by the test until it joins the worker.
		job: ^Job,
	}
	worker := thread.create_and_start_with_poly_data(Worker_Data{&job}, proc(data: Worker_Data) {
		j := data.job
		hooks.range_before_lock = &j.ready
		defer hooks.range_before_lock = nil
		j.n, j.status, j.err = page.page_source_text_boxes(j.source, 0, {text = "one\ntwo\nthree", end = 3}, nil, &j.token)
	})
	if worker == nil {
		sync.mutex_unlock(&st.kit_mu)
		testing.expect(t, false, "worker did not start")
		return
	}
	testing.expect(t, sync.wait_group_wait_with_timeout(&job.ready, 10 * time.Second), "worker reached kit_mu")
	page.cancel_token_cancel(wait_token)
	sync.mutex_unlock(&st.kit_mu)
	thread.destroy(worker)
	testing.expect(t, job.n == 0 && job.status == .Cancelled && job.err == .None)
}

@(test)
range_supplied_text :: proc(t: ^testing.T) {
	data := fx.shapes(0, FULL_CROP, false)
	defer delete(data)
	s := open_ok(t, data)
	defer close(&s)
	view := page_source(s)
	hello := [2]page.Word_Box{{0, 5, {1000, 1000, 3000, 2000}}, {6, 11, {3200, 1000, 5200, 2000}}}
	cat := [1]page.Word_Box{{0, 12, {1000, 3000, 2500, 4000}}}
	blocks := [2]page.Text_Block{{id = 4, text = "Hello world", words = hello[:]}, {id = 9, text = "猫です。", words = cat[:]}}
	testing.expect_value(t, set_text_layer(s, 0, {blocks = blocks[:]}), Supply_Status.Ok)
	out: [2]page.Norm_Rect
	n, status, err := page.page_source_text_boxes(view, 0, {.Block, 4, blocks[0].text, 0, 11}, out[:])
	testing.expect(t, n == 1 && status == .Ok && err == .None)
	testing.expect_value(t, out[0], page.Norm_Rect{1000, 1000, 5200, 2000})
	hit := page.Text_Place{text = "Hello world\n猫です。", start = 6, end = 15}
	n, status, err = page.page_source_text_boxes(view, 0, hit, out[:])
	testing.expect(t, n == 2 && status == .Ok && err == .None)
	testing.expect_value(t, out, [2]page.Norm_Rect{hello[1].rect, cat[0].rect})
	blocks[0].text = "Jello world"
	testing.expect_value(t, set_text_layer(s, 0, {blocks = blocks[:]}), Supply_Status.Ok)
	n, status, err = page.page_source_text_boxes(view, 0, hit, out[:])
	testing.expect(t, n == 0 && status == .Text_Differs && err == .None)
	testing.expect(t, clear_text_layer(s, 0))
	n, status, err = page.page_source_text_boxes(view, 0, hit, out[:])
	testing.expect(t, n == 0 && status == .No_Text && err == .None)
}

@(test)
range_allocation_sweep :: proc(t: ^testing.T) {
	data := fx.text_page(fx.GUTTER_CONTENT, 0, {}, false)
	defer delete(data)
	s := open_ok(t, data)
	defer close(&s)
	txt := range_copy(t, s)
	defer delete(txt)
	view := page_source(s)
	for hit in ([?]page.Text_Place{range_place(t, txt, "left right"), {.Block, 0, "left more", 0, 9}}) {
		finished := false
		out: [4]page.Norm_Rect
		for fail_at in 1 ..= SWEEP_LIMIT {
			c: Counting
			allocator := counting_make(&c, fail_at)
			n, status, res := page.page_source_text_boxes(view, 0, hit, out[:], nil, allocator)
			expect_sweep_class(t, res, c, fail_at)
			testing.expect_value(t, c.live, 0)
			if res == .None {
				testing.expect(t, n == 2 && status == .Ok)
				finished = true
				break
			}
			testing.expect(t, n == 0 && status == .Unsupported && res == .Out_Of_Memory)
			again, ok, err := page.page_source_text_boxes(view, 0, hit, out[:])
			testing.expect(t, again == 2 && ok == .Ok && err == .None)
		}
		testing.expect(t, finished)
	}
}

Range_Wrapper :: struct {
	// lifetime: the test owns the underlying source and layer storage through the calls.
	inner: page.Page_Source,
	layer: page.Text_Layer,
}

range_wrapper_boxes :: proc(raw: rawptr, index: u32, place: page.Text_Place, out: []page.Norm_Rect,
	cancel: ^page.Cancel_Token, allocator: runtime.Allocator) -> (int, page.Boxes_Status, page.Resource_Error) {
	w := cast(^Range_Wrapper)raw
	if index == 0 do return page.page_source_text_boxes(w.inner, index, place, out, cancel, allocator)
	if index != 1 do return 0, .Bad_Page, .None
	n, status := page.layer_text_boxes(w.layer, place, {300, 200}, out, cancel)
	return n, status, .None
}

@(test)
range_through_a_wrapper :: proc(t: ^testing.T) {
	data := fx.text_page("BT /F1 16 Tf 60 700 Td (left) Tj ET", 0, {}, false)
	defer delete(data)
	s := open_ok(t, data)
	defer close(&s)
	words := [1]page.Word_Box{{0, 4, {2000, 1000, 4000, 2000}}}
	blocks := [1]page.Text_Block{{id = 9, text = "left", words = words[:]}}
	wrapper := Range_Wrapper{page_source(s), {blocks = blocks[:]}}
	table := page.Page_Source_Table{text_boxes = range_wrapper_boxes}
	view := page.Page_Source{state = &wrapper, table = &table}
	out: [1]page.Norm_Rect
	n, status, err := page.page_source_text_boxes(view, 0, {text = "left", end = 4}, out[:])
	testing.expect(t, n == 1 && status == .Ok && err == .None)
	range_x(t, out[0], 1000, 1356)
	n, status, err = page.page_source_text_boxes(view, 1, {.Block, 9, "left", 0, 4}, out[:])
	testing.expect(t, n == 1 && status == .Ok && err == .None)
	testing.expect_value(t, out[0], words[0].rect)
}
