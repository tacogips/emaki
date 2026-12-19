# Composing a measured Document pane

The workspace paints Document through the strip Canvas in an existing render pass.
Selection and painting must use the same shaped lines. The strip may have two
frames in flight, each with its own completion ticket.

## Why the surface exposes a borrowed view

At Emaki revision `1288aa4`, `strip_window.canvas_text` accepted a string, size,
color and pen coordinates. It could not accept measured glyphs or the selection
spans of a published document. Shaping substrings again would introduce a second
source of line breaks and hit positions.

The standalone `document_host/native.surface_encode_published` accepted a
`Target` and clear color. Its `encode_draw_panels` reserves the surface's
single draw record. A second call before retirement returns `.Busy` when
`d.sequence != 0`. It cannot append a published row to an existing strip
encoder with the pane's translated origin and clip.

The missing operation was synchronous access to the current published panel
views. Both paths now call `surface_published_panels`. Document uses
`canvas_custom` and `rich_paint` to draw those views in strip order. It moves
the clip independently of the text origin, and never stores borrowed rows
across input, layout or destruction. Each retained painter frame follows the
strip slot's own completion or discard. The workspace article uses styled
text. Media still requires the native media provider.

## Reproduction and checks

Run `mise run test:workspace-host` on macOS. The following tests exercise
different parts of the contract.

- `document_measured_selection` lays out a heading with W, i, Japanese text and
  an emoji. It measures unequal letter advances, selects from the published
  stops, rejects an expired view and checks reflow after a resize.
- `physical_capacity_and_ledger_pressure` holds two Document and Rich submissions
  outstanding, then checks deferral, release and retry. It also injects a failed
  reservation after the Document operation was recorded.
- `all_panes` renders the five panes through the Metal consumer at 1× and 2×.
