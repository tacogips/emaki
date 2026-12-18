#+build darwin
#+test
package editor_video

import "core:testing"
import rp "../rich_paint"
import gpu "../../vendor/gekko/gpu"

@(test)
preloaded_poster_batches_respect_clip_and_content :: proc(t: ^testing.T) {
	image := new(Thumbnail, context.temp_allocator)
	image.width, image.height = 32, 2
	image.cells[32] = {255, 128, 0, 255}
	entries := [?]Preloaded_Poster{{path = "/poster", image = image}}
	testing.expect(t, valid_posters(entries[:]))
	req := rp.Media_Request{slot = {0,0,64,60}, clip = {0,20,64,20}}
	quads: [32]gpu.Quad
	testing.expect_value(t, poster_batch(image, &req, 0, &quads), 0)
	testing.expect_value(t, poster_batch(image, &req, 32, &quads), 32)
	testing.expect(t, quads[0].bounds.y == 20 && quads[0].bounds.height == 20 && quads[0].rgba[0] == 1)
	image.width = 33
	testing.expect(t, !valid_posters(entries[:]))
}
