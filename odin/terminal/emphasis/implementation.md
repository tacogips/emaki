# Terminal row emphasis

This integration candidate combines the reviewed media playback branch and
Gekko 0582489. The original design and design review refer to the earlier
Gekko pin. The implementation review records a rejection of the prior
snapshot. This revision still requires independent approval.

The terminal resolves pen colors, selection, visibility and ANSI attributes.
Only the Gekko text package synthesizes bold and slanted glyphs. A row uses
one shaped line. The row cache examines its pieces before reserving space
for either color records or emphasis records. Layout allocation failure
releases partially initialized buffers. A failed frame cannot publish draws.

The view counts rasterization by route and counts upload attempts separately
from successful sprite creation. The external consumer opens a focused
session, shapes the prompt, inserts Japanese text and an emoji, and checks
row refresh and reuse before destroying the view and session.

See [tests.md](tests.md) for scope. The current replay still counts image
owners. It does not prove generation identity or individual texture release.
Those review findings remain open.
