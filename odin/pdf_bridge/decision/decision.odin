// Package decision: the headless reconciliation, demand and publication core
// of the PDF bridge. It owns the element_host registry and host, validated
// limits, per-row page selection, failure suppression and the retained-texture
// cache charge. Texture upload and release are injected procedures: the
// production bridge supplies Gekko uploads, replay supplies counted fakes.
// The same procedures drive every path, so replay observes production
// decisions and the real registry without importing an editor or a GPU.
//
// Ownership: State is zero-initialized owner storage at a stable address.
// One serial thread holds the busy guard across each whole operation
// including provider callbacks; nested public calls return Busy before any
// argument checks. Keys are copied with the supplied allocator. A closed
// owner rejects every operation except destroy (which is idempotent) and
// re-initialization.
package decision

import "base:runtime"
import "core:strings"
import eh "../../element_host"
import page "../../page"

Error :: enum u8 {
	None,
	Invalid,
	Busy,
	Closed,
	Stale,
	Hidden,
	Limit,
	Cancelled,
	Out_Of_Memory,
	Overflow,
	Invalid_Spec,
	Invalid_Source,
	Unavailable,
	Out_Of_Range,
	Backend,
	Callback,
	GPU,
	Missing,
	Duplicate_Id,
}

MAX_KEYS :: 64
MAX_PAYLOAD :: 4096
MAX_BYTES :: u64(64 << 20)

Limits :: struct {
	max_keys:    int,
	max_payload: int,
	max_bytes:   u64,
}

DEFAULT_LIMITS :: Limits {
	max_keys    = MAX_KEYS,
	max_payload = MAX_PAYLOAD,
	max_bytes   = MAX_BYTES,
}

limits_valid :: proc(l: Limits) -> bool {
	return l.max_keys >= 1 && l.max_keys <= MAX_KEYS &&
		l.max_payload >= 1 && l.max_payload <= MAX_PAYLOAD &&
		l.max_bytes >= 1 && l.max_bytes <= MAX_BYTES
}

Upload_Proc :: proc(user: rawptr, width, height: int, pixels: []u8) -> (rawptr, bool)
Release_Proc :: proc(user: rawptr, tex: rawptr)

Demand :: struct {
	key:           eh.Key,
	page:          u64,
	width, height: int,
}

Outcome :: struct {
	status:     Error,
	authorized: bool,
	tex:        rawptr,
	bmp_width:  u32,
	bmp_height: u32,
	charge:     u64,
}

Row_View :: struct {
	key:       eh.Key, // borrowed from the row
	page:      u64,
	present:   bool,
	has_tex:   bool,
	charge:    u64,
	bmp_width: u32,
	bmp_height: u32,
	tex_rev:   u64,
	tex_page:  u64,
	tex_width: int,
	tex_height: int,
	failed:    bool,
	failed_err: Error,
	failed_rev: u64,
	failed_page: u64,
	failed_width: int,
	failed_height: int,
	last_err:  Error,
}

Stats :: struct {
	hits, attempts, uploads, releases: u64,
	retained:                          u64,
	rows:                              int,
	rev:                               u64,
	has_rev, visible, live:            bool,
}

Mode :: enum u8 {
	Zero,
	Live,
	Closed,
}

Row :: struct {
	key:        eh.Key, // owned strings
	page:       u64,
	has_tex:    bool,
	tex:        rawptr,
	charge:     u64,
	bmp_width:  u32,
	bmp_height: u32,
	tex_rev:    u64,
	tex_page:  u64,
	tex_width:  int,
	tex_height: int,
	failed:     bool,
	failed_rev: u64,
	failed_page: u64,
	failed_width: int,
	failed_height: int,
	failed_err: Error,
	last_err:   Error,
}

