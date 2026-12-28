#+build darwin
package pdf_source

import "base:runtime"
import "core:sync"
import NS "core:sys/darwin/Foundation"
import pdf "../../vendor/odin-pdf"
import policy "../../vendor/odin-pdf/outline_policy"
import pg "../page"

Outline_Entry :: struct {
	title: string,
	level: u16,
	has_page: bool,
	page: u32, // one-based
	has_position: bool,
	position: pg.Norm_Pt, // top-left display coordinates
}

Outline_List :: struct {
	items: []Outline_Entry,
	allocator: runtime.Allocator,
}

// The returned rows and titles are owned by the caller and survive close.
outline_list :: proc(source: Source, work_budget := OUTLINE_UNLIMITED, allocator := context.allocator) -> (Outline_List, Outline_Status) {
	if source.state == nil {return {}, .Invalid_Document}
	NS.scoped_autoreleasepool()
	st := state_of(source.state)
	sync.mutex_lock(&st.cg_mu)
	defer sync.mutex_unlock(&st.cg_mu)
	rows, status := outline_read(st.outline_doc, work_budget, allocator)
	if status != .Ok {return {}, status}
	defer release_outline(&rows)
	if len(rows.items) == 0 {return {}, .Ok}

	items, err := make([]Outline_Entry, len(rows.items), allocator)
	if err != nil {return {}, .Out_Of_Memory}
	for row, i in rows.items {
		items[i] = {level = row.depth, has_page = row.has_page, page = row.page}
	}
	if status = position_walk(st, items, work_budget, allocator); status != .Ok {
		delete(items, allocator)
		return {}, status
	}
	for &row, i in rows.items {
		items[i].title = row.title
		row.title = ""
	}
	return {items, allocator}, .Ok
}

release_outline_list :: proc(list: ^Outline_List) {
	if list == nil {return}
	for row in list.items {delete(row.title, list.allocator)}
	delete(list.items, list.allocator)
	list^ = {}
}

// CGPDFObjectType values used by the destination reader.
@(private)
DEST_NULL :: i32(1)
@(private)
DEST_NAME :: i32(5)
@(private)
DEST_STRING :: i32(6)
@(private)
DEST_ARRAY :: i32(7)
@(private)
DEST_DICTIONARY :: i32(8)

@(private)
Position_Walk :: struct {
	// lifetime: st is borrowed under cg_mu and w belongs to position_walk.
	st: ^State,
	w: ^policy.Walker,
	pages, seen: policy.Id_Map,
	names: policy.Name_Table,
	// lifetime: arrays borrow st.outline_doc and items belong to outline_list.
	arrays: [dynamic]Rawref,
	items: []Outline_Entry,
	next: int,
}

@(private)
position_walk :: proc(st: ^State, items: []Outline_Entry, budget: u64, a: runtime.Allocator) -> Outline_Status {
	w: policy.Walker
	limits := policy.DEFAULT_LIMITS
	limits.work = min(budget, limits.work)
	policy.walker_init(&w, limits, a)
	defer policy.walker_destroy(&w)
	n := Position_Walk{st = st, w = &w, items = items, arrays = make([dynamic]Rawref, 0, 0, a)}
	policy.id_map_init(&n.pages, a)
	policy.id_map_init(&n.seen, a)
	policy.name_table_init(&n.names, a)
	defer policy.id_map_destroy(&n.pages)
	defer policy.id_map_destroy(&n.seen)
	defer policy.name_table_destroy(&n.names)
	defer delete(n.arrays)

	doc := st.outline_doc
	catalog := CGPDFDocumentGetCatalog(doc.cg)
	root := position_dict(&n, catalog, "Outlines")
	first := position_dict(&n, root, "First")
	if first != nil {
		for i in 0 ..< len(st.pages) {
			if !policy.walker_charge(&w, 1) {break}
			p := pdf.darwin_cg_page(&doc, u32(i)+1)
			if p == nil {continue}
			d := CGPDFPageGetDictionary(p)
			if d == nil || !policy.walker_charge(&w, 1) {continue}
			if _, status := policy.id_map_insert(&n.pages, position_id(d), u32(i)+1, false); status != .Ok {
				policy.walker_fail(&w, status)
			}
		}
		if dests := position_dict(&n, catalog, "Dests"); dests != nil && policy.walker_charge(&w, u64(CGPDFDictionaryGetCount(dests))) {
			// lifetime: CoreGraphics calls synchronously and does not retain &n.
			CGPDFDictionaryApplyFunction(dests, position_dict_entry, &n)
		}
		if names := position_dict(&n, catalog, "Names"); names != nil {
			if tree := position_dict(&n, names, "Dests"); tree != nil {position_name_tree(&n, tree, 0)}
		}
		if w.status == .Ok {
			policy.walker_start(&w, position_id(first))
			policy.walker_run(&w, {data = &n, load = position_load, resolve = position_resolve})
		}
	}
	if w.status != .Ok {return outline_walk_status(w.status)}
	if n.next != len(items) {return .Invalid_Document}
	return .Ok
}

