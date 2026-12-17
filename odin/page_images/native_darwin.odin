#+build darwin
package page_images

// native_darwin.odin: libc file access and the CoreFoundation / ImageIO / CoreGraphics
// bindings, kept private. Fixed-width types follow the 64-bit Darwin ABI: CFIndex and
// CFTypeID are 64-bit, size_t is 64-bit, CGFloat is f64, Boolean is one byte.
//
// Every native object is counted on acquisition (native_live) and released exactly once in
// reverse dependency order. native_inject_at lets tests turn the Nth acquisition into a nil
// result; it is zero in production.

import "core:c"
import CF "core:sys/darwin/CoreFoundation"
import "../page"

foreign import libc "system:System"
foreign import cf "system:CoreFoundation.framework"
foreign import imageio "system:ImageIO.framework"
foreign import cg "system:CoreGraphics.framework"

@(private)
O_RDONLY :: c.int(0x0000)
@(private)
O_NONBLOCK :: c.int(0x0004)
@(private)
O_CLOEXEC :: c.int(0x1000000)
@(private)
E_INTR :: c.int(4)
@(private)
S_IFMT :: u16(0o170000)
@(private)
S_IFREG :: u16(0o100000)

@(private)
Timespec :: struct {
	sec:  c.long,
	nsec: c.long,
}

// Darwin `struct stat` with 64-bit inodes.
@(private)
Stat :: struct {
	dev:     i32,
	mode:    u16,
	nlink:   u16,
	ino:     u64,
	uid:     u32,
	gid:     u32,
	rdev:    i32,
	atim:    Timespec,
	mtim:    Timespec,
	ctim:    Timespec,
	btim:    Timespec,
	size:    i64,
	blocks:  i64,
	blksize: i32,
	flags:   u32,
	gen:     u32,
	lspare:  i32,
	qspare:  [2]i64,
}
#assert(size_of(Stat) == 144)

when ODIN_ARCH == .amd64 {
	@(private)
	FSTAT_SYMBOL :: "fstat$INODE64"
} else {
	@(private)
	FSTAT_SYMBOL :: "fstat"
}

@(private)
CGRect :: struct {
	x, y, w, h: f64,
}

