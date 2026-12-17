#+build darwin
package main

// Public external consumer: uses only the exported finite-session API
// (Reading_Session_Result, Reading_Session_Status, run_reading_session)
// from outside the rich_editor package. Compiled and run by check.py;
// a nil panel must fail closed as Invalid/safe without opening a window.

import "core:fmt"
import "core:os"
import re "../../../odin/rich_editor"

noop_handler :: proc(user: rawptr, p: ^re.Panel, key: re.Reading_Key) -> re.Error {
	return .None
}

main :: proc() {
	keys := [1]re.Reading_Key{.Next}
	r := re.run_reading_session(nil, "consumer", nil, noop_handler, keys[:], 1000)
	fmt.printfln("consumer status=%v ok=%v safe=%v actions=%d presentations=%d", r.status, r.ok, r.safe, r.actions, r.presentations)
	if r.status != .Invalid || !r.safe || r.ok {
		os.exit(1)
	}
}
