#+build darwin
package emaki_diagram_presenter

// Host-facing assembly of one live diagram_edit.Session plus its diagram_catalog.Catalog into
// the inputs of diagram_view.view_prepare and diagram_svg.export_svg. See design.md and
// implementation.md. This package projects and caches. It never renders, evaluates shapes,
// routes, shapes text, writes XML or resolves styles: each consumer applies its own rules.
//
// Lifetimes (all explicit):
//   * Presenter owns its retained metadata (one Entry) and descriptor strings, all allocated
//     from the allocator given to presenter_init. It must stay at one address after init
//     because the bundle's sidecar pointer targets a field of it.
//   * A Bundle is BORROWED. It expires at the next presenter call, presenter_destroy, any
//     successful session mutation, destruction of the session or catalog, or expiry of the
//     host borrows (scene, family, overlay, ...). Consume it synchronously.
//   * The host serializes session mutation, assembly, consumption and teardown.
//
// Cache key K = (session_epoch, snapshot generation, catalog_epoch). The host assigns fresh
// nonzero u64 epochs (never wrapped or recycled for a different owner) when it creates or
// replaces the session and when it publishes a catalog. Addresses, document IDs and counts
// alone cannot tell a destroyed-and-reinitialized session apart.

import dg "../diagram"
import catalog "../diagram_catalog"
import edit "../diagram_edit"
import view "../diagram_view"
import svg "../diagram_svg"
import "core:mem"
import metal "../../vendor/gekko/metal"
import paths "../../vendor/gekko/paths"

Status :: enum u8 {
	Ok,
	Invalid_Argument, // nil or uninitialized presenter/output
	Invalid_Binding, // nil/zero source, stale catalog pairing, misaligned metadata
	Capacity, // a count or byte product does not fit
	Revision_Exhausted, // the u64 scene revision cannot advance
	Allocation,
}

status_string :: proc(s: Status) -> string {
	switch s {
	case .Ok:
		return "ok"
	case .Invalid_Argument:
		return "invalid argument"
	case .Invalid_Binding:
		return "invalid binding"
	case .Capacity:
		return "capacity"
	case .Revision_Exhausted:
		return "revision exhausted"
	case .Allocation:
		return "allocation failed"
	}
	return "unknown"
}

// Host-owned identities of the two sources. Epochs are nonzero and fresh per owner.
Source :: struct {
	session:       ^edit.Session,
	catalog:       ^catalog.Catalog,
	session_epoch: u64,
	catalog_epoch: u64,
}

// Fresh values for every call. All borrowed for the call only except where the bundle
// forwards them (overlay pointers stay host owned).
Frame_Params :: struct {
	scene:            string, // empty selects the document default scene in both consumers
	font_family:      string, // empty selects the system UI font
	camera:           dg.Diagram_Camera,
	origin:           [2]f64,
	size:             [2]f64,
	clip:             metal.Rect,
	target:           paths.Target,
	overlay:          ^view.Overlay,
	overlay_revision: u64,
	svg_padding:      Maybe(f64),
	svg_background:   Maybe(string),
}

Key :: struct {
	session_epoch: u64,
	generation:    u64,
	catalog_epoch: u64,
}

// Borrowed result. `snapshot` is the exact value to pass to svg.export_svg.
Bundle :: struct {
	snapshot: edit.Snapshot,
	prepare:  view.Prepare_Input, // pass to view.view_prepare
	options:  svg.Options, // pass to svg.export_svg with `snapshot`
	revision: u64, // scene revision identifying (K, scene, family)
	reused:   bool, // metadata rows were reused (same K); descriptor may still have changed
}

Stats :: struct {
	hits:         u64, // exact reuse, no presenter work
	builds:       u64, // metadata rebuilt (first success or changed K)
	descriptors:  u64, // same K, scene or family changed
	rejected:     u64, // any failed assembly
}

// One immutable metadata publication. Everything reachable lives in `region`.
@(private)
Entry :: struct {
	region:     edit.Region,
	key:        Key,
	shapes:     []view.Style_Entry,
	classes:    []view.Style_Entry,
	elements:   []view.Style_Entry,
	connectors: []view.Style_Entry,
	el_labels:  []view.Label_Entry,
	cn_labels:  []view.Label_Entry,
	svg_styles: []svg.Shape_Style,
}

