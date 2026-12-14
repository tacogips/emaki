#+build darwin
package main

// Executable shell of the native drawing window: parse arguments, call the library on the
// main thread and return its process status.

import "core:os"
import win ".."

main :: proc() {
	os.exit(win.run_app(os.args))
}