State :: struct {
	mode:         Mode,
	busy:         bool,
	allocator:    runtime.Allocator,
	provider:     eh.Provider,
	upload_user:  rawptr,
	upload:       Upload_Proc,
	release_tex:  Release_Proc,
	pdf:          eh.Pdf_Renderer,
	reg:          eh.Registry,
	host:         eh.Host,
	limits:       Limits,
	has_rev:      bool,
	rev:          u64,
	visible:      bool,
	rows:         [dynamic]Row,
	hits:         u64,
	attempts:     u64,
	uploads:      u64,
	releases:     u64,
}

map_eh :: proc(e: eh.Error) -> Error {
	#partial switch e {
	case .None: return .None
	case .Invalid: return .Invalid
	case .Busy: return .Busy
	case .In_Use: return .Invalid
	case .Closed: return .Closed
	case .Missing: return .Missing
	case .Stale: return .Stale
	case .Hidden: return .Hidden
	case .Duplicate_Id: return .Duplicate_Id
	case .Overflow: return .Overflow
	case .Out_Of_Memory: return .Out_Of_Memory
	case .Cancelled: return .Cancelled
	case .Needs_Context: return .Invalid
	case .Invalid_Spec: return .Invalid_Spec
	case .Invalid_Source: return .Invalid_Source
	case .Unavailable: return .Unavailable
	case .Out_Of_Range: return .Out_Of_Range
	case .Backend: return .Backend
	case .Callback: return .Callback
	}
	return .Callback
}

keys_equal :: proc(a, b: eh.Key) -> bool {
	return a.id == b.id && a.kind == b.kind && a.payload == b.payload
}

clone_str :: proc(s: string, allocator: runtime.Allocator) -> (string, bool) {
	if len(s) == 0 {
		return "", true
	}
	out, err := strings.clone(s, allocator)
	return out, err == nil
}

free_str :: proc(s: string, allocator: runtime.Allocator) {
	if len(s) > 0 {
		delete(s, allocator)
	}
}

sat_inc :: proc(v: ^u64) {
	if v^ < max(u64) {
		v^ += 1
	}
}

cancelled_tok :: proc(cancel: ^page.Cancel_Token) -> bool {
	return cancel != nil && page.cancel_token_is_cancelled(cancel^)
}

// ---------------------------------------------------------------------------
// Lifecycle

wrap_acquire :: proc(user: rawptr, src: string, allocator: runtime.Allocator) -> (eh.Lease, eh.Error) {
	s := (^State)(user)
	return s.provider.acquire(s.provider.user, src, allocator)
}

wrap_drop :: proc(user: rawptr, handle: rawptr) {
	s := (^State)(user)
	s.provider.drop(s.provider.user, handle)
}

init :: proc(
	s: ^State,
	provider: eh.Provider,
	upload_user: rawptr,
	upload: Upload_Proc,
	release_tex: Release_Proc,
	allocator: runtime.Allocator,
	limits: Limits,
) -> Error {
	if s == nil {
		return .Invalid
	}
	if s.busy {
		return .Busy
	}
	if s.mode == .Live {
		return .Invalid
	}
	if allocator.procedure == nil || provider.acquire == nil || provider.drop == nil ||
	   upload == nil || release_tex == nil || !limits_valid(limits) {
		return .Invalid
	}
	keep := s.allocator
	s^ = {}
	s.allocator = allocator
	s.provider = provider
	s.upload_user = upload_user
	s.upload = upload
	s.release_tex = release_tex
	s.limits = limits
	s.busy = true
	defer s.busy = false
	prov := eh.Provider{user = s, acquire = wrap_acquire, drop = wrap_drop}
	if e := eh.pdf_init(&s.pdf, prov); e != .None {
		s^ = {mode = .Closed, allocator = keep}
		return map_eh(e)
	}
	if e := eh.init(&s.reg, allocator); e != .None {
		eh.pdf_destroy(&s.pdf)
		s^ = {mode = .Closed, allocator = keep}
		return map_eh(e)
	}
	if e := eh.register_pdf(&s.reg, &s.pdf); e != .None {
		eh.destroy(&s.reg)
		eh.pdf_destroy(&s.pdf)
		s^ = {mode = .Closed, allocator = keep}
		return map_eh(e)
	}
	host, oerr := eh.open(&s.reg)
	if oerr != .None {
		eh.destroy(&s.reg)
		eh.pdf_destroy(&s.pdf)
		s^ = {mode = .Closed, allocator = keep}
		return map_eh(oerr)
	}
	s.host = host
	s.visible = true
	s.mode = .Live
	return .None
}

