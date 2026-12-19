#+test
#+build darwin
package main

import "core:testing"
import host "emaki:workspace_host"

@(test)
all_panes :: proc(t: ^testing.T) {
	specs, err := pane_inputs({vim=true},nil)
	if !testing.expect(t, err == .None) {return}
	ws: host.Workspace
	if !testing.expect_value(t, host.init(&ws, {}, specs[:]),host.Error.None) {return}
	defer testing.expect_value(t,host.destroy(&ws),host.Error.None)
	testing.expect(t,offscreen(&ws))
}
