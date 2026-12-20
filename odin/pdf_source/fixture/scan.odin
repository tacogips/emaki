package pdf_fixture

import "core:fmt"
import "core:strings"

// Rust's block letters: strokes (x, y, width, height) inside a 110 x 160 cell.

Stroke :: struct {
	x, y, w, h: int,
}

LEFT :: Stroke{0, 0, 28, 160}
RIGHT :: Stroke{82, 0, 28, 160}
TOP :: Stroke{0, 0, 110, 28}
MIDDLE :: Stroke{0, 66, 110, 28}
BOTTOM :: Stroke{0, 132, 110, 28}
NONE :: Stroke{}

HELLO :: [5][4]Stroke {
	{LEFT, RIGHT, MIDDLE, NONE},
	{LEFT, TOP, MIDDLE, BOTTOM},
	{LEFT, BOTTOM, NONE, NONE},
	{LEFT, BOTTOM, NONE, NONE},
	{LEFT, RIGHT, TOP, BOTTOM},
}

// A synthetic scan without searchable text. Caller owns the returned PDF.
hello_scan :: proc() -> []u8 {
	// Mirror draw_hello into PDF coordinates. No font or embedded string.
	stream := strings.builder_make()
	defer strings.builder_destroy(&stream)
	strings.write_string(&stream, "0 0 0 rg\n")
	letters := HELLO
	for letter, i in letters {
		// Give O stepped corners and a wider counter so it stays legible after rasterization.
		if i == 4 {
			strings.write_string(&stream,
				"865 610 28 100 re f 967 610 28 100 re f\n" +
				"895 580 70 28 re f 895 712 70 28 re f\n" +
				"875 590 28 28 re f 957 590 28 28 re f\n" +
				"875 702 28 28 re f 957 702 28 28 re f\n")
			continue
		}
		for stroke in letter {
			if stroke.w == 0 {continue}
			fmt.sbprintf(&stream, "%d %d %d %d re f\n",
			             225 + 160*i + stroke.x, 800 - (60 + stroke.y + stroke.h), stroke.w, stroke.h)
		}
	}
	pages := [1]Page_Desc{{media={0,0,1200,800}, content=strings.to_string(stream)}}
	return assemble(pages[:], nil)
}
