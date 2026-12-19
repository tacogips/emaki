# Emaki workspace on macOS

The example opens one native Gekko window with five independently editable
or navigable panes. From the Emaki checkout, build and run it with

```sh
mise run build:port-raven
d=$(mktemp -d "$(.raven/raven home)/workspace-example.XXXXXXXX")
mise exec -- odin run odin/workspace_host/consumer -collection:emaki=odin -vet -out:"$d/workspace" -- --focus Rich
```

Pass an optional UTF-8 source file of at most 16 MiB to populate Code.
The example edits in memory. Closing the window discards changes.

| Pane | Interaction |
| --- | --- |
| Code | Press i to insert text and Escape to return to Vim normal mode. |
| Document | Drag to select text and scroll with the wheel. |
| Rich | Type text and use Command-Z to undo an edit. |
| Draw | Press 0 to select a shape or 1 to draw with the pen. |
| Diagram | Hold Space and drag to pan, scroll to zoom, and press F to fit. |

The host maps Command-1 through Command-5 to the pane order above.
The handler rejects repeats and suppresses focus changes during active
Rich composition. AppKit key-equivalent delivery and the native text
input session still need end-to-end coverage.

## Verification

* `mise run test:workspace-host` checks Lean proofs, Quint scenarios and
  Odin tests. The offscreen consumer draws into Metal attachments at 1×
  and 2× and checks the settled pane pixels. Intermediate animation
  frames complete on the GPU without a CPU pixel readback.
* `mise run manual:workspace-host` opens and closes the actual window.
  Its driver calls the focus command and strip input handlers. It checks
  the resulting editor text, selection, undo, shape selection and drawing,
  diagram navigation, GPU completions and pane destruction.

The design describes the full migration target. The model checks do not
establish equivalence to every native event. Differential replay of the
Quint traces and the fault-injection controls remain separate acceptance
work in the workspace workflow.
