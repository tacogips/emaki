#+build darwin
#+test
package pdf_source

import "base:runtime"
import "core:sync"
import "core:testing"
import "core:thread"
import page "../page"
import fx "fixture"

@(test)
supplied_find_select_copy :: proc(t: ^testing.T) {
	data := fx.hello_scan()
	defer delete(data)
	s := open_ok(t, data)
	defer close(&s)
	w := [3]page.Word_Box{{0,5,{1000,1000,3000,2000}}, {6,11,{3200,1000,5200,2000}}, {0,12,{1000,3000,2500,4000}}}
	b := [2]page.Text_Block{{0,"Hello world",w[:2]}, {1,"猫です。",w[2:]}}
	if !testing.expect_value(t, set_text_layer(s, 0, {b[:]}), Supply_Status.Ok) {return}
	// Both original slices may change as soon as set returns.
	w[0].rect = {}
	b[0].text = ""
	text, has, err := extract_page_text(s, 0)
	defer delete(text)
	testing.expect(t, err == .None && has && text == "Hello world\n猫です。")
	regional, region_has, region_err := extract_region_text(s, 0, {900,900,3100,2100})
	defer delete(regional)
	testing.expect(t, region_err == .None && region_has && regional == "Hello")
	boxes, locate_err := locate_text(s, 0, "hello WORLD")
	defer delete(boxes)
	testing.expect(t, locate_err == .None && len(boxes) == 1 && boxes[0] == page.Norm_Rect{1000,1000,5200,2000},
		"locate uses supplied whole-word boxes")
	view := page_source(s)
	found, find_err := page.find_text(view, "world")
	defer page.match_list_destroy(&found)
	testing.expect(t, find_err == .None && len(found.items) == 1 && found.items[0].start == 6 && found.items[0].end == 11)
	lease, present, lease_err := page.page_source_text_layer(view, 0)
	defer page.text_layer_lease_release(&lease)
	if !testing.expect(t, lease_err == .None && present) {return}
	poly := [4]page.Norm_Pt{{900,2900},{2600,2900},{2600,4100},{900,4100}}
	selected, ok, select_err := page.select_lasso(lease.layer, nil, poly[:], {})
	defer page.selection_destroy(&selected)
	testing.expect(t, ok && select_err == .None && selected.text == "猫です。")
	testing.expect(t, clear_text_layer(s, 0))
	after, _, after_err := extract_page_text(s, 0)
	defer delete(after)
	testing.expect(t, after_err == .None && after == "" && !has_supplied_text(s, 0))
}

@(test)
supplied_refusals_and_leases :: proc(t: ^testing.T) {
	data := fx.hello_scan()
	defer delete(data)
	counter: Counting
	a := counting_make(&counter, 0)
	s := open_ok(t, data, a)
	defer close(&s)
	w := [1]page.Word_Box{{0,3,{100,200,300,400}}}
	b := [1]page.Text_Block{{8,"猫",w[:]}}
	layer := page.Text_Layer{b[:]}
	testing.expect_value(t, set_text_layer(Source{}, 0, layer), Supply_Status.Closed)
	testing.expect_value(t, set_text_layer(s, 1, layer), Supply_Status.Bad_Page)
	testing.expect_value(t, text_revision(s), u64(0))
	base := counter.count
	live := counter.live
	// Four deep-copy requests, then the page-owner table.
	for i in 1 ..= 5 {
		counter.fail_at = counter.count+i
		testing.expect_value(t, set_text_layer(s, 0, layer), Supply_Status.Out_Of_Memory)
		testing.expect(t, text_revision(s) == 0 && counter.live == live)
	}
	counter.fail_at = 0
	if !testing.expect_value(t, set_text_layer(s, 0, layer), Supply_Status.Ok) {return}
	testing.expect(t, counter.count > base && text_revision(s) == 1 && has_supplied_text(s, 0))

	lease, present, err := page.page_source_text_layer(page_source(s), 0)
	defer page.text_layer_lease_release(&lease)
	if !testing.expect(t, present && err == .None && len(lease.layer.blocks) == 1) {return}
	lease_counter: Counting
	for i in 1 ..= 4 {
		lease_alloc := counting_make(&lease_counter, i)
		rejected, available, resource := page.page_source_text_layer(page_source(s), 0, lease_alloc)
		testing.expect(t, !available && resource == .Out_Of_Memory && rejected.owner == nil)
		page.text_layer_lease_release(&rejected)
		testing.expect_value(t, lease_counter.live, 0)
	}
	dup := [2]page.Text_Block{b[0],b[0]}
	bad_utf8 := [1]page.Text_Block{{0,"\xff",nil}}
	invalid := [?]page.Text_Layer{{}, {dup[:]}, {bad_utf8[:]}}
	for bad in invalid {testing.expect_value(t, set_text_layer(s, 0, bad), Supply_Status.Invalid_Layer)}
	bad_words := [?]page.Word_Box{
		{0,2,{100,200,300,400}}, {3,3,{100,200,300,400}}, {0,4,{100,200,300,400}},
		{0,3,{300,200,100,400}}, {0,3,{100,200,300,10001}},
	}
	for bad in bad_words {
		w[0] = bad
		testing.expect_value(t, set_text_layer(s, 0, layer), Supply_Status.Invalid_Layer)
	}
	reversed := [2]page.Word_Box{{1,2,{100,200,300,400}}, {0,1,{100,200,300,400}}}
	b[0] = {8,"AB",reversed[:]}
	testing.expect_value(t, set_text_layer(s, 0, layer), Supply_Status.Invalid_Layer)
	b[0] = {8,"Dog",w[:]}
	w[0] = {0,3,{100,200,300,400}}
	for i in 1 ..= 4 {
		live = counter.live
		counter.fail_at = counter.count+i
		testing.expect_value(t, set_text_layer(s, 0, layer), Supply_Status.Out_Of_Memory)
		old, old_present, old_err := extract_page_text(s, 0)
		testing.expect(t, old_present && old_err == .None && old == "猫" && text_revision(s) == 1 && counter.live == live)
		delete(old)
	}
	counter.fail_at = 0
	testing.expect_value(t, set_text_layer(s, 0, layer), Supply_Status.Ok)
	testing.expect_value(t, text_revision(s), u64(2))
	testing.expect(t, clear_text_layer(s, 0) && !clear_text_layer(s, 0))
	testing.expect_value(t, text_revision(s), u64(3))
	close(&s)
	testing.expect(t, lease.layer.blocks[0].text == "猫" && lease.layer.blocks[0].words[0].end == 3 && counter.live == 0)
}

