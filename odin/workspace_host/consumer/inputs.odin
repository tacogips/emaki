#+build darwin
package main

import "core:strings"
import hl "emaki:highlight"
import strip "emaki:strip"
import host "emaki:workspace_host"
import opt "./options"

// Same apply_ops batch as crates/emaki-gpui/src/app.rs at 6937479.
FLOWCHART :: #load("flowchart.json", string)

SAMPLE :: `fn main() {
    let pages = ["Code", "Document", "Rich", "Draw", "Diagram"];
    for (i, title) in pages.iter().enumerate() {
        println!("⌘{}  {}", i + 1, title);
    }
}`

ARTICLE :: `# A field notebook

A field notebook keeps observations in the order you made them.
Select a passage here and move to Rich to write a summary.

## The first entry

Record the time, the place and one thing that surprised you.
Keep the words you heard separate from your own interpretation.
When the light changes, make another entry. The two descriptions
may reveal more together than either would on its own.

## Draw what changed

Use Draw for a quick sketch. Start with the outline of the room.
Mark the direction of the light and the position of the window.
Leave space for a second outline where the shadow fell an hour later.

## Compare the evidence

The flowchart in Diagram shows a decision with two possible paths.
Follow each line from the input to its destination. Record which
observation would make you choose a different path.

## Reviewing your notes

Read the first entry again. Select the sentence that best explains
the difference between the two sketches. Copy it into your summary
and add a question to guide your next visit.

## 次に観察すること

同じ場所を違う時間に訪れて、窓から入る光の向きを記録します。
前回のスケッチに重ねて、影の形と長さを比べてみましょう。
`

// The caller retains scratch until host.init has copied the pane seeds.
pane_inputs :: proc(opts: opt.Options, scratch: []u8, libraries: []string = nil) -> (specs: [5]host.Pane_Spec, err: opt.Read_Error) {
	text, lang := string(SAMPLE), hl.Language_Id.Rust
	if opts.path != "" {
		text, err = opt.read_source(opts.path, scratch)
		if err != .None {return}
		name := opts.path
		if slash := strings.last_index(name, "/"); slash >= 0 {name = name[slash+1:]}
		lang = hl.language_from_filename(name)
	}
	width := strip.proportion(1, 2)
	specs = {
		{kind = .Code, title = "Code", width = width, code_text = text, language = lang, vim = opts.vim, wrap = opts.wrap},
		{kind = .Document, title = "Document", width = width, doc_text = ARTICLE},
		{kind = .Rich, title = "Rich", width = width, rich_text = "Field notes\n\n観察したこと\n\nNext visit — résumé"},
		{kind = .Draw, title = "Draw", width = width},
		{kind = .Diagram, title = "Diagram", width = width, diagram_ops = FLOWCHART, diagram_libraries = libraries},
	}
	return
}

// The panes only the interactive window shows go after every other pane, so the
// scripted runs and the first seven number commands keep their places. storage
// holds the earlier panes in its first count slots.
interactive_specs :: proc(storage: []host.Pane_Spec, count: int) -> []host.Pane_Spec {
	storage[count] = {kind = .Stream, title = "Stream", width = strip.proportion(1, 2)}
	return storage[:count + 1]
}
