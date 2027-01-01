#+build darwin
package file_window

// Private Objective-C helpers. Native handles never leave the package.

import "base:intrinsics"
import NS "core:sys/darwin/Foundation"
import ObjC "core:sys/darwin/ObjectiveC"

foreign import system_lib "system:System.framework"
foreign import appkit_lib "system:AppKit.framework"
foreign import objc_runtime "system:objc"

@(private, default_calling_convention = "c")
foreign system_lib {
	pthread_main_np :: proc() -> i32 ---
	realpath :: proc(path: cstring, out: [^]u8) -> cstring ---
}

// Referencing an AppKit symbol keeps the framework linked for the class lookups.
@(private, default_calling_convention = "c")
foreign appkit_lib {
	NSApplicationMain :: proc(argc: i32, argv: [^]cstring) -> i32 ---
}

@(private, default_calling_convention = "c")
foreign objc_runtime {
	objc_initWeak :: proc(location: ^rawptr, object: rawptr) -> rawptr ---
	objc_loadWeakRetained :: proc(location: ^rawptr) -> rawptr ---
	objc_destroyWeak :: proc(location: ^rawptr) ---
}

@(private)
Id :: ^NS.Object

@(private)
UTF8_ENCODING :: 4

@(private)
class_id :: proc(name: cstring) -> Id {
	return (Id)(ObjC.objc_lookUpClass(name))
}

@(private)
alloc_of :: proc(name: cstring) -> Id {
	return intrinsics.objc_send(Id, class_id(name), "alloc")
}

@(private)
new_of :: proc(name: cstring) -> Id {
	return intrinsics.objc_send(Id, alloc_of(name), "init")
}

@(private)
retain_obj :: proc(o: Id) {
	if o != nil {
		intrinsics.objc_send(Id, o, "retain")
	}
}

@(private)
release_obj :: proc(o: Id) {
	if o != nil {
		intrinsics.objc_send(nil, o, "release")
	}
}

// A +1 NSString copied from the caller's bytes, or nil.
@(private)
ns_string :: proc(s: string) -> Id {
	raw := alloc_of("NSString")
	if raw == nil {
		return nil
	}
	if len(s) == 0 {
		return intrinsics.objc_send(Id, raw, "init")
	}
	return intrinsics.objc_send(Id, raw, "initWithBytes:length:encoding:", rawptr(raw_data(s)), NS.UInteger(len(s)), NS.UInteger(UTF8_ENCODING))
}

// The exact UTF-8 bytes of a string, NUL included. Borrowed until the pool drains. An
// unpaired surrogate is refused.
@(private)
ns_bytes :: proc(str: Id) -> (text: string, ok: bool) {
	if str == nil {
		return "", false
	}
	data := intrinsics.objc_send(Id, str, "dataUsingEncoding:", NS.UInteger(UTF8_ENCODING))
	if data == nil {
		return "", false
	}
	n := int(intrinsics.objc_send(NS.UInteger, data, "length"))
	if n == 0 {
		return "", true
	}
	p := intrinsics.objc_send(rawptr, data, "bytes")
	return string(([^]u8)(p)[:n]), true
}

// launch_directory resolves the physical working directory into buf (at least 1024 bytes).
launch_directory :: proc(buf: []u8) -> (path: string, ok: bool) {
	if len(buf) < 1024 || realpath(".", raw_data(buf)) == nil {
		return "", false
	}
	return string(cstring(raw_data(buf))), true
}

// AppKit otherwise treats command line arguments as files to open, which would bypass the
// session's own single initial selection. The registration lives only in this process.
@(private)
disable_argument_opening :: proc() {
	key := ns_string("NSTreatUnknownArgumentsAsOpen")
	value := ns_string("NO")
	defer release_obj(key)
	defer release_obj(value)
	dict := intrinsics.objc_send(Id, class_id("NSDictionary"), "dictionaryWithObject:forKey:", value, key)
	defaults := intrinsics.objc_send(Id, class_id("NSUserDefaults"), "standardUserDefaults")
	intrinsics.objc_send(nil, defaults, "registerDefaults:", dict)
}
