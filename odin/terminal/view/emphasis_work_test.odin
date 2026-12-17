#+test
#+build darwin
package terminal_view

// Per styled row work on the real offscreen Metal rig: raster calls, uploads, live sprites
// and row draws passed to a successful composite encode, for a cold frame, a warm frame and
// a frame after a scale change. Draws are attributed to rows by the sprite pointer of each
// visible entry, so labels, quads and unrelated rows never count. The test prints one
// `EMPHASIS_WORK` line per phase for the external checker, which requires the exact values.
//
//   cold  : 1 raster, 1 upload, 1 sprite, 1 draw per nonempty visible row
//   warm  : 0 raster, 0 upload, 0 new sprite, 1 draw, 0 retirement, 0 reshape
//   rescale: 1 raster, 1 upload, 1 sprite, 1 draw, one retirement of the old image, 0 reshape

import "core:fmt"
import "core:testing"

Work :: struct {
	rows:    int, // nonempty visible rows (entries whose image has a texture)
	all:     int, // visible rows with complete current ink (empty rows hold a textureless sprite)
	raster:  u64,
	styled: u64,
	emphasized: u64,
	raster_failed: u64,
	upload_failed: u64,
	upload:  u64,
	sprites: u64,
	draws:   int,
	max_per_row: int,
	retired: u64,
	shaped:  u64,
}

@(private = "file")
snapshot :: proc(g: ^Rig) -> Stats {
	return g.v.stats
}

@(private = "file")
measure_work :: proc(t: ^testing.T, g: ^Rig, before: Stats) -> (w: Work) {
	after := g.v.stats
	w.raster = after.rows_rasterized - before.rows_rasterized
	w.styled = after.row_raster_styled - before.row_raster_styled
	w.emphasized = after.row_raster_emphasized - before.row_raster_emphasized
	w.raster_failed = after.row_raster_failures - before.row_raster_failures
	w.upload_failed = after.row_upload_failures - before.row_upload_failures
	w.upload = after.row_upload_attempts - before.row_upload_attempts
	w.sprites = after.sprites_made - before.sprites_made
	w.retired = after.sprites_retired - before.sprites_retired
	w.shaped = after.rows_shaped - before.rows_shaped
	for row in g.v.first ..< g.v.end {
		e, ok := g.v.cache[row]
		if ok && e.sprite_ok {
			w.all += 1
		}
		if !ok || e.sprite.texture == nil {
			continue
		}
		w.rows += 1
		per := 0
		for d in g.v.draws {
			if d.sprite == &e.sprite {
				per += 1
			}
		}
		w.draws += per
		w.max_per_row = max(w.max_per_row, per)
		testing.expectf(t, per == 1, "row %d has %d draws", row, per)
	}
	return
}

@(private = "file")
report :: proc(phase: string, scale: f64, w: Work) {
	fmt.printfln(
		"EMPHASIS_WORK phase=%s scale=%v rows=%d all=%d raster=%d upload=%d sprites=%d draws=%d max_draws_per_row=%d retired=%d shaped=%d",
		phase, scale, w.rows, w.all, w.raster, w.upload, w.sprites, w.draws, w.max_per_row, w.retired, w.shaped,
	)
	fmt.printfln(
		"EMPHASIS_ROUTES phase=%s styled=%d emphasized=%d raster_failed=%d upload_failed=%d",
		phase, w.styled, w.emphasized, w.raster_failed, w.upload_failed,
	)
}

@(test)
gpu_emphasis_per_row_work_counts :: proc(t: ^testing.T) {
	g: Rig
	if !rig_open(t, &g, transcript = emphasis_output()) {
		return
	}
	defer rig_close(t, &g)

	before := snapshot(&g)
	if _, ok := render(t, &g, LW, LH, 1); !ok {
		return
	}
	cold := measure_work(t, &g, before)
	testing.expect_value(t, cold.raster, cold.styled + cold.emphasized)
	testing.expect(t, cold.styled > 0 && cold.emphasized > 0, "both raster routes exercised")
	testing.expect_value(t, cold.raster_failed + cold.upload_failed, u64(0))
	report("cold", 1, cold)
	testing.expect(t, cold.rows >= 4, "at least the four styled rows are nonempty")
	// Every visible row is complete; each costs one raster, one upload and one sprite, and
	// each nonempty one exactly one draw (empty rows have no texture to draw).
	testing.expect_value(t, cold.all, int(g.v.end - g.v.first))
	testing.expect_value(t, cold.raster, u64(cold.all))
	testing.expect_value(t, cold.upload, u64(cold.all))
	testing.expect_value(t, cold.sprites, u64(cold.all))
	testing.expect_value(t, cold.draws, cold.rows)
	testing.expect_value(t, cold.retired, u64(0))

	before = snapshot(&g)
	if _, ok := render(t, &g, LW, LH, 1); !ok {
		return
	}
	warm := measure_work(t, &g, before)
	report("warm", 1, warm)
	testing.expect_value(t, warm.rows, cold.rows)
	testing.expect_value(t, warm.all, cold.all)
	testing.expect_value(t, warm.raster, u64(0))
	testing.expect_value(t, warm.upload, u64(0))
	testing.expect_value(t, warm.sprites, u64(0))
	testing.expect_value(t, warm.draws, cold.rows)
	testing.expect_value(t, warm.retired, u64(0))
	testing.expect_value(t, warm.shaped, u64(0))

	live_labels := 0
	for _, l in g.v.labels {
		if sprite_live(l.sprite) {
			live_labels += 1
		}
	}
	before = snapshot(&g)
	if _, ok := render(t, &g, LW, LH, 2); !ok {
		return
	}
	rescaled := measure_work(t, &g, before)
	// Label images share the retirement counter; report row retirements only.
	testing.expect(t, rescaled.retired >= u64(live_labels), "labels retired with the rescale")
	rescaled_rows := rescaled
	rescaled_rows.retired -= u64(live_labels) if rescaled.retired >= u64(live_labels) else rescaled.retired
	report("rescale", 2, rescaled_rows)
	testing.expect_value(t, rescaled.rows, cold.rows)
	testing.expect_value(t, rescaled.all, cold.all)
	testing.expect_value(t, rescaled.raster, u64(cold.all))
	testing.expect_value(t, rescaled.upload, u64(cold.all))
	testing.expect_value(t, rescaled.sprites, u64(cold.all))
	testing.expect_value(t, rescaled.draws, cold.rows)
	// Textureless empty images hold nothing to pin; label images share the retirement counter.
	testing.expect_value(t, rescaled.retired, u64(cold.rows + live_labels))
	testing.expect_value(t, rescaled.shaped, u64(0))
}