@(private)
position_id :: proc(ref: Rawref) -> u64 {return u64(uintptr(ref))}

@(private)
position_dict :: proc(n: ^Position_Walk, d: Rawref, key: cstring) -> Rawref {
	out: Rawref
	if d != nil && policy.walker_charge(n.w, 1) {CGPDFDictionaryGetDictionary(d, key, &out)}
	return out
}

@(private)
position_array :: proc(n: ^Position_Walk, d: Rawref, key: cstring) -> Rawref {
	out: Rawref
	if d != nil && policy.walker_charge(n.w, 1) {CGPDFDictionaryGetArray(d, key, &out)}
	return out
}

@(private)
position_object :: proc(n: ^Position_Walk, d: Rawref, key: cstring) -> Rawref {
	out: Rawref
	if d != nil && policy.walker_charge(n.w, 1) {CGPDFDictionaryGetObject(d, key, &out)}
	return out
}

@(private)
position_string :: proc(s: Rawref) -> []u8 {
	if s == nil {return nil}
	count := CGPDFStringGetLength(s)
	if count == 0 || count > uint(max(int)) {return nil}
	ptr := CGPDFStringGetBytePtr(s)
	return ptr[:count] if ptr != nil else nil
}

@(private)
position_name :: proc(n: ^Position_Walk, value: cstring) -> []u8 {
	if value == nil {return nil}
	p := ([^]u8)(rawptr(value))
	i := 0
	for p[i] != 0 {
		if !policy.walker_charge(n.w, 1) {return nil}
		i += 1
	}
	return p[:i]
}

@(private)
position_load :: proc(user: rawptr, w: ^policy.Walker, handle: u64) -> policy.Node {
	n := (^Position_Walk)(user)
	d := Rawref(uintptr(handle))
	title: Rawref
	has := policy.walker_charge(w, 1) && CGPDFDictionaryGetString(d, "Title", &title)
	first := position_dict(n, d, "First")
	next := position_dict(n, d, "Next")
	return {first = position_id(first), next = position_id(next), has_title = has, title = position_string(title)}
}

@(private)
position_array_page :: proc(n: ^Position_Walk, arr: Rawref) -> (u32, bool) {
	if arr == nil || !policy.walker_charge(n.w, 1) || CGPDFArrayGetCount(arr) == 0 {return 0, false}
	d: Rawref
	if !CGPDFArrayGetDictionary(arr, 0, &d) || !policy.walker_charge(n.w, 1) {return 0, false}
	return policy.id_map_get(&n.pages, position_id(d))
}

@(private)
position_bind :: proc(n: ^Position_Walk, key: []u8, value: Rawref) {
	if value == nil || !policy.walker_charge(n.w, 1) {return}
	arr: Rawref
	switch CGPDFObjectGetType(value) {
	case DEST_ARRAY: CGPDFObjectGetValue(value, DEST_ARRAY, &arr)
	case DEST_DICTIONARY:
		d: Rawref
		if CGPDFObjectGetValue(value, DEST_DICTIONARY, &d) {arr = position_array(n, d, "D")}
	}
	if _, valid := position_array_page(n, arr); !valid || !policy.walker_charge(n.w, 1) {return}
	if u64(len(n.arrays)) >= u64(max(u32)) {policy.walker_fail(n.w, .Overflow); return}
	if _, err := append(&n.arrays, arr); err != nil {policy.walker_fail(n.w, .No_Memory); return}
	if status := policy.name_set(&n.names, key, u32(len(n.arrays)-1)); status != .Ok {
		policy.walker_fail(n.w, status)
	}
}

@(private)
position_dict_entry :: proc "c" (key: cstring, value: Rawref, user: rawptr) {
	context = runtime.default_context()
	n := (^Position_Walk)(user)
	if n.w.status != .Ok || key == nil {return}
	position_bind(n, position_name(n, key), value)
}

