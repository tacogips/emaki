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
exports under `$(.raven/raven home)/reference/page-catalog/`.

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
mise run build
mise run test
```

Model checks use the shared Veil installation. `raven veil install --check` tells
whether it is ready; `raven veil install` sets it up once per machine.
`mise run test` runs the product checks, including model replay and failure handling.
The native Raven commands under ignored `bin/` are on the mise PATH. Prefix
commands with `mise exec --` outside an activated shell.

## Build output

For a fresh checkout, `mise run build:cli` and tasks that depend on it prepare
two local links. `.raven` points to `~/.builds/raven/<directory>-<hash>/` and
`_apalache-out` points to its `_apalache-out` subdirectory. The hash is
the first 16 hex digits of SHA-256 of the canonical checkout path. Same-name
clones and worktrees have distinct paths. Switching branches in place
reuses the same directory. Set `RAVEN_BUILD_ROOT` before the first run to
choose another parent. The CLI binaries stay in ignored `bin/`.
Without an explicit storage policy, an existing local `.raven` directory is
preserved and preparation does not create the paired `_apalache-out` link.

The CLI sources follow the pinned Raven submodule. Initialize submodules
before building. With explicit storage settings, a local output directory
or a mismatched link stops the build. Compare `raven home` with
`raven builds path` and stop writers before `mise run builds:migrate`.
Migration refuses to combine two nonempty output trees.

Use `raven builds run -- PROGRAM [ARG...]` for disposable test output.
Write temporary files to the child process’s `RAVEN_RUN_DIR`. Raven keeps
failed runs and removes this directory on success. Keep durable reports
outside the run directory. See `raven skill prompt` for usage. The Lean-specific `RAVEN_LEAN_OUT` and `RAVEN_LEAN_OLEAN` settings
still override their respective defaults.

## Odin build output

Use the `odin` mise task for standalone Odin packages. It sends executables,
test binaries, and libraries to `~/.builds/odin/<package>-<path-hash>/`. The hash
comes from the absolute package path so separate checkouts and same-named
packages get separate directories. Set `ODIN_BUILD_ROOT` to use another root.

```text
mise run odin build replay
mise run odin test path/to/package
mise run odin build path/to/library -build-mode:static
mise run odin build path/to/library -build-mode:shared
```

Use `mise run odin run path/to/package` to run a program, or
`mise run odin -- run path/to/package -- arg1` to pass it an argument.
Odin removes executables from `run` and `test` after they finish unless you pass
`-keep-executable`. Raven verification uses `.raven/` for its integration
outputs and traces.

## Raven examples

Raven's extraction, model, replay and Lean examples live in `vendor/raven`. Product verification tasks use their own models, replay drivers and proofs.
