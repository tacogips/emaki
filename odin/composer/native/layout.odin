#+build darwin
package composer_native

// Equal history and input panes are the normal attached layout. A successful
// configure_routing replaces them with the host's committed scene. See
// ../pane-design.md.

import "core:math"
import composer ".."
import editor "../../editor"
import rich_commands "../../rich_commands"
import heightmap "../../heightmap"
import ui "../../../vendor/gekko/ui"
import win "../../../vendor/gekko/window"

@(private)
EQUAL_HISTORY_TARGET :: ui.ID(1)
@(private)
EQUAL_EDITOR_TARGET :: ui.ID(2)

// Publish the current content metrics to the equal panes. routing_hooks calls
// this on resize unless the host owns that hook, in which case the host calls it.
// Returns false for a detached adapter, an explicit scene or a stale revision.
update_layout :: proc(a: ^Adapter, metrics: win.Metrics) -> bool {
 if !apply_layout(a, metrics) {return false}
 repaint(a)
 return true
}

// The same update without a repaint request, for use while drawing.
@(private)
apply_layout :: proc(a: ^Adapter, metrics: win.Metrics) -> bool {
 if a == nil || a.controller == nil || a.scene != nil {return false}
 if metrics.revision < a.layout_revision {return false}
 a.layout_revision = metrics.revision
 a.layout_width, a.layout_height = metrics.width, metrics.height
 _, input, ok := sync_panes(a)
 if ok && a.editor_scroll_y > 0 {
  if content, measured := input_content_height(a, input.w); measured {
   a.editor_content_height = content
   a.editor_scroll_y = clamp(a.editor_scroll_y, 0, input_scroll_limit(content, input.h, true))
  }
 }
 return true
}

// Both panes keep fractional points and share one edge at half the height.
@(private)
equal_panes :: proc(width, height: f64) -> (history, input: Pane, ok: bool) {
 if !(width > 0) || !(height > 0) || math.is_inf_f64(width) || math.is_inf_f64(height) {return {}, {}, false}
 half := height / 2
 return {0, 0, width, half}, {0, half, width, height - half}, true
}

// Snap the shared edge to a whole drawable row. A spare row goes to the input.
// Only backgrounds and clips use these; text origins and limits stay fractional.
@(private)
raster_panes :: proc(history, input: Pane, logical_height: f64, pixel_height: int) -> (Pane, Pane) {
 edge := f64(pixel_height / 2) * logical_height / f64(pixel_height)
 h, e := history, input
 h.h = edge
 e.y, e.h = edge, logical_height - edge
 return h, e
}

// The equal layout scrolls against the inset viewport. An explicit scene keeps
// the whole pane height.
@(private)
input_scroll_limit :: proc(content, pane_height: f64, equal: bool) -> f64 {
 viewport := max(0, pane_height - 2 * PANE_PAD) if equal else pane_height
 return max(0, content - viewport)
}

// Current input content height at the given pane width.
@(private)
input_content_height :: proc(a: ^Adapter, pane_width: f64) -> (f64, bool) {
 c := a.controller
 if composer.controller_mode(c) == .Code {
  return f64(heightmap.total_height(editor.engine_heightmap(&c.engines[c.engine_index]))), true
 }
 width := i32(pane_width - 2 * PANE_PAD)
 if width <= 0 {return 0, false}
 o := &c.riches[c.rich_index]
 preview: rich_commands.Rich_Commands
 defer rich_commands.destroy(&preview)
 if composer.controller_marked(c) {
  if !rich_preedit_preview(a, &preview) {return 0, false}
  o = &preview
 }
 _, total, ok := layout_rich(a, o, width, 1)
 return total, ok
}
