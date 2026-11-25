# space-p07-packaging: the `emaki/space` package export and bundle-size entry

- **Wave:** 4
- **dependsOn:** `space-p06-space-core`
- **Design:** §4.2 (`package.json`, `scripts/bundle-size.mjs` rows), §12, §16
- **writePaths:**
  - `package.json`
  - `scripts/bundle-size.mjs`
  - `impl-plans/progress/space-p07-packaging.md`
  - `tmp/space-3d-20261125/space-p07-packaging` (artifact root)
- **sharedPaths:** none

## Intent and context

Publish `src/space/index.ts` as the `emaki/space` subpath. Make the bundle-size script measure it, so the cost of the new entry is visible and the core entry stays unaffected (design §16).

## Non-goals

- No dependency, script, version or other field changes in `package.json`.
- No changes to existing bundle entries.

## File-level changes

- **`package.json`:** in `exports`, add `"./space": "./src/space/index.ts"`, placed right after `"./board"`. Change nothing else. Do not reformat other lines.
- **`scripts/bundle-size.mjs`:** inside the same `--entries all` block that adds `./board` (around line 36), add `entries['./space'] = 'src/space/index.ts';`. The `core` selection must not include it.

## Pitfalls

- **Keep the formatting.** Preserve the indentation and key order of `package.json`, because the reconcile step diffs it.
- **Stay in your files.** Do not touch `vite.config.ts`; p08 owns it.

## Test cases and verification

Write logs to `tmp/space-3d-20261125/space-p07-packaging/`.

- `node -e "const p=require('./package.json'); if(p.exports['./space']!=='./src/space/index.ts') process.exit(1)" > export-check.log 2>&1` → exit 0.
- `git diff a78c21f -- package.json > package-diff.txt` → exactly one added line.
- `node scripts/bundle-size.mjs --entries all --out tmp/space-3d-20261125/space-p07-packaging/bundle-all.json > bundle.log 2>&1` → exit 0, and the JSON has an `entries["./space"]` record.
- `node scripts/bundle-size.mjs --entries core --out tmp/space-3d-20261125/space-p07-packaging/bundle-core.json > bundle-core.log 2>&1` → exit 0, and the JSON has no `./space` entry.
- `npx vitest run test/boundary.test.ts > boundary.log 2>&1` → exit 0.

## Done criteria

- [ ] The export exists and the diff is a single added line.
- [ ] The bundle JSON contains `./space` for `--entries all` only.
- [ ] The progress log records hashes and exit codes.