Presenter :: struct {
	allocator: mem.Allocator,
	ready:     bool,
	entry:     ^Entry,
	scene:     []byte, // owned descriptor copies
	family:    []byte,
	sidecar:   view.Sidecar_Input, // stable descriptor handed to the view
	revision:  u64,
	stats:     Stats,
}

// `revision_floor` continues a previous presenter's counter for the same view (the view's
// revision namespace outlives presenters). A fresh view starts at zero.
presenter_init :: proc(p: ^Presenter, allocator: mem.Allocator, revision_floor: u64 = 0) -> Status {
	if p == nil || allocator.procedure == nil {return .Invalid_Argument}
	p^ = Presenter{allocator = allocator, ready = true, revision = revision_floor}
	return .Ok
}

// Releases presenter storage only; zeroes the state (the revision is reported by the caller
// beforehand if it needs to continue). Safe on a zero value and when repeated.
presenter_destroy :: proc(p: ^Presenter) {
	if p == nil {return}
	if p.ready {
		entry_destroy(p.entry, p.allocator)
		bytes_free(p.scene, p.allocator)
		bytes_free(p.family, p.allocator)
	}
	p^ = Presenter{}
}

presenter_revision :: proc(p: ^Presenter) -> u64 {
	return p.revision
}

// The key of the published metadata, if any.
presenter_key :: proc(p: ^Presenter) -> (Key, bool) {
	if p == nil || p.entry == nil {return {}, false}
	return p.entry.key, true
}

// Borrowed view of the published rows and descriptor, valid until the next presenter call.
// For diagnostics and replay; hosts consume the Bundle instead.
Published :: struct {
	shapes:         []view.Style_Entry,
	element_labels: []view.Label_Entry,
	scene:          string,
	family:         string,
}

presenter_published :: proc(p: ^Presenter) -> (Published, bool) {
	if p == nil || p.entry == nil {return {}, false}
	return Published{
			shapes = p.entry.shapes,
			element_labels = p.entry.el_labels,
			scene = string(p.scene),
			family = string(p.family),
		},
		true
}

// Row and chunk counts held by the published entry (diagnostics for rollback tests).
presenter_retained :: proc(p: ^Presenter) -> (chunks: int, rows: int) {
	if p == nil || p.entry == nil {return 0, 0}
	e := p.entry
	return e.region.chunks,
		len(e.shapes) + len(e.classes) + len(e.elements) + len(e.connectors) + len(e.el_labels) + len(e.cn_labels) + len(e.svg_styles)
}

@(private)
bytes_free :: proc(b: []byte, a: mem.Allocator) {
	if len(b) > 0 {mem.free_bytes(b, a)}
}

@(private)
bytes_copy :: proc(s: string, a: mem.Allocator) -> ([]byte, bool) {
	if len(s) == 0 {return nil, true}
	b, err := mem.alloc_bytes(len(s), 1, a)
	if err != nil {return nil, false}
	copy(b, transmute([]byte)s)
	return b, true
}

@(private)
entry_destroy :: proc(e: ^Entry, a: mem.Allocator) {
	if e == nil {return}
	edit.region_free(&e.region)
	free(e, a)
}

// Checked u64 successor: false at max.
@(private)
succ_u64 :: proc(v: u64) -> (u64, bool) {
	if v == max(u64) {return v, false}
	return v + 1, true
}

// Checked sum and byte product for counts. `elem` is the element size in bytes. The region
// refuses blocks above max(int)/4, so the same bound is applied here before narrowing.
@(private)
add_count :: proc(a, b: int) -> (int, bool) {
	if a < 0 || b < 0 || a > max(int) - b {return 0, false}
	return a + b, true
}

@(private)
count_fits :: proc(n, elem: int) -> bool {
	if n < 0 || elem <= 0 {return false}
	return n <= (max(int) / 4) / elem
}

@(private)
alloc_rows :: proc($T: typeid, n: int, ra: mem.Allocator) -> (rows: []T, st: Status) {
	if n == 0 {return nil, .Ok}
	if !count_fits(n, size_of(T)) {return nil, .Capacity}
	r, err := make([]T, n, ra)
	if err != nil {return nil, .Allocation}
	return r, .Ok
}

