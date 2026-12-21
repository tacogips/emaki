# Scoped design for unreviewed document view owners

This design is awaiting independent review. No code implements it. The three document_view rows in ODIN-PARITY.md stay open until it is reviewed and implemented.

## Live source replacement in the native viewer

Gap. `native.run_viewer` binds one immutable source. The host already supports `refresh_entries`, `refresh_stream` and `bind` with scroll anchoring, and tests/document_host_contracts/anchor_actions_test.odin covers them through the public Host. No public owner lets a running viewer call them.

Proposed owner. A `native.Viewer_Control` handle created by the caller before `run_viewer` and filled in once the surface exists. It exposes `viewer_refresh_entries(control, entries, version)` and `viewer_bind(control, source)`. Both only enqueue a request on the main thread queue. The surface drains the queue before the next layout pass and calls the Host procedures with the same arguments. A request after the surface is destroyed returns `.Closed`.

Invariants.
- A refresh with a stale version changes nothing and returns the Host error.
- A bind retires frames, block text and selection, and resets the scroll to the top.
- After a refresh the rendered top row is the same entry line when the entry survives.

Required test once built. A synthetic offscreen surface scrolls to the third line of the second entry, grows entry one by two lines through the control, and reads the rendered top row against the fixed expected line.

## Built-in image, video, canvas and custom providers

Gap. providers.odin only dispatches to caller supplied typed procs and draws a placeholder when none is set. No production owner loads images or caches video blocks. odin/element_host/registry.odin is not connected to the providers.

Proposed owner. A `native.Provider_Cache` in odin/document_host/native with these rules.
- Image. Load by source key through a caller supplied loader proc. A load failure draws the fallback text from the media preview and records the failure once per key. A later retry with a changed key recovers.
- Video. Cache one decoded frame source per block identity. The cache entry is released when the block identity leaves the published frame or when the epoch changes.
- Canvas. Read-only. The canvas proc is called with no input path. Unsupported and Failed draw the placeholder.
- Custom. Resolve the element name through `element_host` registry lookup and call its draw proc. An unknown name draws the placeholder. Unregistering an element clears its cache entries.

Cleanup. `provider_cache_destroy` releases every entry and is called from the surface teardown. Stale epoch results are rejected as in the existing Media_Draw path.

Required tests once built. Contract tests in tests/document_host_contracts use fake loaders and fake element procs to check the fallback text, one load per key, release on frame change, release on destroy and unknown element placeholder.

## Marked range composition

The Rust DocumentViewPart in interaction.rs is read-only. It returns no marked range and treats replace_text_in_range, replace_and_mark_text_in_range and unmark_text as no-ops. No editable composition exists in the original, so this is not a gap and needs no owner.
