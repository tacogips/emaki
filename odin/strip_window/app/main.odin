#+build darwin
package main

// strip-window [--smoke]
//
// Opens one real Gekko Metal window with alternating editor and canvas panes in a carousel.
// --smoke runs a finite, self-driving check (real draw, commit and input, deterministic
// result and counters, safe close). Exit status: 0 success, 1 initialization, rendering,
// smoke or shutdown failure, 2 invalid arguments (rejected before any window exists).

import "core:os"
import example "../example"

main :: proc() {
	os.exit(example.run_app(os.args))
}
