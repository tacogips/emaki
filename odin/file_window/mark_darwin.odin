#+build darwin
package file_window

import "base:intrinsics"
import NS "core:sys/darwin/Foundation"
import ObjC "core:sys/darwin/ObjectiveC"

// Commit marked text as typed and put the caret behind it. The input context
// must forget the mark so an input method does not insert it again after a
// declined question.
@(private)
commit_mark :: proc(w: ^File_Window) -> bool {
	if !has_marked(w) {return true}
	if w.phase != .Live || w.busy {return false}
	NS.scoped_autoreleasepool()
	// lifetime: w owns the view for the call. The view provides the input context.
	view := Id(w.view)
	mark := intrinsics.objc_send(NS._NSRange, view, "markedRange")
	intrinsics.objc_send(nil, view, "unmarkText")
	if has_marked(w) {return false}
	if ctx := intrinsics.objc_send(Id, view, "inputContext"); ctx != nil {
		intrinsics.objc_send(nil, ctx, "discardMarkedText")
	}
	intrinsics.objc_send(nil, view, "setSelectedRange:", NS._NSRange{mark.location + mark.length, 0})
	return true
}

// Keep the mark during Select All so the next input cannot replace the document.
// lifetime: the registered class lives as long as the process.
@(private)
text_view_class :: proc() -> Id {
	NAME :: "EmakiFileTextView"
	if cls := class_id(NAME); cls != nil {return cls}
	super := ObjC.objc_lookUpClass("NSTextView")
	if super == nil {return nil}
	cls := ObjC.objc_allocateClassPair(super, NAME, 0)
	if cls == nil {return nil}
	if !bool(ObjC.class_addMethod(cls, ObjC.sel_registerName("selectAll:"), auto_cast select_all_imp, "v@:@")) {
		ObjC.objc_disposeClassPair(cls)
		return nil
	}
	ObjC.objc_registerClassPair(cls)
	return class_id(NAME)
}

@(private)
select_all_imp :: proc "c" (self: Id, sel: NS.SEL, sender: rawptr) {
	// lifetime: AppKit owns self and sender throughout this responder action.
	if intrinsics.objc_send(bool, self, "hasMarkedText") {return}
	Action :: #type proc "c" (Id, NS.SEL, rawptr)
	method := ObjC.class_getInstanceMethod(ObjC.objc_lookUpClass("NSTextView"), auto_cast sel)
	if method == nil {return}
	Action(ObjC.method_getImplementation(method))(self, sel, sender)
}
