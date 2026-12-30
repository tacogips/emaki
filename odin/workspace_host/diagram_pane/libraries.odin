#+build darwin
package workspace_diagram

import cat "../../diagram_catalog"
import edit "../../diagram_edit"
import input "../../diagram_input"
import present "../../diagram_presenter"
import tools "../../diagram_tools"
import view "../../diagram_view"
import watch "../../diagram_watch"
import paths "../../../vendor/gekko/paths"

Library_Outcome :: enum u8 {None, Skipped, Unchanged, Failed, Rejected, Committed}

active_catalog :: proc(p: ^Pane) -> ^cat.Catalog {return p.active}

// Borrowed from the pane until the next poll.
libraries_warning :: proc(p: ^Pane) -> string {return string(p.warning[:p.warning_len])}

@(private)
libraries_record_warning :: proc(p: ^Pane) {
	p.warning_len = copy(p.warning[:], watch.diag_string(&p.watcher.diag))
}

@(private)
libraries_start :: proc(p: ^Pane, libraries: []string, reader: watch.Reader) -> bool {
	if len(libraries) == 0 {return true}
	w, err := new(watch.Watcher, p.allocator)
	if err != nil {return false}
	p.watcher = w
	source := reader if reader.read != nil else watch.darwin_reader(&p.fs)
	if watch.watcher_init(w, p.allocator, source, libraries, &p.catalog.catalog) != .Ok {return false}
	if watch.observe(w, 0) != .Proposal {
		libraries_record_warning(p)
		return true
	}
	if !watch.verify(w) {
		watch.reject(w, .Transient, .None, 0, 0, "", 0)
		libraries_record_warning(p)
		return true
	}
	if !watch.accept(w) {
		watch.reject(w, .Transient, .Bind, 0, 0, "cannot publish shape libraries", 0)
		libraries_record_warning(p)
		return true
	}
	watch.retire(w)
	p.active = watch.active_catalog(w)
	return true
}

libraries_poll :: proc(p: ^Pane, now_ns: u64, force := false) -> Library_Outcome {
	w := p.watcher
	if w == nil || !w.enabled || w.stopped || p.ctrl.drag.kind != .None || drafting(p) {return .Skipped}
	if !force && p.polled && !watch.elapsed_due(p.last_poll_ns, now_ns, p.idle_ns) {return .Skipped}
	p.polled, p.last_poll_ns = true, now_ns
	gen := edit.generation(&p.session)
	outcome: Library_Outcome
	switch watch.observe(w, gen) {
	case .Busy: return .Skipped
	case .Unchanged: outcome = .Unchanged
	case .Failed: outcome = .Failed
	case .Cached: outcome = .Rejected
	case .Proposal: outcome = libraries_stage(p, gen)
	}
	watch.note_attempt(w, now_ns)
	interval := watch.POLL_INTERVAL_NS
	p.idle_ns = min(max(p.idle_ns, interval) * 2, 4 * interval) if outcome == .Unchanged else interval
	libraries_record_warning(p)
	return outcome
}

@(private)
libraries_reject :: proc(p: ^Pane, gen: u64, phase: watch.Phase, message: string, semantic := false) -> Library_Outcome {
	watch.reject(p.watcher, .Semantic if semantic else .Transient, phase, 0, 0, message, gen)
	return .Rejected
}

@(private)
libraries_stage :: proc(p: ^Pane, gen: u64) -> Library_Outcome {
	w := p.watcher
	candidate := watch.proposal_catalog(w)
	report: edit.Compat_Report
	if !edit.catalog_validate(&p.session, cat.view(candidate), &report) {
		tx: watch.Text
		watch.text_put(&tx, "shape library conflicts with the diagram or its history")
		if report.id != "" {
			watch.text_put(&tx, ": ")
			watch.text_put_escaped(&tx, report.id)
		}
		return libraries_reject(p, gen, .Compatibility, watch.text_finish(&tx), edit.compat_is_semantic(report.code))
	}
	_, gen_ok := watch.succ(gen)
	epoch, epoch_ok := watch.succ(p.catalog_epoch)
	active := &p.presenters[p.slot]
	_, tool_present := cat.find_index(candidate, p.ctrl.tool_shape)
	removed := p.ctrl.tool == .Insert && !tool_present
	need := u64(2) if removed else u64(1)
	if !gen_ok || !epoch_ok || active.revision > max(u64) - 2 || p.ctrl.exhausted || p.ctrl.overlay_rev > max(u64) - need {
		return libraries_reject(p, gen, .Preflight, "revision exhausted")
	}
	shape_index := tools.default_shape(candidate)
	shapes := cat.view(p.active).shapes
	if p.shape_index >= 0 && p.shape_index < len(shapes) {
		if next, found := cat.find_index(candidate, shapes[p.shape_index].id); found {shape_index = next}
	}

	tok: edit.Catalog_Token
	if !edit.catalog_stage(&p.session, cat.view(candidate), &tok) {
		return libraries_reject(p, gen, .Staging, "cannot stage the diagram catalog")
	}
	spare := &p.presenters[1 - p.slot]
	if present.presenter_init(spare, p.allocator, active.revision) != .Ok {
		return libraries_rollback(p, spare, &tok, gen, .Staging, "cannot create the staging presenter")
	}
	src := present.Source{session = &p.session, catalog = candidate, session_epoch = p.epoch, catalog_epoch = epoch}
	overlay: view.Overlay
	params := present.Frame_Params{
		camera = input.controller_camera(&p.ctrl), size = {1, 1}, clip = {0, 0, 1, 1},
		target = paths.Target{logical = {1, 1}, pixels = {1, 1}}, overlay = &overlay,
	}
	bundle: present.Bundle
	if present.presenter_assemble(spare, src, params, &bundle) != .Ok {
		return libraries_rollback(p, spare, &tok, gen, .Staging, "the presenter rejected the shape library")
	}
	if !watch.verify(w) {return libraries_rollback(p, spare, &tok, gen, .None, "")}
	if w.stopped || watch.proposal_catalog(w) != candidate {
		return libraries_rollback(p, spare, &tok, gen, .Bind, "shape library reload stopped")
	}
	binding := input.Binding{session = &p.session, catalog = candidate, session_epoch = p.epoch, catalog_epoch = epoch}
	if status := input.controller_bind(&p.ctrl, binding); status != .Ok {
		return libraries_rollback(p, spare, &tok, gen, .Bind, input.status_string(status))
	}
	if removed {_ = input.controller_set_tool(&p.ctrl, .Select)}
	_ = edit.catalog_stage_commit(&p.session, &tok)
	p.slot, p.active, p.shape_index, p.catalog_epoch = 1 - p.slot, candidate, shape_index, epoch
	_ = watch.accept(w)
	present.presenter_destroy(active)
	watch.retire(w)
	return .Committed
}

@(private)
libraries_rollback :: proc(p: ^Pane, spare: ^present.Presenter, tok: ^edit.Catalog_Token, gen: u64, phase: watch.Phase, message: string) -> Library_Outcome {
	present.presenter_destroy(spare)
	_ = edit.catalog_stage_restore(&p.session, tok)
	return libraries_reject(p, gen, phase, message)
}
