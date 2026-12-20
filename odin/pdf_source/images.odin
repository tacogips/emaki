#+private
#+build darwin
// images.odin: embedded image placements from the page content stream, using the public
// CGPDFScanner API. Tracks q/Q and cm in PDF order, resolves Do through the current resource
// dictionary, recurses into Form XObjects (inherited resources, form matrix, BBox clip, cycle
// guard, depth limit) and reports each painted Image XObject as a clipped display rectangle.
//
// Not covered: inline images (BI/ID/EI), patterns, arbitrary clip paths, soft masks and
// occlusion. A form BBox clips by its axis-aligned bounds in page space.
package pdf_source

import pdf "../../vendor/odin-pdf"

import "base:runtime"
import "core:slice"
import "core:sync"
import NS "core:sys/darwin/Foundation"
import page "../page"

MAX_FORM_DEPTH :: 32
MAX_GSTATE_DEPTH :: 4096

Gstate :: struct {
	ctm:  Affine,
	clip: Bounds, // page-space bounds, infinite until a form BBox applies
}

Scan :: struct {
	ctx:       runtime.Context,
	allocator: runtime.Allocator,
	info:      Page_Info,
	table:     Rawref,
	cs:        Rawref, // current content stream, for resource lookup
	cur:       Gstate,
	stack:     [dynamic]Gstate,
	floor:     int, // stack length at the start of the current stream
	active:    [dynamic]Rawref, // streams on the active form path
	regions:   [dynamic]page.Image_Region,
	res:       page.Resource_Error,
	depth:     int,
	rejected:  int, // malformed operators and unsupported constructs, for diagnostics
}

INFINITE_CLIP :: Bounds{-1.0e300, -1.0e300, 1.0e300, 1.0e300}

scan_fail :: proc(scan: ^Scan, scanner: Rawref, res: page.Resource_Error) {
	scan.res = res
	CGPDFScannerStop(scanner)
}

push_state :: proc(scan: ^Scan, scanner: Rawref) -> bool {
	if len(scan.stack) >= MAX_GSTATE_DEPTH {
		scan.rejected += 1
		return false
	}
	if _, err := append(&scan.stack, scan.cur); err != nil {
		scan_fail(scan, scanner, page.resource_from_alloc(err))
		return false
	}
	return true
}

op_q :: proc "c" (scanner: Rawref, info: rawptr) {
	scan := cast(^Scan)info
	context = scan.ctx
	push_state(scan, scanner)
}

op_big_q :: proc "c" (scanner: Rawref, info: rawptr) {
	scan := cast(^Scan)info
	context = scan.ctx
	if len(scan.stack) > scan.floor {
		scan.cur = pop(&scan.stack)
	} else {
		scan.rejected += 1
	}
}

pop_matrix :: proc(scanner: Rawref) -> (m: Affine, ok: bool) {
	vals: [6]f64
	// Operands pop in reverse: f e d c b a.
	for i := 5; i >= 0; i -= 1 {
		if !CGPDFScannerPopNumber(scanner, &vals[i]) {
			return {}, false
		}
	}
	m = Affine{vals[0], vals[1], vals[2], vals[3], vals[4], vals[5]}
	return m, affine_finite(m)
}

op_cm :: proc "c" (scanner: Rawref, info: rawptr) {
	scan := cast(^Scan)info
	context = scan.ctx
	m, ok := pop_matrix(scanner)
	if !ok {
		scan.rejected += 1
		return
	}
	next := affine_concat(m, scan.cur.ctm)
	if !affine_finite(next) {
		scan.rejected += 1
		return
	}
	scan.cur.ctm = next
}

// Clip a page-space bounds to the current clip.
clip_bounds :: proc(b, clip: Bounds) -> (Bounds, bool) {
	out := Bounds{max(b.x0, clip.x0), max(b.y0, clip.y0), min(b.x1, clip.x1), min(b.y1, clip.y1)}
	return out, out.x1 > out.x0 && out.y1 > out.y0
}

emit_image :: proc(scan: ^Scan, scanner: Rawref) {
	unit, ok := bounds_through(scan.cur.ctm, Bounds{0, 0, 1, 1})
	if !ok {
		scan.rejected += 1
		return
	}
	clipped, visible := clip_bounds(unit, scan.cur.clip)
	if !visible {
		return
	}
	rect, rok := norm_from_page(scan.info.t, clipped, scan.info.w, scan.info.h)
	if !rok {
		return
	}
	if len(scan.regions) >= int(max(u32)) {
		scan_fail(scan, scanner, .Overflow)
		return
	}
	region := page.Image_Region{id = u32(len(scan.regions)), rect = rect}
	if _, err := append(&scan.regions, region); err != nil {
		scan_fail(scan, scanner, page.resource_from_alloc(err))
	}
}