// release_row_tex releases one row texture through the injected proc.
release_row_tex :: proc(s: ^State, row: ^Row) {
	if row.has_tex {
		if s.release_tex != nil {
			s.release_tex(s.upload_user, row.tex)
		}
		sat_inc(&s.releases)
		row.has_tex = false
		row.tex = nil
		row.charge = 0
		row.bmp_width = 0
		row.bmp_height = 0
	}
}

free_row_key :: proc(s: ^State, row: ^Row) {
	free_str(row.key.kind, s.allocator)
	free_str(row.key.payload, s.allocator)
	row.key = {}
}

destroy :: proc(s: ^State) -> Error {
	if s == nil {
		return .Invalid
	}
	if s.busy {
		return .Busy
	}
	if s.mode != .Live {
		return .None
	}
	allocator := s.allocator
	s.busy = true
	s.mode = .Closed
	_ = eh.release(&s.reg, s.host)
	for &row in s.rows {
		release_row_tex(s, &row)
	}
	for &row in s.rows {
		free_row_key(s, &row)
	}
	delete(s.rows)
	_ = eh.destroy(&s.reg)
	eh.pdf_destroy(&s.pdf)
	s^ = {mode = .Closed, allocator = allocator}
	return .None
}

enter :: proc(s: ^State) -> Error {
	if s == nil {
		return .Invalid
	}
	if s.busy {
		return .Busy
	}
	if s.mode != .Live {
		return .Closed
	}
	return .None
}

retained_bytes :: proc(s: ^State) -> u64 {
	total: u64
	for row in s.rows {
		if row.has_tex {
			total += row.charge
		}
	}
	return total
}

find_row :: proc(s: ^State, key: eh.Key) -> int {
	for row, i in s.rows {
		if keys_equal(row.key, key) {
			return i
		}
	}
	return -1
}

row_by_id :: proc(s: ^State, id: u64) -> int {
	for row, i in s.rows {
		if row.key.id == id {
			return i
		}
	}
	return -1
}

keys_unchanged :: proc(s: ^State, keys: []eh.Key) -> bool {
	if len(keys) != len(s.rows) {
		return false
	}
	for k, i in keys {
		if !keys_equal(s.rows[i].key, k) {
			return false
		}
	}
	return true
}

// ---------------------------------------------------------------------------
// Synchronization

