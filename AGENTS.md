# Odin development

Use the odin-coding skill for package changes, raven-quint for state machines
and raven-lean for verified algorithms. Work from a reviewed invariant or theorem,
implement the smallest change that satisfies it, then run `mise run verify:formal` for formal verification and `mise run test` before merging.
Keep generated traces and binaries in the Raven output directory. Check in a minimized failing
trace under tests when it becomes a regression test.

Checks compile with -o:none; `mise run test:release` (ODIN_CHECK_RELEASE=1) adds the optimized builds before a release.
Take modes from scripts/check_modes.py, never from a private list; `mise run verify:check-modes` enforces this.

Comparisons with the original Rust code read stored answers through
tests/recorded.py. No check builds or runs Rust. Run mise run verify:rust-free
to enforce this.

Use the homebrew-release skill for Odin CLI archives, GitHub Releases for
Homebrew, tap formula updates and installation checks.

Threads, `defer` cleanup, allocations and foreign callbacks follow the memory
safety rules of the odin-coding skill, with details in `.agents/odin-safety/GUIDE.md`.
Run `mise run verify:safety` after changing Odin code.

For Odin package boundaries and dependency checks, use the
[odin-package-design skill](.agents/skills/odin-package-design/SKILL.md).

## Temporary files

Resolve `root=$(python3 -B scripts/odin_paths.py)` before changing HOME.
This creates `$ODIN_BUILD_ROOT/<checkout>-<hash>`, where ODIN_BUILD_ROOT
defaults to `$HOME/.builds/odin`. The hash is the first 12 hexadecimal digits
of SHA-256 of the canonical absolute checkout path. Never hardcode a checkout
name in the build root. For isolated runs use `mktemp -d "$root/run.XXXXXXXX"`.
Point TMPDIR, TMP and TEMP at that private run directory and clean up only
that run on exit. Keep Raven traces and verification binaries in the directory reported by `raven home`.

Use `python3 -B scripts/odin_paths.py --logical` to display paths through
the configured root, including `~/.builds` symlinks. The default form returns
the same directory with links resolved for tools that require it. Always
quote the result. Run checks directly in the current background job without
opening a terminal window or creating a `.command` launcher.


## Fewer runs

- While coding: `odin check` and the tests of the changed package.
- Part finished: `raven verify PACKAGE` for the formal checks of that part.
- Review: read the logs. Repeat only what is missing, failed or outdated.
- Same inputs, options and Raven commit already passed: reuse the result.
- Complete test suite: once, before the merge.
- Run at most two exhaustive searches at a time, for three minutes each. Record a missing verdict as open.
