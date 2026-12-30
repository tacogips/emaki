#+build darwin
package pdf_source

import "base:intrinsics"
import "base:runtime"
import "core:sync"
import page "../page"

Supply_Status :: enum u8 {Ok, Closed, Bad_Page, Invalid_Layer, Out_Of_Memory, Overflow}

@(private)
copy_supplied :: proc(layer: page.Text_Layer, a: runtime.Allocator, validate: bool) -> (^Layer_Owner, Supply_Status) {
	if len(layer.blocks) == 0 {return nil, .Invalid_Layer}
	bytes, words := 0, 0
	for b, i in layer.blocks {
		if validate {
			if (i > 0 && b.id <= layer.blocks[i-1].id) || !page.text_is_valid(b.text) {
				return nil, .Invalid_Layer
			}
			last: uint
			for w in b.words {
				if w.start < last || w.start >= w.end || !page.is_char_boundary(b.text, w.start) ||
				   !page.is_char_boundary(b.text, w.end) || !page.norm_rect_is_well_formed(w.rect) {
					return nil, .Invalid_Layer
				}
				last = w.start
			}
		}
		if len(b.text) > max(int)-bytes || len(b.words) > max(int)-words {return nil, .Overflow}
		bytes += len(b.text)
		words += len(b.words)
	}
	if len(layer.blocks) > max(int)/size_of(page.Text_Block) || words > max(int)/size_of(page.Word_Box) {
		return nil, .Overflow
	}
	o, err := new(Layer_Owner, a)
	if err != nil || o == nil {return nil, .Out_Of_Memory}
	o.allocator = a
	o.blocks, err = make([]page.Text_Block, len(layer.blocks), a)
	if err == nil {o.backing, err = make([]u8, bytes, a)}
	if err == nil {o.words, err = make([]page.Word_Box, words, a)}
	if err != nil {
		layer_owner_release(o)
		return nil, .Out_Of_Memory
	}
	offset, word_offset := 0, 0
	for b, i in layer.blocks {
		// lifetime: block slices borrow the backing and words of o.
		text := o.backing[offset:offset+len(b.text)]
		boxes := o.words[word_offset:word_offset+len(b.words)]
		copy(text, b.text)
		copy(boxes, b.words)
		o.blocks[i] = {b.id, string(text), boxes}
		offset += len(text)
		word_offset += len(boxes)
	}
	return o, .Ok
}

// Borrow the input through return. The Source owns a deep copy on success.
set_text_layer :: proc(source: Source, index: u32, layer: page.Text_Layer) -> Supply_Status {
	if source.state == nil {return .Closed}
	st := state_of(source.state)
	if int(index) >= len(st.pages) {return .Bad_Page}
	next, status := copy_supplied(layer, st.allocator, true)
	if status != .Ok {return status}
	old, installed := install_supplied(st, index, next)
	if installed != .Ok {
		layer_owner_release(next)
		return installed
	}
	if old != nil {layer_owner_release(old)}
	return .Ok
}

@(private)
install_supplied :: proc(st: ^State, index: u32, next: ^Layer_Owner) -> (^Layer_Owner, Supply_Status) {
	sync.mutex_lock(&st.text_mu)
	defer sync.mutex_unlock(&st.text_mu)
	rev := intrinsics.atomic_load(&st.text_rev)
	if rev == max(u64) {return nil, .Overflow}
	if st.supplied == nil {
		if len(st.pages) > max(int)/size_of(^Layer_Owner) {return nil, .Overflow}
		table, err := make([]^Layer_Owner, len(st.pages), st.allocator)
		if err != nil {return nil, .Out_Of_Memory}
		st.supplied = table
	}
	old := st.supplied[index]
	st.supplied[index] = next
	intrinsics.atomic_store(&st.text_rev, rev+1)
	return old, .Ok
}

clear_text_layer :: proc(source: Source, index: u32) -> bool {
	if source.state == nil {return false}
	st := state_of(source.state)
	sync.mutex_lock(&st.text_mu)
	if int(index) >= len(st.supplied) || st.supplied[index] == nil {
		sync.mutex_unlock(&st.text_mu)
		return false
	}
	rev := intrinsics.atomic_load(&st.text_rev)
	if rev == max(u64) {
		sync.mutex_unlock(&st.text_mu)
		return false
	}
	old := st.supplied[index]
	st.supplied[index] = nil
	intrinsics.atomic_store(&st.text_rev, rev+1)
	sync.mutex_unlock(&st.text_mu)
	layer_owner_release(old)
	return true
}

has_supplied_text :: proc(source: Source, index: u32) -> bool {
	if source.state == nil {return false}
	st := state_of(source.state)
	sync.mutex_lock(&st.text_mu)
	defer sync.mutex_unlock(&st.text_mu)
	return int(index) < len(st.supplied) && st.supplied[index] != nil
}

text_revision :: proc(source: Source) -> u64 {
	if source.state == nil {return 0}
	return intrinsics.atomic_load(&state_of(source.state).text_rev)
}

// Call with text_mu held. The borrow ends before unlocking.
@(private)
supplied_at :: proc(st: ^State, index: u32) -> ^Layer_Owner {
	if int(index) >= len(st.supplied) {return nil}
	return st.supplied[index]
}

@(private)
supplied_lease :: proc(st: ^State, index: u32, a: runtime.Allocator) -> (page.Text_Layer_Lease, bool, page.Resource_Error, bool) {
	sync.mutex_lock(&st.text_mu)
	defer sync.mutex_unlock(&st.text_mu)
	from := supplied_at(st, index)
	if from == nil {return {}, false, .None, false}
	o, status := copy_supplied({from.blocks}, a, false)
	#partial switch status {
	case .Ok: return {layer = {o.blocks}, owner = o, release = layer_owner_release}, true, .None, true
	case .Overflow: return {}, false, .Overflow, true
	case: return {}, false, .Out_Of_Memory, true
	}
}