sync :: proc(s: ^State, rev: u64, keys: []eh.Key) -> Error {
	if err := enter(s); err != .None {
		return err
	}
	if !s.has_rev {
		if rev == 0 {
			return .Stale
		}
	} else if rev < s.rev {
		return .Stale
	}
	if len(keys) > s.limits.max_keys {
		return .Limit
	}
	for k in keys {
		if len(k.payload) > s.limits.max_payload {
			return .Limit
		}
	}
	if s.has_rev && rev == s.rev && keys_unchanged(s, keys) {
		return .None
	}
	newer := !s.has_rev || rev > s.rev
	s.busy = true
	defer s.busy = false
	// Stage owned keys first; nothing commits before host.report succeeds.
	staged, serr := make([dynamic]Row, 0, len(keys), s.allocator)
	if serr != nil {
		return .Out_Of_Memory
	}
	_ = serr
	staged_ok := false
	defer {
		if !staged_ok {
			for &row in staged {
				free_row_key(s, &row)
			}
			delete(staged)
		}
	}
	for k in keys {
		kind_copy, kok := clone_str(k.kind, s.allocator)
		if !kok {
			return .Out_Of_Memory
		}
		pay_copy, pok := clone_str(k.payload, s.allocator)
		if !pok {
			free_str(kind_copy, s.allocator)
			return .Out_Of_Memory
		}
		if _, aerr := append(&staged, Row{key = eh.Key{id = k.id, kind = kind_copy, payload = pay_copy}}); aerr != nil {
			free_str(kind_copy, s.allocator)
			free_str(pay_copy, s.allocator)
			return .Out_Of_Memory
		}
	}
	staged_keys, kerr := make([]eh.Key, len(staged), s.allocator)
	if kerr != nil {
		return .Out_Of_Memory
	}
	defer delete(staged_keys, s.allocator)
	for row, i in staged {
		staged_keys[i] = row.key
	}
	if e := eh.report(&s.reg, s.host, rev, staged_keys); e != .None {
		return map_eh(e)
	}
	// Commit by infallible moves, then release displaced textures and keys.
	if !newer {
		for &nrow in staged {
			j := find_row(s, nrow.key)
			if j >= 0 {
				old := s.rows[j]
				nrow.page = old.page
				nrow.has_tex = old.has_tex
				nrow.tex = old.tex
				nrow.charge = old.charge
				nrow.bmp_width = old.bmp_width
				nrow.bmp_height = old.bmp_height
				nrow.tex_rev = old.tex_rev
				nrow.tex_page = old.tex_page
				nrow.tex_width = old.tex_width
				nrow.tex_height = old.tex_height
				nrow.failed = old.failed
				nrow.failed_rev = old.failed_rev
				nrow.failed_page = old.failed_page
				nrow.failed_width = old.failed_width
				nrow.failed_height = old.failed_height
				nrow.failed_err = old.failed_err
				nrow.last_err = old.last_err
				s.rows[j].has_tex = false
				s.rows[j].tex = nil
				s.rows[j].charge = 0
				free_str(nrow.key.kind, s.allocator)
				free_str(nrow.key.payload, s.allocator)
				nrow.key = old.key
				s.rows[j].key = {}
			}
		}
	}
	for &row in s.rows {
		release_row_tex(s, &row)
		free_row_key(s, &row)
	}
	delete(s.rows)
	s.rows = staged
	staged = nil
	staged_ok = true
	s.has_rev = true
	s.rev = rev
	if snap, serr := eh.inspect(&s.reg, s.host); serr == .None {
		s.visible = snap.visible
	}
	return .None
}

set_visible :: proc(s: ^State, rev: u64, on: bool) -> Error {
	if err := enter(s); err != .None {
		return err
	}
	if !s.has_rev || rev != s.rev {
		return .Stale
	}
	s.busy = true
	defer s.busy = false
	if e := eh.set_visible(&s.reg, s.host, rev, on); e != .None {
		return map_eh(e)
	}
	s.visible = on
	return .None
}

set_page :: proc(s: ^State, rev: u64, key: eh.Key, index: u64) -> Error {
	if err := enter(s); err != .None {
		return err
	}
	if !s.has_rev || rev != s.rev {
		return .Stale
	}
	j := find_row(s, key)
	if j < 0 {
		return .Stale
	}
	row := &s.rows[j]
	if row.key.kind == "pdf-page" {
		if index != 0 {
			return .Out_Of_Range
		}
		return .None
	}
	if row.page == index {
		return .None
	}
	s.busy = true
	defer s.busy = false
	release_row_tex(s, row)
	row.page = index
	row.tex_rev = 0
	row.tex_page = 0
	row.tex_width = 0
	row.tex_height = 0
	row.failed = false
	row.failed_err = .None
	row.last_err = .None
	return .None
}

retry :: proc(s: ^State, rev: u64, key: eh.Key) -> Error {
	if err := enter(s); err != .None {
		return err
	}
	if !s.has_rev || rev != s.rev {
		return .Stale
	}
	j := find_row(s, key)
	if j < 0 {
		return .Stale
	}
	s.rows[j].failed = false
	s.rows[j].failed_err = .None
	return .None
}

// ---------------------------------------------------------------------------
// Demand preparation and publication

