#+build darwin
package main

// A deterministic four page source for the replay driver. Every page is 400 x 300 points and
// carries four words inside the central area. Page index 2 also carries one covering image.
// Pixel (x, y) of page p is {x * 255 / w, y * 255 / h, 60 + 50 * p, 255}. The source counts
// every text, region and render call so the driver can check that no lease is left behind.

import "base:runtime"
import page "emaki:page"

FX_ID :: u64(0xE3BED)
FX_PAGES :: 4
FX_WORDS :: 4

Fx :: struct {
	words:                            [FX_PAGES][FX_WORDS]page.Word_Box,
	blocks:                           [FX_PAGES][1]page.Text_Block,
	regions:                          [FX_PAGES][1]page.Image_Region,
	text_acq, text_rel:               int,
	reg_acq, reg_rel:                 int,
	renders:                          int,
}

fx_texts := [FX_PAGES]string {
	"Page 1 alpha. Page 1 beta.",
	"Page 2 alpha. Page 2 beta.",
	"Page 3 alpha. Page 3 beta.",
	"Page 4 alpha. Page 4 beta.",
}

fx_init :: proc(f: ^Fx) {
	f^ = {}
	for pg in 0 ..< FX_PAGES {
		txt := fx_texts[pg]
		n, start := 0, -1
		for i in 0 ..= len(txt) {
			gap := i == len(txt) || txt[i] == ' '
			if !gap && start < 0 {
				start = i
			}
			if gap && start >= 0 {
				if n < FX_WORDS {
					x0 := u16(3000 + (n % 2) * 2000)
					y0 := u16(3000 + (n / 2) * 1000)
					f.words[pg][n] = page.Word_Box{uint(start), uint(i), page.Norm_Rect{x0, y0, x0 + 1500, y0 + 500}}
					n += 1
				}
				start = -1
			}
		}
		f.blocks[pg][0] = page.Text_Block{id = u32(pg + 1), text = txt, words = f.words[pg][:n]}
	}
	f.regions[2][0] = page.Image_Region{9, page.Norm_Rect{0, 0, 10000, 10000}}
}

@(private = "file")
fx_of :: proc(raw: rawptr) -> ^Fx {
	return cast(^Fx)raw
}

@(private = "file")
fx_id :: proc(raw: rawptr) -> u64 {
	return FX_ID
}

@(private = "file")
fx_count :: proc(raw: rawptr) -> u32 {
	return FX_PAGES
}

@(private = "file")
fx_meta :: proc(raw: rawptr, pg: u32) -> (page.Page_Meta, bool) {
	if pg >= FX_PAGES {
		return {}, false
	}
	return page.Page_Meta{width = 400, height = 300}, true
}

@(private = "file")
fx_release_text :: proc(owner: rawptr) {
	fx_of(owner).text_rel += 1
}

@(private = "file")
fx_release_regions :: proc(owner: rawptr) {
	fx_of(owner).reg_rel += 1
}

@(private = "file")
fx_text :: proc(raw: rawptr, pg: u32, allocator: runtime.Allocator) -> (page.Text_Layer_Lease, bool, page.Resource_Error) {
	f := fx_of(raw)
	if pg >= FX_PAGES {
		return {}, false, .None
	}
	f.text_acq += 1
	return page.Text_Layer_Lease{layer = page.Text_Layer{blocks = f.blocks[pg][:]}, owner = f, release = fx_release_text}, true, .None
}

@(private = "file")
fx_regions :: proc(raw: rawptr, pg: u32, allocator: runtime.Allocator) -> (page.Image_Region_Lease, page.Resource_Error) {
	f := fx_of(raw)
	if pg >= FX_PAGES {
		return {}, .None
	}
	f.reg_acq += 1
	regions := f.regions[pg][:]
	if pg != 2 {
		regions = nil
	}
	return page.Image_Region_Lease{regions = regions, owner = f, release = fx_release_regions}, .None
}

@(private = "file")
fx_render :: proc(raw: rawptr, pg, w, h: u32, cancel: ^page.Cancel_Token, allocator: runtime.Allocator) -> (page.Rgba_Bitmap, page.Render_Error, page.Resource_Error) {
	f := fx_of(raw)
	if pg >= FX_PAGES {
		return {}, page.Render_Error{kind = .Page_Out_Of_Range}, .None
	}
	f.renders += 1
	bm, res := page.bitmap_init(w, h, allocator)
	if res != .None {
		return {}, {}, res
	}
	for y in 0 ..< h {
		for x in 0 ..< w {
			i := (int(y) * int(w) + int(x)) * 4
			bm.pixels[i + 0] = u8(x * 255 / w)
			bm.pixels[i + 1] = u8(y * 255 / h)
			bm.pixels[i + 2] = u8(60 + 50 * pg)
			bm.pixels[i + 3] = 255
		}
	}
	return bm, {}, .None
}

fx_table := page.Page_Source_Table {
	source_id     = fx_id,
	page_count    = fx_count,
	page_meta     = fx_meta,
	text_layer    = fx_text,
	image_regions = fx_regions,
	render        = fx_render,
}
