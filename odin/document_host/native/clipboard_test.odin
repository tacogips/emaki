#+build darwin
#+test
package document_host_native

import "core:testing"
import host ".."

@(test)
system_copy_rejects_invalid_input :: proc(t: ^testing.T) {
	cfg := host.Config{sink = {write = system_copy}}
	// Invalid UTF-8 is rejected before acquiring the board even on the main
	// thread. Never write a probe to the user's real clipboard.
	testing.expect(t, !cfg.sink.write(cfg.sink.user, "\xff"))
}