row_evictable :: proc(s: ^State, self: int, pins: []bool, demanded: []bool, protected: []bool, i: int) -> bool {
	if i == self || !s.rows[i].has_tex {
		return false
	}
	if pins != nil && i < len(pins) && pins[i] {
		return false
	}
	if demanded != nil && i < len(demanded) && demanded[i] {
		return false
	}
	if protected != nil && i < len(protected) && protected[i] {
		return false
	}
	return true
}

record_failure :: proc(row: ^Row, rev, page: u64, w, h: int, err: Error) {
	row.failed = true
	row.failed_rev = rev
	row.failed_page = page
	row.failed_width = w
	row.failed_height = h
	row.failed_err = err
	row.last_err = err
}

paint_locked :: proc(
	s: ^State,
	rev: u64,
	d: Demand,
	cancel: ^page.Cancel_Token,
	pins: []bool,
	demanded: []bool,
	protected: []bool,
) -> Outcome {
	out: Outcome
	j := find_row(s, d.key)
	if !s.has_rev || rev != s.rev || j < 0 {
		out.status = .Stale
		return out
	}
	row := &s.rows[j]
	if d.page != row.page {
		row.last_err = .Stale
		out.status = .Stale
		return out
	}
	if !s.visible {
		row.last_err = .Hidden
		out.status = .Hidden
		return out
	}
	if cancelled_tok(cancel) {
		row.last_err = .Cancelled
		out.status = .Cancelled
		return out
	}
	if d.width < 1 || d.width > 4096 || d.height < 1 || d.height > 4096 {
		row.last_err = .Limit
		out.status = .Limit
		return out
	}
	full := u64(d.width) * u64(d.height) * 4
	if full > s.limits.max_bytes {
		row.last_err = .Limit
		out.status = .Limit
		return out
	}
	if row.failed && row.failed_rev == rev && row.failed_page == d.page &&
	   row.failed_width == d.width && row.failed_height == d.height {
		row.last_err = row.failed_err
		out.status = row.failed_err
		return out
	}
	if row.has_tex && row.tex_rev == rev && row.tex_page == d.page &&
	   row.tex_width == d.width && row.tex_height == d.height {
		sat_inc(&s.hits)
		row.last_err = .None
		out.status = .None
		out.authorized = true
		out.tex = row.tex
		out.bmp_width = row.bmp_width
		out.bmp_height = row.bmp_height
		out.charge = row.charge
		return out
	}
	// Admission: simulate eviction before releasing anything.
	own_charge: u64 = row.has_tex ? row.charge : 0
	used_after_own := retained_bytes(s) - own_charge
	if used_after_own + full > s.limits.max_bytes {
		room := used_after_own
		for i in 0 ..< len(s.rows) {
			if room + full <= s.limits.max_bytes {
				break
			}
			if row_evictable(s, j, pins, demanded, protected, i) {
				room -= s.rows[i].charge
			}
		}
		if room + full > s.limits.max_bytes {
			row.last_err = .Limit
			out.status = .Limit
			return out
		}
	}
	sat_inc(&s.attempts)
	// A miss evicts the row's previous texture and failure record first.
	release_row_tex(s, row)
	row.tex_rev = 0
	row.tex_page = 0
	row.tex_width = 0
	row.tex_height = 0
	row.failed = false
	row.failed_err = .None
	if used_after_own + full > s.limits.max_bytes {
		for i in 0 ..< len(s.rows) {
			if retained_bytes(s) + full <= s.limits.max_bytes {
				break
			}
			if row_evictable(s, j, pins, demanded, protected, i) {
				release_row_tex(s, &s.rows[i])
			}
		}
	}
	if protected != nil {
		protected[j] = true
	}
	req := eh.Request{width = u32(d.width), height = u32(d.height), index = d.page, cancel = cancel, allocator = s.allocator}
	ctx := eh.Context{host = s.host, rev = rev, key = row.key}
	res, err := eh.render_element(&s.reg, ctx, req)
	defer eh.result_destroy(&res)
	if cancelled_tok(cancel) || err == .Cancelled {
		row.last_err = .Cancelled
		out.status = .Cancelled
		return out
	}
	if err != .None {
		st := map_eh(err)
		record_failure(row, rev, d.page, d.width, d.height, st)
		out.status = st
		return out
	}
	p := res.pdf
	bm := p.bitmap
	cells := u64(bm.width) * u64(bm.height)
	valid := res.tag == .Pdf && bm.width > 0 && bm.height > 0 && bm.pixels != nil &&
		cells <= u64(max(int)) / 4 && u64(len(bm.pixels)) == cells * 4 &&
		p.index >= u64(p.lo) && p.index < u64(p.hi) && p.index - u64(p.lo) == d.page &&
		p.crop.x0 <= p.crop.x1 && p.crop.y0 <= p.crop.y1 &&
		p.crop.x1 <= u32(d.width) && p.crop.y1 <= u32(d.height) &&
		p.crop.x1 - p.crop.x0 == bm.width && p.crop.y1 - p.crop.y0 == bm.height
	if !valid {
		if cancelled_tok(cancel) {
			row.last_err = .Cancelled
			out.status = .Cancelled
			return out
		}
		record_failure(row, rev, d.page, d.width, d.height, .Callback)
		out.status = .Callback
		return out
	}
	charge := cells * 4
	if charge > full {
		if cancelled_tok(cancel) {
			row.last_err = .Cancelled
			out.status = .Cancelled
			return out
		}
		record_failure(row, rev, d.page, d.width, d.height, .Callback)
		out.status = .Callback
		return out
	}
	if cancelled_tok(cancel) {
		row.last_err = .Cancelled
		out.status = .Cancelled
		return out
	}
	tex, ok := s.upload(s.upload_user, int(bm.width), int(bm.height), bm.pixels)
	upload_cancelled := cancelled_tok(cancel)
	if tex != nil {
		sat_inc(&s.uploads)
	}
	if upload_cancelled || !ok || tex == nil {
		if tex != nil {
			s.release_tex(s.upload_user, tex)
			sat_inc(&s.releases)
		}
		if upload_cancelled {
			row.last_err = .Cancelled
			out.status = .Cancelled
			return out
		}
		record_failure(row, rev, d.page, d.width, d.height, .GPU)
		out.status = .GPU
		return out
	}
	row.has_tex = true
	row.tex = tex
	row.charge = charge
	row.bmp_width = bm.width
	row.bmp_height = bm.height
	row.tex_rev = rev
	row.tex_page = d.page
	row.tex_width = d.width
	row.tex_height = d.height
	row.last_err = .None
	out.authorized = true
	out.tex = tex
	out.bmp_width = bm.width
	out.bmp_height = bm.height
	out.charge = charge
	return out
}

