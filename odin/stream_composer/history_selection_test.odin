#+build darwin
#+test
package stream_composer

import "base:runtime"
import "core:testing"

Clipboard_Probe :: struct {
	expected: string,
	calls: int,
}

probe_history_write :: proc(user: rawptr,text: string) -> bool {
	p := (^Clipboard_Probe)(user)
	p.calls += 1
	return p.expected == text
}

@(test)
history_copy_separator_size_is_checked_before_conversion :: proc(t: ^testing.T) {
	n,ok := copy_separator_count(0,u64(max(int)))
	testing.expect(t,ok && n == max(int))
	_,too_large := copy_separator_count(0,u64(max(int))+1)
	testing.expect(t,!too_large)
	_,reversed := copy_separator_count(2,1)
	testing.expect(t,!reversed)
}

@(test)
copy_includes_offscreen_bytes_and_empty_entries_with_left_affinity :: proc(t: ^testing.T) {
	clip := Clipboard_Probe{expected="漢\r\n\x00\n\n🙂"}
	f := Fail_Allocator{backing=context.allocator,fail_at=max(int)}
	a := runtime.Allocator{procedure=fail_alloc,data=&f}
	c: Composer
	o := Options{initial="keep",clipboard={user=&clip,write=probe_history_write}}
	testing.expect_value(t,init(&c,o,a,context.allocator),Error.None)
	defer destroy(&c)
	testing.expect_value(t,layout_test(&c).err,Error.None)
	for text in ([3]string{"x漢\r\n\x00","","🙂"}) {
		id,e := start_stream(&c)
		testing.expect_value(t,e,Error.None)
		ok,err := append_stream(&c,id,text)
		testing.expect(t,ok && err == .None)
	}
	testing.expect_value(t,focus(&c,.History).err,Error.None)
	testing.expect_value(t,select_history(&c,{2,4},{0,1}).err,Error.None)
	ok,err := append_stream(&c,2,"new\nlines\nmore\nend")
	testing.expect(t,ok && err == .None)
	v,_ := history_view(&c)
	testing.expect(t,v.selected && v.rows[0].entry.id > 0)
	testing.expect_value(t,select_history(&c,{2,4},{0,2}).err,Error.Invalid)
	testing.expect_value(t,select_history(&c,{99,0},{0,0}).err,Error.Invalid)
	after,_ := history_view(&c)
	testing.expect(t,after.first == v.first && after.last == v.last && after.generation == v.generation)
	f.fail_at = f.calls
	testing.expect_value(t,key(&c,"c",{.Command}).err,Error.Allocation)
	testing.expect_value(t,clip.calls,0)
	f.fail_at = max(int)
	testing.expect_value(t,key(&c,"C",{.Command}).err,Error.None)
	testing.expect_value(t,clip.calls,1)
	clip.expected = "x漢\r\n\x00\n\n🙂new\nlines\nmore\nend"
	testing.expect(t,key(&c,"a",{.Command}).changed)
	testing.expect_value(t,key(&c,"c",{.Command}).err,Error.None)
	testing.expect_value(t,clip.calls,2)
	testing.expect_value(t,select_history(&c,{0,4},{0,1}).err,Error.None)
	clip.expected = "漢"
	f.fail_at = f.calls
	testing.expect_value(t,key(&c,"c",{.Command}).err,Error.None)
	testing.expect_value(t,clip.calls,3)
	testing.expect(t,key(&c,"enter",{.Command}).handled)
	testing.expect(t,key(&c,"x",{.Command}).handled)
	testing.expect(t,key(&c,"z",{.Command,.Shift}).handled)
	testing.expect(t,!key(&c,"q",{.Command}).handled)
	testing.expect(t,!key(&c,"q",{.Command,.Shift}).handled)
	d,_ := draft(&c)
	testing.expect_value(t,d.text,"keep")
}
