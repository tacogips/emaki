#+build darwin
package file_window

// The AppKit host. One main-thread owner holds the Session, the delegate and the views.
// Every read or write decision stays in file_editor. This file only moves committed text,
// commands, titles and decisions between AppKit and the session.

import "base:intrinsics"
import "base:runtime"
import "core:strings"
import NS "core:sys/darwin/Foundation"
import ObjC "core:sys/darwin/ObjectiveC"
import "../document"
import "../recovery"
import ed "../editor"
import fe "../file_editor"

// The decisions a user makes. A nil callback is a failure, never consent. A picked path
// stays valid until the next callback.
Choices :: struct {
	user:              rawptr,
	pick_open:         proc(user: rawptr) -> fe.Pick,
	pick_save:         proc(user: rawptr, suggested: string) -> fe.Pick,
	confirm_open_path: proc(user: rawptr, path: string) -> fe.Choice,
	confirm_save_path: proc(user: rawptr, path: string) -> fe.Choice,
	confirm_overwrite: proc(user: rawptr, path: string) -> fe.Choice,
	confirm_discard:   proc(user: rawptr) -> fe.Choice,
}

Options :: struct {
	recovery: Recovery_Hooks,
	root:          string, // trusted absolute directory, also the working directory
	argv:          []string,
	hidden:        bool, // never ordered in, decisions come only from `choices`
	choices:       Choices, // ignored unless hidden
	map_allocator: runtime.Allocator, // see file_editor.Config
}

Open_Error :: enum u8 {
	None,
	Not_Main_Thread,
	Busy, // this process already has a file window
	Activation, // hidden mode could not keep activation prohibited
	Native,
	Session,
}

Destroy_Error :: enum u8 {
	None,
	Busy, // called from inside a callback
	Not_Closed, // no approved close happened
}

// Caller-owned and address-stable: never copy a File_Window after window_open. The package
// and AppKit callbacks keep its address, so the storage must stay alive until window_destroy
// returns .None. A process-lifetime variable satisfies this on every return path.
File_Window :: struct {
	recovery: File_Recovery,
	session:             fe.Session,
	ctx:                 runtime.Context,
	choices:             Choices,
	phase:               Phase,
	opened:              bool,
	hidden:              bool,
	busy:                bool,
	projecting:          bool,
	unfaithful:          bool, // the control cannot show the document bytes exactly
	bom:                 bool, // a leading U+FEFF is kept outside the control
	stop:                bool,
	depth:               int,
	answer:              fe.Choice, // last discard answer
	last:                fe.Outcome,
	// Counters for observation.
	work:                Sync_Work,
	// The committed text path. The index covers the shown text of the engine revision it
	// records and lives in allocator until teardown.
	edit:                Pending_Edit,
	index:               Utf16_Index,
	index_generation:    u64,
	index_revision:      u64,
	allocator:           runtime.Allocator,
	text_notifications:  int,
	close_notifications: int,
	vetoes:              int,
	releases:            int,
	// Native objects. Private to this package by convention.
	app:                 rawptr,
	window:              rawptr,
	scroll:              rawptr,
	view:                rawptr,
	label:               rawptr,
	delegate:            rawptr,
	menu:                rawptr,
	app_menu:            rawptr, // borrowed from menu
	file_menu:           rawptr, // borrowed from menu
	root_buf:            [1024]u8,
	root_len:            int,
	pick_buf:            [4096]u8,
}

@(private)
g_window: ^File_Window

@(private)
g_launched: bool

// Zeroing weak reference to the last built delegate, for observation. The Objective-C
// runtime keeps this address, so it has static storage and not caller storage.
@(private)
g_weak_delegate: rawptr

@(private)
POLICY_REGULAR :: 0
@(private)
POLICY_PROHIBITED :: 2

// ---------------------------------------------------------------------------
// Open and close

