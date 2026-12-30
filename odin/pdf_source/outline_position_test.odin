#+build darwin
#+test
package pdf_source

import "core:testing"
import page "../page"
import fx "fixture"

@(test)
outline_positions :: proc(t: ^testing.T) {
	cases := [?]struct {opts, dest: string, has: bool, position: page.Norm_Pt}{
		{"", "/Dest [3 0 R /XYZ 75 150 null]", true, {2500,2500}},
		{"", "/Dest [3 0 R /FitH 50]", true, {0,7500}},
		{"", "/Dest [3 0 R /FitBH 50]", true, {0,7500}},
		{"", "/Dest [3 0 R /FitV 75]", true, {2500,0}},
		{"", "/Dest [3 0 R /FitBV 75]", true, {2500,0}},
		{"", "/Dest [3 0 R /FitR 30 40 90 100]", true, {1000,5000}},
		{"", "/Dest [3 0 R /Fit]", false, {}},
		{"", "/Dest [3 0 R /FitB]", false, {}},
		{"", "/Dest [3 0 R /XYZ null null null]", false, {}},
		{"", "/Dest [3 0 R /XYZ (invalid) 150 null]", false, {}},
		{"", "/Dest [3 0 R /XYZ -100 500 null]", true, {0,0}},
		{"", "/Dest [3 0 R /XYZ 75 null]", true, {2500,0}},
		{"/Rotate 90", "/Dest [3 0 R /XYZ 75 150 null]", true, {7500,2500}},
		{"/CropBox [50 20 250 180]", "/Dest [3 0 R /XYZ 100 140 null]", true, {2500,2500}},
		{"", "/Dest /legacy", true, {2500,2500}},
		{"", "/Dest /named", true, {2500,2500}},
		{"", "/A << /S /GoTo /D (named) >>", true, {2500,2500}},
		{"", "/Dest [3 0 R /Fit] /A << /S /GoTo /D (named) >>", false, {}},
		{"", "/A << /S /GoToR /D (named) >>", false, {}},
	}
	for c in cases {
		data := fx.placed(c.opts, c.dest)
		defer delete(data)
		s := open_ok(t, data)
		list, status := outline_list(s)
		close(&s)
		defer release_outline_list(&list)
		if !testing.expect(t, status == .Ok && len(list.items) == 1) {continue}
		r := list.items[0]
		testing.expect(t, r.title == "Placed" && r.level == 0)
		if c.has {testing.expect(t, r.has_page && r.page == 1)}
		testing.expect(t, r.has_position == c.has && r.position == c.position, "destination maps to displayed page coordinates")
	}
}

@(test)
outline_list_matches_outline :: proc(t: ^testing.T) {
	data := fx.outlined()
	defer delete(data)
	s := open_ok(t, data)
	defer close(&s)
	rows, status := outline(s)
	defer release_outline(&rows)
	if !testing.expect_value(t, status, Outline_Status.Ok) {return}
	list, read := outline_list(s)
	defer release_outline_list(&list)
	if !testing.expect(t, read == .Ok && len(list.items) == len(rows.items)) {return}
	for r, i in rows.items {
		p := list.items[i]
		testing.expect(t, p.title == r.title && p.level == r.depth && p.page == r.page && p.has_page == r.has_page)
	}
	low, limited := outline_list(s, 0)
	defer release_outline_list(&low)
	testing.expect(t, limited == .Work_Limit && low.items == nil)
	c: Counting
	a := counting_make(&c, 0)
	probe, measured := outline_list(s, allocator = a)
	requests := c.count
	release_outline_list(&probe)
	if !testing.expect(t, measured == .Ok && requests > 0 && c.live == 0) {return}
	for i in 1 ..= requests {
		a = counting_make(&c, i)
		result, failed := outline_list(s, allocator = a)
		testing.expect(t, failed == .Out_Of_Memory && result.items == nil)
		release_outline_list(&result)
		testing.expect_value(t, c.live, 0)
	}
}
