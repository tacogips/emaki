#+build darwin
#+test
package stream_composer

import "core:testing"
import ed "../editor"

Draft_Clip :: struct {
	value,expected: string,
	reads,writes: int,
}

read_draft_clip :: proc(user: rawptr) -> (string,bool,bool) {
	p := (^Draft_Clip)(user)
	p.reads += 1
	return p.value,true,true
}

write_draft_clip :: proc(user: rawptr,text: string) -> bool {
	p := (^Draft_Clip)(user)
	p.writes += 1
	return text == p.expected
}

@(test)
code_clipboard_failures_preserve_selected_utf8_and_undo :: proc(t: ^testing.T) {
	for ro in ([2]bool{false,true}) {
		c: Composer
		p := Draft_Clip{value="\xff"}
		cfg := ed.config_default()
		cfg.read_only = ro
		o := Options{code=cfg,initial="漢🙂",clipboard={user=&p,read=read_draft_clip,write=write_draft_clip}}
		testing.expect_value(t,init(&c,o,context.allocator,context.allocator),Error.None)
		defer destroy(&c)
		testing.expect_value(t,layout_test(&c).err,Error.None)
		testing.expect(t,key(&c,"a",{.Command}).changed)
		if ro {
			p.expected = o.initial
			testing.expect_value(t,key(&c,"c",{.Command}).err,Error.None)
			for k in ([3]string{"x","v","z"}) {
				r := key(&c,k,{.Command})
				testing.expect(t,r.handled && !r.changed && r.err == .None)
			}
			testing.expect(t,p.writes == 1 && p.reads == 0)
			continue
		}
		testing.expect_value(t,key(&c,"x",{.Command}).err,Error.Clipboard)
		testing.expect_value(t,key(&c,"v",{.Command}).err,Error.Clipboard)
		p.expected = o.initial
		testing.expect(t,key(&c,"X",{.Command}).changed)
		testing.expect(t,p.writes == 2 && p.reads == 1)
		testing.expect(t,key(&c,"z",{.Command}).changed)
		d,_ := draft(&c)
		testing.expect_value(t,d.text,o.initial)
		_ = key(&c,"a",{.Command})
		p.value = "新しい\n行"
		testing.expect(t,key(&c,"v",{.Command}).changed)
		d,_ = draft(&c)
		testing.expect_value(t,d.text,p.value)
	}
}
