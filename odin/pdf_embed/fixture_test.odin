#+build darwin
#+test
package pdf_embed

// fixture_test.odin: a real multipage PDF generated in memory, plus the independent
// constants and helpers used to check what a real pdf_source.Source produces from it.
//
// The bytes are built here, never read from disk. Every expected value is derived from the
// page-space constants below (PDF points, bottom-left origin), not from anything the
// production renderer or text extractor returns. The helpers take plain sources, bitmaps
// and constants so a later offscreen GPU check can reuse the same documents and the same
// expectations without a second fixture.
//
// Primary document, three pages with distinct text and asymmetric colored regions:
//   page 0: 400 x 300 MediaBox with CropBox [40 30 360 270] (320 x 240 displayed). Red, blue
//           and green patches, one of them running past the crop, plus a yellow bleed strip
//           that lies wholly outside the CropBox. Text "Quartz Meadow".
//   page 1: 400 x 300 without CropBox. Magenta, cyan and yellow patches. "Basalt Harbor".
//   page 2: 300 x 400 portrait without CropBox. Red, blue and green. "Cobalt Ridge".
// The second document shares page geometry with the first on page 0 but has other text,
// other colors and only two pages, so its source identity and content differ.

import "core:fmt"
import "core:strings"
import "core:testing"
import page "../page"

// Pure primaries and secondaries keep colour management from moving the expected values
// by more than RP_COLOR_TOLERANCE per channel.
RP_RED :: [3]u8{255, 0, 0}
RP_GREEN :: [3]u8{0, 255, 0}
RP_BLUE :: [3]u8{0, 0, 255}
RP_YELLOW :: [3]u8{255, 255, 0}
RP_CYAN :: [3]u8{0, 255, 255}
RP_MAGENTA :: [3]u8{255, 0, 255}
RP_WHITE :: [3]u8{255, 255, 255}

RP_COLOR_TOLERANCE :: 48
RP_SAMPLE_INSET :: 4 // points between a sampled corner and the patch edge
RP_MAX_PATCHES :: 4
RP_FONT_SIZE :: 24
RP_NORM :: 10000

// An element id and crop shared by the tests. The crop is off center on both axes.
RP_EMBED_ID :: u64(0x5EED0001)
RP_EMBED_CROP :: page.Norm_Rect{2500, 1000, 9500, 6000}

// Device pixel rectangles of RP_EMBED_CROP on page 0, worked out by hand with
// floor(a * d / 10000) for the low edges and ceil(b * d / 10000) for the high edges.
RP_EMBED_PX_1X :: page.Px_Rect{80, 24, 304, 144} // 320 x 240 raster, 224 x 120 crop
RP_EMBED_PX_2X :: page.Px_Rect{160, 48, 608, 288} // 640 x 480 raster, 448 x 240 crop

// A filled rectangle in page points, [x0, y0, x1, y1] with a bottom-left origin.
Rp_Patch :: struct {
	name:  string,
	pt:    [4]int,
	rgb:   [3]u8,
	bleed: bool, // lies wholly outside the displayed box and must never be visible
}

Rp_Page :: struct {
	media:       [4]int,
	crop:        [4]int,
	has_crop:    bool,
	text:        string,
	text_at:     [2]int, // baseline origin of the text in points
	blank:       [2]int, // a point that only shows the white page
	patches:     [RP_MAX_PATCHES]Rp_Patch,
	patch_count: int,
}

RP_PRIMARY_COUNT :: 3
RP_SECOND_COUNT :: 2

