#+build darwin
package validation

import av "../../media_playback/avfoundation"
import vs ".."

// Manual playback has no concurrent producer. Merge at the saved event
// boundaries after timing, without relying on pointer identity after release.
@(private)
Storage :: struct {
	decoder, bridge, live, peak: u64,
	entries: [256]struct {
		image: uintptr,
		size: u64,
		refs: [3]u64, // decoder samples, native backings, direct pool
	},
}

@(private)
change :: proc(s: ^Storage, image: uintptr, size: u64, owner: int, take: bool) {
	check(image != 0 && size != 0, "missing CV identity")
	free_slot := -1
	for &entry, i in s.entries {
		if entry.image == 0 && free_slot < 0 {free_slot = i}
		if entry.image != image {continue}
		check(entry.size == size, "inconsistent image size")
		if take {
			if owner == 2 {check(entry.refs[1] > 0, "direct image lacks provider backing")}
			check(entry.refs[owner] < max(u64), "CV reference overflow")
			entry.refs[owner] += 1
		} else {
			check(entry.refs[owner] > 0, "unmatched image release")
			entry.refs[owner] -= 1
			if entry.refs == {} {
				check(s.live >= size, "CV storage underflow")
				s.live -= size
				entry = {}
			}
		}
		return
	}
	check(take && owner != 2 && free_slot >= 0 && size <= max(u64)-s.live, "unknown image or storage overflow")
	slot := &s.entries[free_slot]
	slot.image, slot.size, slot.refs[owner] = image, size, 1
	s.live += size
	s.peak = max(s.peak, s.live)
}

@(private)
provider_events :: proc(s: ^Storage, end: u64) {
	check(end >= s.decoder, "decoder cursor")
	for s.decoder < end {
		e, ok := av.event_at(s.decoder)
		check(ok, "missing decoder event")
		#partial switch e.kind {
		case .SampleIn, .SampleOut: change(s, e.image, e.data_size, 0, e.kind == .SampleIn)
		case .Retain, .Release: change(s, e.image, e.data_size, 1, e.kind == .Retain)
		}
		s.decoder += 1
	}
}

@(private)
storage_peak :: proc(timings: []Timing) -> u64 {
	s: Storage
	for t in timings {
		provider_events(&s, t.provider)
		check(s.bridge == t.before && t.after == t.before+4 && t.end == t.after+1, "bridge cursor")
		image: uintptr
		direct := false
		order := [5]vs.Event_Kind{.BeforeAcquire, .AfterAcquire, .ConsumerDrop, .Draw, .Poll}
		for kind in order {
			e, ok := vs.event_at(s.bridge)
			check(ok && e.kind == kind && e.status == .Ok, "bridge import order")
			if kind == .BeforeAcquire {image = e.image}
			check(image != 0 && e.image == image, "image changed during draw")
			if kind == .AfterAcquire {
				check(e.path == .Direct || e.path == .Copy, "missing import path")
				direct = e.path == .Direct
				check(direct == (e.info.reason == .None), "unexpected import path")
			}
			if kind == .Poll {check((e.path == .Direct) == direct && e.phase == .Vacant, "unretired import")}
			if direct && (kind == .AfterAcquire || kind == .Poll) {
				change(&s, image, e.info.size_bytes, 2, kind == .AfterAcquire)
			}
			s.bridge += 1
		}
	}
	a := av.counters()
	provider_events(&s, a.event_count)
	check(s.bridge == vs.counters().event_count && s.live == 0 && a.storage_errors == 0, "CV storage debt")
	// In this serial fixture display ownership spans each import through poll.
	check(s.peak == a.cv_peak_bytes && s.peak != 0, "CV storage peak")
	return s.peak
}
