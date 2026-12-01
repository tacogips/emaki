# pdfstrip-02-lean-strip-oracle

- **planId**: `pdfstrip-02-lean-strip-oracle` · **planPath**: `impl-plans/active/pdfstrip-02-lean-strip-oracle.md` · **Wave** 1 · **dependsOn**: none
- **Design**: design-carousel-strip.md §4 (Lean extension + `strip` oracle), §6.5 (Overview-exit fixture); design-pdf-viewer.md §14 (`pageview` oracle). Common protocol: `pdfstrip-00-index.md`.

## Intent & Context
Lean-first rule: the full strip reducer is modelled and proved in Lean **before** the Rust port in plan 04. This plan also adds the two oracle subcommands, `strip` and `pageview`, that plans 03 and 04 compare against. The oracle line grammars below are a **contract** with plans 03 and 04. Implement them exactly as written and document them in a comment next to each Lean handler.

## Non-goals
- Do not change any existing definition or theorem in `CarouselStrip.lean`.
- Do not change `PageView.lean`.
- Do not touch any other oracle family.
- No Rust code.

## File-level changes
1. `proofs/Emaki/CarouselStrip.lean`. Append the following sections; existing content stays unchanged.
   - `def widthPresets : List WidthSpec := [.proportion 1 3, .proportion 1 2, .proportion 2 3, .proportion 1 1]`
   - The operations `closePane`, `focusColumn`, `focusPaneStep (delta : Int)`, `cycleWidthPreset`, `toggleMaximize`, `setCenterMode`, `toggleOverview (zoomPct)`, `setCameraX (x viewportW)` and `openAdjacent (p w)`, with exactly the semantics in design-carousel-strip §4:
     - `closePane`: erase from the **first** column containing `p`; `activePane := min (active - [removedIdx < active]) (len-1)`; drop an emptied column; repair focus by decrementing when the removed index < focused, or when focused == removed and it was the last column, then clamp; 0 when empty.
     - `cycleWidthPreset`: matches by cross-multiplication `num*den' = num'*den` (and `den ≠ 0`); `(k+1) % 4`, else preset 0; clears `maximized`.
     - `toggleOverview`: `normal → overview (min 100 (max 20 z))`, `overview → normal`.
     - `setCameraX`: `min x (stripWidth … - viewportW)`.
   - `inductive StripCommand` with constructors `insertColumnAfter (p) (w)`, `closePane (p)`, `focusStep (d : Int)`, `focusColumn (i)`, `focusPaneStep (d : Int)`, `swapColumns (right : Bool)`, `cycleWidthPreset`, `toggleMaximize`, `consumeRightIntoFocused`, `expelActiveFromFocused`, `setCenterMode (m)`, `toggleOverview (z)`, `setCameraX (x)`, `openAdjacent (p) (w)`.
   - `def recenter (st) (vw) : StripState`. When there are columns, it sets `cameraX := targetCameraX st.centerMode (colLeft st.columns vw st.minColW st.gap st.focusedCol) (colRight … st.focusedCol) vw st.cameraX`.
   - `def step (st) (cmd) (vw) : StripState`: apply the operation, then `recenter` for every command except `setCameraX` and `toggleOverview`.
   - Theorems (required names): `closePane_wf`, `focusColumn_wf`, `focusPaneStep_wf`, `cycleWidthPreset_wf`, `toggleMaximize_wf`, `setCenterMode_wf`, `toggleOverview_wf`, `setCameraX_wf`, `openAdjacent_wf`, `recenter_wf`, `step_wf : st.Wf → (step st cmd vw).Wf`, and `step_focused_visible`.
     - `step_focused_visible`: for `cmd` other than `setCameraX`/`toggleOverview`, let `s' := step st cmd vw`. If `s'.columns ≠ []` and `colRight − colLeft ≤ vw` at `s'.focusedCol`, then `s'.cameraX ≤ colLeft ∧ colRight ≤ s'.cameraX + vw`. Derive it from the existing `targetCameraX_*_visible` theorems plus `colLeft ≤ colRight`.
   - Update the module doc header to list the new theorems.
