# richtext-p03-rich-store progress

Status: incomplete. Dependency p01 admitted by the dispatch acceptedPlanIds. The plan aligns with design revision 7. Public data and host specification types are implemented in `src/rich/types.ts`; store, history adapter, and store tests remain outstanding.

| Design §11 store case | Test name | Status |
| --- | --- | --- |
| Inline, elements RT-D01, undo/redo RT-D02, load, blocks RT-D03, presentation mapping | Not yet implemented | Outstanding |

Evidence directory: `tmp/rich-text-20261125/richtext-p03-rich-store`. `edit-01-before.txt`, `edit-01-intent.txt`, `edit-01-after.txt` and `edit-01-after.sha256` record the source edit. `edit-02-before.txt` and `edit-02-intent.txt` record this log's creation; its hash is in `edit-02-after.sha256`.

Current-tree checks: `npx vitest run test/rich/store.test.ts` exit 1 (no test file); `npx tsc --noEmit` exit 0; `npx vitest run test/boundary.test.ts` exit 0 (4 tests). Complete logs are `store-current.log`, `tsc-current.log`, and `boundary-current.log` in the evidence directory. These checks ran on the shared working tree.

Completion requires implementing the C8 store, revision 7 history adapter, all named cases and their mapping table, and rerunning all required checks. Formal reviews and downstream integrations follow implementation.

## Continuation: history adapter

Implemented `src/rich/history-adapter.ts`: event ownership registration, post-undo coordinate mapping for registered effects, grouping mapping for fresh effects, and rejection of unsupported layouts. It accepts CodeMirror's valid selection-only history events. The adapter is not yet connected to a store; its snapshot mapping is supplied by the eventual store.

| Design §11 case | Current test | Status |
| --- | --- | --- |
| RT-D02 excluded insertion after deletion, adapter coordinate mapping | `rich history adapter > maps a stored inverse through an excluded insertion` | Partial adapter regression only; full formatting assertions outstanding |
| RT-D02 adapter pin | `rich history adapter > rejects an unsupported history layout` | Partial; all mapping call sites still require coverage |
| All other inline, RT-D01, RT-D02, load, RT-D03 and presentation cases | Not yet implemented | Outstanding |

Source hashes: see `edit-03-after.sha256` (history adapter), `edit-04-after.sha256` and `edit-05-before.sha256`/`edit-05-after.sha256` (test), plus prior `edit-01-after.sha256` (types). Intent and before/after snapshots are in the same evidence directory. Earlier test-file absence and intermediate TypeScript failures are superseded; complete logs remain in the evidence directory.

Current shared-tree checks: `npx vitest run test/rich/store.test.ts` exit 0, 2 tests; `npx tsc --noEmit` exit 0; `npx vitest run test/boundary.test.ts` exit 0, 4 tests. Complete logs: `store-final.log`, `tsc-final2.log`, `boundary-final2.log`. These checks do not establish completion: implement the C8 field, effects, mapping, conditional history restore, queries, load, invalidation and all named cases, connect and fully exercise the adapter, update the case table, and rerun all gates. Formal reviews and integration belong to downstream workflow steps.

## Continuation 1: store integration

Implemented C8 in `src/rich/store.ts`, including the revision-7 conditional restore and adapter integration. The old source document is associated privately with store-produced fields for block mapping and presentation mapping. Source edits and intentions are preserved in `store-agent-01-*` through `store-agent-03-*`, `tests-agent-*`, and `edit-07-*` through `edit-08-*` in the evidence directory. Initial integrated `store-cont1.log` exited 1 (56 passed, 2 failed): grouped restore produced adjacent equal spans. `edit-07-*` records their normalization within the combined restore region; `store-cont3.log` exits 0 (60 passed). The following table maps design §11 cases to named tests in `test/rich/store.test.ts` (parameterized names are abbreviated).

