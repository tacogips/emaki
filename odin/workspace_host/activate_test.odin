#+test
#+build darwin
package emaki_workspace_host

import "core:testing"

@(test)
activation_once :: proc(t: ^testing.T) {
	for smoke in ([?]bool{false, true}) {
		cfg := run_config({smoke = smoke})
		testing.expect_value(t, cfg.activate, !smoke)
		testing.expect_value(t, cfg.unattended, smoke)
		testing.expect(t, !cfg.nonactivating)
	}
}
