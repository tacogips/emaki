package main

// Stands in for the compiler in tests that need a running child: it ignores its
// arguments and stays alive. The sandbox profile allows the one program that is
// started, so this is a native program and not a script.

import "core:time"

main :: proc() {
	time.sleep(30 * time.Second)
}