// Page 0 of the primary document shows the bottom-left part of the red patch only through
// the crop. The blue patch runs from x 300 to 380 but the crop ends at 360.
rp_primary := [RP_PRIMARY_COUNT]Rp_Page {
	{
		media = {0, 0, 400, 300},
		crop = {40, 30, 360, 270},
		has_crop = true,
		text = "Quartz Meadow",
		text_at = {60, 200},
		blank = {100, 140},
		patches = {
			{name = "bleed", pt = {0, 0, 30, 300}, rgb = RP_YELLOW, bleed = true},
			{name = "red", pt = {20, 10, 120, 90}, rgb = RP_RED},
			{name = "blue", pt = {300, 200, 380, 260}, rgb = RP_BLUE},
			{name = "green", pt = {170, 100, 240, 170}, rgb = RP_GREEN},
		},
		patch_count = 4,
	},
	{
		media = {0, 0, 400, 300},
		text = "Basalt Harbor",
		text_at = {60, 190},
		blank = {60, 140},
		patches = {
			{name = "magenta", pt = {20, 220, 100, 280}, rgb = RP_MAGENTA},
			{name = "cyan", pt = {150, 100, 250, 150}, rgb = RP_CYAN},
			{name = "yellow", pt = {300, 20, 390, 60}, rgb = RP_YELLOW},
			{},
		},
		patch_count = 3,
	},
	{
		media = {0, 0, 300, 400},
		text = "Cobalt Ridge",
		text_at = {30, 300},
		blank = {200, 100},
		patches = {
			{name = "red", pt = {200, 320, 280, 380}, rgb = RP_RED},
			{name = "blue", pt = {20, 20, 100, 120}, rgb = RP_BLUE},
			{name = "green", pt = {120, 180, 260, 230}, rgb = RP_GREEN},
			{},
		},
		patch_count = 3,
	},
}

rp_second := [RP_SECOND_COUNT]Rp_Page {
	{
		media = {0, 0, 400, 300},
		crop = {40, 30, 360, 270},
		has_crop = true,
		text = "Onyx Delta",
		text_at = {60, 200},
		blank = {100, 140},
		patches = {
			{name = "bleed", pt = {0, 0, 30, 300}, rgb = RP_YELLOW, bleed = true},
			{name = "cyan", pt = {20, 10, 120, 90}, rgb = RP_CYAN},
			{name = "magenta", pt = {300, 200, 380, 260}, rgb = RP_MAGENTA},
			{name = "yellow", pt = {170, 100, 240, 170}, rgb = RP_YELLOW},
		},
		patch_count = 4,
	},
	{
		media = {0, 0, 300, 400},
		text = "Garnet Pier",
		text_at = {30, 300},
		blank = {200, 100},
		patches = {
			{name = "red", pt = {20, 20, 100, 120}, rgb = RP_RED},
			{},
			{},
			{},
		},
		patch_count = 1,
	},
}

// ---------------------------------------------------------------------------------------
// PDF assembly

rp_unit :: proc(channel: u8) -> int {
	return 1 if channel == 255 else 0
}

// Start the next indirect object and remember its byte offset. Its number is its position.
rp_begin_obj :: proc(b: ^strings.Builder, offsets: ^[dynamic]int) {
	append(offsets, strings.builder_len(b^))
	fmt.sbprintf(b, "%d 0 obj\n", len(offsets^))
}

rp_page_content :: proc(p: Rp_Page, out: ^strings.Builder) {
	for i in 0 ..< p.patch_count {
		patch := p.patches[i]
		fmt.sbprintf(
			out,
			"%d %d %d rg %d %d %d %d re f\n",
			rp_unit(patch.rgb[0]),
			rp_unit(patch.rgb[1]),
			rp_unit(patch.rgb[2]),
			patch.pt[0],
			patch.pt[1],
			patch.pt[2] - patch.pt[0],
			patch.pt[3] - patch.pt[1],
		)
	}
	fmt.sbprintf(out, "0 g BT /F1 %d Tf %d %d Td (%s) Tj ET\n", RP_FONT_SIZE, p.text_at[0], p.text_at[1], p.text)
}