read_numbers :: proc(array: Rawref, out: []f64) -> bool {
	if array == nil || CGPDFArrayGetCount(array) != uint(len(out)) {
		return false
	}
	for i in 0 ..< len(out) {
		if !CGPDFArrayGetNumber(array, uint(i), &out[i]) || !finite(out[i]) {
			return false
		}
	}
	return true
}

op_do :: proc "c" (scanner: Rawref, info: rawptr) {
	scan := cast(^Scan)info
	context = scan.ctx
	name: cstring
	if !CGPDFScannerPopName(scanner, &name) {
		scan.rejected += 1
		return
	}
	obj := CGPDFContentStreamGetResource(scan.cs, "XObject", name)
	if obj == nil {
		return // an unused or missing resource paints nothing
	}
	stream: Rawref
	if !CGPDFObjectGetValue(obj, PDF_OBJECT_STREAM, &stream) || stream == nil {
		scan.rejected += 1
		return
	}
	dict := CGPDFStreamGetDictionary(stream)
	subtype: cstring
	if dict == nil || !CGPDFDictionaryGetName(dict, "Subtype", &subtype) {
		scan.rejected += 1
		return
	}
	switch string(subtype) {
	case "Image":
		emit_image(scan, scanner)
	case "Form":
		do_form(scan, scanner, stream, dict)
	case:
		scan.rejected += 1
	}
}

do_form :: proc(scan: ^Scan, scanner: Rawref, stream, dict: Rawref) {
	if scan.depth >= MAX_FORM_DEPTH {
		scan.rejected += 1
		return
	}
	for active in scan.active {
		if active == stream {
			scan.rejected += 1 // cycle
			return
		}
	}
	form_transform := IDENTITY
	matrix_array: Rawref
	if CGPDFDictionaryGetArray(dict, "Matrix", &matrix_array) {
		vals: [6]f64
		if !read_numbers(matrix_array, vals[:]) {
			scan.rejected += 1
			return
		}
		form_transform = Affine{vals[0], vals[1], vals[2], vals[3], vals[4], vals[5]}
	}
	saved := scan.cur
	saved_cs := scan.cs
	saved_floor := scan.floor
	next := Gstate {
		ctm  = affine_concat(form_transform, scan.cur.ctm),
		clip = scan.cur.clip,
	}
	if !affine_finite(next.ctm) {
		scan.rejected += 1
		return
	}
	bbox_array: Rawref
	if CGPDFDictionaryGetArray(dict, "BBox", &bbox_array) {
		box: [4]f64
		if !read_numbers(bbox_array, box[:]) {
			scan.rejected += 1
			return
		}
		// PDF 1.7 7.9.5: a rectangle names opposite corners in any order.
		box = {min(box[0], box[2]), min(box[1], box[3]), max(box[0], box[2]), max(box[1], box[3])}
		if !(box[2] > box[0]) || !(box[3] > box[1]) {
			scan.rejected += 1
			return
		}
		mapped, ok := bounds_through(next.ctm, Bounds{box[0], box[1], box[2], box[3]})
		if !ok {
			scan.rejected += 1
			return
		}
		next.clip = Bounds{max(next.clip.x0, mapped.x0), max(next.clip.y0, mapped.y0), min(next.clip.x1, mapped.x1), min(next.clip.y1, mapped.y1)}
	}
	if _, err := append(&scan.active, stream); err != nil {
		scan_fail(scan, scanner, page.resource_from_alloc(err))
		return
	}
	resources: Rawref
	CGPDFDictionaryGetDictionary(dict, "Resources", &resources)
	child := CGPDFContentStreamCreateWithStream(stream, resources, scan.cs)
	if child == nil {
		_ = pop(&scan.active)
		scan.rejected += 1
		return
	}
	inner := CGPDFScannerCreate(child, scan.table, scan)
	if inner == nil {
		CGPDFContentStreamRelease(child)
		_ = pop(&scan.active)
		scan.rejected += 1
		return
	}
	scan.cur = next
	scan.cs = child
	scan.floor = len(scan.stack)
	scan.depth += 1
	CGPDFScannerScan(inner)
	scan.depth -= 1
	// Restore the parent state: unbalanced q inside the form is discarded.
	for len(scan.stack) > scan.floor {
		_ = pop(&scan.stack)
	}
	scan.cur = saved
	scan.cs = saved_cs
	scan.floor = saved_floor
	_ = pop(&scan.active)
	CGPDFScannerRelease(inner)
	CGPDFContentStreamRelease(child)
	if scan.res != .None {
		CGPDFScannerStop(scanner)
	}
}

