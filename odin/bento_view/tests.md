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
input consumption. Six mutations cover hover, observation flags, pointer
presence, scroll limits and retired-frame counts. A second simulation runs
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

The native example drives nine interaction checks, including a drag, hiding
and restoring a panel, and resizing. It checks that every submitted frame
retires and the window closes exactly once. A passing smoke run covers a
scripted sequence on the current Mac. It does not measure frame latency.
