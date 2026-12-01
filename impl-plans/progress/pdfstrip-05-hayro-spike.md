# pdfstrip-05 progress

Implementation complete for the spike, with the S1 fallback below. Independent review remains pending.
## Spike Record

- S1 — unresolved: `s1_interpret_fixtures` checks actual Alpha and first A outline bounds within 1% after CropBox and rotation, exact 日本語, three missing Unicode mappings and three image placements within 1% using clip bounding rectangles. Japanese outline bounds are font-fallback dependent and not established. Fallback: plan 08 uses positioned glyph metrics for boxes and validates overlays; never infer reliable text from unmapped glyphs. Hayro may infer Unicode for some Adobe-Japan1 CIDs even without ToUnicode.
- S2 — confirmed: `s2_pdf_send_sync` compiles with `Pdf: Send + Sync`; shared parsed PDF is viable.
- S3 — confirmed: `s3_white_raster_and_dimension_clamp` rendered both 8192 and 70000 requested edges to 8192×8192 and checked every alpha byte is 255. The prototype caps requests before rendering.
- S4 — confirmed: `s4_cancellation_at_job_boundaries` verifies pre-cancel avoids rendering and cancellation after parse or after rendering discards an actual raster. Hayro is not interrupted mid-render.
- S5 — confirmed headless: `s5_scripted_scroll_zoom_and_close_records_bounded_residency` records 281 samples, atlas maximum 24 and 140 unique painted evictions. Native observation: not observed. Fallback: retain recorder-based cache tests and verify `Window::drop_image` delivery in a native run.
- S6 — confirmed headless: `grid_hit_and_fit` and `browse_and_select_routing` exercise 120px grid, aspect fitting, gaps, Browse activation, Enter, Select capture and Escape. Native observation: not observed. Fallback: exercise interactions in the plan 12/15 native demo.

Verification: continuation package checks exit 0; scoped nextest 7/7 passed; workspace `mise run verify` 183/183 passed. Complete logs in `tmp/pdfstrip-20261130/pdfstrip-05-hayro-spike/`.
