# Joining the viewer, reading, editor and media slices

Four slices were written with `odin check` only. This slice builds them together, runs their tests and
mutation controls for the first time, and repairs what fails. The behaviour of each part is specified in its
own design: [viewer](port-emaki-viewer.md), [reading](port-emaki-reading.md), [editor](port-emaki-editor.md)
and [media](port-emaki-media.md). This page holds only what concerns the join.

## Rules

1. A caller that uses no new option sees no difference. The older entry points keep their signatures.
2. Each slice has one task, and `mise run test` depends on it: `verify:emaki-viewer`, `verify:emaki-reading`,
   `verify:source-editor` and `verify:emaki-media`.
3. One owner for block hooks. `document_blocks.run_viewer_with` installs its own and refuses options that
   already carry some.
4. The caller owns an injected media source and keeps it alive until the mount has closed.
5. Rectangle hit tests come from `vendor/gekko/ui`.

## Teardown with a movie

Retiring a pane never blocks, because it also runs inside a service turn. While the workers of a disposed
movie are still exiting, the pane stays registered and a later service turn retires it. A final teardown has
no later turn, so it calls `workspace_host.video_shutdown` before it destroys the strip host. The window host
does this. An offscreen test host with a movie must do it too.

## Checks under a private home

A check may give the programs it tests a private `HOME`. It compiles with the caller's environment, because
the compiler starts `clang`, which can be a version manager shim that needs the user's trust record.

## Verification after the join repairs

| Area | Repair and result |
| --- | --- |
| FFmpeg fallback | Builds use the caller's environment. Fixtures and tests use a private home. `verify:emaki-media` passed with a mise clang shim first in PATH. All 11 fallback tests and four baselines passed, and all four mutants were rejected. |
| Rich pane teardown | The offscreen stage now joins the movie workers before destroying the strip host, fixing a race present at the base commit. All 79 stage tests passed. The movie test also passed 96 separate runs with up to 12 running at once. `verify:rich-blocks` rejected all seven mutants. |
| Gekko hit tests | Composer history and document blocks now use the pinned `ui.area_contains` for half-open hit tests, replacing two copies present at the base commit. `verify:gekko-geometry`, `verify:document-blocks` and `verify:stream-history` passed with their controls. |
| Viewer | `verify:emaki-viewer` passed its offscreen suites and focus model check and rejected all four mutants. It is a dependency of `mise run test`. |

The independent gate will verify the repaired checkout.

## Gekko gaps and open points

The gaps and duplicates are listed in the four designs. The join adds none.
