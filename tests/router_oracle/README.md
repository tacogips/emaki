# Diagram route comparison

Run `mise run parity:router` to compare 1,024 Odin card routes across all 16
ordered port pairs with the original Rust answers in `recorded/`.
The check compares ports, rectangles and point counts exactly, then compares
route coordinates, directions, label positions and bounds within 1e-9.
`recorded/recorded.json` records the provenance. The check also changes one
recorded coordinate in memory and requires a diagnostic naming the route.
