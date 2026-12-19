# PDF composition in the rich editor

Keep the panel, renderer and bridge at stable addresses. The caller supplies a
page provider and owns the panel and renderer through bridge destruction.
Use init_markdown to construct the panel, init to attach the provider, and
sync after edits. Pass the current revision to visibility, page selection,
retry and encode operations. Destroy the bridge before its renderer.

The decision package owns the registry, selection, failure and texture
accounting. Callbacks run under the operation guard. The replay executable
uses the same state transitions with counted texture callbacks. The native
bridge uses Gekko for texture creation, drawing and release. During ordered
painting, media_draw checks authorization and raster dimensions against
prepared demand. A stale revision cannot borrow a new revision's texture.

For a book crop, the page parser retains the normalized rectangle alongside
the selected page interval. The element host applies it to each selected
page. This requires the page and host changes in 1943f68. An earlier build
rejected the combined pages and crop fragment before provider acquisition.
