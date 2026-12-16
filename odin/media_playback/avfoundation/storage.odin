#+build darwin
package avfoundation

// A sample may still own the same image as one or more native backings.
// The table contains numeric identities only, and forgets an address on
// its last release, before the release callback can recycle that address.
@(private)
Image_Refs :: struct {
	image: uintptr,
	size, samples, backings: u64,
}

@(private)
Image_Set :: struct {
	entries: [256 when COUNTERS else 0]Image_Refs,
	used: int,
}

@(private)
images: Image_Set

// Return bytes added or removed on a zero crossing. No mutation on error.
@(private)
track_image :: proc(s: ^Image_Set, e: Event, kind: Event_Kind, live: u64) -> (added, removed: u64, ok: bool) {
	when COUNTERS {
		if e.image == 0 || e.data_size == 0 {return 0, 0, false}
		sample := kind == .SampleIn || kind == .SampleOut
		take := kind == .SampleIn || kind == .Retain
		if !sample && kind != .Retain && kind != .Release {return 0, 0, false}
		i := 0
		for i < s.used && s.entries[i].image != e.image {i += 1}
		if i == s.used {
			if !take || i == len(s.entries) || e.data_size > max(u64)-live {return 0, 0, false}
			s.entries[i] = {image = e.image, size = e.data_size}
			s.used += 1
			added = e.data_size
		}
		entry := &s.entries[i]
		if entry.size != e.data_size {return 0, 0, false}
		ref := &entry.samples if sample else &entry.backings
		if take {
			if ref^ == max(u64) {return 0, 0, false}
			ref^ += 1
		} else {
			if ref^ == 0 {return 0, 0, false}
			ref^ -= 1
			if entry.samples == 0 && entry.backings == 0 {
				removed = e.data_size
				s.used -= 1
				s.entries[i] = s.entries[s.used]
				s.entries[s.used] = {}
			}
		}
		return added, removed, true
	} else {
		return 0, 0, false
	}
}

@(private)
sample_event :: proc(st: ^Stream_State, sample: rawptr, kind: Event_Kind) {
	when COUNTERS {
		img := CMSampleBufferGetImageBuffer(sample)
		e := Event{stream_id = st.stream_id, sample = uintptr(sample), image = uintptr(img)}
		if img != nil {e.data_size = u64(CVPixelBufferGetDataSize(img))}
		record(e, kind)
	}
}