// Image placements of one page in paint order, with sequential IDs. Caller holds cg_mu.
// Returns an exact-length owned slice (nil when there are none).
scan_images :: proc(pg: Rawref, info: Page_Info, allocator: runtime.Allocator) -> (regions: []page.Image_Region, res: page.Resource_Error) {
	NS.scoped_autoreleasepool()
	table: Rawref = nil
	if !hooks.fail_scan_nil {
		table = CGPDFOperatorTableCreate()
	}
	if table == nil {
		return nil, .None // framework refusal: no placements, not an allocation failure
	}
	defer CGPDFOperatorTableRelease(table)
	CGPDFOperatorTableSetCallback(table, "q", op_q)
	CGPDFOperatorTableSetCallback(table, "Q", op_big_q)
	CGPDFOperatorTableSetCallback(table, "cm", op_cm)
	CGPDFOperatorTableSetCallback(table, "Do", op_do)

	cs := CGPDFContentStreamCreateWithPage(pg)
	if cs == nil {
		return nil, .None
	}
	defer CGPDFContentStreamRelease(cs)

	scan := Scan {
		ctx       = context,
		allocator = allocator,
		info      = info,
		table     = table,
		cs        = cs,
		cur       = Gstate{ctm = IDENTITY, clip = INFINITE_CLIP},
		stack     = make([dynamic]Gstate, 0, 0, allocator),
		active    = make([dynamic]Rawref, 0, 0, allocator),
		regions   = make([dynamic]page.Image_Region, 0, 0, allocator),
	}
	defer delete(scan.stack)
	defer delete(scan.active)
	defer delete(scan.regions)

	scanner := CGPDFScannerCreate(cs, table, &scan)
	if scanner == nil {
		return nil, .None
	}
	CGPDFScannerScan(scanner)
	CGPDFScannerRelease(scanner)
	if scan.res != .None {
		return nil, scan.res
	}
	if len(scan.regions) == 0 {
		return nil, .None
	}
	out, err := make([]page.Image_Region, len(scan.regions), allocator)
	if err != nil {
		return nil, page.resource_from_alloc(err)
	}
	copy(out, scan.regions[:])
	// Sort is a no-op for ordered IDs but keeps the contract independent of append order.
	slice.sort_by(out, proc(a, b: page.Image_Region) -> bool {return a.id < b.id})
	return out, .None
}

Image_Owner :: struct {
	allocator: runtime.Allocator,
	regions:   []page.Image_Region,
}

image_owner_release :: proc(raw: rawptr) {
	owner := cast(^Image_Owner)raw
	allocator := owner.allocator
	delete(owner.regions, allocator)
	free(owner, allocator)
}

// Independent immutable lease; release exactly once even when empty.
image_region_lease :: proc(st: ^State, index: u32, allocator: runtime.Allocator) -> (lease: page.Image_Region_Lease, res: page.Resource_Error) {
	if int(index) >= len(st.pages) {
		return {}, .None
	}
	info := st.pages[index]
	if !info.usable {
		return {}, .None
	}
	regions: []page.Image_Region
	{
		NS.scoped_autoreleasepool()
		sync.mutex_lock(&st.cg_mu)
		defer sync.mutex_unlock(&st.cg_mu)
		pg := pdf.darwin_cg_page(&st.document, u32(index) + 1)
		if pg == nil {
			return {}, .None
		}
		regions, res = scan_images(pg, info, allocator)
		if res != .None {
			return {}, res
		}
	}
	if len(regions) == 0 {
		return page.Image_Region_Lease{}, .None
	}
	owner, err := new(Image_Owner, allocator)
	if err != nil {
		delete(regions, allocator)
		return {}, page.resource_from_alloc(err)
	}
	owner.allocator = allocator
	owner.regions = regions
	return page.Image_Region_Lease{regions = regions, owner = owner, release = image_owner_release}, .None
}
