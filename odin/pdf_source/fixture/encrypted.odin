#+build darwin
package pdf_fixture

foreign import encrypted_frameworks {
	"system:CoreFoundation.framework",
	"system:CoreGraphics.framework",
}

@(private)
Box :: struct {
	x, y, w, h: f64,
}

@(private, default_calling_convention = "c")
foreign encrypted_frameworks {
	CFDataCreateMutable :: proc(allocator: rawptr, capacity: int) -> rawptr ---
	CFDataGetBytePtr :: proc(data: rawptr) -> [^]u8 ---
	CFDataGetLength :: proc(data: rawptr) -> int ---
	CFDictionaryCreateMutable :: proc(allocator: rawptr, capacity: int, key_callbacks, value_callbacks: rawptr) -> rawptr ---
	CFDictionarySetValue :: proc(dict, key, value: rawptr) ---
	CFRelease :: proc(ref: rawptr) ---
	CFStringCreateWithCharacters :: proc(allocator: rawptr, chars: [^]u16, count: int) -> rawptr ---
	CGDataConsumerCreateWithCFData :: proc(data: rawptr) -> rawptr ---
	CGDataConsumerRelease :: proc(consumer: rawptr) ---
	CGPDFContextCreate :: proc(consumer: rawptr, media: ^Box, info: rawptr) -> rawptr ---
	CGPDFContextBeginPage :: proc(ctx, info: rawptr) ---
	CGPDFContextEndPage :: proc(ctx: rawptr) ---
	CGPDFContextClose :: proc(ctx: rawptr) ---
	CGContextRelease :: proc(ctx: rawptr) ---
	@(link_name = "kCGPDFContextOwnerPassword") owner_key: rawptr
	@(link_name = "kCGPDFContextUserPassword") user_key: rawptr
}

// An ASCII CFString built from UTF-16 units. It avoids redeclaring a CoreFoundation symbol
// that core:sys/darwin binds with a different signature in the same program.
@(private)
cf_string :: proc(text: string) -> rawptr {
	units: [32]u16
	assert(len(text) <= len(units))
	for i in 0 ..< len(text) {
		units[i] = u16(text[i])
	}
	return CFStringCreateWithCharacters(nil, raw_data(units[:]), len(text))
}

// A one-page document encrypted by CoreGraphics. With an empty user password it opens
// unlocked; with a user password it stays locked.
encrypted :: proc(locked: bool, allocator := context.allocator) -> []u8 {
	data := CFDataCreateMutable(nil, 0)
	dict := CFDictionaryCreateMutable(nil, 0, nil, nil)
	owner := cf_string("owner-password")
	user := cf_string("user-password" if locked else "")
	defer {
		CFRelease(user)
		CFRelease(owner)
		CFRelease(dict)
		CFRelease(data)
	}
	CFDictionarySetValue(dict, owner_key, owner)
	CFDictionarySetValue(dict, user_key, user)
	consumer := CGDataConsumerCreateWithCFData(data)
	defer CGDataConsumerRelease(consumer)
	box := Box{0, 0, 100, 100}
	ctx := CGPDFContextCreate(consumer, &box, dict)
	CGPDFContextBeginPage(ctx, nil)
	CGPDFContextEndPage(ctx)
	CGPDFContextClose(ctx)
	CGContextRelease(ctx)
	n := CFDataGetLength(data)
	out := make([]u8, n, allocator)
	copy(out, CFDataGetBytePtr(data)[:n])
	return out
}
