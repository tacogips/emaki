package main

import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"
import NS "core:sys/darwin/Foundation"
import re "../../odin/rich_editor"
import t "../../odin/typography"

number :: proc(s: string) -> uint {
	n, ok := strconv.parse_uint(s, 10)
	assert(ok)
	return uint(n)
}

trial :: proc(row: string, i: int) {
	NS.scoped_autoreleasepool()
	fields := strings.split(row, "|")
	defer delete(fields)
	assert(len(fields) == 8)
	style := re.Style{font=t.default_scale().body, font_key=1, wrap=true,
	                  foreground={0,0,0,1}, caret={0,0,0,1}, composition={0,0,1,1}}
	p: re.Panel
	assert(re.init(&p, fields[0], nil, style) == .None)
	defer assert(re.destroy(&p) == .None)
	k := 1 + i % 2
	v := re.Viewport{
		bounds={31,47,420,230}, clip={12,11,570,360}, focused=true,
		metrics={width=600, height=400, scale=f64(k), pixel_w=600*k, pixel_h=400*k, revision=1},
	}
	assert(re.configure(&p, v, style).err == .None)
	sel := re.Event{kind=.Select, target={present=true, value={number(fields[1]),number(fields[2])}}}
	assert(re.dispatch(&p, sel).err == .None)
	flags := number(fields[4])
	key := re.Event{kind=.Key, key=fields[3]}
	if flags & 1 != 0 {key.mods += {.Shift}}
	if flags & 2 != 0 {key.mods += {.Control}}
	if flags & 4 != 0 {key.mods += {.Option}}
	got := re.dispatch(&p, key)
	c := re.state(&p).content
	if got.err != .None || c.selection.anchor != number(fields[5]) ||
	   c.selection.head != number(fields[6]) || c.text != fields[7] {
		fmt.eprintfln("case %d key %q flags %d range %s..%s in %q", i, key.key, flags, fields[1], fields[2], fields[0])
		fmt.eprintfln("Rust %s..%s %q, Odin %v %q %v", fields[5], fields[6], fields[7], c.selection, c.text, got.err)
		panic("editor key mismatch")
	}
}

main :: proc() {
	ime_geometry(1)
	ime_geometry(2)
	bytes, err := os.read_entire_file(os.args[1], context.allocator)
	assert(err == nil)
	defer delete(bytes)
	rows := strings.split(string(bytes), "\x00")
	defer delete(rows)
	assert(len(rows) == 4097 && rows[4096] == "")
	for row, i in rows[:4096] {trial(row, i)}
	fmt.println("Matched 4096 Rust key dispatch, text and directed selection outcomes")
}

// AppKit ranges count UTF-16 code units. A supplementary scalar precedes
// the Japanese composition and a second one follows the replacement.
ime_geometry :: proc(k: int) {
	NS.scoped_autoreleasepool()
	style := re.Style{font=t.default_scale().body, font_key=1, wrap=true,
	                  foreground={0,0,0,1}, caret={0,0,0,1}, composition={0,0,1,1}}
	p: re.Panel
	original :: "😀\n前abc😀後"
	assert(re.init(&p, original, nil, style) == .None)
	defer assert(re.destroy(&p) == .None)
	v := re.Viewport{
		bounds={31,47,420,230}, clip={12,11,570,360}, focused=true,
		metrics={width=600, height=400, scale=f64(k), pixel_w=600*k, pixel_h=400*k, revision=1},
	}
	assert(re.configure(&p,v,style).err == .None)
	assert(re.dispatch(&p,{kind=.Select,target={true,{7,4}}}).err == .None)
	assert(re.dispatch(&p,{kind=.Mark,text="にほん",relative={true,{2,2}}}).err == .None)
	assert(re.state(&p).content.text == "😀\n前にほん😀後")
	m := re.marked_range(&p)
	assert(m.present && m.value.from == 4 && m.value.to == 7)
	assert(re.selected_range(&p).from == 6)
	assert(re.layout(&p) == .None)
	b, visible := re.bounds_for_range(&p,{4,7})
	assert(visible && b.x >= 31 && b.y > 47 && b.w > 0 && b.h > 0)
	assert(re.dispatch(&p,{kind=.Cancel}).err == .None)
	restored := re.state(&p).content
	assert(restored.text == original && restored.selection.anchor == 11 && restored.selection.head == 8)
	assert(re.dispatch(&p,{kind=.Mark,text="に",relative={true,{1,1}}}).err == .None)
	assert(re.dispatch(&p,{kind=.Commit,text="日本"}).err == .None)
	assert(re.state(&p).content.text == "😀\n前日本😀後" && !re.marked_range(&p).present)
	text, actual := re.text_for_range(&p,{4,7})
	assert(text == "日本" && actual.from == 4 && actual.to == 6)
	assert(re.layout(&p) == .None)
	caret, ok := re.bounds_for_range(&p,{6,6})
	assert(ok && caret.h > 0)
	first := render(&p,k)
	defer delete(first)
	v.bounds.x += 40
	v.bounds.y += 20
	v.metrics.revision += 1
	assert(re.configure(&p,v,style).err == .None)
	assert(re.layout(&p) == .None)
	shifted, shown := re.bounds_for_range(&p,{6,6})
	assert(shown && abs(shifted.x-caret.x-40) < 0.01 && abs(shifted.y-caret.y-20) < 0.01)
	second := render(&p,k)
	defer delete(second)
	compare_shift(first,second,k)
	assert(re.dispatch(&p,{kind=.Key,key="z",mods={.Command}}).err == .None)
	assert(re.state(&p).content.text == original)
	assert(re.dispatch(&p,{kind=.Key,key="z",mods={.Command,.Shift}}).err == .None)
	assert(re.state(&p).content.text == "😀\n前日本😀後")
}
