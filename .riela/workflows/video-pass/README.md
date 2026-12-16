# Ordered rich media composition on macOS

Read AGENTS.md and Odin package design, coding and Raven skills. Read the reviewed
odin/editor_video/design.md for the host contract. Work in odin/video_pass,
odin/video_source and odin/rich_paint only. Do not modify the editor_video host,
workflow, submodules, dependency policy or existing assertions. No git operations,
network, live media, compatibility wrappers for Rust, raw Metal or platform GPU imports.
The Gekko 381670f public API and its pass/readback example are available in
vendor/gekko/pixel_buffer. Design for the real APIs as implemented. Verify lazy
rejection, status latching and ownership in scoped_pass.odin and pool.odin.

Deliver a runnable production adapter for one prepared rich panel on a shared
Gekko encoder. Share planning and ledger logic with rich_paint.encode_panel.
Preserve the existing offscreen API. Provide an opt-in host entry and consumer
that composes real rich text, quads, video and arbitrary non-video Media_Provider
callbacks in the original span order. This must be directly usable at the
rich_editor.encode_frame boundary after the parallel host merges. Include the
precise integration recipe. Do not duplicate layout, shader or playback logic.

Preflight and acquire each selected display outside with_pass. Carry stable
bounded tokens, snapshot identity and lease ownership. Never acquire, cancel,
poll, destroy or call legacy draw while the pass is open. No new encoder in
a paint callback. Schedule paint_in_pass and draw_region_in_pass as siblings
from the body, including a matte before and controls after video. Never cover
a later sibling with a deferred overlay. Preserve default viewport and intersect
all clips with the correct parent. Verify real sprite and glyph clips, reverse
overlap and fallback. Keep late or replaced results inert and retain resources
until terminal completion or definite discard. Reconcile unused tokens on every
exit, including a failure before body entry or after only one issued sibling.
Enforce checked generations, exact renderer and command ownership, no stack
borrows after return, no extra frame copies or per-frame file opens. Preserve
legacy video_region and painter behavior and original mutation controls.

Test with generated offline fixtures and AVFoundation plus actual Gekko pixel
readback under Metal validation. Compare every pixel with an independent oracle,
require exactly one encoder per composition, no retain for skips, one retain per
issued ticket, no leaks or premature releases and bounded allocations. Exercise
offscreen commit, completion, rejection, reentry, stale, skip and definite
abandonment. Do not assert unmeasured performance improvements.

Design and independent review precede implementation. Use .raven/raven from mise run build:port-raven, Lean proofs with dependency audit and matching vectors in both Odin builds. Model lifecycle and capacity in Quint on Rust backend with directed and seeded random replay against production decisions. Exercise valid baseline, precisely rejected mutants and restored controls. Test debug and speed with explicit counts, memory tracking, dependency closure and actual editor consumer checks. Fail on native diagnostics, skipped or inconclusive checks, leaks and stale evidence.

Implement odin/video_pass/check.py. Only the verify node publishes integrated evidence. Require fresh absolute empty EMAKI_VIDEO_PASS_EVIDENCE under .raven without symlinks. Record input fingerprints, tools, commands, seeds, outputs and statuses. Publish manifest.json atomically after full success only with complete true, failures and skipped empty arrays, stages mapping exactly lean vectors quint replay debug speed deps native mutations editor to distinct fresh nonempty relative logs. Inspect .raven/video-pass-check.log and prior reports on retries. Review actual fresh evidence and unchanged video-region and rich-editor regressions before approval.