2. `proofs/Main.lean`: add `runStrip` and `runPageview` with `runLines`, and register `| ["strip"] => …` and `| ["pageview"] => …` in `main`. Imitate `runLasso` (`proofs/Main.lean:runLasso`) for token parsing with `String.toNat!`.

## Oracle grammar (contract; all tokens are space-separated naturals)
- **pageview**: input `x0 y0 x1 y1 w h`, output `px0 py0 px1 py1`, computed with `PageView.NormRect.toPx`.
- **strip** input: `vw gap minW cm ncols <col>*ncols focused cam mt zoom ncmds <cmd>*ncmds`.
  - `cm`: 0 never, 1 always, 2 onOverflow.
  - `mt`: 0 normal (zoom ignored), 1 overview with `zoom`.
  - `<col>` = `np p1..pnp active wt a b mx`, where `wt` 0 means `proportion a b` and 1 means `fixed a` (b is ignored), and `mx` 0/1 is maximized.
  - `<cmd>` = exactly 5 tokens `op x y z w`:
    - 0 insert(pane=x, width=(wt=y, a=z, b=w))
    - 1 closePane(x)
    - 2 focusStep(Int x − Int y)
    - 3 focusColumn(x)
    - 4 focusPaneStep(Int x − Int y)
    - 5 swap(right = x≠0)
    - 6 cycleWidthPreset
    - 7 toggleMaximize
    - 8 consume
    - 9 expel
    - 10 setCenterMode(cm=x)
    - 11 toggleOverview(zoom=x)
    - 12 setCameraX(x)
    - 13 openAdjacent(pane=x, width=(y,z,w))
    - Unused tokens are 0. An unknown op is a no-op.
- **strip** output: one line per input line. It holds one dump per command **after** each `step`, joined by ` ; `. Each dump is `F C CM MT Z N <col>*N V K <idx>*K`:
  - `F`/`C`: focusedCol and cameraX.
  - `CM`/`MT`/`Z`: encoded as on input (`Z` = 0 when normal).
  - `<col>`: encoded as on input.
  - `V`: the literal letter V.
  - `K` and `<idx>`: `visibleColumns cols vw minW gap C (C+vw)`.
- A malformed line outputs an empty line, so the line count stays in sync (as in `runLasso`'s fallback).

## Pitfalls
- No `sorry`, `admit`, `native_decide` or custom `axiom`. `formal:verify` greps for them.
- Do **not** use `decide` on large concrete states.
- Keep proofs structural, following the style of `consumeRightIntoFocused_wf`.
- Int deltas must come from two Nats, because the grammar has no negative tokens.
- `step` must not recenter for `toggleOverview`/`setCameraX`. Plan 04's Overview-exit regression depends on this.

## Acceptance Criteria
1. `mise run formal:verify` exits 0. The build includes the oracle, and the grep finds no placeholder.
2. `printf '0 0 10000 10000 120 160\n' | proofs/.lake/build/bin/oracle pageview` prints `0 0 120 160`.
3. The Overview-exit fixture gives `C = 600` in the last dump of its output, and column 2 appears in that dump's `V` list:
   - input: `vw=1200 gap=0 minW=1 cm=0`, three columns `Fixed(600)` with panes 1, 2, 3, `focused=0 cam=0 mt=0`
   - commands: `toggleOverview 45`, `toggleOverview 45`, `focusColumn 2`
   - Record the exact input line and output in the progress log.
4. All theorem names listed above exist (`rg -n 'theorem (closePane_wf|…|step_focused_visible)' proofs/Emaki/CarouselStrip.lean` shows 12 hits).

## Verification
- `mise run formal:verify` → exit 0. Keep the full log in the progress log, tail included.
- The two `printf … | proofs/.lake/build/bin/oracle …` probes above → their outputs are recorded.

## Progress log
`impl-plans/progress/pdfstrip-02-lean-strip-oracle.md`

## Implementation status

Implementation complete: reducer, preservation and visibility proofs, both oracle handlers, and required fixtures are verified. Independent review and workflow finalization remain pending; see the plan-local progress log.
