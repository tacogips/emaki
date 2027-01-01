package emaki_control_inkcheck

import "core:fmt"
import "core:os"
import "core:strings"
import controls ".."

Image :: struct {
	pixels: []u8, // BGRA unless rgba is set; the caller owns the bytes.
	width, height, stride: int,
	rgba: bool,
}
Found :: struct {
	ink: [4]int,
	first: [2]int,
	faint, strong: [2]int, // column intervals at 15% and 35% coverage
	any: bool,
}
Row :: struct {
	window, control: string,
	scale: int,
	box: [4]int,
	found: Found,
	align: controls.Align,
	pad: int,
	note: string,
	capitals: bool,
}

bounds :: proc "contextless" (box: controls.Rect, scale: int) -> [4]int {
	f := f64(scale)
	return {controls.edge(box.x, f), controls.edge(box.y, f), controls.edge(box.x + box.w, f), controls.edge(box.y + box.h, f)}
}

// lifetime: img borrows pixels owned by the caller. Colors are given in RGB order.
measure :: proc(img: Image, box: [4]int, back, ink: [3]u8) -> Found {
	channel := 0
	for i in 1 ..< 3 {
		if abs(int(ink[i]) - int(back[i])) > abs(int(ink[channel]) - int(back[channel])) do channel = i
	}
	diff := int(ink[channel]) - int(back[channel])
	if diff == 0 do return {}
	offset := channel if img.rgba else 2-channel
	left, top := max(box[0], 0), max(box[1], 0)
	right, bottom := min(box[2], img.width), min(box[3], img.height)
	result := Found{ink = {right, bottom, left, top}, first = {bottom, top}, faint = {right, left}, strong = {right, left}}
	first := false
	for x in left ..< right {
		column := [2]int{bottom, top}
		for y in top ..< bottom {
			delta := int(img.pixels[y*img.stride + x*4 + offset]) - int(back[channel])
			projection := 20 * delta * diff
			full := diff * diff
			if projection >= 3 * full do result.faint = {min(result.faint[0], x), x+1}
			if projection > 7 * full do result.strong = {min(result.strong[0], x), x+1}
			if projection < 5 * full do continue
			column = {min(column[0], y), max(column[1], y+1)}
		}
		if column[1] <= column[0] {
			if result.any do first = true
			continue
		}
		result.any = true
		result.ink = {min(result.ink[0], x), min(result.ink[1], column[0]), x+1, max(result.ink[3], column[1])}
		if !first {
			result.first = {min(result.first[0], column[0]), max(result.first[1], column[1])}
		}
	}
	return result if result.any else {}
}

// A single boundary pixel can cross quarter coverage when blended into the
// attachment. Use the adjacent 15–35% column only when it accounts for the imbalance.
reading :: proc "contextless" (r: Row) -> [4]int {
	f := r.found
	b := f.ink
	if !f.any || r.align != .Center do return b
	left, right := b[0]-r.box[0], r.box[2]-b[2]
	if left == right-2 {
		if f.strong[0] == b[0]+1 && f.strong[1] > f.strong[0] {
			b[0] += 1
		} else if f.faint[1] == b[2]+1 && right > r.pad {
			b[2] += 1
		}
	} else if right == left-2 {
		if f.strong[1] == b[2]-1 && f.strong[1] > f.strong[0] {
			b[2] -= 1
		} else if f.faint[0] == b[0]-1 && left > r.pad {
			b[0] -= 1
		}
	}
	return b
}

rests :: proc "contextless" (r: Row) -> [4]int {
	b := reading(r)
	return {b[0]-r.box[0], b[1]-r.box[1], r.box[2]-b[2], r.box[3]-b[3]}
}

verdict :: proc(r: Row) -> (ok: bool, why: string) {
	if !r.found.any do return false, "missing ink"
	space := rests(r)
	if space[0] < r.pad || space[2] < r.pad do return false, "ink in padding"
	if r.align == .Center && abs(space[0]-space[2]) > 1 do return false, "horizontal rests"
	if r.capitals && abs((r.found.first[0]-r.box[1]) - (r.box[3]-r.found.first[1])) > 1 {
		return false, "capital rests"
	}
	return true, "pass"
}

// lifetime: the caller owns img and rows. The local PPM buffer owns its bytes.
report :: proc(dir, name: string, img: Image, rows: []Row) -> bool {
	if len(dir) == 0 || img.width <= 0 || img.height <= 0 do return false
	head: [80]u8
	header := fmt.bprintf(head[:], "P6\n%d %d\n255\n", img.width, img.height)
	if img.width > (max(int)-len(header)) / 3 / img.height do return false
	bytes, err := make([]u8, len(header) + img.width * img.height * 3)
	if err != nil do return false
	defer delete(bytes)
	copy(bytes, header)
	at := len(header)
	for y in 0 ..< img.height {
		for x in 0 ..< img.width {
			i := y*img.stride + 4*x
			if img.rgba {
				copy(bytes[at:at+3], img.pixels[i:i+3])
			} else {
				bytes[at], bytes[at+1], bytes[at+2] = img.pixels[i+2], img.pixels[i+1], img.pixels[i]
			}
			at += 3
		}
	}
	path: [4096]u8
	if os.write_entire_file(fmt.bprintf(path[:], "%s/%s.ppm",dir,name), bytes) != nil do return false
	table := strings.builder_make()
	defer strings.builder_destroy(&table)
	fmt.sbprintfln(&table, "window\tcontrol\tscale\tbox\tink\tleft top right bottom\tverdict\tnote")
	for row in rows {
		_, why := verdict(row)
		fmt.sbprintfln(&table, "%s\t%s\t%d\t%v\t%v\t%v\t%s\t%s", row.window,row.control,row.scale,row.box,reading(row),rests(row),why,row.note)
	}
	return os.write_entire_file(fmt.bprintf(path[:], "%s/%s.tsv",dir,name), strings.to_string(table)) == nil
}

// Missing destination is allowed when an existing test suite runs these tests without a report.
picture_dir :: proc(buffer: []u8) -> string {
	root := os.get_env("RAVEN_RUN_DIR", context.temp_allocator)
	if root == "" do return ""
	dir := fmt.bprintf(buffer, "%s/pictures", root)
	if err := os.make_directory(dir); err != nil && !os.is_dir(dir) do return ""
	return dir
}

// Converts a straight RGB color to the bytes of a readback.
rgb :: proc "contextless" (c: [4]f32) -> [3]u8 {
	return {u8(c[0]*255+0.5), u8(c[1]*255+0.5), u8(c[2]*255+0.5)}
}
