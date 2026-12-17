#+build darwin
#+test
package rich_editor

import "core:testing"

@(test)
reader_keys_and_damage :: proc(t: ^testing.T) {
	f: Fixture
	if !fixture_init(t,&f,"第一章",2,false) {return}
	defer fixture_destroy(t,&f)
	p := &f.p
	prev := state(p)
	change := proc(user: rawptr, panel: ^Panel, key: Reading_Key) -> Error {
		if key != .Next {return .Invalid}
		return replace_reading(panel,"第二章",nil)
	}
	h := Host{panel=p,read_key=change,active=true}
	testing.expect(t,!host_read_key(nil,&h,{kind=.Up,key_code=124}))
	testing.expect(t,!host_read_key(nil,&h,{kind=.Down,key_code=124,is_repeat=true}))
	testing.expect(t,!host_read_key(nil,&h,{kind=.Down,key_code=124,modifiers={.Command}}))
	testing.expect(t,!host_read_key(nil,&h,{kind=.Down,key_code=0}))
	testing.expect(t,state(p).generation == prev.generation)
	testing.expect(t,replace_reading(p,"\xff",nil) != .None)
	testing.expect(t,state(p).content.text == "第一章" && state(p).current)
	testing.expect(t,host_read_key(nil,&h,{kind=.Down,key_code=124}))
	testing.expect(t,!h.failed && state(p).content.text == "第二章")
	testing.expect_value(t,frame_finished(p,prev.generation,true),Error.Stale)
	testing.expect(t,state(p).dirty && !state(p).current)
	testing.expect_value(t,layout(p),Error.None)
	updated,ok := view(p)
	testing.expect(t,ok && updated.text == "第二章")
}

@(test)
reader_contents_keys :: proc(t: ^testing.T) {
	for code,i in ([4]u16{17,36,76,53}) {
		keys := [4]Reading_Key{.Contents,.Confirm,.Confirm,.Cancel}
		key,ok := reading_key({kind=.Down,key_code=code})
		testing.expect(t,ok && key == keys[i])
		_,repeat := reading_key({kind=.Down,key_code=code,is_repeat=true})
		_,modified := reading_key({kind=.Down,key_code=code,modifiers={.Command}})
		testing.expect(t,!repeat && !modified)
	}
}
