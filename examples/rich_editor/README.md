# Emaki rich editor for macOS

This example connects the editable Emaki panel to a Gekko window. It uses
AppKit text input, Core Text layout and Metal drawing. Start from the repository
root with the submodules initialized and an existing writable output directory.

```sh
mise run example:rich-editor
mkdir -p .raven/editor-documents
.raven/emaki-editor .raven/editor-documents
```

Type or paste text, select a range and use ⌘B, ⌘I, ⌘U or ⇧⌘X to toggle
bold, italic, underline or strike. Use ⌘Z and ⇧⌘Z to undo and redo.

Press ⌘Return to save a new copy. The terminal prints its path. Finish any
active IME composition first. **Closing the window discards unsaved edits.**
To reopen, pass the printed file path as the second argument.

```sh
.raven/emaki-editor .raven/editor-documents .raven/editor-documents/emaki-ABC123.json
```

Replace the example filename with the saved name. Each save writes a private
staging file in the output directory, flushes it and links it to a fresh name
on the same filesystem. This requires hard link support. The command never
overwrites the input. It uses synchronous I/O and does not provide autosave,
a media provider or crash recovery. Use a trusted, stable local directory.

## Verification

`mise run test:rich-editor` includes the example's save and reload tests.
`mise run live:rich-editor` additionally needs an unlocked macOS desktop.
Keep the test window focused. The driver uses the actual first responder to
insert Japanese text and an emoji, select all, apply bold and submit. It closes
the window and checks the single saved file in a new panel. The test only
targets the example's own key window and fails if it cannot obtain focus.
