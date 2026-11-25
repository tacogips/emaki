# richtext-p02-heightmap progress

Implementation complete for C3: sparse absolute text heights coexist with blocks, participate in geometry and hit testing, and survive baseline changes until replaced or truncated. Existing tests are unchanged and new cases are appended. Formal review and integration remain downstream.

Evidence directory: `tmp/rich-text-20261125/richtext-p02-heightmap/`. Per-edit intentions and snapshots are recorded there. SHA-256:

- Heightmap before edit 01: `ee9c99a129db47eaf7d1e5dddffd395d02ae1ace9d48a30cee7ec961fc3cb0d6`; after edit 01 / before edit 02: `21d37453ab354ade770c499478f4211594bce4627e37a8777cfc83bb0737cb99`; after edit 02 / before edit 04: `07dfe30e961b3311b55d989e57c93329cf71906d5b5bfc8cae9e58bc504f7282`; after edit 04: `d794c4f97b53d94837df897b16a7138438a828638767dff3e579a9cebc144ce4`.
- Test before edit 03: `1363c200103c9f1f7c3f071d93366eb8ccb36a25ea95c9c490ce6d6b7bb4c94a`; after: `cdab09ee91def5132807f5568f4bf0d3fc31882ba1dfa71376f936e62584b0b6`.
- Progress file before edit 05: absent; after hash recorded in `progress-after.sha256`.

Verification on the moving shared tree:

- Preflight absent; `npx vitest run` baseline, possibly concurrent: exit 0, 1659 passed; `baseline-test.log`.
- `npx vitest run test/layout/heightmap.test.ts test/render/heightmap-geometry.test.ts test/input/vertical-motion.test.ts`: exit 0, 17 passed; `focused-final.log`.
- `npx tsc --noEmit`: exit 0; `tsc-final.log`.
- `git diff --check -- src/layout/heightmap.ts test/layout/heightmap.test.ts`: exit 0; `diff-check.log`.
- Existing test file is an exact prefix of current file against `1af490a`: exit 0; `additive-check.log`.