window_open :: proc(w: ^File_Window, opts: Options, allocator := context.allocator) -> Open_Error {
	if pthread_main_np() != 1 {
		return .Not_Main_Thread
	}
	if g_window != nil {
		return .Busy
	}
	NS.scoped_autoreleasepool()
	w^ = {}
	if len(opts.root) == 0 || len(opts.root) > len(w.root_buf) || NSApplicationMain == nil {
		return .Native
	}
	w.ctx = context
	w.allocator = allocator
	w.hidden = opts.hidden
	w.choices = opts.choices if opts.hidden else native_choices(w)
	w.root_len = copy(w.root_buf[:], opts.root)

	app := intrinsics.objc_send(Id, class_id("NSApplication"), "sharedApplication")
	if app == nil {
		return .Native
	}
	w.app = app
	policy := NS.Integer(POLICY_PROHIBITED if opts.hidden else POLICY_REGULAR)
	if intrinsics.objc_send(NS.Integer, app, "activationPolicy") != policy {
		intrinsics.objc_send(bool, app, "setActivationPolicy:", policy)
	}
	if intrinsics.objc_send(NS.Integer, app, "activationPolicy") != policy ||
	   (opts.hidden && intrinsics.objc_send(bool, app, "isActive")) {
		return .Activation
	}
	if !g_launched {
		disable_argument_opening()
		intrinsics.objc_send(nil, app, "finishLaunching")
		g_launched = true
	}
	w.opened = true
	if !build_native(w) {
		teardown(w)
		w.phase = .Released
		return .Native
	}
	g_window = w
	host := fe.Host {
		user              = w,
		pick_open_path    = cb_pick_open,
		pick_save_path    = cb_pick_save,
		confirm_open_path = cb_confirm_open,
		confirm_save_path = cb_confirm_save,
		confirm_overwrite = cb_overwrite,
		confirm_discard   = cb_discard,
		set_title         = cb_title,
	}
	cfg := fe.Config {
		root          = opts.root,
		cwd           = opts.root,
		argv          = opts.argv,
		host          = host,
		map_allocator = opts.map_allocator,
	}
	if fe.session_init(&w.session, cfg, allocator) != .None {
		// Failed construction cleans up without a lifecycle approval.
		teardown(w)
		w.phase = .Released
		return .Session
	}
	project(w, true)
	w.recovery.hooks = opts.recovery
	file_recovery_bind(w)
	if err := fe.session_startup_error(&w.session); err != .None {
		set_status(w, fe.error_text(err))
	} else {
		set_status(w, "Ready")
	}
	if !opts.hidden {
		window := Id(w.window)
		intrinsics.objc_send(nil, window, "center")
		intrinsics.objc_send(nil, window, "makeKeyAndOrderFront:", Id(nil))
		intrinsics.objc_send(bool, window, "makeFirstResponder:", Id(w.view))
	}
	return .None
}

// AppKit otherwise treats command line arguments as files to open, which would bypass the
// session's own single initial selection. The registration lives only in this process.
@(private)
disable_argument_opening :: proc() {
	key := ns_string("NSTreatUnknownArgumentsAsOpen")
	value := ns_string("NO")
	defer release_obj(key)
	defer release_obj(value)
	dict := intrinsics.objc_send(Id, class_id("NSDictionary"), "dictionaryWithObject:forKey:", value, key)
	defaults := intrinsics.objc_send(Id, class_id("NSUserDefaults"), "standardUserDefaults")
	intrinsics.objc_send(nil, defaults, "registerDefaults:", dict)
}

// window_destroy releases a window whose close was approved. It is inert afterwards.
window_destroy :: proc(w: ^File_Window) -> Destroy_Error {
	if !w.opened {
		return .None
	}
	if w.depth > 0 || w.busy {
		return .Busy
	}
	step := lifecycle_step(w.phase, .Complete, Facts{})
	if !step.release {
		return .None if w.phase == .Released else .Not_Closed
	}
	w.phase = step.phase
	teardown(w)
	w.releases += 1
	return .None
}

// Detach targets and delegates, destroy the session, then release in reverse order. Safe
// on a partially built window and safe to repeat.
@(private)
teardown :: proc(w: ^File_Window) {
	file_recovery_end(w)
	if keeper := w.recovery.hooks.keeper; keeper != nil {
		recovery.owner_unbind(keeper, w.recovery.id)
	}
	w.recovery.hooks = {}
	NS.scoped_autoreleasepool()
	if w.window != nil {
		intrinsics.objc_send(nil, Id(w.window), "setDelegate:", Id(nil))
	}
	if w.view != nil {
		if storage := intrinsics.objc_send(Id, Id(w.view), "textStorage"); storage != nil {
			intrinsics.objc_send(nil, storage, "setDelegate:", Id(nil))
		}
		intrinsics.objc_send(nil, Id(w.view), "setDelegate:", Id(nil))
	}
	index_destroy(&w.index)
	if w.app != nil && w.delegate != nil {
		app := Id(w.app)
		if intrinsics.objc_send(rawptr, app, "delegate") == w.delegate {
			intrinsics.objc_send(nil, app, "setDelegate:", Id(nil))
		}
		if w.menu != nil && intrinsics.objc_send(rawptr, app, "mainMenu") == w.menu {
			intrinsics.objc_send(nil, app, "setMainMenu:", Id(nil))
		}
	}
	if w.window != nil && w.close_notifications == 0 {
		intrinsics.objc_send(nil, Id(w.window), "close")
	}
	fe.session_destroy(&w.session)
	release_obj(Id(w.menu))
	release_obj(Id(w.label))
	release_obj(Id(w.view))
	release_obj(Id(w.scroll))
	release_obj(Id(w.window))
	release_obj(Id(w.delegate))
	w.menu, w.app_menu, w.file_menu = nil, nil, nil
	w.label, w.view, w.scroll, w.window, w.delegate = nil, nil, nil, nil, nil
	if g_window == w {
		g_window = nil
	}
}