@(private)
position_name_tree :: proc(n: ^Position_Walk, node: Rawref, depth: int) {
	if depth > n.w.limits.name_depth || !policy.walker_charge(n.w, policy.NODE_COST) {return}
	added, status := policy.id_map_insert(&n.seen, position_id(node), 0, false)
	if status != .Ok {policy.walker_fail(n.w, status); return}
	if !added {return}
	if names := position_array(n, node, "Names"); names != nil {
		count := CGPDFArrayGetCount(names)
		for i := uint(0); i + 1 < count; i += 2 {
			if !policy.walker_charge(n.w, 2) {return}
			key, value: Rawref
			if CGPDFArrayGetString(names, i, &key) && CGPDFArrayGetObject(names, i+1, &value) {
				bytes := position_string(key)
				if !policy.walker_charge(n.w, u64(len(bytes))) {return}
				position_bind(n, bytes, value)
			}
		}
	}
	if kids := position_array(n, node, "Kids"); kids != nil {
		for i in 0 ..< CGPDFArrayGetCount(kids) {
			if !policy.walker_charge(n.w, 1) {return}
			kid: Rawref
			if CGPDFArrayGetDictionary(kids, i, &kid) {position_name_tree(n, kid, depth+1)}
		}
	}
}

@(private)
position_operand :: proc(n: ^Position_Walk, value: Rawref) -> (Rawref, bool) {
	if value == nil || !policy.walker_charge(n.w, 1) {return nil, false}
	key: []u8
	switch CGPDFObjectGetType(value) {
	case DEST_ARRAY:
		arr: Rawref
		if CGPDFObjectGetValue(value, DEST_ARRAY, &arr) {return arr, true}
	case DEST_NAME:
		name: cstring
		if !CGPDFObjectGetValue(value, DEST_NAME, &name) {return nil, false}
		key = position_name(n, name)
	case DEST_STRING:
		ref: Rawref
		if !CGPDFObjectGetValue(value, DEST_STRING, &ref) {return nil, false}
		key = position_string(ref)
		if !policy.walker_charge(n.w, u64(len(key))) {return nil, true}
	case: return nil, false
	}
	if policy.walker_charge(n.w, 1) {
		if index, ok := policy.name_get(&n.names, key); ok {return n.arrays[index], true}
	}
	return nil, true
}

@(private)
position_destination :: proc(n: ^Position_Walk, d: Rawref) -> Rawref {
	if arr, recognized := position_operand(n, position_object(n, d, "Dest")); recognized {return arr}
	action := position_dict(n, d, "A")
	kind: cstring
	if action == nil || !policy.walker_charge(n.w, 1) || !CGPDFDictionaryGetName(action, "S", &kind) ||
	   string(position_name(n, kind)) != "GoTo" {return nil}
	arr, _ := position_operand(n, position_object(n, action, "D"))
	return arr
}

@(private)
position_resolve :: proc(user: rawptr, w: ^policy.Walker, handle: u64) -> (u32, bool) {
	n := (^Position_Walk)(user)
	if n.next >= len(n.items) {policy.walker_fail(w, .Invalid); return 0, false}
	row := &n.items[n.next]
	n.next += 1
	arr := position_destination(n, Rawref(uintptr(handle)))
	p, found := position_array_page(n, arr)
	if found && row.has_page && row.page == p {
		row.position, row.has_position = position_point(n, arr, n.st.pages[p-1])
	}
	return p, found
}

@(private)
position_point :: proc(n: ^Position_Walk, arr: Rawref, info: Page_Info) -> (pg.Norm_Pt, bool) {
	kind: cstring
	if !info.usable || !policy.walker_charge(n.w, 1) || !CGPDFArrayGetName(arr, 1, &kind) {return {}, false}
	x_index, y_index: uint
	switch string(position_name(n, kind)) {
	case "XYZ": x_index, y_index = 2, 3
	case "FitH", "FitBH": y_index = 2
	case "FitV", "FitBV": x_index = 2
	case "FitR": x_index, y_index = 2, 5
	case: return {}, false
	}
	x, has_x, valid_x := position_coordinate(n, arr, x_index, info.box.origin.x)
	y, has_y, valid_y := position_coordinate(n, arr, y_index, info.box.origin.y + info.box.size.height)
	if (!has_x && !has_y) || !valid_x || !valid_y {return {}, false}
	dx, dy := affine_apply(info.t, x, y)
	if !finite(dx) || !finite(dy) {return {}, false}
	return {norm_axis(clamp(dx, 0, info.w), info.w, false), norm_axis(info.h-clamp(dy, 0, info.h), info.h, false)}, true
}

@(private)
position_coordinate :: proc(n: ^Position_Walk, arr: Rawref, index: uint, fallback: f64) -> (value: f64, present, valid: bool) {
	if index == 0 {return fallback, false, true}
	if !policy.walker_charge(n.w, 1) {return fallback, false, false}
	if CGPDFArrayGetNumber(arr, index, &value) {return value, true, finite(value)}
	if !policy.walker_charge(n.w, 1) {return fallback, false, false}
	obj: Rawref
	if !CGPDFArrayGetObject(arr, index, &obj) || obj == nil {return fallback, false, true}
	return fallback, false, CGPDFObjectGetType(obj) == DEST_NULL
}
