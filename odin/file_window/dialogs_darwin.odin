#+build darwin
package file_window

// Human launch decisions: single-file panels and alerts. Hidden windows never reach this
// file. Cancel is the default button of every confirmation.

import "base:intrinsics"
import NS "core:sys/darwin/Foundation"
import fe "../file_editor"

@(private)
native_choices :: proc(w: ^File_Window) -> Choices {
	return Choices {
		user = w,
		pick_open = native_pick_open,
		pick_save = native_pick_save,
		confirm_open_path = native_confirm_open,
		confirm_save_path = native_confirm_save,
		confirm_overwrite = native_confirm_overwrite,
		confirm_discard = native_confirm_discard,
	}
}

// Run the panel and copy the one local path into storage owned by the window.
@(private)
run_panel :: proc(w: ^File_Window, panel: Id) -> fe.Pick {
	response := intrinsics.objc_send(NS.Integer, panel, "runModal")
	if response == 0 {
		return fe.Pick{status = .Cancelled}
	}
	if response != 1 {
		return fe.Pick{status = .Failed}
	}
	url := intrinsics.objc_send(Id, panel, "URL")
	if url == nil || !intrinsics.objc_send(bool, url, "isFileURL") {
		return fe.Pick{status = .Failed}
	}
	path, ok := ns_bytes(intrinsics.objc_send(Id, url, "path"))
	if !ok || len(path) == 0 || len(path) > len(w.pick_buf) {
		return fe.Pick{status = .Failed}
	}
	n := copy(w.pick_buf[:], path)
	return fe.Pick{path = string(w.pick_buf[:n]), status = .Picked}
}

@(private)
native_pick_open :: proc(user: rawptr) -> fe.Pick {
	NS.scoped_autoreleasepool()
	panel := intrinsics.objc_send(Id, class_id("NSOpenPanel"), "openPanel")
	if panel == nil {
		return fe.Pick{status = .Failed}
	}
	intrinsics.objc_send(nil, panel, "setCanChooseFiles:", bool(true))
	intrinsics.objc_send(nil, panel, "setCanChooseDirectories:", bool(false))
	intrinsics.objc_send(nil, panel, "setAllowsMultipleSelection:", bool(false))
	return run_panel((^File_Window)(user), panel)
}

@(private)
native_pick_save :: proc(user: rawptr, suggested: string) -> fe.Pick {
	NS.scoped_autoreleasepool()
	panel := intrinsics.objc_send(Id, class_id("NSSavePanel"), "savePanel")
	name := ns_string(suggested)
	defer release_obj(name)
	if panel == nil || name == nil {
		return fe.Pick{status = .Failed}
	}
	intrinsics.objc_send(nil, panel, "setNameFieldStringValue:", name)
	return run_panel((^File_Window)(user), panel)
}

@(private)
native_confirm :: proc(question, detail, accept: string) -> fe.Choice {
	NS.scoped_autoreleasepool()
	alert := new_of("NSAlert")
	question_string := ns_string(question)
	detail_string := ns_string(detail)
	cancel_string := ns_string("Cancel")
	accept_string := ns_string(accept)
	defer release_obj(alert)
	defer release_obj(question_string)
	defer release_obj(detail_string)
	defer release_obj(cancel_string)
	defer release_obj(accept_string)
	if alert == nil || question_string == nil || detail_string == nil || cancel_string == nil || accept_string == nil {
		return .Failed
	}
	intrinsics.objc_send(nil, alert, "setMessageText:", question_string)
	intrinsics.objc_send(nil, alert, "setInformativeText:", detail_string)
	intrinsics.objc_send(Id, alert, "addButtonWithTitle:", cancel_string)
	intrinsics.objc_send(Id, alert, "addButtonWithTitle:", accept_string)
	switch intrinsics.objc_send(NS.Integer, alert, "runModal") {
	case 1000:
		return .Decline
	case 1001:
		return .Accept
	}
	return .Failed
}

@(private)
native_confirm_open :: proc(user: rawptr, path: string) -> fe.Choice {
	return native_confirm("Open this file?", path, "Open")
}

@(private)
native_confirm_save :: proc(user: rawptr, path: string) -> fe.Choice {
	return native_confirm("Save to this file?", path, "Save")
}

@(private)
native_confirm_overwrite :: proc(user: rawptr, path: string) -> fe.Choice {
	return native_confirm("Replace the existing file?", path, "Replace")
}

@(private)
native_confirm_discard :: proc(user: rawptr) -> fe.Choice {
	return native_confirm("Discard unsaved changes?", "The edits have not been saved.", "Discard")
}