// ---------------------------------------------------------------------------
// Construction

@(private)
build_native :: proc(w: ^File_Window) -> bool {
	cls := delegate_class()
	if cls == nil {
		return false
	}
	delegate := intrinsics.objc_send(Id, intrinsics.objc_send(Id, cls, "alloc"), "init")
	if delegate == nil {
		return false
	}
	w.delegate = delegate

	frame := NS.Rect{origin = {0, 0}, size = {640, 480}}
	window := intrinsics.objc_send(Id, alloc_of("NSWindow"), "initWithContentRect:styleMask:backing:defer:", frame, NS.UInteger(15), NS.UInteger(2), bool(false))
	if window == nil {
		return false
	}
	w.window = window
	intrinsics.objc_send(nil, window, "setReleasedWhenClosed:", bool(false))
	intrinsics.objc_send(nil, window, "setRestorable:", bool(false))

	class := text_view_class()
	if class == nil {
		return false
	}
	scroll := intrinsics.objc_send(Id, class, "scrollableTextView")
	if scroll == nil {
		return false
	}
	retain_obj(scroll)
	w.scroll = scroll
	view := intrinsics.objc_send(Id, scroll, "documentView")
	if view == nil {
		return false
	}
	retain_obj(view)
	w.view = view
	intrinsics.objc_send(nil, scroll, "setFrame:", NS.Rect{origin = {0, 22}, size = {640, 458}})
	intrinsics.objc_send(nil, scroll, "setAutoresizingMask:", NS.UInteger(18))
	intrinsics.objc_send(nil, view, "setRichText:", bool(false))
	intrinsics.objc_send(nil, view, "setImportsGraphics:", bool(false))
	// Undo lives in the engine. The control must not rewrite bytes on its own.
	intrinsics.objc_send(nil, view, "setAllowsUndo:", bool(false))
	intrinsics.objc_send(nil, view, "setAutomaticQuoteSubstitutionEnabled:", bool(false))
	intrinsics.objc_send(nil, view, "setAutomaticDashSubstitutionEnabled:", bool(false))
	intrinsics.objc_send(nil, view, "setAutomaticTextReplacementEnabled:", bool(false))
	intrinsics.objc_send(nil, view, "setAutomaticSpellingCorrectionEnabled:", bool(false))
	intrinsics.objc_send(nil, view, "setContinuousSpellCheckingEnabled:", bool(false))
	intrinsics.objc_send(nil, view, "setSmartInsertDeleteEnabled:", bool(false))

	label := intrinsics.objc_send(Id, alloc_of("NSTextField"), "initWithFrame:", NS.Rect{origin = {0, 0}, size = {640, 22}})
	if label == nil {
		return false
	}
	w.label = label
	intrinsics.objc_send(nil, label, "setEditable:", bool(false))
	intrinsics.objc_send(nil, label, "setBezeled:", bool(false))
	intrinsics.objc_send(nil, label, "setDrawsBackground:", bool(false))
	intrinsics.objc_send(nil, label, "setAutoresizingMask:", NS.UInteger(2))

	content := intrinsics.objc_send(Id, window, "contentView")
	intrinsics.objc_send(nil, content, "addSubview:", scroll)
	intrinsics.objc_send(nil, content, "addSubview:", label)

	if !build_menu(w) {
		return false
	}
	intrinsics.objc_send(nil, window, "setDelegate:", delegate)
	intrinsics.objc_send(nil, view, "setDelegate:", delegate)
	// The storage reports the range of every edit. It is borrowed from the view.
	storage := intrinsics.objc_send(Id, view, "textStorage")
	if storage == nil {
		return false
	}
	intrinsics.objc_send(nil, storage, "setDelegate:", delegate)
	intrinsics.objc_send(nil, Id(w.app), "setDelegate:", delegate)
	intrinsics.objc_send(nil, Id(w.app), "setMainMenu:", Id(w.menu))
	objc_destroyWeak(&g_weak_delegate)
	objc_initWeak(&g_weak_delegate, w.delegate)
	return true
}

