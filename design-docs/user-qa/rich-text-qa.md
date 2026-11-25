# User Q&A: rich-text extension points

Each item has a default that implementation proceeds with (`design-docs/specs/design-rich-text-extension-points.md`). Answer only if you want something different.

1. **Rich clipboard.**
   - **Default:** copy and paste stay plain text. Elements copy as U+FFFC and paste without formats. No clipboard hook is added.
   - **Alternative:** add `copy` and `paste` events to `PluginHost.on`, so hosts can write and read their own MIME types together with `rich.toJSON`.
2. **Paging.**
   - **Default:** no pagination in core. Hosts draw page boundaries, headers and footers with render layers and insert spacers with block widgets. emaki never splits the rows of one document line across pages.
   - **Alternative:** a core page model with row-level page breaks. This is a larger layout change.
3. **Tables.**
   - **Default:** a table is a host-defined block element. Its cell model lives in the element value, and editing happens in interactive DOM content that dispatches value changes through a command. The example demonstrates a separator, not a table.
   - **Alternative:** require a table in the example.
4. **Vim in rich mode.**
   - **Default:** not supported or tested. Rich mode is opt-in, and `emaki/vim` motions are not row-aware.
   - **Alternative:** make vim's `j`/`k` row-aware in rich mode.
5. **Line metrics.**
   - **Default:** run boxes are proportional to the base font's lineHeight/size and baseline/size ratios. This is deterministic, and a base-style rich line keeps the plain row height.
   - **Alternative:** use measured `fontBoundingBoxAscent`/`Descent` when the browser provides them. This is more accurate per family but differs across browsers and in jsdom.
6. **Unknown format types in `load`.**
   - **Default:** they are kept and round-trip, but they are not rendered until a definition exists.
   - **Alternative:** reject them with `RangeError`.
7. **Format continuation at a collapsed caret ("stored marks").**
   - **Default:** not an emaki API. Inline formats are end-inclusive by default, and hosts can add format effects to input transactions through `EditorOptions.extensions`.
   - **Alternative:** a `rich.pending` API.
