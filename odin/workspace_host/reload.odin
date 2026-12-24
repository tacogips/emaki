#+build darwin
package emaki_workspace_host

// Live source replacement of the Document pane. The next presentation is staged
// beside the active one with the running viewer's admission, binding and
// restoration, then switched without callbacks. The workspace keeps ownership of
// Markdown embeds and page ranges.

import eh "../element_host"
import pb "../pdf_bridge"
import doc_host "../document_host"
import native_doc "../document_host/native"
import doc_view "../document_view"
import rich "../rich"
import sw "../strip_window"
import vsrc "../viewer_source"
import dec "./decision"

// Replaces the source of one Document pane. Main thread, outside draw and input
// callbacks. Consecutive Stream snapshots keep selection, search and scroll. A
// refusal leaves the pane untouched and never consumes the version. The update is
// borrowed for this call. Returns the outcome and the committed version.
reload_document :: proc(ws: ^Workspace, key: u64, update: native_doc.Viewer_Update) -> (outcome: native_doc.Replace_Outcome, version: u64) {
	if ws == nil || !ws.modal_ok {return .Bad_Control, 0}
	b := box_of_key(ws, key)
	if b == nil || b.kind != .Document || !b.doc_ready {return .Bad_Control, 0}
	if ws.closed || ws.failed || b.dead || b.retiring || b.destroyed || !dec.live(&ws.st, key) {
		return .Not_Live, b.doc_reload.version
	}
	s := &b.doc_surface
	busy := ws.frame.valid || ws.app != nil && ws.app.host.busy || ws.st.held == key ||
		ws.click.owner == b || b.doc_drag || b.doc_press.direction != 0 || b.capture_token != 0
	next, fx, den := vsrc.step(b.doc_reload, .Begin, {
		version = update.version,
		metrics_ok = s.has_metrics && s.width > 0 && s.height > 0,
		busy = busy,
	})
	b.doc_reload = next
	if fx != .Proceed {return native_doc.outcome_of(den), b.doc_reload.version}
	outcome = document_replace(b, update)
	if outcome != .Committed {b.doc_reload, _, _ = vsrc.step(b.doc_reload, .Abort)}
	return outcome, b.doc_reload.version
}

@(private)
document_replace :: proc(b: ^Pane_Box, update: native_doc.Viewer_Update) -> native_doc.Replace_Outcome {
	if refusal, ok := native_doc.update_admissible(update); !ok {return refusal}
	if len(update.previews) > 0 || update.provider.draw != nil {return .Unsupported}
	if source, is_rich := update.typed.(doc_view.Rich_Source); is_rich && source.store != nil &&
	   source.store.ready && len(rich.elements(source.store)) > 0 {
		return .Unsupported
	}
	// Outstanding tickets still read the active presentation.
	if b.lease_debt != 0 || b.slots[0].active || b.slots[1].active {return .Busy}
	context.allocator = b.allocator
	old := b.shown
	pair, aerr := new(Doc_Pair, b.allocator)
	if aerr != nil {return .Out_Of_Memory}
	pages: [dynamic]pb.Media_Page
	committed := false
	defer if !committed {
		delete(pages)
		doc_pair_destroy(b, pair)
	}
	if e := doc_host.host_init(&pair.doc_host, document_config(b)); e != .None {
		return .Out_Of_Memory if e == .Out_Of_Memory else .Staging_Failed
	}
	staged := update
	if staged.typed == nil && b.ws.specs[b.spec_index].doc_format == .Djot {
		staged.typed, staged.source = native_doc.Djot_Source{staged.source.text, DOC_STYLE}, {}
	}
	if staged.typed == nil && b.ws.cfg.embeds.acquire != nil {
		if e := eh.markdown_init(&pair.doc_markdown, staged.source.text, b.allocator); e != .None {
			return .Out_Of_Memory if e == .Out_Of_Memory else .Invalid_Source
		}
		if source, is_rich := eh.markdown_source(&pair.doc_markdown).(doc_view.Rich_Source); is_rich {
			staged.typed, staged.source = source, {}
		}
	}
	if outcome := native_doc.stage_host(&pair.doc_host, &old.doc_host, staged, &pair.doc_djot); outcome != .Committed {return outcome}
	if native_doc.surface_init(&pair.doc_surface, &pair.doc_host) != .None {return .Staging_Failed}
	document_surface_setup(b, &pair.doc_surface)
	if pair.doc_djot.ready && native_doc.surface_set_markup(&pair.doc_surface, &pair.doc_djot) != .None {return .Staging_Failed}
	live := &old.doc_surface
	if native_doc.surface_resize(&pair.doc_surface, live.width, live.height, live.scale) != .None {return .Staging_Failed}
	anchor := b.doc_reload.anchor
	if !b.doc_reload.pending {
		captured, ok := native_doc.logical_anchor(live)
		if !ok {return .Invalid_Geometry}
		anchor = captured
	}
	if outcome := native_doc.stage_position(&pair.doc_surface, anchor); outcome != .Committed {return outcome}
	listed: bool
	pages, listed = document_pages(b, &pair.doc_host)
	if !listed {return .Out_Of_Memory}

	// A provider called during staging may have closed the pane.
	if b.shown != old || b.dead || b.ws.closed || b.ws.failed {return .Not_Live}
	state, fx, den := vsrc.step(b.doc_reload, .Commit, {version = update.version, anchor = anchor})
	b.doc_reload = state
	if fx != .Request_Display {return native_doc.outcome_of(den)}
	// An unchanged embed keeps the page the reader turned to.
	for &choice in pages {
		for previous in b.doc_pages {
			if previous.key == choice.key && previous.first == choice.first && previous.count == choice.count {
				choice.index = previous.index
			}
		}
	}
	// Callback-free switch: pair, pages and version change together.
	delete(b.doc_pages)
	b.shown, b.doc_pages = pair, pages
	b.doc_lasso_done = false // the replaced pair takes its pick with it
	committed = true
	// Panel caches belong to the old text. No ticket is outstanding here.
	rich_destroy_painters(b)
	doc_pair_destroy(b, old)
	if b.ws.app != nil {sw.host_damage(&b.ws.app.host)}
	return .Committed
}