@(private)
add_item :: proc(menu: Id, title: string, action: cstring, key: string, target: Id) {
	title_string := ns_string(title)
	key_string := ns_string(key)
	defer release_obj(title_string)
	defer release_obj(key_string)
	item := intrinsics.objc_send(Id, alloc_of("NSMenuItem"), "initWithTitle:action:keyEquivalent:", title_string, ObjC.sel_registerName(action), key_string)
	intrinsics.objc_send(nil, item, "setTarget:", target)
	intrinsics.objc_send(nil, menu, "addItem:", item)
	release_obj(item)
}

// The returned menu is borrowed from the bar.
@(private)
add_submenu :: proc(bar: Id, title: string) -> Id {
	title_string := ns_string(title)
	defer release_obj(title_string)
	menu := intrinsics.objc_send(Id, alloc_of("NSMenu"), "initWithTitle:", title_string)
	item := new_of("NSMenuItem")
	intrinsics.objc_send(nil, item, "setSubmenu:", menu)
	intrinsics.objc_send(nil, bar, "addItem:", item)
	release_obj(item)
	release_obj(menu)
	return menu
}

@(private)
build_menu :: proc(w: ^File_Window) -> bool {
	bar := new_of("NSMenu")
	if bar == nil {
		return false
	}
	w.menu = bar
	delegate := Id(w.delegate)

	app_menu := add_submenu(bar, "emaki")
	add_item(app_menu, "Quit", "terminate:", "q", Id(w.app))
	w.app_menu = app_menu

	// Item order matches the Command enum.
	file_menu := add_submenu(bar, "File")
	add_item(file_menu, "New", "newDocument:", "n", delegate)
	add_item(file_menu, "Open…", "openDocument:", "o", delegate)
	add_item(file_menu, "Save", "saveDocument:", "s", delegate)
	add_item(file_menu, "Save As…", "saveDocumentAs:", "S", delegate) // uppercase implies Shift
	add_item(file_menu, "Close", "performClose:", "w", Id(w.window))
	w.file_menu = file_menu

	edit_menu := add_submenu(bar, "Edit")
	add_item(edit_menu, "Cut", "cut:", "x", nil)
	add_item(edit_menu, "Copy", "copy:", "c", nil)
	add_item(edit_menu, "Paste", "paste:", "v", nil)
	add_item(edit_menu, "Select All", "selectAll:", "a", nil)
	return true
}

@(private)
delegate_class :: proc() -> Id {
	NAME :: "EmakiFileWindowDelegate"
	if existing := class_id(NAME); existing != nil {
		return existing
	}
	cls := ObjC.objc_allocateClassPair(intrinsics.objc_find_class("NSObject"), NAME, 0)
	if cls == nil {
		return nil
	}
	ok := bool(ObjC.class_addMethod(cls, ObjC.sel_registerName("newDocument:"), auto_cast new_imp, "v@:@"))
	ok = bool(ObjC.class_addMethod(cls, ObjC.sel_registerName("openDocument:"), auto_cast open_imp, "v@:@")) && ok
	ok = bool(ObjC.class_addMethod(cls, ObjC.sel_registerName("saveDocument:"), auto_cast save_imp, "v@:@")) && ok
	ok = bool(ObjC.class_addMethod(cls, ObjC.sel_registerName("saveDocumentAs:"), auto_cast save_as_imp, "v@:@")) && ok
	ok = bool(ObjC.class_addMethod(cls, ObjC.sel_registerName("windowShouldClose:"), auto_cast should_close_imp, "B@:@")) && ok
	ok = bool(ObjC.class_addMethod(cls, ObjC.sel_registerName("windowWillClose:"), auto_cast will_close_imp, "v@:@")) && ok
	ok = bool(ObjC.class_addMethod(cls, ObjC.sel_registerName("textDidChange:"), auto_cast text_changed_imp, "v@:@")) && ok
	ok = bool(ObjC.class_addMethod(cls, ObjC.sel_registerName("textStorage:didProcessEditing:range:changeInLength:"), auto_cast storage_edited_imp, "v@:@Q{_NSRange=QQ}q")) && ok
	ok = bool(ObjC.class_addMethod(cls, ObjC.sel_registerName("applicationShouldTerminate:"), auto_cast should_terminate_imp, "Q@:@")) && ok
	ok = bool(ObjC.class_addMethod(cls, ObjC.sel_registerName("application:openFile:"), auto_cast open_file_imp, "B@:@@")) && ok
	if !ok {
		ObjC.objc_disposeClassPair(cls)
		return nil
	}
	ObjC.objc_registerClassPair(cls)
	return class_id(NAME)
}

// ---------------------------------------------------------------------------
// Delegate entry points

@(private)
owner_of :: proc "contextless" (self: rawptr) -> ^File_Window {
	w := g_window
	if w == nil || self != w.delegate {
		return nil
	}
	return w
}

