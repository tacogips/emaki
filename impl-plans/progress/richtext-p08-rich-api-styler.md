# p08 implementation progress

Status: implementation complete; implementation_blocked: false. Formal test-integrity and adversarial reviews and serial integration remain downstream.

Implemented the C9 attachment, store delegation, registration, style resolution, transient IME mapping and pending invalidations. IR-W3-P08-MEASURE: throwing or invalid element measurements now report at most once per element id and definition and return a valid 1×1 fallback. The reviewer authorized this variation instead of skipping the element or rendering plain text. Low residual IR-W3-L3: exact plain-glyph fallback requires C1/C5 amendments. Valid measurements remain validated and default ascent to height.

The new throwing and width-5000 regressions failed on the prior source (measure-negative.log, 2 failed) and pass now. Final shared-tree verification: `npx vitest run test/rich` exit 0, 76/76 (measure-final-0.log); `npx tsc --noEmit` exit 0 (measure-final-1.log); `npx vitest run test/boundary.test.ts` exit 0, 4/4 (measure-final-2.log). Earlier tsc failed on the new report-set type and was corrected (measure-gate-1.log). Per-edit intentions and hashes are under `tmp/rich-text-20261125/richtext-p08-rich-api-styler/`. Plan file remains unchanged.
