#+build darwin
#+test
package rich_editor

import "core:testing"
import window "../../vendor/gekko/window"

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
reader_key_map_full :: proc(t: ^testing.T) {
	// Shift-Space is Page_Up, plain Space is Page_Down; both allow repeat.
	k, ok := reading_key({kind = .Down, key_code = 49})
	testing.expect(t, ok && k == .Page_Down)
	k, ok = reading_key({kind = .Down, key_code = 49, modifiers = {.Shift}})
	testing.expect(t, ok && k == .Page_Up)
	k, ok = reading_key({kind = .Down, key_code = 49, is_repeat = true})
	testing.expect(t, ok && k == .Page_Down)
	k, ok = reading_key({kind = .Down, key_code = 49, is_repeat = true, modifiers = {.Shift}})
	testing.expect(t, ok && k == .Page_Up)
	// Repeat-allowed navigation keys stay accepted on key repeat.
	{
		codes := [4]u16{126, 125, 116, 121}
		wants := [4]Reading_Key{.Up, .Down, .Page_Up, .Page_Down}
		for code, i in codes {
			k, ok = reading_key({kind = .Down, key_code = code, is_repeat = true})
			testing.expect(t, ok && k == wants[i])
		}
		// Next (124) is not repeat-allowed.
		_, nok := reading_key({kind = .Down, key_code = 124, is_repeat = true})
		testing.expect(t, !nok)
	}
	// Non-repeat keys are rejected on repeat: Previous, First, Last (and the
	// Contents/Confirm/Cancel set covered by reader_contents_keys).
	for code in ([3]u16{123, 115, 119}) {
		_, rok := reading_key({kind = .Down, key_code = code, is_repeat = true})
		testing.expect(t, !rok)
		_, nok := reading_key({kind = .Down, key_code = code})
		testing.expect(t, nok)
	}
	// Control and Option modifiers reject every representative key class.
	for code in ([6]u16{124, 126, 49, 36, 17, 53}) {
		for mods in ([2]window.Modifiers{{.Control}, {.Option}}) {
			_, mok := reading_key({kind = .Down, key_code = code, modifiers = mods})
			testing.expect(t, !mok)
			_, sok := reading_key({kind = .Down, key_code = code, modifiers = mods | {.Shift}})
			testing.expect(t, !sok)
		}
	}
	// Command also rejects, and non-Down kinds never decode.
	_, cmd_ok := reading_key({kind = .Down, key_code = 124, modifiers = {.Command}})
	testing.expect(t, !cmd_ok)
	_, up_ok := reading_key({kind = .Up, key_code = 124})
	testing.expect(t, !up_ok)
}

@(test)
reader_keys_full_mapping :: proc(t: ^testing.T) {
	// Every ordinary navigation key, including Space and Shift-Space.
	Case :: struct {
		code: u16,
		mods: window.Modifiers,
		want: Reading_Key,
	}
	cases := []Case {
		{123, {}, .Previous},
		{124, {}, .Next},
		{115, {}, .First},
		{119, {}, .Last},
		{126, {}, .Up},
		{125, {}, .Down},
		{116, {}, .Page_Up},
		{121, {}, .Page_Down},
		{49, {}, .Page_Down}, // Space
		{49, {.Shift}, .Page_Up}, // Shift-Space
		{17, {}, .Contents},
		{36, {}, .Confirm},
		{76, {}, .Confirm},
		{53, {}, .Cancel},
	}
	for c in cases {
		key, ok := reading_key({kind = .Down, key_code = c.code, modifiers = c.mods})
		testing.expect(t, ok && key == c.want)
	}
	// Scroll/navigation keys accept repeats; discrete keys reject them.
	for code in ([?]u16{126, 125, 116, 121, 49}) {
		_, ok := reading_key({kind = .Down, key_code = code, is_repeat = true})
		testing.expect(t, ok)
	}
	// Shift-Space repeats are Page_Up repeats.
	{
		key, ok := reading_key({kind = .Down, key_code = 49, is_repeat = true, modifiers = {.Shift}})
		testing.expect(t, ok && key == .Page_Up)
	}
	for code in ([?]u16{123, 124, 115, 119, 17, 36, 76, 53}) {
		_, ok := reading_key({kind = .Down, key_code = code, is_repeat = true})
		testing.expect(t, !ok)
	}
	// Command, Control and Option all reject every key above.
	for c in cases {
		for mod in ([?]window.Modifier{.Command, .Control, .Option}) {
			_, ok := reading_key({kind = .Down, key_code = c.code, modifiers = {mod}})
			testing.expect(t, !ok)
		}
	}
	// Releases and unknown codes never map.
	_, ok_up := reading_key({kind = .Up, key_code = 124})
	testing.expect(t, !ok_up)
	_, ok_unknown := reading_key({kind = .Down, key_code = 0})
	testing.expect(t, !ok_unknown)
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
