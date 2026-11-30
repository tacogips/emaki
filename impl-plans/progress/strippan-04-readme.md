# strippan-04-readme progress

## Acceptance criteria (verbatim)
- The four field names and their defaults, the empty-list rule, natural drag-pan versus `System`/`Inverted` wheel, release-time click replay, and the plain-Left trade-off all appear in the kit section.
- `git diff README.md` touches only lines inside the `## Native GPUI kit (Rust)` section.

## Implementation — 2026-11-30
- Dependency `strippan-01-config-contract` accepted by runtime dispatch; plan aligns with design §6.4 and §6.6.
- README.md SHA-256 before: `444203282beafb7a01c5db16ab480a796cb2ae6042b5f7d9dc708af5b8c8f74c`; after: `e83978c8e8ac3bb824b0da4f35b025cd92b47ae848800ae3484a554e6749f894`.
- Added five nested bullets documenting configuration, gesture direction, replay and trade-off. Pre-edit snapshot and intent: `tmp/strippan-20261130/strippan-04-readme/`.
- `grep -n 'pan_triggers\|pan_threshold\|pan_release\|wheel_direction' README.md`: exit 0; matches lines 552–554 within the kit section. Complete output: `tmp/strippan-20261130/strippan-04-readme/grep.log`.
- `git diff --stat -- README.md`: exit 0; `README.md | 5 +++++`, one file changed, five insertions. Complete output: `tmp/strippan-20261130/strippan-04-readme/diff-stat.log`.
- `git diff -- README.md`: exit 0; all five inserted lines are in the kit section. Complete output: `tmp/strippan-20261130/strippan-04-readme/diff.log`.
- Formal review and workspace gates are owned by subsequent workflow steps.

STATUS: done