// ---------------------------------------------------------------------------------------
// Style field conversion. One converter for all four tables.
// ---------------------------------------------------------------------------------------

// Cap by name: round and square, anything else Butt.
cap_of :: proc(name: string) -> view.Cap {
	switch name {
	case "round":
		return .Round
	case "square":
		return .Square
	}
	return .Butt
}

join_of :: proc(name: string) -> view.Join {
	switch name {
	case "round":
		return .Round
	case "bevel":
		return .Bevel
	}
	return .Miter
}

// Interprets the opaque `dash` JSON value. Only a JSON string whose decoded text is exactly
// `dashed` or `dotted` selects a preset (escaped spellings included). Any other present value
// is Solid so it overrides inherited presets. Nothing is matched by substring.
dash_preset_of :: proc(o: edit.Opaque) -> view.Dash_Preset {
	b := o.bytes
	i := 0
	ws :: proc(bs: []byte, ix: ^int) {
		for ix^ < len(bs) && (bs[ix^] == ' ' || bs[ix^] == '\t' || bs[ix^] == '\n' || bs[ix^] == '\r') {ix^ += 1}
	}
	ws(b, &i)
	if i >= len(b) || b[i] != '"' {return .Solid}
	i += 1
	buf: [8]byte // longest preset is 6 bytes; a longer decoded string cannot match
	n := 0
	overflow := false
	put :: proc(pbuf: ^[8]byte, pn: ^int, pover: ^bool, cp: u32) {
		// Presets are ASCII; any non-ASCII code point makes the string a non-match.
		if cp >= 0x80 || pn^ >= len(pbuf) {
			pover^ = true
			return
		}
		pbuf[pn^] = byte(cp)
		pn^ += 1
	}
	hex4 :: proc(hs: []byte, at: int) -> (v: u32, ok: bool) {
		if at + 4 > len(hs) {return 0, false}
		for k in 0 ..< 4 {
			hc := hs[at + k]
			d: u32
			if hc >= '0' && hc <= '9' {
				d = u32(hc - '0')
			} else if hc >= 'a' && hc <= 'f' {
				d = u32(hc - 'a') + 10
			} else if hc >= 'A' && hc <= 'F' {
				d = u32(hc - 'A') + 10
			} else {
				return 0, false
			}
			v = v * 16 + d
		}
		return v, true
	}
	closed := false
	for i < len(b) {
		c := b[i]
		if c == '"' {
			closed = true
			i += 1
			break
		}
		if c == '\\' {
			if i + 1 >= len(b) {return .Solid}
			e := b[i + 1]
			i += 2
			switch e {
			case '"': put(&buf, &n, &overflow, '"')
			case '\\': put(&buf, &n, &overflow, '\\')
			case '/': put(&buf, &n, &overflow, '/')
			case 'b': put(&buf, &n, &overflow, 8)
			case 'f': put(&buf, &n, &overflow, 12)
			case 'n': put(&buf, &n, &overflow, 10)
			case 'r': put(&buf, &n, &overflow, 13)
			case 't': put(&buf, &n, &overflow, 9)
			case 'u':
				v, ok := hex4(b, i)
				if !ok {return .Solid}
				i += 4
				// A high surrogate consumes its low half so the pair is one non-ASCII point.
				if v >= 0xD800 && v < 0xDC00 && i + 6 <= len(b) && b[i] == '\\' && b[i + 1] == 'u' {
					if _, ok2 := hex4(b, i + 2); ok2 {i += 6}
				}
				put(&buf, &n, &overflow, v)
			case: return .Solid
			}
			continue
		}
		if c < 0x20 {return .Solid}
		// Raw UTF-8 bytes: only ASCII can match a preset.
		put(&buf, &n, &overflow, u32(c))
		i += 1
	}
	if !closed {return .Solid}
	ws(b, &i)
	if i != len(b) || overflow {return .Solid}
	switch string(buf[:n]) {
	case "dashed":
		return .Dashed
	case "dotted":
		return .Dotted
	}
	return .Solid
}