| Design §11 store case | Test name |
| --- | --- |
| Inline effects, queries, ordering and inclusivity | sets, splits, merges and removes ranges; maps inclusive and non-inclusive typing at the end |
| JSON values | freezes a deep copy and rejects non-JSON values; round trips a loaded null JSON value |
| Element identity, replacement, edge insertion | keeps adjacent equal images separate; replacing a placeholder; insertion at edge |
| Last element set and invalid element effects | the last element set at one position wins; rejects inline effects for elements and elements on ordinary text |
| Duplicate element load | load rejects duplicate element positions |
| Formatted deletion and mixed insert/format | deleting formatted text restores it; mixed insert-and-format undoes to plain a |
| Element deletion and original id | element deletion undo restores the same id |
| Excluded insertion and adapter mapping | excluded insertion after a recorded deletion; maps a stored inverse through an excluded insertion; uses the same post-undo descriptor as CodeMirror startSelection mapping |
| Excluded insertion with italic | excluded insertion with italic survives repeated undo and redo |
| Excluded join, write, clear | excluded join after a historical edit; excluded write over historical coverage; excluded color clear |
| Excluded surviving block clear | excluded block clear on a surviving line wins on repeated undo and redo |
| Recreated block lines | recreated whole line/true join restores list on repeated undo |
| Excluded prefix | excluded prefix on a surviving line retains its list |
| Grouped backspaces and excluded edit | grouped backspaces preserve partial bold; grouped then excluded insertion |
| Partial bold isolated, typing and no-touch | partial bold isolated deletion; maps inclusive and non-inclusive typing at the end; a no-touch edit records no restore effect |
| Adapter pin | rejects an unsupported history layout; rejects a history event missing changes/effects; uses the same post-undo descriptor as CodeMirror startSelection mapping |
| Load, reset history, rejected and unknown types | round trips unknown types and a second load clears history; a rejected load leaves state and undo and redo depths unchanged; load rejects duplicate element positions |
| Block true/list-only joins | true join keeps the earlier heading; list-only join drops the list |
| Block Enter, typing, replacement | Enter or typing at middle/end/start; replacement with a newline keeps the following line |
| First-character deletion/replacement and select-all | first-character single/middle deletion/replacement keeps heading on undo and redo; select-all deletion on a single line keeps the heading |
| Whole middle line, empty heading and empty join | whole middle-line deletion keeps the following line format; typing into an empty heading line; joining an empty line with the next |
| Presentation preedit | maps preedit before an element and extends inclusive end without changing ids |
| Block removal invalidation | invalidates the resulting line when a formatted line is removed |

Latest authored source hashes are recorded in `edit-07-after.sha256`, `edit-08-after.sha256`, `edit-03-after.sha256`, and `edit-01-after.sha256`. This is shared-tree verification; formal review and final serial integration remain downstream.

Current continuation status: implementation cases above are implemented and the required moving-shared-tree gates passed. `npx vitest run test/rich/store.test.ts` exit 0 (60 passed), `npx tsc --noEmit` exit 0, and `npx vitest run test/boundary.test.ts` exit 0 (4 passed). Complete logs are `store-cont-final.log`, `tsc-cont-final.log`, and `boundary-cont-final.log`. Earlier incomplete status entries and intermediate failures describe previous snapshots. Formal integrity/adversarial review, serial integration, and final workflow actions remain downstream.

## Adversarial repair p03-adv-1-quadratic-block-invalidation

Replaced the block collision scan in `mapForPresentation` with a key Set and precomputed each old block destination once in `invalidationRanges`; indexed lookups retain range order and first collision identity. The new test `RichStore large block invalidation > reports exact ranges for unchanged, changed, joined and entered blocks` checks 3,000 formatted lines without a timing assertion. All prior 60 tests remain unchanged.

Benchmark command: `adv-benchmark-command.txt`; Node version: `adv-benchmark-version.txt`. Complete logs: `adv-benchmark-before.log` (exit 0: 1000 blocks 424.35 ms, 4000 blocks 8721.68 ms) and `adv-benchmark-after.log` (exit 0: 1000 blocks 1.83 ms, 4000 blocks 9.38 ms). Store source identities are `adv-edit-store-before.sha256` and `adv-edit-store-after.sha256`; test before/after identities are `adv-edit-test-before.sha256` and `adv-edit-test2-after.sha256`. Intent and content snapshots are alongside them. Intermediate TypeScript failure from the test helper (`adv-tsc.log`) was fixed with an explicit TransactionSpec type.

Final shared-tree checks: `npx vitest run test/rich/store.test.ts` exit 0 (61 tests), `npx tsc --noEmit` exit 0, `npx vitest run test/boundary.test.ts` exit 0 (4 tests); complete logs `adv-store-final.log`, `adv-tsc-final.log`, `adv-boundary-final.log`. Independent re-review remains pending. The optional full-document after-snapshot optimization was not included; it is separate from the repaired quadratic scan.