paint :: proc(s: ^State, rev: u64, d: Demand, cancel: ^page.Cancel_Token) -> Outcome {
	if err := enter(s); err != .None {
		return Outcome{status = err}
	}
	s.busy = true
	defer s.busy = false
	return paint_locked(s, rev, d, cancel, nil, nil, nil)
}

prepare :: proc(s: ^State, rev: u64, demands: []Demand, cancel: ^page.Cancel_Token, outcomes: []Outcome) -> Error {
	if err := enter(s); err != .None {
		for i in 0 ..< len(outcomes) {
			outcomes[i] = Outcome{status = err}
		}
		return err
	}
	s.busy = true
	defer s.busy = false
	nrows := len(s.rows)
	pins_buf: [MAX_KEYS]bool
	demanded_buf: [MAX_KEYS]bool
	protected_buf: [MAX_KEYS]bool
	pins := pins_buf[:min(nrows, MAX_KEYS)]
	demanded := demanded_buf[:min(nrows, MAX_KEYS)]
	protected := protected_buf[:min(nrows, MAX_KEYS)]
	for d in demands {
		j := find_row(s, d.key)
		if j < 0 || j >= len(pins) {
			continue
		}
		row := &s.rows[j]
		// Invalid demands cannot authorize replacing their resident. Keep that
		// resident protected while admitting other requests in this batch.
		if !s.has_rev || rev != s.rev || !s.visible || cancelled_tok(cancel) ||
		   d.page != row.page || d.width < 1 || d.width > 4096 ||
		   d.height < 1 || d.height > 4096 {
			demanded[j] = true
			continue
		}
		full := u64(d.width) * u64(d.height) * 4
		if full > s.limits.max_bytes ||
		   (row.failed && row.failed_rev == rev && row.failed_page == d.page &&
		    row.failed_width == d.width && row.failed_height == d.height) {
			demanded[j] = true
			continue
		}
		if row.has_tex && row.tex_rev == rev && row.tex_page == d.page &&
		   row.tex_width == d.width && row.tex_height == d.height {
			pins[j] = true
		}
	}
	for d, i in demands {
		if i < len(outcomes) {
			outcomes[i] = paint_locked(s, rev, d, cancel, pins, demanded, protected)
		}
	}
	return .None
}