// Copies strings and the dash array into `ra`; absent stays absent, present empty stays
// present. Per-item font family, text color and other fields have no view slot.
@(private)
fields_of :: proc(ra: mem.Allocator, s: edit.Visual_Style) -> (f: view.Style_Fields, ok: bool) {
	f.fill = edit.cl_mstr(ra, s.fill) or_return
	f.stroke = edit.cl_mstr(ra, s.stroke) or_return
	f.opacity = s.opacity
	if name, has := s.stroke_cap.?; has {f.cap = cap_of(name)}
	if name, has := s.stroke_join.?; has {f.join = join_of(name)}
	f.miter_limit = s.stroke_miter_limit
	if o, has := s.dash.?; has {f.dash_preset = dash_preset_of(o)}
	if arr, has := s.stroke_dash_array.?; has {
		c := edit.cl_pod(ra, arr) or_return
		f.dash_array = c
	}
	f.dash_phase = s.stroke_dash_offset
	f.font_size = s.font_size
	return f, true
}

// ---------------------------------------------------------------------------------------
// Build. Everything is private to the candidate until the infallible swap.
// ---------------------------------------------------------------------------------------

@(private)
build_entry :: proc(a: mem.Allocator, snap: edit.Snapshot, c: ^catalog.Catalog, key: Key) -> (e: ^Entry, st: Status) {
	shapes := c.dg_catalog.shapes
	doc := snap.doc

	// Counts first, with checked sums, before any row allocation.
	n_shapes, n_classes, n_el, n_cn, n_ell, n_cnl: int
	for i in 0 ..< len(c.meta) {
		if _, has := c.meta[i].style_defaults.?; has {
			// Aligned geometry definition must agree on presence and width.
			n_shapes += 1
		}
	}
	for el in doc.elements {
		if _, has := el.style.?; has {n_el += 1}
		sum, ok := add_count(n_ell, len(el.labels))
		if !ok {return nil, .Capacity}
		n_ell = sum
	}
	for cn in doc.connectors {
		if _, has := cn.style.?; has {n_cn += 1}
		if _, has := cn.label.?; has {n_cnl += 1}
	}

	// Deduplicate class IDs: first occurrence wins. The set uses exact string keys, so
	// equal hashes or embedded NULs never merge distinct IDs. Reserve is checked; inserts
	// after it cannot allocate.
	if len(doc.styles) > 0 {
		if !count_fits(len(doc.styles), size_of(bool)) {return nil, .Capacity}
		k, kerr := make([]bool, len(doc.styles), a)
		if kerr != nil {return nil, .Allocation}
		defer delete(k, a)
		seen := make(map[string]struct{}, a)
		defer delete(seen)
		if reserve(&seen, len(doc.styles)) != nil {return nil, .Allocation}
		for s, i in doc.styles {
			if _, dup := seen[s.id]; dup {continue}
			seen[s.id] = {}
			k[i] = true
			n_classes += 1
		}
		return build_rows(a, snap, c, key, shapes, k, n_shapes, n_classes, n_el, n_cn, n_ell, n_cnl)
	}
	return build_rows(a, snap, c, key, shapes, nil, n_shapes, n_classes, n_el, n_cn, n_ell, n_cnl)
}

