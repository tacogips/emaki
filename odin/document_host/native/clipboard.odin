#+build darwin
package document_host_native

import pasteboard "../../../vendor/gekko/pasteboard"

// Opt in with host.Config{sink = {write = system_copy}} on the AppKit main thread.
// Selection bytes are borrowed only for this synchronous call. Leave the sink
// unset for a host that must never access the system pasteboard.
system_copy :: proc(user: rawptr, text: string) -> bool {
	return pasteboard.write_text(text) == .None
}
