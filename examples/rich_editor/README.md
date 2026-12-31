# Emaki rich editor for macOS

This example connects the editable Emaki panel to a Gekko window. It uses
AppKit text input, Core Text layout and Metal drawing. Start from the repository
root with the submodules initialized and an existing writable output directory.

**This example keeps no recovery copy.** Closing the window, a crash or a
forced end loses everything since the last saved copy. The code editor, the
file window, the drawing and diagram windows, and the workspace keep recovery
copies.

```sh
mise run example:rich-editor
mkdir -p .raven/editor-documents
.raven/emaki-editor .raven/editor-documents
```

Type or paste text, select a range and use ⌘B, ⌘I, ⌘U or ⇧⌘X to toggle
bold, italic, underline or strike. Use ⌘Z and ⇧⌘Z to undo and redo.

The toolbar above the text toggles styles, aligns the line and inserts an image,
a video or an empty drawing. ⌥⌘T moves the keyboard to it: the arrows and Tab
choose a button, Return or Space presses it and Escape returns to the text.
Images are decoded beside the main loop, one file at a time, up to 16 MiB each.
Use the controls in a video block to play, pause or seek. Up to four visible
movies can play together. AVFoundation is tried first. Containers such as MKV,
WebM and AVI can use FFmpeg and ffprobe when both are installed in
`/opt/homebrew/bin`, `/usr/local/bin` or `/opt/local/bin`. Restart the editor
after installing the tools. A movie that cannot open shows the reason in its
slot.

Press ⌘Return to save a new copy. The terminal prints its path. Finish any
active IME composition first.
To reopen, pass the printed file path as the second argument.

```sh
.raven/emaki-editor .raven/editor-documents .raven/editor-documents/emaki-ABC123.json
```

Replace the example filename with the saved name. Each save writes a private
staging file in the output directory, flushes it and links it to a fresh name
on the same filesystem. This requires hard link support. The command never
overwrites the input. It uses synchronous I/O. Use a trusted, stable local directory.

## Verification

`mise run test:rich-editor` includes the example's save and reload tests.
`mise run live:rich-editor` additionally needs an unlocked macOS desktop.
Keep the test window focused. The driver uses the actual first responder to
insert Japanese text and an emoji, select all, apply bold and submit. It closes
the window and checks the single saved file in a new panel. The test only
targets the example's own key window and fails if it cannot obtain focus.

VoiceOver can read and press the buttons in the Formatting toolbar while the editor keeps text focus.