// ---------------------------------------------------------------------------
// Queries

stats :: proc(s: ^State) -> Stats {
	if s == nil || s.mode != .Live {
		return {}
	}
	return Stats {
		hits      = s.hits,
		attempts  = s.attempts,
		uploads   = s.uploads,
		releases  = s.releases,
		retained  = retained_bytes(s),
		rows      = len(s.rows),
		rev       = s.rev,
		has_rev   = s.has_rev,
		visible   = s.visible,
		live      = true,
	}
}

row_view :: proc(s: ^State, i: int) -> Row_View {
	if s == nil || i < 0 || i >= len(s.rows) {
		return {}
	}
	row := s.rows[i]
	return Row_View {
		key         = row.key,
		page        = row.page,
		present     = true,
		has_tex     = row.has_tex,
		charge      = row.charge,
		bmp_width   = row.bmp_width,
		bmp_height  = row.bmp_height,
		tex_rev     = row.tex_rev,
		tex_page    = row.tex_page,
		tex_width   = row.tex_width,
		tex_height  = row.tex_height,
		failed      = row.failed,
		failed_err  = row.failed_err,
		failed_rev  = row.failed_rev,
		failed_page = row.failed_page,
		failed_width = row.failed_width,
		failed_height = row.failed_height,
		last_err    = row.last_err,
	}
}

// A prepared offer remains drawable only while the exact resident and its
// original demand are still current. Cancellation is recorded on that row.
authorize_draw :: proc(s: ^State, rev: u64, d: Demand, out: Outcome, cancel: ^page.Cancel_Token) -> bool {
	if s == nil { return false }
	i := row_by_id(s, d.key.id)
	if i < 0 { return false }
	row := &s.rows[i]
	if cancelled_tok(cancel) {
		row.last_err = .Cancelled
		return false
	}
	return out.authorized && out.tex != nil && row.has_tex && row.tex == out.tex &&
		keys_equal(row.key, d.key) && row.tex_rev == rev && row.tex_page == d.page &&
		row.tex_width == d.width && row.tex_height == d.height
}

// Ordered drawing can observe cancellation after preparation committed a
// texture. Record that outcome without retiring the reusable resident.
record_draw_cancelled :: proc(s: ^State, i: int) {
	if s == nil || i < 0 || i >= len(s.rows) {
		return
	}
	s.rows[i].last_err = .Cancelled
}

row_count :: proc(s: ^State) -> int {
	return 0 if s == nil else len(s.rows)
}

committed :: proc(s: ^State) -> (u64, bool) {
	if s == nil || s.mode != .Live {
		return 0, false
	}
	return s.rev, s.has_rev
}

is_visible :: proc(s: ^State) -> bool {
	return s != nil && s.mode == .Live && s.visible
}

is_live :: proc(s: ^State) -> bool {
	return s != nil && s.mode == .Live
}