@(private)
build_rows :: proc(
	a: mem.Allocator,
	snap: edit.Snapshot,
	c: ^catalog.Catalog,
	key: Key,
	shapes: []dg.Shape_Def,
	keep: []bool,
	n_shapes, n_classes, n_el, n_cn, n_ell, n_cnl: int,
) -> (
	e: ^Entry,
	st: Status,
) {
	doc := snap.doc
	cand, nerr := new(Entry, a)
	if nerr != nil {return nil, .Allocation}
	edit.region_init(&cand.region, a)
	defer if st != .Ok {
		entry_destroy(cand, a)
		e = nil
	}
	ra := edit.region_allocator(&cand.region)
	cand.key = key

	rst: Status
	cand.shapes, rst = alloc_rows(view.Style_Entry, n_shapes, ra)
	if rst != .Ok {return nil, rst}
	cand.svg_styles, rst = alloc_rows(svg.Shape_Style, n_shapes, ra)
	if rst != .Ok {return nil, rst}
	cand.classes, rst = alloc_rows(view.Style_Entry, n_classes, ra)
	if rst != .Ok {return nil, rst}
	cand.elements, rst = alloc_rows(view.Style_Entry, n_el, ra)
	if rst != .Ok {return nil, rst}
	cand.connectors, rst = alloc_rows(view.Style_Entry, n_cn, ra)
	if rst != .Ok {return nil, rst}
	cand.el_labels, rst = alloc_rows(view.Label_Entry, n_ell, ra)
	if rst != .Ok {return nil, rst}
	cand.cn_labels, rst = alloc_rows(view.Label_Entry, n_cnl, ra)
	if rst != .Ok {return nil, rst}

	// Shape defaults, keyed by the aligned catalog ID, plus the complete SVG style.
	j := 0
	for i in 0 ..< len(c.meta) {
		sd, has := c.meta[i].style_defaults.?
		if !has {continue}
		def := &shapes[i]
		gd, ghas := def.style_defaults.?
		if !ghas || gd.stroke_width != sd.stroke_width {return nil, .Invalid_Binding}
		id, ok := edit.cl_str(ra, def.id)
		if !ok {return nil, .Allocation}
		fields, fok := fields_of(ra, sd)
		if !fok {return nil, .Allocation}
		full, sok := edit.cl_style(ra, sd)
		if !sok {return nil, .Allocation}
		cand.shapes[j] = view.Style_Entry{id = id, fields = fields}
		cand.svg_styles[j] = svg.Shape_Style{shape = id, style = full}
		j += 1
	}
	// A shape default absent in metadata but present in geometry would be a misaligned
	// catalog the SVG exporter cannot reconcile.
	for i in 0 ..< len(c.meta) {
		if _, has := c.meta[i].style_defaults.?; !has {
			if _, ghas := shapes[i].style_defaults.?; ghas {return nil, .Invalid_Binding}
		}
	}

	j = 0
	for s, i in doc.styles {
		if !keep[i] {continue}
		id, ok := edit.cl_str(ra, s.id)
		if !ok {return nil, .Allocation}
		fields, fok := fields_of(ra, s.style)
		if !fok {return nil, .Allocation}
		cand.classes[j] = view.Style_Entry{id = id, fields = fields}
		j += 1
	}

	j = 0
	k := 0
	for el in doc.elements {
		if s, has := el.style.?; has {
			id, ok := edit.cl_str(ra, el.id)
			if !ok {return nil, .Allocation}
			fields, fok := fields_of(ra, s)
			if !fok {return nil, .Allocation}
			cand.elements[j] = view.Style_Entry{id = id, fields = fields}
			j += 1
		}
		for l in el.labels {
			id, ok1 := edit.cl_str(ra, el.id)
			slot, ok2 := edit.cl_str(ra, l.key)
			txt, ok3 := edit.cl_str(ra, l.value)
			if !ok1 || !ok2 || !ok3 {return nil, .Allocation}
			cand.el_labels[k] = view.Label_Entry{id = id, slot = slot, text = txt}
			k += 1
		}
	}

	j = 0
	k = 0
	for cn in doc.connectors {
		if s, has := cn.style.?; has {
			id, ok := edit.cl_str(ra, cn.id)
			if !ok {return nil, .Allocation}
			fields, fok := fields_of(ra, s)
			if !fok {return nil, .Allocation}
			cand.connectors[j] = view.Style_Entry{id = id, fields = fields}
			j += 1
		}
		if txt, has := cn.label.?; has {
			id, ok1 := edit.cl_str(ra, cn.id)
			t, ok2 := edit.cl_str(ra, txt)
			if !ok1 || !ok2 {return nil, .Allocation}
			cand.cn_labels[k] = view.Label_Entry{id = id, slot = "", text = t}
			k += 1
		}
	}
	return cand, .Ok
}

// ---------------------------------------------------------------------------------------
// Assembly.
// ---------------------------------------------------------------------------------------

