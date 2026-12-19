#+build darwin
package main

import bridge "../../odin/pdf_bridge"
import eh "../../odin/element_host"
import re "../../odin/rich_editor"
import window "../../vendor/gekko/window"

// Compile-time regression: Bukko must be able to open an editable PDF window.
main :: proc() {
	panel: ^re.Panel
	provider: eh.Provider
	r,e,quarantined := bridge.run_window(panel, window.Config{}, re.Client{}, provider)
	assert(r.failure == .Bad_Config && e == .Invalid && !quarantined)
}