@(private)
new_imp :: proc "c" (self: rawptr, _: NS.SEL, _: rawptr) {
	if w := owner_of(self); w != nil {
		context = w.ctx
		shortcut(w, 'n', false)
	}
}

@(private)
open_imp :: proc "c" (self: rawptr, _: NS.SEL, _: rawptr) {
	if w := owner_of(self); w != nil {
		context = w.ctx
		shortcut(w, 'o', false)
	}
}

@(private)
save_imp :: proc "c" (self: rawptr, _: NS.SEL, _: rawptr) {
	if w := owner_of(self); w != nil {
		context = w.ctx
		shortcut(w, 's', false)
	}
}

@(private)
save_as_imp :: proc "c" (self: rawptr, _: NS.SEL, _: rawptr) {
	if w := owner_of(self); w != nil {
		context = w.ctx
		shortcut(w, 's', true)
	}
}

@(private)
should_close_imp :: proc "c" (self: rawptr, _: NS.SEL, _: rawptr) -> bool {
	w := owner_of(self)
	if w == nil {
		return false
	}
	context = w.ctx
	return should_close(w)
}

@(private)
will_close_imp :: proc "c" (self: rawptr, _: NS.SEL, _: rawptr) {
	if w := owner_of(self); w != nil {
		w.close_notifications += 1
		if w.phase == .Closing {
			w.stop = true
		}
	}
}

@(private)
text_changed_imp :: proc "c" (self: rawptr, _: NS.SEL, _: rawptr) {
	if w := owner_of(self); w != nil {
		context = w.ctx
		NS.scoped_autoreleasepool()
		w.text_notifications += 1
		w.depth += 1
		sync_text(w)
		w.depth -= 1
	}
}

// NSTextStorageEditedCharacters
@(private)
EDITED_CHARACTERS :: NS.UInteger(2)

@(private)
storage_edited_imp :: proc "c" (self: rawptr, _: NS.SEL, _: rawptr, mask: NS.UInteger, range: NS._NSRange, delta: NS.Integer) {
	// The projection of the engine's text is not an edit of the control.
	if w := owner_of(self); w != nil && !w.projecting && mask & EDITED_CHARACTERS != 0 {
		pending_note(&w.edit, int(range.location), int(range.length), int(delta))
		w.recovery.serial += 1
	}
}

// Quit takes the same guard as the close button. The process never terminates from here:
// an approved close stops the loop and the program returns normally.
@(private)
should_terminate_imp :: proc "c" (self: rawptr, _: NS.SEL, _: rawptr) -> NS.UInteger {
	if w := owner_of(self); w != nil {
		context = w.ctx
		NS.scoped_autoreleasepool()
		if w.phase == .Live {
			intrinsics.objc_send(nil, Id(w.window), "performClose:", Id(nil))
		}
	}
	return 0 // NSTerminateCancel
}

// A file dropped on the application is a named open with its own confirmation.
@(private)
open_file_imp :: proc "c" (self: rawptr, _: NS.SEL, _: rawptr, name: rawptr) -> bool {
	w := owner_of(self)
	if w == nil {
		return false
	}
	context = w.ctx
	NS.scoped_autoreleasepool()
	path, ok := ns_bytes(Id(name))
	if !ok {
		return false
	}
	out, ran := run_command(w, fe.Cmd_Open_Named{path = path})
	return ran && out.kind == .Done
}

@(private)
shortcut :: proc(w: ^File_Window, key: u8, shift: bool) {
	NS.scoped_autoreleasepool()
	run_command(w, fe.Cmd_Shortcut{key = key, shift = shift})
}

// ---------------------------------------------------------------------------
// Commands, close and text

@(private)
has_marked :: proc(w: ^File_Window) -> bool {
	return w.view != nil && intrinsics.objc_send(bool, Id(w.view), "hasMarkedText")
}

@(private)
run_command :: proc(w: ^File_Window, cmd: fe.Command) -> (out: fe.Outcome, ran: bool) {
	marked := !commit_mark(w)
	if w.phase != .Live || w.busy || marked {
		w.vetoes += 1
		if marked {
			set_status(w, "Finish the text composition first")
		}
		return {}, false
	}
	w.depth += 1
	defer w.depth -= 1
	sync_text(w)
	generation := fe.session_generation(&w.session)
	w.answer = .Decline
	w.busy = true
	out = fe.dispatch(&w.session, cmd)
	w.busy = false
	w.last = out
	replaced := fe.session_generation(&w.session) != generation
	project(w, replaced)
	file_recovery_command(w, cmd, out, replaced)
	show_outcome(w, out)
	return out, true
}

