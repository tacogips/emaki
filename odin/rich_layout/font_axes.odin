#+build darwin
package rich_layout

@(private)
FVAR_TAG :: u32(0x66766172)

@(private = "file")
be16 :: proc(bytes: []u8, at: int) -> int {
	return int(bytes[at]) << 8 | int(bytes[at + 1])
}

@(private = "file")
be32 :: proc(bytes: []u8, at: int) -> u32 {
	return u32(bytes[at]) << 24 | u32(bytes[at + 1]) << 16 | u32(bytes[at + 2]) << 8 | u32(bytes[at + 3])
}

// CoreText rounds fractional limits on some installed faces (for example Skia).
// Only whole-number limits take this path so their values match CoreText's.
@(private)
fvar_axes :: proc(table: []u8) -> (Axis_Set, bool) {
	if len(table) < 16 || be16(table, 0) != 1 || be16(table, 2) != 0 || be16(table, 6) != 2 {
		return {}, false
	}
	at, count, size := be16(table, 4), be16(table, 8), be16(table, 10)
	if at < 16 || at > len(table) || size < 20 || count < 1 || count > MAX_FACE_AXES ||
	   count > (len(table) - at) / size {
		return {}, false
	}
	instances, instance_size := be16(table, 12), be16(table, 14)
	axis_end := at + count * size
	if instances > 0 {
		min_size := 4 + 4 * count
		if (instance_size != min_size && instance_size != min_size + 2) ||
		   instances > (len(table) - axis_end) / instance_size {
			return {}, false
		}
	}

	set: Axis_Set
	for index in 0 ..< count {
		record := at + index * size
		id := i64(be32(table, record))
		lo := i32(be32(table, record + 4))
		def := i32(be32(table, record + 8))
		hi := i32(be32(table, record + 12))
		if lo > def || def > hi || ((lo | def | hi) & 0xFFFF) != 0 {
			return {}, false
		}
		slot := set.count
		for slot > 0 && set.items[slot - 1].id > id {
			set.items[slot] = set.items[slot - 1]
			slot -= 1
		}
		if slot > 0 && set.items[slot - 1].id == id {
			return {}, false
		}
		set.items[slot] = Axis_Info{id, f64(lo) / 65536, f64(def) / 65536, f64(hi) / 65536}
		set.count += 1
	}
	return set, true
}

@(private)
font_table_axes :: proc(font: rawptr) -> (Axis_Set, bool) {
	data := cf_made(ct_font_table(font, FVAR_TAG, 0))
	if data == nil {
		return {}, false
	}
	defer cf_release(data)
	// lifetime: data owns the borrowed bytes through fvar_axes.
	length, bytes := int(cf_data_length(data)), cf_data_bytes(data)
	if length <= 0 || bytes == nil {
		return {}, false
	}
	return fvar_axes(bytes[:length])
}
