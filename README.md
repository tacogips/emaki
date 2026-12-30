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
mise run build:cli
bin/raven veil install --check
mise run test
```

Model checking uses a prepared shared Veil installation. The readiness check
reports its status before you run the suite. Use `mise run verify` for model
checking, replay and native proof integration.
`mise run test` also checks failure handling. The native Raven commands under ignored bin/ are on the
mise PATH. Prefix commands with `mise exec --` outside an activated shell.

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

## From Odin to Quint and Lean

Start with a pure Odin package or an explicit state transition. Use the
compiler check and inspect the reported arithmetic obligations.

```text
raven-ir check examples/gate_controller
raven-ir obligations examples/gate_controller
raven-ir extract-quint examples/gate_controller -o .raven/gate.qnt
raven-quint check .raven/gate.qnt
raven-ir extract-lean examples/gate_controller -o .raven/Gate.lean
raven-lean olean .raven/Gate.lean
```

The extraction is restricted to the supported verification fragment. Keep
independent Quint invariants and Lean proofs in separate files. Use
`raven-ir check-quint SOURCE OUTPUT` and `raven-ir check-lean SOURCE OUTPUT`
to detect stale generated models. Typechecking generated definitions alone
does not establish a property of your implementation.

### Checked array updates

The advanced fragment supports fixed arrays, slices, concrete generic
instances and restricted mutable borrows. Try the grid example with
checked indexing and arithmetic.

```text
raven-ir check --fragment=advanced examples/fixed_arrays
raven-ir extract-quint --fragment=advanced examples/fixed_arrays -o .raven/grid.qnt
raven-quint check .raven/grid.qnt
raven-ir extract-lean --fragment=advanced examples/fixed_arrays -o .raven/Grid.lean
raven-lean olean .raven/Grid.lean
```

Quint requires finite bounds for loops and recursion. Check
`raven-ir bounds --fragment=advanced PACKAGE` and supply
`--quint-bound PROC=K` where needed. Treat a bound failure as a distinct
outcome and prove the bound separately if the application requires it.

## Quint to Odin

```text
raven-quint check specs/counter.qnt
raven quint verify specs/counter.qnt --invariant safe
raven-quint simulate specs/counter.qnt safe 10 30 42
raven-quint test specs/counter.qnt safe 10 30 42
```

The last three arguments select trace count, step bound and seed. Each run
prints a fresh directory. Use `raven-quint replay PATH.itf.json` to repeat a
trace or `raven-quint shrink PATH.itf.json NEW.itf.json` to save the shortest
failing prefix of a deterministic step mismatch. The original stays intact.

The counter saturates at ten and resets to zero. In replay/main.odin, register
callbacks in a quint-odin Model parameterized by your state type. The selector
names a string field of each ITF state. The first operation must be init.
Callbacks consume inputs from the current row. The comparator checks the
independently computed state on every row. Use q.integer for signed 64-bit
integers including ITF #bigint. Other values are raw Odin JSON unions.
Set RAVEN_RUNNER to select another runner package. Veil checks every reachable
state of the counter model. The Rust simulator creates traces for native replay.
Use `raven quint refute MODEL INVARIANT` for expected counterexamples.

## Lean to Odin

```text
raven-lean prove proofs/Verified.lean
raven-lean bindings
raven-lean build
raven-lean run
```

The example proves an upper bound and preservation below the limit for UInt32
clamp. Odin calls the compiled function after Lean initialization. The ABI
generator accepts raven_ exports with supported fixed-width scalar C types.
Review generated lean-odin/lean.odin when signatures change. Build rejects
stale bindings. Use relative alphanumeric module paths and a single standalone
Lean module. The local executable uses the project library and pinned Lean
runtime. Rebuild after moving the checkout. The proof covers the Lean function.
The host, compiler, FFI and memory management remain trusted.

Use `raven quint` and `raven lean` as aliases, or `raven verify` to run both.
