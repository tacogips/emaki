#+build darwin
package rich_images

// Finished bitmaps decoded elsewhere. A Picture_Source is the only way a picture that is
// still loading, ready or failed reaches the displayed set.
import "../page"

Reason :: enum u8 {None, Not_Found, Not_A_File, Too_Large, Unreadable, Not_An_Image, Limit}
Picture_State :: enum u8 {Loading, Ready, Failed}

// Ready transfers the bitmap to the caller, exactly once.
Picture :: struct {
	state:  Picture_State,
	reason: Reason,
	bitmap: page.Rgba_Bitmap,
}

// Main thread only. poll starts an unknown source. drop forgets one that nobody wants.
Picture_Source :: struct {
	user: rawptr,
	poll: proc(user: rawptr, src: string) -> Picture,
	drop: proc(user: rawptr, src: string),
}

// Static text for a placeholder.
reason_text :: proc(r: Reason) -> string {
	switch r {
	case .None:
	case .Not_Found:
		return "file not found"
	case .Not_A_File:
		return "not a regular file"
	case .Too_Large:
		return "larger than 16 MiB"
	case .Unreadable:
		return "cannot be read"
	case .Not_An_Image:
		return "not a supported image"
	case .Limit:
		return "too many pictures in this document"
	}
	return ""
}

// adopt takes the bitmap only when ok, and then clears the caller's copy. It refuses key
// zero, a full set, an empty bitmap, a length that is not width * height * 4 and bytes
// beyond the budget.
adopt :: proc(s: ^Set, bitmap: ^page.Rgba_Bitmap, key: u64) -> (id: u64, ok: bool) {
	if s == nil || bitmap == nil || key == 0 || s.count >= MAX_IMAGES {return}
	w, h := u64(bitmap.width), u64(bitmap.height)
	if w == 0 || h == 0 || bitmap.pixels == nil {return}
	// w and h are below 2^32, so the product fits and the division cannot overflow.
	if w * h > u64(MAX_BYTES) / 4 || u64(len(bitmap.pixels)) != w * h * 4 {return}
	index := reserve(s)
	if index < 0 || MAX_BYTES - s.bytes < w * h * 4 {return}
	s.sources[s.count] = index
	s.items[index] = {key = key, active = true, bitmap = bitmap^, width = bitmap.width, height = bitmap.height}
	s.bytes += w * h * 4
	s.count += 1
	bitmap^ = {}
	return u64(s.count), true
}
