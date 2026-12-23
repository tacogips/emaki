#+build darwin
package document_host_native

// Block_Owner is the production owner of rich image resources for one
// Surface. It binds explicit local assets to a source epoch, prepares them
// through rich_images, and installs the typed image provider. Document text is
// only an exact key into the supplied assets. No path or URL is ever opened.
//
// The owner pins one lease per encoded command (viewer_blocks decisions):
// encode pins, submitted submits, abandoned discards and settle releases. The
// provider only draws while that pin is held for the current epoch. Replace,
// add and close return Busy while a pin or a Surface draw is outstanding.
//
// Implemented: encoded images. NOT implemented here: decoded video, custom
// tokens and PDF pages through element_host, diagram canvases and the combined
// single-panel video composition. Those kinds keep the Surface fallback. Keep
// the owner at a stable address and close it before destroying the Surface.

import "base:runtime"
import "core:mem"
import "core:strings"
import host ".."
import gpu "../../../vendor/gekko/gpu"
import rich "../../rich"
import ri "../../rich_images"
import rp "../../rich_paint"
import vb "../../viewer_blocks"

@(private = "file")
Owned_Asset :: struct {
	key:   string,
	bytes: []byte,
}

@(private = "file")
Slot_State :: enum u8 {
	Unavailable, // supplied asset could not be decoded or admitted
	Ready,
}

@(private = "file")
Slot_Entry :: struct {
	element: u64,
	slot:    u64,
	state:   Slot_State,
}

Owner_Stats :: struct {
	prepares:     u64,
	rebuilds:     u64,
	draws:        u64,
	declines:     u64,
	failures:     u64,
	publications: u64,
	uploads:      u64,
	cache_hits:   u64,
	assets:       int,
	slots:        int,
}

Block_Owner :: struct {
	surface:        ^Surface,
	allocator:      runtime.Allocator,
	lease:          vb.Lease,
	images:         ri.Set,
	assets:         [dynamic]Owned_Asset,
	asset_bytes:    u64,
	text_bytes:     u64,
	assets_rev:     u64,
	built_rev:      u64,
	built_gen:      u64,
	slots:          [vb.MAX_BLOCKS]Slot_Entry,
	slot_count:     int,
	pending_seq:    u64,
	pending_serial: u64,
	installed:      bool,
	ready:          bool,
	stats:          Owner_Stats,
}

owner_init :: proc(o: ^Block_Owner, s: ^Surface, allocator := context.allocator) -> Error {
	if o == nil || s == nil || !s.ready {
		return .Bad_Input
	}
	if o.ready {
		return .Layout
	}
	o^ = {}
	o.surface = s
	o.allocator = allocator
	o.assets = make([dynamic]Owned_Asset, allocator)
	o.ready = true
	return .None
}

@(private = "file")
owner_idle :: proc(o: ^Block_Owner) -> bool {
	return o.lease.phase == .Idle && o.pending_seq == 0 && o.surface.draw.sequence == 0
}

// owner_add_image copies one exact key and its encoded bytes. The copy counts
// against the retained key and encoded input caps. A later owner_prepare
// rebuilds the images. The image provider is installed on the first success.
owner_add_image :: proc(o: ^Block_Owner, key: string, encoded: []byte) -> Error {
	if o == nil || !o.ready || len(key) == 0 || len(encoded) == 0 {
		return .Bad_Input
	}
	if !owner_idle(o) || o.lease.closed {
		return .Busy
	}
	if len(o.assets) >= vb.MAX_BLOCKS ||
	   !vb.admit_total(o.text_bytes, u64(len(key)), vb.MAX_TEXT_BYTES) ||
	   !vb.admit_total(o.asset_bytes, u64(len(encoded)), vb.MAX_ENCODED_BYTES) {
		return .Limit
	}
	for a in o.assets {
		if a.key == key {
			return .Bad_Input
		}
	}
	s := o.surface
	if !o.installed {
		// Never displace a caller-supplied provider or user pointer.
		if s.providers.image != nil || (s.providers.user != nil && s.providers.user != rawptr(o)) {
			return .Bad_Input
		}
	}
	key_copy, kerr := strings.clone(key, o.allocator)
	if kerr != nil {
		return .Limit
	}
	bytes_copy, berr := make([]byte, len(encoded), o.allocator)
	if berr != nil {
		delete(key_copy, o.allocator)
		return .Limit
	}
	mem.copy(raw_data(bytes_copy), raw_data(encoded), len(encoded))
	if _, aerr := append(&o.assets, Owned_Asset{key_copy, bytes_copy}); aerr != nil {
		delete(key_copy, o.allocator)
		delete(bytes_copy, o.allocator)
		return .Limit
	}
	o.text_bytes += u64(len(key))
	o.asset_bytes += u64(len(encoded))
	o.assets_rev += 1
	if !o.installed {
		s.providers.user = o
		s.providers.image = owner_image_provider
		o.installed = true
	}
	return .None
}