// Empty rows still pass through raster/upload accounting, but have no image
// ownership and therefore neither draw nor generate image-observer events.
when TRACK_IMAGES {
	Empty_Work_Images :: struct { created, retired, released: int }
	empty_work_created :: proc(data, identity: rawptr) {
		(^Empty_Work_Images)(data).created += 1
	}
	empty_work_retired :: proc(data, identity: rawptr) {
		(^Empty_Work_Images)(data).retired += 1
	}
	empty_work_released :: proc(data, identity: rawptr) {
		(^Empty_Work_Images)(data).released += 1
	}
}

@(test)
gpu_empty_row_work_counts :: proc(t: ^testing.T) {
	g: Rig
	if !rig_open(t, &g, transcript = "ink\n\n\nink") {return}
	when TRACK_IMAGES {
		images: Empty_Work_Images
		g.v.observer = {&images, empty_work_created, empty_work_retired, empty_work_released}
		expected_released := -1
	}
	defer {
		rig_close(t, &g)
		when TRACK_IMAGES {
			if expected_released >= 0 {
				testing.expect_value(t, images.released, expected_released)
				fmt.printfln("EMPTY_ROW_IMAGES created=%d retired=%d released=%d", images.created, images.retired, images.released)
			}
		}
	}
	before := snapshot(&g)
	if _, ok := render(t, &g, LW, LH, 1); !ok {return}
	cold := measure_work(t, &g, before)
	if !testing.expect(t, cold.all > cold.rows && cold.rows > 0, "fixture requires both empty and textured rows") {return}
	testing.expect_value(t, cold.raster, u64(cold.all))
	testing.expect_value(t, cold.upload, u64(cold.all))
	testing.expect_value(t, cold.sprites, u64(cold.all))
	testing.expect_value(t, cold.draws, cold.rows)
	testing.expect_value(t, cold.raster_failed, u64(0))
	testing.expect_value(t, cold.upload_failed, u64(0))
	when TRACK_IMAGES {testing.expect_value(t, images.created, cold.rows)}
	before = snapshot(&g)
	if _, ok := render(t, &g, LW, LH, 1); !ok {return}
	warm := measure_work(t, &g, before)
	testing.expect_value(t, warm.raster + warm.upload + warm.sprites, u64(0))
	testing.expect_value(t, warm.draws, cold.rows)
	testing.expect_value(t, warm.raster_failed, u64(0))
	testing.expect_value(t, warm.upload_failed, u64(0))
	when TRACK_IMAGES {testing.expect_value(t, images.released, 0)}
	labels := 0
	for _, label in g.v.labels {if sprite_live(label.sprite) {labels += 1}}
	before = snapshot(&g)
	if _, ok := render(t, &g, LW, LH, 2); !ok {return}
	rescaled := measure_work(t, &g, before)
	testing.expect_value(t, rescaled.all, cold.all)
	testing.expect_value(t, rescaled.raster, u64(cold.all))
	testing.expect_value(t, rescaled.upload, u64(cold.all))
	testing.expect_value(t, rescaled.sprites, u64(cold.all))
	testing.expect_value(t, rescaled.draws, cold.rows)
	testing.expect_value(t, rescaled.raster_failed, u64(0))
	testing.expect_value(t, rescaled.upload_failed, u64(0))
	testing.expect_value(t, rescaled.retired, u64(cold.rows + labels))
	when TRACK_IMAGES {
		testing.expect_value(t, images.created, 2 * cold.rows)
		testing.expect_value(t, images.retired, cold.rows)
		expected_released = 2 * cold.rows
	}
}