@(private)
should_close :: proc(w: ^File_Window) -> bool {
	if w.phase != .Live {
		return w.phase == .Closing
	}
	NS.scoped_autoreleasepool()
	w.depth += 1
	defer w.depth -= 1
	facts := Facts {
		busy   = w.busy,
		marked = !commit_mark(w),
	}
	out: fe.Outcome
	if !facts.busy && !facts.marked {
		sync_text(w)
		w.answer = .Decline
		hooks := w.recovery.hooks
		if !fe.session_dirty(&w.session) && hooks.may_close != nil && !hooks.may_close(hooks.user) {return false}
		w.busy = true
		out = fe.dispatch(&w.session, fe.Cmd_Close{})
		w.busy = false
		w.last = out
		facts.permitted = out.close == .Approved
	}
	e := fe.session_engine(&w.session)
	facts.live = ed.engine_text(e)
	facts.baseline = ed.engine_clean_baseline(e)
	facts.answer = w.answer
	step := lifecycle_step(w.phase, .Close, facts)
	if step.close {
		if w.answer == .Accept {file_recovery_discard(w)}
		file_recovery_end(w)
	}
	w.phase = step.phase
	if !step.close {
		w.vetoes += 1
		if facts.marked {
			set_status(w, "Finish the text composition first")
		} else if !facts.busy {
			show_outcome(w, out)
		}
	}
	return step.close
}

// sync_text applies a committed control edit and the selection to the session engine.
// Marked text stays local. A rejected edit restores the engine's text. Only the range that
// the storage reported is converted and compared. Without one the whole control is.
@(private)
sync_text :: proc(w: ^File_Window) {
	if w.projecting || w.busy || w.unfaithful || w.phase != .Live || w.view == nil || has_marked(w) {
		return
	}
	view := Id(w.view)
	str := intrinsics.objc_send(Id, view, "string")
	if str == nil {
		return
	}
	units := intrinsics.objc_send(NS.UInteger, str, "length")
	result := Sync_Result.Unknown
	if w.edit.known {
		result = sync_range(w, str, units)
	}
	if result == .Unknown {
		result = sync_full(w, str, units)
	}
	if result == .Rejected {
		project(w, false)
		set_status(w, "Edit rejected")
		return
	}
	fe.session_sync(&w.session)
	if fe.session_title_failed(&w.session) {
		set_status(w, "The title could not be shown")
	}
}

@(private)
Sync_Result :: enum u8 {
	Unknown, // the range cannot be used and nothing changed
	Applied,
	Rejected,
}

@(private)
apply_control_edit :: proc(e: ^ed.Engine, from, to: int, insert: string) -> bool {
	applied, err := ed.engine_apply_edit(
		e,
		document.Edit{uint(from), uint(to), insert},
		document.selection_cursor(uint(from + len(insert))),
		.Input_Type,
		true,
	)
	return applied && err == .None
}

@(private)
unit_at :: proc(str: Id, index: int) -> u16 {
	return intrinsics.objc_send(u16, str, "characterAtIndex:", NS.UInteger(index))
}

// Whether the position index lies inside a surrogate pair of the control's text.
@(private)
splits_pair :: proc(str: Id, index, units: int) -> bool {
	if index <= 0 || index >= units {
		return false
	}
	low := unit_at(str, index)
	high := unit_at(str, index - 1)
	return low >= 0xDC00 && low <= 0xDFFF && high >= 0xD800 && high <= 0xDBFF
}

// The index of the shown text of the engine's current revision.
@(private)
current_index :: proc(w: ^File_Window, e: ^ed.Engine, shown: string) -> bool {
	generation := fe.session_generation(&w.session)
	revision := ed.engine_revision(e)
	if w.index.valid && w.index_generation == generation && w.index_revision == revision && w.index.bytes == len(shown) {
		return true
	}
	w.index_generation, w.index_revision = generation, revision
	return index_build(&w.index, shown, w.allocator, &w.work)
}

@(private)
Control_Span :: struct {
	from, to, old_units, new_units: int,
	text: string,
}