@(private)
Supplied_Worker :: struct {
	// lifetime: the test keeps source, gates and result alive through thread.destroy.
	source: Source,
	ready, start: ^sync.Wait_Group,
	ok: ^bool,
}

@(private)
supplied_worker :: proc(job: Supplied_Worker) {
	sync.wait_group_done(job.ready)
	sync.wait_group_wait(job.start)
	ok := true
	for _ in 0 ..< 64 {
		lease, present, err := page.page_source_text_layer(page_source(job.source), 0, runtime.heap_allocator())
		blocks := lease.layer.blocks
		valid := present && err == .None && len(blocks) == 1 && len(blocks[0].words) == 1
		if valid {
			b := blocks[0]
			valid = (b.text == "old" && b.words[0].rect.x0 == 100) ||
			        (b.text == "new" && b.words[0].rect.x0 == 200)
		}
		ok = ok && valid
		page.text_layer_lease_release(&lease)
	}
	job.ok^ = ok
}

@(test)
supplied_concurrent :: proc(t: ^testing.T) {
	data := fx.hello_scan()
	defer delete(data)
	s := open_ok(t, data, runtime.heap_allocator())
	defer close(&s)
	w := [1]page.Word_Box{{0,3,{100,100,400,400}}}
	b := [1]page.Text_Block{{0,"old",w[:]}}
	layer := page.Text_Layer{b[:]}
	if !testing.expect_value(t, set_text_layer(s, 0, layer), Supply_Status.Ok) {return}
	ready, start: sync.Wait_Group
	sync.wait_group_add(&ready, 2)
	sync.wait_group_add(&start, 1)
	ok: [2]bool
	workers: [2]^thread.Thread
	for &worker, i in workers {
		// lifetime: s, gates, and each result cell are owned by this test through join.
		worker = thread.create_and_start_with_poly_data(Supplied_Worker{s,&ready,&start,&ok[i]}, supplied_worker)
		if worker == nil {
			testing.expect(t, false, "reader thread creation")
			sync.wait_group_done(&ready)
		}
	}
	sync.wait_group_wait(&ready)
	sync.wait_group_done(&start)
	for i in 0 ..< 64 {
		b[0].text = "new" if i % 2 == 0 else "old"
		w[0].rect.x0 = 200 if i % 2 == 0 else 100
		testing.expect_value(t, set_text_layer(s, 0, layer), Supply_Status.Ok)
	}
	for worker, i in workers {
		if worker == nil {continue}
		thread.destroy(worker)
		testing.expect(t, ok[i])
	}
}