@(default_calling_convention = "c", private)
foreign libc {
	@(link_name = "open")
	sys_open :: proc(path: cstring, flags: c.int, #c_vararg args: ..any) -> c.int ---
	@(link_name = "close")
	sys_close :: proc(fd: c.int) -> c.int ---
	@(link_name = "read")
	sys_read :: proc(fd: c.int, buf: rawptr, n: c.size_t) -> c.ssize_t ---
	@(link_name = FSTAT_SYMBOL)
	sys_fstat :: proc(fd: c.int, st: ^Stat) -> c.int ---
	@(link_name = "__error")
	sys_errno :: proc() -> ^c.int ---
}

@(private)
foreign cf {
	kCFAllocatorNull: rawptr
	kCFBooleanTrue: rawptr
	kCFBooleanFalse: rawptr
}

@(default_calling_convention = "c", private)
foreign cf {
	CFRelease :: proc(obj: rawptr) ---
	CFDataCreateWithBytesNoCopy :: proc(alloc: rawptr, bytes: [^]u8, length: c.long, deallocator: rawptr) -> rawptr ---
	CFDictionaryCreate :: proc(alloc: rawptr, keys: [^]rawptr, values: [^]rawptr, n: c.long, key_cb: rawptr, value_cb: rawptr) -> rawptr ---
	CFDictionaryGetValue :: proc(d: rawptr, key: rawptr) -> rawptr ---
	CFNumberCreate :: proc(alloc: rawptr, type: c.long, value: rawptr) -> rawptr ---
	CFNumberGetValue :: proc(n: rawptr, type: c.long, value: rawptr) -> u8 ---
	CFNumberIsFloatType :: proc(n: rawptr) -> u8 ---
	CFNumberGetTypeID :: proc() -> c.ulong ---
	CFGetTypeID :: proc(obj: rawptr) -> c.ulong ---
}

@(private)
foreign imageio {
	kCGImageSourceShouldCacheImmediately: rawptr
	kCGImageSourceShouldCache: rawptr
	kCGImageSourceCreateThumbnailFromImageAlways: rawptr
	kCGImageSourceCreateThumbnailWithTransform: rawptr
	kCGImageSourceThumbnailMaxPixelSize: rawptr
	kCGImagePropertyPixelWidth: rawptr
	kCGImagePropertyPixelHeight: rawptr
	kCGImagePropertyOrientation: rawptr
}

@(default_calling_convention = "c", private)
foreign imageio {
	CGImageSourceCreateWithData :: proc(data: rawptr, options: rawptr) -> rawptr ---
	CGImageSourceGetType :: proc(src: rawptr) -> rawptr ---
	CGImageSourceGetCount :: proc(src: rawptr) -> c.size_t ---
	CGImageSourceGetStatus :: proc(src: rawptr) -> i32 ---
	CGImageSourceGetStatusAtIndex :: proc(src: rawptr, index: c.size_t) -> i32 ---
	CGImageSourceCopyPropertiesAtIndex :: proc(src: rawptr, index: c.size_t, options: rawptr) -> rawptr ---
	CGImageSourceCreateThumbnailAtIndex :: proc(src: rawptr, index: c.size_t, options: rawptr) -> rawptr ---
}

@(private)
foreign cg {
	kCGColorSpaceSRGB: rawptr
}

@(default_calling_convention = "c", private)
foreign cg {
	CGColorSpaceCreateWithName :: proc(name: rawptr) -> rawptr ---
	CGBitmapContextCreate :: proc(data: rawptr, width, height, bits_per_component, bytes_per_row: c.size_t, space: rawptr, info: u32) -> rawptr ---
	CGContextSetBlendMode :: proc(ctx: rawptr, mode: i32) ---
	CGContextSetInterpolationQuality :: proc(ctx: rawptr, quality: i32) ---
	CGContextDrawImage :: proc(ctx: rawptr, rect: CGRect, image: rawptr) ---
	CGImageGetWidth :: proc(image: rawptr) -> c.size_t ---
	CGImageGetHeight :: proc(image: rawptr) -> c.size_t ---
}

@(private)
KCF_NUMBER_SINT64 :: c.long(4)
@(private)
KCF_STRING_UTF8 :: u32(0x08000100)
// kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big
@(private)
BITMAP_INFO_RGBA_PREMUL :: u32(1 | (4 << 12))
// CGContext.h: kCGBlendModeNormal = 0, kCGBlendModeMultiply = 1, ...,
// kCGBlendModeClear = 16, kCGBlendModeCopy = 17. Copy replaces the destination exactly,
// independent of its previous contents (Multiply only matched over a zeroed buffer).
@(private)
BLEND_COPY :: i32(17)
@(private)
INTERPOLATION_HIGH :: i32(3)

// ---------------------------------------------------------------------------
// Counters and test seams (all zero / nil in production)

@(private, thread_local)
native_live: int // successful acquisitions minus releases
@(private, thread_local)
native_calls: int // acquisitions attempted
@(private, thread_local)
native_inject_at: int // fail the Nth attempted acquisition (1-based) when positive
@(private, thread_local)
native_float_props: bool // pretend every CFNumber property is a float
@(private, thread_local)
fd_opened: int
@(private, thread_local)
fd_closed: int
// Called after the data reads, before the closing identity check. Tests mutate the file here.
@(private, thread_local)
fs_after_read_hook: proc(fd: c.int)

// Called at the instant an injected native failure is about to be reported, so a test can
// cancel from another thread exactly when a failure is pending.
@(private, thread_local)
native_fault_hook: proc()

@(private)
inject_fault :: proc() -> bool {
	when ODIN_TEST {
		native_calls += 1
		if native_inject_at == native_calls {
			if hook := native_fault_hook; hook != nil {
				hook()
			}
			return true
		}
		return false
	} else {
		return false
	}
}

@(private)
acquire :: proc(p: rawptr) -> rawptr {
	if p != nil {
		when ODIN_TEST {
			native_live += 1
		}
	}
	return p
}

@(private)
release :: proc(p: rawptr) {
	if p != nil {
		CFRelease(p)
		when ODIN_TEST {
			native_live -= 1
		}
	}
}

@(private)
make_dict :: proc(keys: []rawptr, values: []rawptr) -> rawptr {
	if inject_fault() {
		return nil
	}
	return acquire(CFDictionaryCreate(nil, raw_data(keys), raw_data(values), c.long(len(keys)), rawptr(&CF.kTypeDictionaryKeyCallBacks), rawptr(&CF.kTypeDictionaryValueCallBacks)))
}

// ---------------------------------------------------------------------------
// File reading

// Read a local regular file into an owned buffer of at most `remaining` bytes. The data
// buffer is allocated only after the size passed every check. Descriptors are closed on
// every exit.
@(private)
read_file :: proc(path: string, remaining: u64, allocator := context.allocator) -> (data: []u8, err: Error) {
	if len(path) == 0 {
		return nil, error_status(.Invalid_Path)
	}
	for i in 0 ..< len(path) {
		if path[i] == 0 {
			return nil, error_status(.Invalid_Path)
		}
	}
	if len(path) > MAX_PATH_BYTES {
		return nil, error_res(.Overflow)
	}
	scratch: [MAX_PATH_BYTES + 1]u8
	copy(scratch[:], path)
	fd := sys_open(cstring(&scratch[0]), O_RDONLY | O_NONBLOCK | O_CLOEXEC)
	if fd < 0 {
		return nil, error_status(.IO)
	}
	when ODIN_TEST {
		fd_opened += 1
	}
	defer {
		sys_close(fd)
		when ODIN_TEST {
			fd_closed += 1
		}
	}
	before: Stat
	if sys_fstat(fd, &before) != 0 {
		return nil, error_status(.IO)
	}
	if before.mode & S_IFMT != S_IFREG {
		return nil, error_status(.Not_Regular)
	}
	if before.size < 0 {
		return nil, error_status(.IO)
	}
	if before.size == 0 {
		return nil, error_status(.Invalid_Image)
	}
	size := u64(before.size)
	if size > MAX_ENCODED_PAGE || size > remaining {
		return nil, error_res(.Overflow)
	}
	buf, me := make([]u8, int(size), allocator)
	if me != .None {
		return nil, error_res(page.resource_from_alloc(me))
	}
	off := 0
	for off < len(buf) {
		n := sys_read(fd, rawptr(&buf[off]), c.size_t(len(buf[off:])))
		if n < 0 {
			if sys_errno()^ == E_INTR {
				continue
			}
			delete(buf, allocator)
			return nil, error_status(.IO)
		}
		if n == 0 {
			delete(buf, allocator)
			return nil, error_status(.File_Changed)
		}
		off += int(n)
	}
	extra: [1]u8
	for {
		n := sys_read(fd, rawptr(&extra[0]), 1)
		if n < 0 && sys_errno()^ == E_INTR {
			continue
		}
		if n != 0 {
			delete(buf, allocator)
			if n < 0 {
				return nil, error_status(.IO)
			}
			return nil, error_status(.File_Changed)
		}
		break
	}
	when ODIN_TEST {
		if hook := fs_after_read_hook; hook != nil {
			hook(fd)
		}
	}
	after: Stat
	if sys_fstat(fd, &after) != 0 {
		delete(buf, allocator)
		return nil, error_status(.IO)
	}
	if after.dev != before.dev || after.ino != before.ino || after.size != before.size || after.mtim != before.mtim {
		delete(buf, allocator)
		return nil, error_status(.File_Changed)
	}
	return buf, error_ok()
}

// ---------------------------------------------------------------------------
// ImageIO probing

@(private)
uti_allowed :: proc(uti: rawptr, inline_raster := false) -> (known: bool, allowed: bool) {
	buf: [64]u8
	if !bool(CF.StringGetCString(CF.StringRef(uti), cstring(&buf[0]), c.long(len(buf)), CF.StringEncoding(KCF_STRING_UTF8))) {
		return false, false // longer than any allowed identifier
	}
	name := string(cstring(&buf[0]))
	switch name {
	case "com.compuserve.gif": return true,inline_raster
	case "public.tiff": return true,!inline_raster
	case "public.png", "public.jpeg", "org.webmproject.webp":
		return true, true
	}
	return true, false
}

// Read an integer property. present is false for a missing key; ok is false for a wrong
// type, a float, or a value that does not convert losslessly.
@(private)
cf_integer :: proc(dict: rawptr, key: rawptr) -> (v: i64, present: bool, ok: bool) {
	n := CFDictionaryGetValue(dict, key)
	if n == nil {
		return 0, false, true
	}
	if CFGetTypeID(n) != CFNumberGetTypeID() {
		return 0, true, false
	}
	if (ODIN_TEST && native_float_props) || CFNumberIsFloatType(n) != 0 {
		return 0, true, false
	}
	value: i64
	if CFNumberGetValue(n, KCF_NUMBER_SINT64, &value) == 0 {
		return 0, true, false
	}
	return value, true, true
}

// Open the encoded bytes for decoding. The returned data and source must be released with
// release (source first). options may be nil.
@(private)
open_source :: proc(bytes: []u8, options: rawptr) -> (data: rawptr, src: rawptr) {
	if inject_fault() {
		return nil, nil
	}
	data = acquire(CFDataCreateWithBytesNoCopy(nil, raw_data(bytes), c.long(len(bytes)), kCFAllocatorNull))
	if data == nil {
		return nil, nil
	}
	if inject_fault() {
		return data, nil
	}
	return data, acquire(CGImageSourceCreateWithData(data, options))
}

// Validate type, frame and properties of the first frame. Returns displayed dimensions
// (width and height swapped for EXIF orientations 5 through 8).
@(private)
probe_image :: proc(bytes: []u8, inline_raster := false) -> (w, h: u32, err: Error) {
	keys := [1]rawptr{kCGImageSourceShouldCache}
	vals := [1]rawptr{kCFBooleanFalse}
	opts := make_dict(keys[:], vals[:])
	if opts == nil {
		return 0, 0, error_status(.Invalid_Image)
	}
	defer release(opts)
	data, src := open_source(bytes, opts)
	defer release(data)
	if src == nil {
		return 0, 0, error_status(.Invalid_Image)
	}
	defer release(src)
	uti := CGImageSourceGetType(src)
	if uti == nil {
		return 0, 0, error_status(.Invalid_Image)
	}
	known, allowed := uti_allowed(uti,inline_raster)
	if !known || !allowed {
		return 0, 0, error_status(.Unsupported_Type)
	}
	if CGImageSourceGetCount(src) == 0 || CGImageSourceGetStatus(src) != 0 || CGImageSourceGetStatusAtIndex(src, 0) != 0 {
		return 0, 0, error_status(.Invalid_Image)
	}
	props: rawptr
	if !inject_fault() {
		props = acquire(CGImageSourceCopyPropertiesAtIndex(src, 0, opts))
	}
	if props == nil {
		return 0, 0, error_status(.Invalid_Image)
	}
	defer release(props)
	pw, pw_present, pw_ok := cf_integer(props, kCGImagePropertyPixelWidth)
	ph, ph_present, ph_ok := cf_integer(props, kCGImagePropertyPixelHeight)
	orient, o_present, o_ok := cf_integer(props, kCGImagePropertyOrientation)
	if !pw_ok || !ph_ok || !o_ok || !pw_present || !ph_present {
		return 0, 0, error_status(.Invalid_Image)
	}
	if !o_present {
		orient = 1
	}
	if orient < 1 || orient > 8 || pw <= 0 || ph <= 0 {
		return 0, 0, error_status(.Invalid_Image)
	}
	if !source_admit(pw, ph) {
		return 0, 0, error_res(.Overflow)
	}
	if orient >= 5 {
		return u32(ph), u32(pw), error_ok()
	}
	return u32(pw), u32(ph), error_ok()
}
