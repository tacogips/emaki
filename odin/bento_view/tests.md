# Bento view verification

Run `mise run verify:bento-view` from the repository root. The default
`mise run test` also includes this task. Inputs and outputs for each verification
run are isolated under `.raven/bento-view.*`. The interactive window is a
separate task, `mise run smoke:bento-view`.

## Geometry

`interaction/geom_diff_test.odin` compares every pixel of a rectangular target
against an independent two-dimensional oracle. A visible horizontal interval
can still be completely outside the vertical bounds.

- Pixel-center predicate `x0 <= (i+0.5)/scale < x1` is evaluated per pixel and compared with
  `device_box` over dyadic edges (negative, exact halves, beyond the target) at scales 1 and 2,
  both axes. This is mutation-sensitive to a wrong rounding rule, doubled scale or missing clamp.
- Empty, negative, zero-target, off-target and sub-pixel-sliver rectangles are rejected.
- Adjacent clips meet at one pixel edge with no overlap.
- `scroll_clamp` bounds, short content and idempotence.

Dyadic edges are used so `a + (b - a) == b` exactly in f32. Edges such as 0.24 are not covered
by this oracle (the f32 sum may differ from `b`).

## Interaction and lifetime

The model uses three panels, symbolic targets, a fixed text measurer and one
outstanding frame. It models scroll extent using the visible panel count.
The grid suite owns ordering after a drop. The view replay independently
tracks when order and hover become unknown so trace edits cannot disable
comparison. Directed regressions cover pointer release outside a card, wheel
cancellation, focus loss and hiding a panel at the end of a scrolled view.

The Rust Quint simulator produces 13 directed traces and 100 seeded random
traces of up to 60 steps. Replay checks production state, effect lists and
input consumption. Twelve mutations include altered initial and intermediate
states, hover observations, focus order, retired-frame counts, missing
effects and unexpected fields. A second simulation runs
1,000 samples with seed 12345. The Lean proofs cover integer pixel geometry,
scroll clamping and frame lifetime. Float rounding, callbacks and GPU behavior
are checked separately.

## Metal

The render consumer reads back a private Metal target through a blit.
It checks 1× and 2× rendering, theme colors, clipping and transparency.
The warm-frame test uses a fresh render target for each frame. It requires four
reuses without painter heap calls, buffer creation or uploads, then requires
a rebuild and a changed pixel after selection changes. Counters cover painter
work only. The host, driver and readback fixture can allocate separately.

The pending-frame test encodes a view with a Japanese title, replaces its
content before submission and tries to prepare a second frame. The painter
must report Busy and preserve the original generation. At 1× and 2×, every
byte of that first frame must match a reference readback. The next frame
must show the replacement despite an unchanged host content revision.

The native example drives 18 interaction checks, including a drag, hiding
and restoring a panel, and resizing. It checks that every submitted frame
retires and the window closes exactly once. A passing smoke run covers a
scripted sequence on the current Mac. It does not measure frame latency.

## Review round 2 additions

- `interaction/regression_test.odin`: empty bounds for all icons and the spinner, in-panel chip
  effect ids, focus repair across `view_update` (next, then previous surviving key), distinct-id
  restore chips, hiding a panel moving focus to its restore chip, `Leave` redraw and stamp,
  viewport-intersected clip rectangles, layout published in the same dispatch as a drag cancel.
- `painter_test.odin`: allocation-failure sweeps through `painter_init` and `painter_prepare`
  (fail-closed, idle afterwards, usable afterwards), the instance bound (`.Limit`), zero heap calls
  and buffer creations over 1,000 warm rebuilds, equal instance counts for 10 and 300 cards with
  more skipped cards. The same test prints measured median and p95 CPU prepare times; they are
  not asserted.
- `example/adapter_test.odin`: key code mapping, ignored keys, exact wheel sign, toolbar and
  in-panel controls changing host state, disabled click, in-panel chip never hides a panel,
  toolbar chip remove/add with focus counterpart, all-hidden restore, initial paired rows.
- `tests/consumer`: wheel sign is exact (16 points a nonprecise line, raw precise delta).
- `check.py`: `odin test` runs on all six packages, `otool -L` is checked for the replay runner
  (no GPU or text frameworks) and the example, and the tamper set covers initial, middle and
  final states, `cons`, `stat`, `effs` and an extra field.

The native smoke passed 18 checks in debug and optimized builds with Metal
validation enabled. Each run retired all submissions and closed once.
The icon atlas test uses two ink landmarks and one negative-space probe per
symbol, with contrast relative to the foreground and surface of each theme.
At both scales it also compares all 210 pairs to detect duplicated glyphs.
The masks sample silhouettes. They do not check every edge of each stroke.

Painter lifetime and failure paths live in `painter_life_test.odin`: public lifetime
transitions (observe, complete, timeout, undrained close), protocol faults, invalid attachment
and argument rejection, CoreText `Measure_Failed` unwind and retry, and sprite LRU eviction
with the pinned working-set limit. `tests/render_consumer/cost_test.odin` runs 1,000 warmed
paints of a `bi.View` with changing hover and spinner phase through `painter_prepare` and
`painter_encode_pass`, counting the supplied, context and temp allocators separately (the
wrappers capture the real allocators once and restore them after each loop) and asserting zero
warm churn. It prints hardware, mode, counts and median/p95 for prepare and encode.

`tests/render_consumer/visual_test.odin` adds native readback at 1x and 2x in both themes for:
grip dots (idle and hovered), toggle knob ends (40x22 and 30x17, on and off), sidebar fill
(expanded and collapsed), badges (icon, text, both, neither), selected versus idle border and
hover, icon-label versus icon-only ink, stat tile with and without detail, standalone header,
opaque tooltip over a translucent tile, two spinner phases, clipped text with an unclipped
twin, and a real `bi.View` drag (skeleton bars, floating chip, layering over the toolbar,
exact restoration after cancel). `test_oracle_rejects_omitted_and_swapped` shows that an
omitted, swapped or wrong-theme render fails the same probes.

## Window growth during smoke

A window manager expanded the initial 560 × 560 window to 628 × 721 points
at 2× scale between Boot and Wheel. The 619-point viewport then covered
the entire demo and correctly clamped both wheel directions to zero.
The smoke catalog now uses a 4096-point final card on load and every
content update. Normal interactive windows retain the original heights.

The adapter regression loads the two catalogs at the observed dimensions,
refreshes the counters, toggles the spinner, and checks that two downward
lines move the smoke viewport by 32 points. Reloading the normal catalog
restores a zero scroll range. The live check still requires the wheel
movement and a real resize with a completed frame. On macOS the optimized
run with Metal validation passed all 18 checks, completed 21 of 21 submitted
frames, reported zero GPU failures and closed once. Frame counts may vary.
