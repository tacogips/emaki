# Review, round 2: `odin/chart_view` replay, interaction, consumer tests, proofs, model

Scope: B3 (replay) and H1-H5, M1-M5, L1-L4 of `review.md` in `interaction/`,
`tests/consumer/`, `proofs/` and `chart.qnt`. B1, B2 and B4 (painter, example, render tests)
belong to the concurrent chart-metal workflow and were not touched, nor were root `*.odin`,
`example/`, `tests/render_consumer/`, `metal_notes/`, `review.md` or `mise.toml`.

## Verification status: nothing was compiled or run

The shell in the authoring session refused `odin`, `mise`, `python3` and compound `cd && ...`
commands, so all work was done with Read, Edit and Write and **every item below is
unverified**. The code was self-reviewed against the APIs it calls, but expect the coordinator's
first compile to surface typos or vet complaints (shadowing, unused). Nothing here was marked
passing on the basis of reading alone.

## Findings status

| Id | Status | Where |
| --- | --- | --- |
| B3 | Implemented, unrun | `replay/main.odin`, `replay/replay_test.odin` |
| H1 | Fixed, unrun | `Result.status`; `chart_dispatch` (`input.odin`); `dispatch_failure_test.odin` incl. transient sweep |
| H2 | Fixed, unrun | `chart_config` fills labels; round trip test |
| H3 | Fixed, unrun | `layout_changed` clamps offset; shrink-then-grow tests |
| H4 | Fixed, unrun | `chart_current_scene`; `Fail_Nth.transient`; `full_script` checks status; fixtures corrected by coordinator |
| H5 | Fixed, unrun | `gauge.odin`, `palette.odin`; non-finite tests |
| M1 | Fixed | `chart_legend_press` (used by the replay) |
| M2 | Implemented, unrun | `styles_test.odin` (pinned Rust vectors from the earlier palette comparison) |
| M3 | Implemented, unrun | `tooltip_test.odin` |
| M4 | Implemented with a documented reduction | `chart.qnt`: `mode`, `refreshVisOk`, `modeOk`, same-width resize identity; whole-point coordinates kept (half-point epsilons appear as 0/1, fractional offsets covered by consumer tests and Lean) |
| M5 | Fixed, unproved | `half_odd_witness`, `half_odd_range`, `half_repin_witness`; needs `raven lean prove/audit` |
| L1 | Fixed | `start_capture(c, raw.x, ...)` |
| L2 | Partly | `Viewport` private. `Data` deliberately stays public: the concurrent painter and consumer tests reach `Chart.data`; changing it would break them. Revisit after the painter lands |
| L3 | Fixed | nil / not-ready guards on all setters; negative `bounds.height` rejected |
| L4 | Fixed | `grow`/`ensure_len` return `Status` (`.Overflow` vs `.Allocation_Failed`); overflow-safe `chart_text` |

## Replay design (B3)

- Fresh `Chart` per trace; nothing from the expected state initializes or repairs it. Decoded:
  `op` and `inp`; on the init row only the model's random choice from `st` (n, w, labels, mode)
  because it configures the fixture and cannot be derived otherwise.
- All 13 ops mapped to public procedures; dispatch must return `status == Ok`; `chart_prepare`
  runs after every step and must succeed.
- Compared at init and every step: `op`, every `st` and `pre` field (labels, vis, offset, pin,
  hover, all capture fields, legend press, travel, mode), ordered `effs`, `cons`. Diagnostics are
  `st.hov.idx`, `pre.off`, `effs[0].b`, `cons` with expected and actual.
- Independent invariants checked on the actual chart. Observations that are not whole points
  become diffs.
- Rejections: unknown or missing ops and fields, wrong types (`Decode`); out-of-range or unused
  non-reset inputs, bad init choice, init mid-trace (`Action_Rejected`).
- Known limitation: the fixture `mode` read back from the chart is the fixture the replay
  installed, so it proves the chart keeps it, not that production derives it.

## Commands for the coordinator (none were run)

Run from the repo root, in the foreground, one at a time. Generated files go under `.raven`;
`out=$HOME/.builds/odin/emaki/chart_view`.

```
mkdir -p "$out" .raven/chart_view
python3 .agents/skills/odin-package-design/deps.py odin/chart_view/interaction   # see the skill for the exact invocation
python3 .agents/skills/odin-package-design/deps.py odin/chart_view/replay        # must not reach vendor/gekko
.raven/raven lean prove odin/chart_view/proofs/Chart.lean
.raven/raven lean audit odin/chart_view/proofs/Chart.lean
.raven/raven quint check odin/chart_view/chart.qnt
quint run odin/chart_view/chart.qnt --main chart --invariant=safe --max-samples=1000 --max-steps=60 --seed=12345
mkdir -p .raven/chart_view/itf
quint test odin/chart_view/chart.qnt --main chart --match '_run$' --backend typescript --seed=12345 --out-itf=.raven/chart_view/itf/{test}.itf.json
odin test odin/chart_view/interaction -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:"$out/interaction_test"
odin test odin/chart_view/tests/consumer -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:"$out/consumer_test"
odin test odin/chart_view/replay -vet -vet-packages:main -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:"$out/replay_test"
odin build odin/chart_view/replay -vet -vet-packages:main -out:"$out/replay"
for f in .raven/chart_view/itf/*.itf.json; do "$out/replay" "$f" || break; done
RAVEN_RUNNER="$out/replay" .raven/raven quint test odin/chart_view/chart.qnt safe 100 60 12345
```

Also run the three `odin test` lines with `-o:speed` (optimized mode) as `mise run test` does. The
named-run loop in `mise.toml` lists only the original seven runs; the coordinator should add
`whole_run none_run resize_run` there and the replay build/test/random-trace lines to the
chart tasks (not edited here by instruction). The exact file names `quint test --out-itf`
produces and the `RAVEN_RUNNER` convention may differ from the lines above; follow
`odin/strip_window` as the working precedent.

## Risks to check first

1. Compile errors in all new files (nothing has been compiled), especially `replay/*.odin` and the
   three new consumer test files.
2. Replay/production divergences the model may expose, to be triaged as model or code bugs:
   legend rectangles (`[45i, 45i+33] x [186, 202]` assumes the legend sits 6 points below
   the 180 high chart with 16 point rows), hover keep-region with the fixture tooltip, wheel
   in the panel for modes 0/1/2, and the same-width resize identity.
3. `quint test --match '_run$'` now runs 10 tests; `safe` gained `modeOk` and `refreshVisOk`.
4. `proofs/Chart.lean` additions use `range_iff` with explicit arguments and may need adjusting.
