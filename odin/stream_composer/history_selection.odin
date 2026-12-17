#+build darwin
package stream_composer

import "core:strings"
import stream "../stream"
import win "../../vendor/gekko/window"

@(private)
valid_position :: proc(s: ^Owner,p: Position) -> bool {
	v,ok := stream.stream_entry_by_id(&s.transcript.history.store,p.id)
	if !ok || p.offset > u64(len(v.content)) {return false}
	// Every committed entry is valid UTF-8. No prefix scan is required.
	return p.offset == u64(len(v.content)) || v.content[p.offset]&0xc0 != 0x80
}

@(private)
select_locked :: proc(s: ^Owner,first,last: Position) -> Result {
	if !valid_position(s,first) || !valid_position(s,last) {return {handled=true,err=.Invalid}}
	t := &s.transcript
	p := &t.projection
	if p.selected && p.first == first && p.last == last {return {handled=true}}
	selected,a,b := p.selected,p.first,p.last
	p.selected,p.first,p.last = true,first,last
	if err := transcript_apply(t,t.view.viewport); err != .None {
		p.selected,p.first,p.last = selected,a,b
		return {handled=true,err=err}
	}
	return {handled=true,changed=true,redraw=true}
}

// Endpoints are byte positions within full entries, independent of the visible
// row segments. A backwards selection keeps its direction through projection.
select_history :: proc(c: ^Composer,first,last: Position) -> Result {
	s,e := access(c,true)
	if e != .None {return {err=e}}
	defer s.phase = .Idle
	return select_locked(s,first,last)
}

@(private)
copy_separator_count :: proc(first,last: u64) -> (int,bool) {
	if last < first || last-first > u64(max(int)) {return 0,false}
	return int(last-first),true
}

@(private)
copy_history :: proc(s: ^Owner) -> Error {
	p := &s.transcript.projection
	if !p.selected || p.first == p.last {return .None}
	clip := s.options.clipboard
	if clip.write == nil {return .Clipboard}
	a,b := p.first,p.last
	if a.id > b.id || a.id == b.id && a.offset > b.offset {a,b = b,a}
	store := &s.transcript.history.store
	// Single-entry copies can directly borrow the committed byte span. For
	// multiple entries measure only the selection, then allocate exactly once.
	length,valid := copy_separator_count(a.id,b.id)
	if !valid {return .Overflow}
	buf: []u8
	defer if buf != nil {delete(buf,s.a)}
	for pass in 0..<2 {
		offset := 0
		for id in a.id..=b.id {
			entry,ok := stream.stream_entry_by_id(store,id)
			if !ok {return .Invalid}
			start := int(a.offset) if id == a.id else 0
			end := int(b.offset) if id == b.id else len(entry.content)
			part := entry.content[start:end]
			if a.id == b.id {
				return .None if clip.write(clip.user,part) else .Clipboard
			}
			if pass == 0 {
				if len(part) > max(int)-length {return .Overflow}
				length += len(part)
			} else {
				if id != a.id {buf[offset] = '\n';offset += 1}
				offset += copy(buf[offset:],transmute([]u8)part)
			}
		}
		if pass == 0 {
			data,err := make([]u8,length,s.a)
			if err != nil {return .Allocation}
			buf = data
		} else {assert(offset == length)}
	}
	return .None if clip.write(clip.user,string(buf)) else .Clipboard
}

@(private)
history_key :: proc(s: ^Owner,name: string,mods: win.Modifiers) -> Result {
	if mods == {.Command} {
		if strings.equal_fold(name,"c") {return {handled=true,err=copy_history(s)}}
		if strings.equal_fold(name,"a") {
			store := &s.transcript.history.store
			n := stream.stream_count(store)
			if n == 0 {return {handled=true}}
			last,_ := stream.stream_entry_at(store,n-1)
			return select_locked(s,{0,0},{last.id,u64(len(last.content))})
		}
	}
	// Leave unrelated command equivalents available to the host. Editing
	// commands and submit remain consumed by this read-only pane.
	if .Command in mods {
		if strings.equal_fold(name,"x") || strings.equal_fold(name,"v") ||
		   strings.equal_fold(name,"z") || strings.equal_fold(name,"enter") ||
		   strings.equal_fold(name,"return") {return {handled=true}}
		return {}
	}
	// Read-only history never forwards edits or submit to the draft.
	return {handled=true}
}