// Validates the binding without allocating. Returns the one snapshot used for everything.
@(private)
check_binding :: proc(src: Source) -> (snap: edit.Snapshot, st: Status) {
	if src.session == nil || src.catalog == nil || src.session_epoch == 0 || src.catalog_epoch == 0 {
		return {}, .Invalid_Binding
	}
	s := src.session
	if s.current == nil || s.generation == 0 {return {}, .Invalid_Binding}
	snap = edit.snapshot(s)
	if snap.doc == nil || snap.geo == nil {return {}, .Invalid_Binding}
	if snap.catalog == nil || snap.catalog != catalog.view(src.catalog) {return {}, .Invalid_Binding}
	if len(src.catalog.meta) != len(src.catalog.dg_catalog.shapes) {return {}, .Invalid_Binding}
	return snap, .Ok
}

@(private)
fill_bundle :: proc(p: ^Presenter, snap: edit.Snapshot, params: Frame_Params, out: ^Bundle, reused: bool) {
	p.sidecar = view.Sidecar_Input {
		shapes           = p.entry.shapes,
		classes          = p.entry.classes,
		elements         = p.entry.elements,
		connectors       = p.entry.connectors,
		element_labels   = p.entry.el_labels,
		connector_labels = p.entry.cn_labels,
		font_family      = string(p.family),
	}
	scene := string(p.scene)
	out^ = Bundle {
		snapshot = snap,
		prepare = view.Prepare_Input {
			doc = snap.geo,
			catalog = snap.catalog,
			sidecar = &p.sidecar,
			scene_id = scene,
			scene_revision = p.revision,
			camera = params.camera,
			origin = params.origin,
			size = params.size,
			clip = params.clip,
			target = params.target,
			overlay = params.overlay,
			overlay_revision = params.overlay_revision,
		},
		options = svg.Options {
			padding = params.svg_padding,
			background = params.svg_background,
			shape_styles = p.entry.svg_styles,
		},
		revision = p.revision,
		reused = reused,
	}
	if len(scene) > 0 {out.options.scene = scene}
}

// Assembles coherent consumer inputs. On any non-Ok status `out` is zeroed, the published
// state, the key, the revision and the owned bytes are unchanged, and nothing was leaked. A
// successful assembly guarantees coherent inputs, not successful rendering.
presenter_assemble :: proc(p: ^Presenter, src: Source, params: Frame_Params, out: ^Bundle) -> Status {
	if out != nil {out^ = Bundle{}}
	if p == nil || !p.ready || out == nil {return .Invalid_Argument}
	snap, bst := check_binding(src)
	if bst != .Ok {
		p.stats.rejected += 1
		return bst
	}
	key := Key{src.session_epoch, snap.generation, src.catalog_epoch}

	same_key := p.entry != nil && p.entry.key == key
	same_desc := string(p.scene) == params.scene && string(p.family) == params.font_family
	if same_key && same_desc {
		p.stats.hits += 1
		fill_bundle(p, snap, params, out, true)
		return .Ok
	}

	// Every remaining path advances the revision exactly once, so reject exhaustion first.
	next, rok := succ_u64(p.revision)
	if !rok {
		p.stats.rejected += 1
		return .Revision_Exhausted
	}

	a := p.allocator
	scene, sok := bytes_copy(params.scene, a)
	if !sok {
		p.stats.rejected += 1
		return .Allocation
	}
	family, fok := bytes_copy(params.font_family, a)
	if !fok {
		bytes_free(scene, a)
		p.stats.rejected += 1
		return .Allocation
	}
	cand: ^Entry
	if !same_key {
		e, est := build_entry(a, snap, src.catalog, key)
		if est != .Ok {
			bytes_free(scene, a)
			bytes_free(family, a)
			p.stats.rejected += 1
			return est
		}
		cand = e
	}

	// Commit: infallible swaps, then free displaced owners exactly once.
	old_scene, old_family, old_entry := p.scene, p.family, p.entry
	p.scene, p.family = scene, family
	if cand != nil {
		p.entry = cand
		p.stats.builds += 1
	} else {
		p.stats.descriptors += 1
	}
	p.revision = next
	bytes_free(old_scene, a)
	bytes_free(old_family, a)
	if cand != nil {entry_destroy(old_entry, a)}
	fill_bundle(p, snap, params, out, same_key)
	return .Ok
}
