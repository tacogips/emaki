# Native integration contract

Design only. Independent approval precedes implementation. All acceptance
checks remain open. A consumer must use the exact value, identity and live
generation admitted by its owner. Reject stale or unverifiable work before
publication. Retire each owned resource once, including on failure.

## Color and catalog

Merge both numerical changes into `color.odin`. Keep straight RGBA for
paint. Require finite f32 channels in [0, 1] or return `.Invalid_Color`
and zero HSLA. Follow [the color contract](color-contract.md) in f64.
For grey return zero hue and saturation. Otherwise divide chroma by the
sum of extrema below or at the midpoint and by the sum of their distances
from one above it. Derive upper lightness from that latter sum. Both
denominators bound chroma even when output lightness rounds to an endpoint.
Wrap negative turns, narrow, then map a rounded one to zero. Bound final
saturation. Require finite f32 H in [0, 1), S and L in [0, 1] and unchanged
alpha bits including negative zero.

Keep both sets of named public tests. Check every channel against NaN,
infinities and adjacent invalid values, transparent RGB, all six sectors,
subnormals, near white and both exact red wraps plus the decimal blue sweep.
Resolve one merged fixture discrepancy before acceptance. For u = 2⁻²⁴
and RGB (½, ½ + u, ½), S = u/(1 − u). Its increment over u exceeds
half an ulp of u, so require exact bits `0x33800001` in place of
`0x33800000`. Keep the exact comparison and L = ½.

Run the separate immutable 517-row oracle on actual output. Check status,
ranges and alpha on every row. On 512 grid rows require circular H and
absolute S and L errors ≤ 10⁻⁶. Only the 72 historical S overshoots
(66 small and six larger) compare against exactly one and require exactly
one back. Never adjust candidate output or dispatch by row. Report the
last five HSL triples separately and enforce the mathematical endpoint
and wrap literals in public tests. No color proof or GPUI bit parity claim.

Update `implementation.md` with these limits and paint evidence while
retaining current numeric matching, width ranking, failure history and
open native gaps. Remove obsolete claims about symbolic lookup alone.

## Layout to paint

Keep typography slot, span, size and italic resolution and catalog family
order. Preserve fractional clamped weights and refuse nonfinite native
requests. Check `Native_Face` cache candidates through cold and warm builds.
`rich_layout` must allocate, finalize and free one parallel detail per
actual CTRun face including fallback. Preserve existing view fields and
glyph indices. Borrow both slices for the plan lifetime. Roll back together.

Trace `ensure_font` into `font_resolve`. Only absent details allow legacy
name and size lookup. Reject malformed or mismatched identities even on
cache hits. Compare slant, native weight and effective axis coordinates
through bounds, glyph cache and ink. Require real CoreText and offscreen
1× and 2× readback for 500 and 600, static faces, overrides and fallback.
Exercise equal-name distinct coordinates in both orders and return to the
first face. Record unavailable native collisions, other variable families
and unforced native failures as gaps. Lean selection and paint lemmas and
bounded Quint replay cannot establish native identity or pixels.

## Viewer dispatch

`viewer_blocks` owns lease decisions. The native block owner copies opaque
image keys and bytes with its allocator. Bind to host lifetime and source
epoch, reject changed assets after prepare and pin through abandonment or
submission and terminal settlement. Reject stale publication, duplicate
settlement, wrap and busy close. Check lease proofs and replay against real
PNG readback, warm reuse, corrupt and missing fallback, failed draw discard,
source replacement in flight and teardown.

`surface_media_draw` must restore the outer draw on every return. Preserve
preview precedence, selection, clipping and the existing borrowed
`Block_Request.target` used by `document_pdf.custom_draw`. The merged
comment claiming that field is absent needs correction. Providers share
one user pointer. Test conflicting installation without overwriting or
clearing another owner. Drive the real Surface with image, video and PDF
routes in their supported configurations, checking target, context and
settlement after refusal and teardown. Add a native dispatch regression
where coverage stops at a helper. Simultaneous independent contexts,
decoded video composition, posters, canvas and PDF ownership in the image
adapter, capacity stress and allocation sweeps remain open.

## Host fixtures

* Drive the registered diagram callback through tool and shape changes,
  both connector routes, flips, history, zoom and fit. Reject stale,
  nested, closed and read-only edits. Require one epoch and total count
  notification per committed reload and none on failure. Check diamond
  pixels. Native menu consumption, recoverable open, captured stderr and
  the nonzero fill proof remain open.
* Exercise file editor save tickets on private files through consent,
  identity change, cancellation, reentry, close, replay and write faults.
  Only a verified save advances the captured baseline. Preserve newer
  edits and history and block unsafe retries after uncertain replacement.
  Pair Lean decisions and Quint replay with disk and session observations.
* Drive Code Hop over visible rows with revision changes, invalid UTF-8,
  repeat, extra modifiers, Escape, blur, offscreen cancellation and Vim
  precedence. Only valid live labels move selection without edits.
  Command-Enter submits without newline. Strip Command-J routing, marked
  text and visible labels remain open.

## Acceptance record

Riela must check every transferred file and named test, unchanged checked
inventory lines, explicit open mappings, automatic merges, source snapshots,
package compilation, proofs, traces and mutation failures. Preserve existing
proofs, fixtures, task definitions and pins. Require the separate color gate
and all six release tasks `test:diagram-window`, `verify:file-editor`,
`verify:font-catalog`, `test:workspace-host`, `test:rich-paint` and
`verify:viewer-blocks`. Record complete log paths and final exit statuses.
Missing evidence or skipped fixtures stay open through independent review.