// Converts only the pending control edit. The text and mark are left unchanged.
@(private)
pending_control_span :: proc(w: ^File_Window, str: Id, units: int, shown: string) -> (Control_Span, Sync_Result) {
	start, old_units, new_units := w.edit.start, w.edit.old_units, w.edit.new_units
	if start < 0 || old_units < 0 || new_units < 0 || start > min(units, w.index.units) ||
	   new_units > units - start || old_units > w.index.units - start ||
	   w.index.units - old_units != units - new_units {
		return {}, .Unknown
	}
	// Both ends move to scalar boundaries.
	if splits_pair(str, start, units) {
		start, old_units, new_units = start - 1, old_units + 1, new_units + 1
	}
	if splits_pair(str, start + new_units, units) {
		old_units, new_units = old_units + 1, new_units + 1
	}
	if start < 0 || start + old_units > w.index.units {
		return {}, .Unknown
	}
	from, from_ok := index_lookup(&w.index, shown, start, &w.work)
	to, to_ok := from, from_ok
	if old_units != 0 {
		to, to_ok = index_lookup(&w.index, shown, start + old_units, &w.work)
	}
	if !from_ok || !to_ok {
		return {}, .Unknown
	}
	changed_str := intrinsics.objc_send(Id, str, "substringWithRange:", NS._NSRange{NS.UInteger(start), NS.UInteger(new_units)})
	span, ok := ns_bytes(changed_str)
	if !ok {
		return {}, .Rejected
	}
	w.work.converted_bytes += len(span)
	if len(shown) - (to - from) > fe.MAX_FILE_BYTES - (3 if w.bom else 0) - len(span) {
		return {}, .Rejected
	}
	return {from, to, old_units, new_units, span}, .Applied
}

@(private)
sync_range :: proc(w: ^File_Window, str: Id, control_units: NS.UInteger) -> Sync_Result {
	if u64(control_units) > u64(fe.MAX_FILE_BYTES) {
		return .Rejected
	}
	units := int(control_units)
	prefix := 3 if w.bom else 0
	e := fe.session_engine(&w.session)
	if !current_index(w, e, ed.engine_text(e)[prefix:]) {
		return .Unknown
	}
	if !w.edit.dirty {
		if units != w.index.units {
			return .Unknown
		}
	} else {
		edit, status := pending_control_span(w, str, units, ed.engine_text(e)[prefix:])
		if status != .Applied {return status}
		from, to, span := edit.from, edit.to, edit.text
		old_units, new_units := edit.old_units, edit.new_units
		shown := ed.engine_text(e)[prefix:]
		w.work.compared_bytes += to - from + len(span)
		head, tail, insert, changed := change_between(shown[from:to], span)
		if changed && !apply_control_edit(e, prefix + from + int(head), prefix + from + int(tail), insert) {
			return .Rejected
		}
		// The engine's text moved with the edit: borrow it again.
		if index_replace(&w.index, ed.engine_text(e)[prefix:], from, to, len(span), old_units, new_units, &w.work) {
			w.index_revision = ed.engine_revision(e)
		}
	}
	w.edit = {known = true}

	selected := intrinsics.objc_send(NS._NSRange, Id(w.view), "selectedRange")
	shown := ed.engine_text(e)[prefix:]
	if !current_index(w, e, shown) {
		select_by_scan(w, e, shown, selected)
		return .Applied
	}
	anchor, anchor_ok := index_lookup(&w.index, shown, int(selected.location), &w.work)
	head, head_ok := anchor, anchor_ok
	w.work.caret_lookups += 1
	if selected.length != 0 {
		head, head_ok = index_lookup(&w.index, shown, int(selected.location) + int(selected.length), &w.work)
		w.work.caret_lookups += 1
	}
	if anchor_ok && head_ok {
		ed.engine_set_selection(e, document.Selection{uint(prefix + anchor), uint(prefix + head)})
	}
	return .Applied
}

// Put the control's selection into the engine by walking the shown text.
@(private)
select_by_scan :: proc(w: ^File_Window, e: ^ed.Engine, shown: string, selected: NS._NSRange) {
	prefix := uint(3 if w.bom else 0)
	anchor, anchor_ok := utf16_to_byte(shown, uint(selected.location))
	head, head_ok := anchor, anchor_ok
	w.work.caret_lookups += 1
	w.work.scanned_bytes += int(anchor)
	if selected.length != 0 {
		head, head_ok = utf16_to_byte(shown, uint(selected.location) + uint(selected.length))
		w.work.caret_lookups += 1
		w.work.scanned_bytes += int(head)
	}
	if anchor_ok && head_ok {
		ed.engine_set_selection(e, document.Selection{prefix + anchor, prefix + head})
	}
}

