#+build darwin
package emaki_diagram_window

// The native replacement of the Rust diagram toolbar. The window builds one action menu from the
// live catalog and routes a selection through the same plans the keys use, so admission,
// read-only refusal and the busy guard are shared. A menu belongs to one host, one session epoch
// and one catalog epoch. It is released on catalog replacement and at destruction, and a held
// menu identity then fails as stale. Keys are stable strings: the fixed actions and
// "shape:<catalog id>". Selections resolve the key again at dispatch time.

import "core:strings"
import catalog "../diagram_catalog"

Action_Entry :: struct {
	key:     string, // owned
	label:   string, // owned copy of the display name
	enabled: bool,
}

Action_Menu :: struct {
	id:            u64, // zero when no menu is live
	session_epoch: u64,
	catalog_epoch: u64,
	entries:       [dynamic]Action_Entry,
}

Action_Result :: enum u8 {
	Done, // the plan ran (its session outcome is observable on the host)
	Not_Live, // failed, closing or not accepting host
	Busy, // a guarded section is running: nothing changed
	Stale, // the menu was released or its epochs or shape no longer match
	Unknown, // the key is not in the menu
	Read_Only, // an editing action in a read-only window
}

// Actions that change the document or the editing tool. Hidden and refused when read-only.
action_mutating :: proc(key: string) -> bool {
	return key != "select" && key != "zoom_out" && key != "zoom_in" && key != "fit"
}

action_known :: proc(key: string) -> bool {
	switch key {
	case "select", "straight", "orthogonal", "flip_h", "flip_v", "undo", "redo", "zoom_out", "zoom_in", "fit":
		return true
	}
	return strings.has_prefix(key, "shape:")
}

action_menu_release :: proc(h: ^Host) {
	for e in h.menu.entries {
		delete(e.key, h.allocator)
		delete(e.label, h.allocator)
	}
	delete(h.menu.entries)
	h.menu = {}
}

@(private = "file")
menu_add :: proc(h: ^Host, key, label: string, enabled := true, key_prefix := "") -> bool {
	// The key is built directly on the host allocator: no temp or context allocation.
	k, kerr := strings.concatenate({key_prefix, key}, h.allocator)
	l, lerr := strings.clone(label, h.allocator)
	if kerr != nil || lerr != nil {
		delete(k, h.allocator)
		delete(l, h.allocator)
		return false
	}
	if _, err := append(&h.menu.entries, Action_Entry{key = k, label = l, enabled = enabled}); err != nil {
		delete(k, h.allocator)
		delete(l, h.allocator)
		return false
	}
	return true
}

// Replaces the live menu and returns its identity. Editing entries are absent when read-only.
host_action_menu :: proc(h: ^Host) -> (id: u64, ok: bool) {
	if !host_accepting(h) || h.busy {
		return 0, false
	}
	action_menu_release(h)
	mid, mok := fresh_epoch()
	if !mok {
		return 0, false
	}
	h.menu.entries = make([dynamic]Action_Entry, 0, 0, h.allocator)
	h.menu.id = mid
	h.menu.session_epoch = h.binding.session_epoch
	h.menu.catalog_epoch = h.binding.catalog_epoch
	good := menu_add(h, "select", "Select")
	if !h.read_only {
		for s in shape_defs(h) {
			good = good && menu_add(h, s.id, s.id, true, "shape:")
		}
		good = good && menu_add(h, "straight", "Straight") && menu_add(h, "orthogonal", "Orthogonal")
		good = good && menu_add(h, "flip_h", "Flip H") && menu_add(h, "flip_v", "Flip V")
		good = good && menu_add(h, "undo", "Undo") && menu_add(h, "redo", "Redo")
	}
	good = good && menu_add(h, "zoom_out", "-") && menu_add(h, "zoom_in", "+") && menu_add(h, "fit", "Fit")
	if !good {
		action_menu_release(h)
		return 0, false
	}
	return mid, true
}

// The production selection callback of the native menu.
host_action_invoke :: proc(h: ^Host, menu_id: u64, key: string) -> Action_Result {
	if !host_accepting(h) {
		return .Not_Live
	}
	if h.busy {
		h.nested_dropped += 1
		return .Busy
	}
	if menu_id == 0 || menu_id != h.menu.id || h.menu.session_epoch != h.binding.session_epoch || h.menu.catalog_epoch != h.binding.catalog_epoch {
		return .Stale
	}
	found := false
	for e in h.menu.entries {
		if e.key == key {
			found = e.enabled
			break
		}
	}
	if !found {
		if h.read_only && action_known(key) && action_mutating(key) {
			set_status(h, "read-only")
			return .Read_Only
		}
		return .Unknown
	}
	switch key {
	case "select":
		host_set_tool(h, .Select)
	case "straight":
		host_set_tool(h, .Connect_Straight)
	case "orthogonal":
		host_set_tool(h, .Connect_Orthogonal)
	case "flip_h":
		_ = host_run_plan(h, command_plan(.Flip_H, true))
	case "flip_v":
		_ = host_run_plan(h, command_plan(.Flip_V, true))
	case "undo":
		_ = host_run_plan(h, command_plan(.Undo, true))
	case "redo":
		_ = host_run_plan(h, command_plan(.Redo, true))
	case "zoom_out":
		_ = host_run_plan(h, command_plan(.Zoom_Out, false))
	case "zoom_in":
		_ = host_run_plan(h, command_plan(.Zoom_In, false))
	case "fit":
		_ = host_run_plan(h, command_plan(.Fit, false))
	case:
		id := key[len("shape:"):]
		idx, ok := catalog.find_index(h.active_cat, id)
		if !ok {
			return .Stale
		}
		h.shape_idx = idx
		host_set_tool(h, .Insert)
	}
	return .Done
}