// Build a valid PDF from the page table. Offsets, stream lengths and the xref table are
// computed. Objects: 1 catalog, 2 page tree, then (page, content) pairs, then the font.
real_pdf_build :: proc(pages: []Rp_Page, allocator := context.allocator) -> []u8 {
	b := strings.builder_make(allocator)
	defer strings.builder_destroy(&b)
	offsets := make([dynamic]int, 0, 4 + 2 * len(pages), allocator)
	defer delete(offsets)
	kids := strings.builder_make(allocator)
	defer strings.builder_destroy(&kids)
	content := strings.builder_make(allocator)
	defer strings.builder_destroy(&content)

	font_obj := 3 + 2 * len(pages)
	strings.write_string(&b, "%PDF-1.4\n")
	rp_begin_obj(&b, &offsets)
	strings.write_string(&b, "<< /Type /Catalog /Pages 2 0 R >>\nendobj\n")
	for i in 0 ..< len(pages) {
		fmt.sbprintf(&kids, "%d 0 R ", 3 + 2 * i)
	}
	rp_begin_obj(&b, &offsets)
	fmt.sbprintf(&b, "<< /Type /Pages /Kids [%s] /Count %d >>\nendobj\n", strings.to_string(kids), len(pages))

	for p, i in pages {
		rp_begin_obj(&b, &offsets)
		fmt.sbprintf(&b, "<< /Type /Page /Parent 2 0 R /MediaBox [%d %d %d %d]", p.media[0], p.media[1], p.media[2], p.media[3])
		if p.has_crop {
			fmt.sbprintf(&b, " /CropBox [%d %d %d %d]", p.crop[0], p.crop[1], p.crop[2], p.crop[3])
		}
		fmt.sbprintf(&b, " /Resources << /Font << /F1 %d 0 R >> >> /Contents %d 0 R >>\nendobj\n", font_obj, 4 + 2 * i)

		strings.builder_reset(&content)
		rp_page_content(p, &content)
		stream := strings.to_string(content)
		rp_begin_obj(&b, &offsets)
		fmt.sbprintf(&b, "<< /Length %d >>\nstream\n%s\nendstream\nendobj\n", len(stream), stream)
	}
	rp_begin_obj(&b, &offsets)
	strings.write_string(&b, "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>\nendobj\n")

	xref := strings.builder_len(b)
	fmt.sbprintf(&b, "xref\n0 %d\n0000000000 65535 f \n", len(offsets) + 1)
	for off in offsets {
		fmt.sbprintf(&b, "%010d 00000 n \n", off)
	}
	fmt.sbprintf(&b, "trailer\n<< /Size %d /Root 1 0 R >>\nstartxref\n%d\n", len(offsets) + 1, xref)
	strings.write_string(&b, "%%EOF\n")

	text := strings.to_string(b)
	out := make([]u8, len(text), allocator)
	copy(out, text)
	return out
}

// ---------------------------------------------------------------------------------------
// Independent expectations

// The displayed box: the CropBox when present, otherwise the MediaBox.
rp_box :: proc(p: Rp_Page) -> [4]int {
	return p.crop if p.has_crop else p.media
}

rp_box_size :: proc(p: Rp_Page) -> (w, h: int) {
	box := rp_box(p)
	return box[2] - box[0], box[3] - box[1]
}

// The part of a patch inside the displayed box. Absent for a bleed patch.
rp_visible :: proc(p: Rp_Page, patch: Rp_Patch) -> (r: [4]int, ok: bool) {
	box := rp_box(p)
	r = {max(patch.pt[0], box[0]), max(patch.pt[1], box[1]), min(patch.pt[2], box[2]), min(patch.pt[3], box[3])}
	return r, r[0] < r[2] && r[1] < r[3]
}

// The center and the four corners inset by RP_SAMPLE_INSET points. They all lie inside the
// rectangle for any rectangle at least 2 * RP_SAMPLE_INSET + 2 points on each side.
rp_samples :: proc(r: [4]int) -> [5][2]int {
	n := RP_SAMPLE_INSET
	return {{(r[0] + r[2]) / 2, (r[1] + r[3]) / 2}, {r[0] + n, r[1] + n}, {r[2] - n, r[1] + n}, {r[0] + n, r[3] - n}, {r[2] - n, r[3] - n}}
}

// The device pixel holding a page point on a w x h raster of the displayed box. Exact for
// integer points when w and h are integer multiples of the box size. A point on a pixel's
// upper-left corner belongs to that pixel.
rp_px :: proc(p: Rp_Page, pt: [2]int, w, h: int) -> (x, y: int) {
	box := rp_box(p)
	bw, bh := rp_box_size(p)
	return (pt[0] - box[0]) * w / bw, (box[3] - pt[1]) * h / bh
}

