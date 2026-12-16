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

## Image ownership

The Quint cache assigns each published image a positive generation. Each
of the two rows and the single retirement slot can hold one generation.
The union of live, retired and released generations must cover the issued
range exactly. Set cardinalities must agree with creation, retirement and
destruction counts. A warm hit leaves all data unchanged, even with an
allocation failure armed.

The replay build defines `TERMINAL_TRACK_IMAGES`. Its per-view observer
numbers actual publications and follows opaque texture identities through
retirement and destruction. It drops the address association once Gekko
clears the sprite. A recycled address receives a new number. Ordinary builds
omit the callbacks. The observer checks sprite ownership, not the timing
of physical GPU memory reclamation.

See [tests.md](tests.md) for verification scope and outstanding review.
