package main

// Harmless stand-in for process lifecycle and resource-limit tests.
import "core:os"
import "core:strings"
import "core:time"

main :: proc() {
	source, err := os.read_entire_file_from_path("main.typ", context.allocator)
	if err == nil {
		defer delete(source)
		if strings.contains(string(source), "stall:spin") {
			for {
				_ = time.tick_now()
			}
		}
	}
	time.sleep(30 * time.Second)
}