// Convert and compare the whole control, for an unknown edited range.
@(private)
sync_full :: proc(w: ^File_Window, str: Id, units: NS.UInteger) -> Sync_Result {
	prefix := 3 if w.bom else 0
	text: string
	ok := u64(units) <= u64(fe.MAX_FILE_BYTES)
	if ok {
		text, ok = ns_bytes(str)
		w.work.converted_bytes += len(text)
		w.work.full_syncs += 1
	}
	if !ok || len(text) > fe.MAX_FILE_BYTES - prefix {
		return .Rejected
	}
	e := fe.session_engine(&w.session)
	w.work.compared_bytes += len(ed.engine_text(e)[prefix:]) + len(text)
	from, to, insert, changed := change_between(ed.engine_text(e)[prefix:], text)
	if changed && !apply_control_edit(e, prefix + int(from), prefix + int(to), insert) {
		return .Rejected
	}
	w.index.valid = false
	w.edit = {known = true}
	select_by_scan(w, e, text, intrinsics.objc_send(NS._NSRange, Id(w.view), "selectedRange"))
	return .Applied
}

// project makes the control show the engine's text. When AppKit cannot hold the bytes
// exactly the control becomes read-only so it can never write a lossy copy back.
@(private)
project :: proc(w: ^File_Window, reset_selection: bool) {
	if w.view == nil {
		return
	}
	view := Id(w.view)
	text := ed.engine_text(fe.session_engine(&w.session))
	w.bom = strings.has_prefix(text, "\uFEFF")
	shown := text[3:] if w.bom else text
	current, ok := ns_bytes(intrinsics.objc_send(Id, view, "string"))
	faithful := ok && current == shown
	if !faithful {
		str := ns_string(shown)
		defer release_obj(str)
		if str != nil {
			w.projecting = true
			intrinsics.objc_send(nil, view, "setString:", str)
			w.projecting = false
			back, back_ok := ns_bytes(intrinsics.objc_send(Id, view, "string"))
			faithful = back_ok && back == shown
		}
	}
	w.unfaithful = !faithful
	// A faithful control holds the engine's text: no edit is pending.
	w.edit = {known = faithful}
	intrinsics.objc_send(nil, view, "setEditable:", bool(faithful))
	if reset_selection {
		intrinsics.objc_send(nil, view, "setSelectedRange:", NS._NSRange{0, 0})
	}
}

@(private)
show_outcome :: proc(w: ^File_Window, out: fe.Outcome) {
	message := out.status
	if out.err != .None {
		message = fe.error_text(out.err)
	}
	if fe.session_title_failed(&w.session) {
		message = "The title could not be shown"
	}
	set_status(w, message)
}

@(private)
set_status :: proc(w: ^File_Window, message: string) {
	if w.label == nil {
		return
	}
	text := strings.concatenate({message, " · files are limited to ", string(w.root_buf[:w.root_len])}, context.temp_allocator)
	str := ns_string(text)
	if str == nil {
		return
	}
	defer release_obj(str)
	intrinsics.objc_send(nil, Id(w.label), "setStringValue:", str)
}

// ---------------------------------------------------------------------------
// Session host callbacks

@(private)
cb_title :: proc(user: rawptr, title: string) -> bool {
	w := (^File_Window)(user)
	str := ns_string(title)
	if str == nil || w.window == nil {
		release_obj(str)
		return false
	}
	defer release_obj(str)
	intrinsics.objc_send(nil, Id(w.window), "setTitle:", str)
	return true
}

@(private)
cb_pick_open :: proc(user: rawptr) -> fe.Pick {
	w := (^File_Window)(user)
	if w.choices.pick_open == nil {
		return fe.Pick{status = .Failed}
	}
	return w.choices.pick_open(w.choices.user)
}

@(private)
cb_pick_save :: proc(user: rawptr, suggested: string) -> fe.Pick {
	w := (^File_Window)(user)
	if w.choices.pick_save == nil {
		return fe.Pick{status = .Failed}
	}
	return w.choices.pick_save(w.choices.user, suggested)
}

@(private)
ask_path :: proc(w: ^File_Window, f: proc(user: rawptr, path: string) -> fe.Choice, path: string) -> fe.Choice {
	if f == nil {
		return .Failed
	}
	return f(w.choices.user, path)
}

@(private)
cb_confirm_open :: proc(user: rawptr, path: string) -> fe.Choice {
	return ask_path((^File_Window)(user), (^File_Window)(user).choices.confirm_open_path, path)
}

@(private)
cb_confirm_save :: proc(user: rawptr, path: string) -> fe.Choice {
	return ask_path((^File_Window)(user), (^File_Window)(user).choices.confirm_save_path, path)
}

@(private)
cb_overwrite :: proc(user: rawptr, path: string) -> fe.Choice {
	return ask_path((^File_Window)(user), (^File_Window)(user).choices.confirm_overwrite, path)
}

@(private)
cb_discard :: proc(user: rawptr) -> fe.Choice {
	w := (^File_Window)(user)
	w.answer = .Failed
	if w.choices.confirm_discard != nil {
		w.answer = w.choices.confirm_discard(w.choices.user)
	}
	return w.answer
}
