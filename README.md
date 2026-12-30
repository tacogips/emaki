# Emaki

Emaki is a UI toolkit for Odin built on [Gekko](https://github.com/tacogips/gekko).
It provides reusable editing, drawing, chart and document views and their
interaction logic. Applications compose these views and supply their own
data and commands. Gekko supplies the underlying UI framework and rendering
backend. See [package boundaries and imports](ODIN-PACKAGES.md).

For inline playback on macOS, attach an [editor_video.Host](odin/editor_video/bindings.odin)
to an initialized rich editor panel before layout. The default source reads
[local H.264 MOV and MP4 files](odin/media_playback/formats.md) through
AVFoundation. Audio is ignored. The [integration test](odin/editor_video/panel_binding_test.odin)
shows insertion, undo, redo, playback and seeking. Keep the host at a stable
address and keep the panel alive until `editor_video.close` returns `.None`.
On `.Busy`, let outstanding work finish and retry on the owner thread.
Run `mise run test:inline-video` for the decision proofs and macOS tests.

For video inside a document, [video_source](odin/video_source/region/README.md)
draws the current playback frame into a clipped rectangle. The host can
combine multiple video layers and ordinary drawing on the same command.

For document thumbnails, [page_catalog](odin/page_catalog/design.md) computes
visible pages, fits pages to cells and maps pointer gestures to page coordinates.
The [consumer example](odin/page_catalog/consumer/consumer.odin) shows how to
request only the visible page range. Run `mise run verify:page-catalog` to test it.

The [catalog view](odin/catalog_view/view.odin) shares thumbnail demand
with a PDF reader. The [consumer example](tests/catalog-view/consumer/main.odin)
shows how to attach both views, navigate and release their shared resources.
Run `mise run build:port-raven` followed by
`mise exec -- python -B tests/catalog-view/check.py` on macOS with Metal.
The gate reads the two Rust reference files from the commit pinned in
[the parity inventory](ODIN-PARITY.md). Shallow clones can supply matching
exports under `$(bin/raven home)/reference/page-catalog/`.

For search fields with a results list, [list_nav](odin/list_nav/design.md)
routes keys around IME composition, steps the selection and checks that the
displayed results still match the query before activation. See the
[consumer example](odin/list_nav/consumer/consumer.odin). Run
`mise run verify:list-nav` to check this behavior.

[Markup](odin/markup/design.md) parses Djot into structured preview blocks
and discovers image references. A host can handle embedded Typst and LaTeX
requests through the provider interface. Typesetting engines are still
pending. See the [consumer](odin/markup/consumer/main.odin) and
run `mise run verify:markup` to check the parser.

[Markup cache](odin/markup_cache/design.md) is a bounded, thread-safe cache
for typeset results behind the public `markup.parse` and `markup.render`
calls. It uses no external engine. See its
[consumer](odin/markup_cache/consumer/main.odin) and run
`mise run verify:markup-cache` for its package checks. That task is part of
`mise run test`.

## Building the Odin port

The current target is macOS with Xcode command line tools and mise.
Run from the project root. Review the configuration before trusting it.

```text
git submodule update --init --recursive
mise trust
mise install
mise run build:cli
mise exec -- bin/raven veil install
mise run verify:formal
mise run test
```

Veil installation is a one-time machine setup. Use
`mise run verify:formal` to check models, proofs, generated files and replays.
`mise run test` includes formal verification and native checks. Run
`mise exec -- bin/raven verify --list` to see the verification plan, or pass a
package such as `odin/hop` to `raven verify` while working on it.

## Build output

`mise run build:cli` builds the pinned Raven CLI under ignored `bin/`.
`mise run builds:prepare` creates the Raven output directory and the generated
`quint-odin` support files. `bin/raven home` prints the active output directory.
Set `RAVEN_BUILD_ROOT` to choose its parent. Same-name clones and worktrees
have distinct output directories based on their canonical checkout paths.

For an older checkout, use `mise run builds:migrate` first if existing output
is stored in a real checkout-local directory. Remove the old support symlinks
`ir`, `quint-odin`, and the links under `lean-odin`, then run
`bin/raven builds unlink` to remove the old `.raven` and `_apalache-out` links.
Run `mise run builds:prepare` afterwards.

Run disposable work through `bin/raven builds run -- PROGRAM [ARG...]`.
Raven sets `RAVEN_OUTPUT_DIR` and a private `RAVEN_RUN_DIR` for the child.
Successful runs remove the private directory. Use `bin/raven home --create`
to resolve output for standalone scripts.

## Odin build output

Use the `odin` mise task for standalone Odin packages. It sends executables,
test binaries, and libraries to `~/.builds/odin/<package>-<path-hash>/`. The hash
comes from the absolute package path so separate checkouts and same-named
packages get separate directories. Set `ODIN_BUILD_ROOT` to use another root.

```text
mise run odin build odin/hop/replay
mise run odin test path/to/package
mise run odin build path/to/library -build-mode:static
mise run odin build path/to/library -build-mode:shared
```

Use `mise run odin run path/to/package` to run a program, or
`mise run odin -- run path/to/package -- arg1` to pass it an argument.
Odin removes executables from `run` and `test` after they finish unless you pass
`-keep-executable`. Raven verification keeps integration outputs and traces in the directory
reported by `raven home`.

## Quint, Lean and Odin replays

```text
mise exec -- bin/raven quint verify odin/document/history.qnt --invariant safe
mise exec -- bin/raven lean prove odin/hop/proofs/Verified.lean
mise exec -- bin/raven verify odin/hop
```

Use `raven quint refute MODEL INVARIANT` for witnesses and source mutants.
Use `raven quint replay TRACE` with the package's runner and
`raven quint shrink TRACE NEW --runner BIN` to minimize deterministic
mismatches. Commit useful minimized failing traces under `tests/`.

For Odin-first extraction, see [the pinned Raven guide](vendor/raven/README.md)
and the local Raven skills. Keep independent Quint invariants and Lean proofs
in separate files. Review the generated files and the scope of each check.