// owner_prepare binds the current source epoch and rebuilds the image slots
// when the epoch or the assets changed. Call it before the Surface prepare.
// An unchanged epoch is a cache hit that touches nothing.
owner_prepare :: proc(o: ^Block_Owner) -> Error {
	if o == nil || !o.ready || o.lease.closed {
		return .Layout
	}
	if !owner_idle(o) {
		return .Busy
	}
	s := o.surface
	snap, snap_ok := host.snapshot(s.host)
	if !snap_ok || host.lifetime(s.host) != s.host_lifetime {
		return .Host
	}
	// Fetch and validate everything that can fail before authority changes.
	// A failure leaves the lease and the built slots exactly as they were.
	elements, els_ok := host.rich_elements(s.host)
	if !els_ok {
		return .Host
	}
	for el, i in elements {
		for prior in elements[:i] {
			if prior.id == el.id {
				return .Bad_Input // duplicate element IDs are ambiguous
			}
		}
	}
	if vb.lease_bind(&o.lease, snap.source_epoch) != .None {
		return .Host
	}
	o.stats.prepares += 1
	if o.built_gen == o.lease.generation && o.built_rev == o.assets_rev {
		return .None
	}
	ri.clear(&o.images)
	ri.begin_view(&o.images)
	o.slot_count = 0
	for el in elements {
		image, is_image := el.media.(rich.Image)
		if !is_image {
			continue
		}
		if o.slot_count >= vb.MAX_BLOCKS {
			break
		}
		asset_index := -1
		for a, i in o.assets {
			if a.key == image.src {
				asset_index = i
				break
			}
		}
		if asset_index < 0 {
			continue // missing asset: the draw declines
		}
		// Ordinals are asset index + 1: nonzero and collision free in the epoch.
		slot, _, _ := ri.add(&o.images, o.assets[asset_index].bytes, u64(asset_index) + 1)
		entry := Slot_Entry{element = el.id, slot = slot, state = .Ready if slot != 0 else .Unavailable}
		o.slots[o.slot_count] = entry
		o.slot_count += 1
	}
	o.built_gen = o.lease.generation
	o.built_rev = o.assets_rev
	o.stats.rebuilds += 1
	return .None
}

// owner_encode pins one request and encodes the published panels. Success
// leaves the pin held until owner_submitted/owner_abandoned and owner_settle.
owner_encode :: proc(o: ^Block_Owner, dst: Target, clear: gpu.Clear_Color, candidate: u32 = 0) -> (u64, Error) {
	if o == nil || !o.ready || o.lease.closed || !o.lease.bound {
		return 0, .Layout
	}
	s := o.surface
	snap, snap_ok := host.snapshot(s.host)
	if !snap_ok || host.lifetime(s.host) != s.host_lifetime {
		return 0, .Host
	}
	vb.lease_observe(&o.lease, snap.source_epoch)
	if snap.source_epoch != o.lease.epoch {
		return 0, .Layout // prepared for another epoch
	}
	if o.built_gen != o.lease.generation || o.built_rev != o.assets_rev {
		return 0, .Layout // assets changed since the last build: prepare again
	}
	serial, pin_status := vb.lease_pin(&o.lease)
	if pin_status != .None {
		return 0, .Busy
	}
	seq, err := surface_encode_published(s, dst, clear, candidate)
	if err != .None || seq == 0 {
		vb.lease_discard(&o.lease, serial)
		return 0, err if err != .None else .Encode
	}
	o.pending_seq = seq
	o.pending_serial = serial
	return seq, .None
}

owner_submitted :: proc(o: ^Block_Owner, seq: u64) -> rp.Error {
	if o == nil || !o.ready || seq == 0 || seq != o.pending_seq {
		return .Bad_Input
	}
	err := surface_submitted(o.surface, seq)
	if err == .None {
		vb.lease_submit(&o.lease, o.pending_serial)
	}
	return err
}

