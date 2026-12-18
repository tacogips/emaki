#+build darwin
package font_catalog

// Darwin adapter: enumerate installed family names once per refresh and
// publish them through the portable transaction. Every CF object obtained
// here is released exactly once; element strings are borrowed only until
// the array is released and their bytes are copied into owned storage.

import CF "core:sys/darwin/CoreFoundation"
import CT "core:sys/darwin/CoreText"

// Diagnostic counters track only owned CoreFoundation results on this thread.
@(private)
Native_Ledger :: struct { acquisitions, releases, enumerations: u64 }
@(private, thread_local)
native_ledger: Native_Ledger

@(private = "file")
UTF8_ENCODING :: CF.StringEncoding(0x08000100)

@(private)
cf_to_owned :: proc(text: rawptr, a: A, remaining: u64) -> (string, Error) {
	if text == nil {
		return "", .Native
	}
	count := CF.StringGetLength(CF.StringRef(text))
	if count < 0 {
		return "", .Native
	}
	needed: CF.Index
	if CF.StringGetBytes(CF.StringRef(text), {0, count}, UTF8_ENCODING, 0, false, nil, 0, &needed) != count || needed < 0 {
		return "", .Native
	}
	if needed == 0 {
		return "", .None
	}
	if u64(needed) > remaining {
		return "", .Overflow
	}
	buffer, err := make([]u8, int(needed), a)
	if err != nil || len(buffer) != int(needed) {
		return "", .Out_Of_Memory
	}
	used: CF.Index
	if CF.StringGetBytes(CF.StringRef(text), {0, count}, UTF8_ENCODING, 0, false, raw_data(buffer), needed, &used) != count || used != needed {
		_ = delete(buffer, a)
		return "", .Native
	}
	return string(buffer), .None
}

// refresh enumerates the native catalog once (CTFontManager copy) and
// atomically replaces the publication. Failure preserves the previous
// publication; an empty or nil enumeration is Native.
refresh :: proc(c: ^Catalog, a: A) -> Error {
	if c == nil || a.procedure == nil {
		return .Invalid_Data
	}
	if c.generation == max(u64) {
		return .Overflow
	}
	native_ledger.enumerations += 1
	array := CT.FontManagerCopyAvailableFontFamilyNames()
	if array == nil {
		return .Native
	}
	native_ledger.acquisitions += 1
	defer {
		CF.Release(rawptr(array))
		native_ledger.releases += 1
	}
	if CF.GetTypeID(rawptr(array)) != CF.ArrayGetTypeID() {
		return .Native
	}
	count := CF.ArrayGetCount(array)
	if count < 0 {
		return .Native
	}
	if count == 0 {
		return .Native
	}
	if count > MAX_ENTRIES {
		return .Overflow
	}
	names, nerr := make([]string, int(count), a)
	if nerr != nil {
		return .Out_Of_Memory
	}
	filled := 0
	total: u64
	result: Error = .None
	for i in 0 ..< int(count) {
		element := CF.ArrayGetValueAtIndex(array, CF.Index(i))
		if element == nil || CF.GetTypeID(element) != CF.StringGetTypeID() {
			result = .Native
			break
		}
		text, cerr := cf_to_owned(element, a, MAX_TOTAL_BYTES - total)
		if cerr != .None {
			result = cerr
			break
		}
		total += u64(len(text))
		if total > MAX_TOTAL_BYTES {
			if len(text) > 0 {
				_ = delete(text, a)
			}
			result = .Overflow
			break
		}
		names[filled] = text
		filled += 1
	}
	if result == .None {
		result = replace(c, names[:filled], a)
	}
	for i in 0 ..< filled {
		if len(names[i]) > 0 {
			_ = delete(names[i], a)
		}
	}
	_ = delete(names, a)
	return result
}
