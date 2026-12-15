package main

// Writes the deterministic 12x16 PNG, JPEG and WebP fixture pages of color (12, 34, 56)
// into the directory given as the only argument. Used by check.py to feed the compiled
// consumer; the bytes are the same ones the package tests generate in memory.

import "core:fmt"
import "core:os"
import fx ".."

main :: proc() {
	if len(os.args) != 2 {
		fmt.eprintln("usage: gen DIR")
		os.exit(2)
	}
	dir := os.args[1]
	png := fx.png_solid(12, 16, 12, 34, 56, 255)
	jpg := fx.jpeg_solid(12, 16, 12, 34, 56)
	webp := fx.webp_solid(12, 16, 12, 34, 56)
	names := [3]string{"page.png", "page.jpg", "page.webp"}
	data := [3][]u8{png, jpg, webp}
	for i in 0 ..< 3 {
		path := fmt.aprintf("%s/%s", dir, names[i])
		if !fx.write_file(path, data[i]) {
			fmt.eprintfln("cannot write %s", path)
			os.exit(1)
		}
		fmt.println(path)
		delete(path)
	}
	delete(png)
	delete(jpg)
	delete(webp)
}