// owner_abandoned discards a command that never reached the GPU.
owner_abandoned :: proc(o: ^Block_Owner, seq: u64) -> rp.Error {
	if o == nil || !o.ready || seq == 0 || seq != o.pending_seq {
		return .Bad_Input
	}
	err := surface_abandoned(o.surface, seq)
	if err != .None {
		return err
	}
	if o.lease.phase == .Pinned {
		vb.lease_discard(&o.lease, o.pending_serial)
	} else {
		vb.lease_terminal(&o.lease, o.pending_serial, false)
	}
	o.pending_seq, o.pending_serial = 0, 0
	return .None
}

// owner_settle reports the terminal status. Publication is counted only when
// the command completed and the live epoch still matches the pinned one.
owner_settle :: proc(o: ^Block_Owner, seq: u64, status: Terminal) -> rp.Error {
	if o == nil || !o.ready || seq == 0 || seq != o.pending_seq {
		return .Bad_Input
	}
	err := surface_settle(o.surface, seq, status)
	if err != .None {
		return err
	}
	if snap, ok := host.snapshot(o.surface.host); ok {
		vb.lease_observe(&o.lease, snap.source_epoch)
	}
	publish, _ := vb.lease_terminal(&o.lease, o.pending_serial, status == .Completed)
	if publish {
		o.stats.publications += 1
	}
	o.pending_seq, o.pending_serial = 0, 0
	return .None
}

owner_stats :: proc(o: ^Block_Owner) -> Owner_Stats {
	if o == nil || !o.ready {
		return {}
	}
	out := o.stats
	out.uploads = o.images.uploads
	out.cache_hits = o.images.hits
	out.assets = len(o.assets)
	out.slots = o.slot_count
	return out
}

// owner_close refuses while a pin or Surface draw is outstanding, clears the
// provider pointers before releasing resources and is inert when repeated.
owner_close :: proc(o: ^Block_Owner) -> Error {
	if o == nil || !o.ready {
		return .None
	}
	if !owner_idle(o) {
		return .Busy
	}
	s := o.surface
	if o.installed {
		if s.providers.user == rawptr(o) {
			s.providers.user = nil
		}
		if s.providers.image == owner_image_provider {
			s.providers.image = nil
		}
		o.installed = false
	}
	vb.lease_close(&o.lease)
	ri.destroy(&o.images)
	for a in o.assets {
		delete(a.key, o.allocator)
		delete(a.bytes, o.allocator)
	}
	delete(o.assets)
	o^ = {}
	return .None
}

// owner_image_provider is the typed image callback. Missing, unavailable,
// unconfigured and over-cap resources decline before drawing. A stale pin or
// a failed draw fails the whole command.
@(private = "file")
owner_image_provider :: proc(user: rawptr, request: ^Block_Request, image: rich.Image) -> Provider_Result {
	o := (^Block_Owner)(user)
	if o == nil || !o.ready || request == nil {
		return .Failed
	}
	resource, slot := owner_resolve(o, request)
	switch vb.outcome_for(resource) {
	case .Decline:
		o.stats.declines += 1
		return .Unsupported
	case .Fail:
		o.stats.failures += 1
		return .Failed
	case .Draw:
	}
	ctx := &o.surface.media_ctx
	if ctx.draw == nil {
		o.stats.failures += 1
		return .Failed
	}
	local := ctx.draw^
	local.id = slot
	provider := ri.provider(&o.images)
	if provider.draw == nil || !provider.draw(provider.user, request.encoder, &local) {
		o.stats.failures += 1
		return .Failed
	}
	o.stats.draws += 1
	return .Drawn
}

@(private = "file")
owner_resolve :: proc(o: ^Block_Owner, request: ^Block_Request) -> (vb.Resource, u64) {
	lease := &o.lease
	if lease.phase != .Pinned {
		return .Unconfigured, 0 // no command pin: a direct call is not owned
	}
	if request.source_epoch != lease.pin_epoch || request.host_lifetime != o.surface.host_lifetime ||
	   lease.pin_generation != lease.generation {
		return .Stale, 0
	}
	for i in 0 ..< o.slot_count {
		entry := o.slots[i]
		if entry.element != request.id {
			continue
		}
		if entry.state != .Ready {
			return .Unavailable, 0
		}
		return .Present, entry.slot
	}
	return .Missing, 0
}
