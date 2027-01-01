

# Source editor geometry

The host chooses line numbers with `Config.line_numbers`. The text viewport
reserves two points at its left for the bar caret. The surrounding clip begins
at the text edge, beyond the gutter. Horizontal extent comes from
`rich_layout.row_extent` so the width includes visual glyph advances.
`verify:pipe-tables` checks gutter choice, the clip seam and scroll geometry.