// A page-point rectangle as a normalized, top-left based rectangle of the displayed box.
rp_norm_rect :: proc(p: Rp_Page, r: [4]int) -> page.Norm_Rect {
	box := rp_box(p)
	bw, bh := rp_box_size(p)
	lo :: proc(v, extent: int) -> u16 {
		return u16(v * RP_NORM / extent)
	}
	hi :: proc(v, extent: int) -> u16 {
		return u16((v * RP_NORM + extent - 1) / extent)
	}
	return page.Norm_Rect{lo(r[0] - box[0], bw), lo(box[3] - r[3], bh), hi(r[2] - box[0], bw), hi(box[3] - r[1], bh)}
}

rp_near :: proc(px: [4]u8, rgb: [3]u8) -> bool {
	for i in 0 ..< 3 {
		if abs(int(px[i]) - int(rgb[i])) > RP_COLOR_TOLERANCE {
			return false
		}
	}
	return px[3] == 255
}

rp_pixel :: proc(bm: page.Rgba_Bitmap, x, y: int) -> [4]u8 {
	if x < 0 || y < 0 || x >= int(bm.width) || y >= int(bm.height) {
		return {}
	}
	i := (y * int(bm.width) + x) * 4
	return {bm.pixels[i], bm.pixels[i + 1], bm.pixels[i + 2], bm.pixels[i + 3]}
}

rp_count_near :: proc(bm: page.Rgba_Bitmap, rgb: [3]u8) -> (n: int) {
	for y in 0 ..< int(bm.height) {
		for x in 0 ..< int(bm.width) {
			if rp_near(rp_pixel(bm, x, y), rgb) {
				n += 1
			}
		}
	}
	return n
}

// Render through the production source with the real page_source_render and require a clean
// result of exactly the requested size. The caller destroys the bitmap.
real_render :: proc(t: ^testing.T, view: page.Page_Source, index: u32, w, h: u32, loc := #caller_location) -> page.Rgba_Bitmap {
	bm, rerr, res := page.page_source_render(view, index, w, h, nil)
	testing.expect_value(t, res, page.Resource_Error.None, loc)
	testing.expect_value(t, rerr.kind, page.Render_Error_Kind.None, loc)
	testing.expect_value(t, bm.width, w, loc)
	testing.expect_value(t, bm.height, h, loc)
	return bm
}

// Check every visible patch of a page at five interior points and the blank point, on a
// raster of scale times the displayed box size. The bitmap may be a crop of that raster
// whose top-left pixel is origin. Samples outside the bitmap are skipped and counted.
real_expect_patches :: proc(t: ^testing.T, bm: page.Rgba_Bitmap, p: Rp_Page, scale: int, origin: [2]int = {}, loc := #caller_location) -> (checked: int) {
	bw, bh := rp_box_size(p)
	w, h := bw * scale, bh * scale
	for i in 0 ..< p.patch_count {
		patch := p.patches[i]
		vis, visible := rp_visible(p, patch)
		if patch.bleed {
			testing.expect(t, !visible, patch.name, loc = loc)
			continue
		}
		testing.expect(t, visible, patch.name, loc = loc)
		for pt in rp_samples(vis) {
			x, y := rp_px(p, pt, w, h)
			x, y = x - origin[0], y - origin[1]
			if x < 0 || y < 0 || x >= int(bm.width) || y >= int(bm.height) {
				continue
			}
			checked += 1
			got := rp_pixel(bm, x, y)
			if !rp_near(got, patch.rgb) {
				testing.expectf(t, false, "%s patch at point %v pixel (%d, %d): got %v, want %v", patch.name, pt, x, y, got, patch.rgb, loc = loc)
			}
		}
	}
	x, y := rp_px(p, p.blank, w, h)
	x, y = x - origin[0], y - origin[1]
	if x >= 0 && y >= 0 && x < int(bm.width) && y < int(bm.height) {
		checked += 1
		testing.expect(t, rp_near(rp_pixel(bm, x, y), RP_WHITE), "blank point is white", loc = loc)
	}
	return checked
}
