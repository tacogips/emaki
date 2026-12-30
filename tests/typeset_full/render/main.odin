package main

// Renders one document through the public typeset package and prints what came
// out: the status, the reason with its place and message, the notices and the
// size and SHA-256 of "W H\n" followed by RGBA8 for every page.
//
//	render COMPILER SCRATCH_ROOT FILE [PAGE_DIR]
//	render --digest PNG...
//
// The second form prints the same page lines for PNG files that the check
// compiled itself, so that both sides are decoded by one decoder.
//
// The syntax follows the extension: .typ, .tex, or .dj with its first request.

import "core:crypto/sha2"
import "core:fmt"
import "core:os"
import "core:strings"
import markup "../../../odin/markup"
import typeset "../../../odin/typeset"

digest :: proc(png: []u8) -> (width, height: int, hex: string, ok: bool) {
	img := typeset.decode_image(png, context.allocator) or_return
	defer typeset.image_destroy(&img, context.allocator)
	head := fmt.tprintf("%d %d\n", img.width, img.height)
	ctx: sha2.Context_256
	sha2.init_256(&ctx)
	sha2.update(&ctx, transmute([]u8)head)
	sha2.update(&ctx, img.rgba)
	sum: [32]u8
	sha2.final(&ctx, sum[:])
	b := strings.builder_make(context.temp_allocator)
	for byte in sum {
		fmt.sbprintf(&b, "%02x", byte)
	}
	return img.width, img.height, strings.to_string(b), true
}

run :: proc(compiler, root, path, pages_dir: string) -> int {
	data, rerr := os.read_entire_file_from_path(path, context.allocator)
	if rerr != nil {
		fmt.eprintfln("render: cannot read %s", path)
		return 2
	}
	defer delete(data)
	format := markup.Format.Djot
	if strings.has_suffix(path, ".typ") {
		format = .Typst
	} else if strings.has_suffix(path, ".tex") {
		format = .Latex
	}
	doc, perr := markup.parse(string(data), context.allocator, format)
	if perr != .None {
		fmt.printfln("parse %v", perr)
		return 0
	}
	defer markup.destroy(&doc)
	cfg := typeset.Config {
		compiler     = compiler,
		scratch_root = root,
		identity     = 1,
		generation   = 1,
	}
	detail: typeset.Detail
	result, err := typeset.render(&cfg, &doc, 0, context.allocator, context.allocator, &detail)
	defer markup.result_destroy(&result)
	view := markup.view(&result)
	status := view.status if err == .None else markup.Status.Unsupported
	message := typeset.detail_message(&detail)
	fmt.printfln("result %v %v %d %d %d %s", status, detail.reason, detail.line, detail.column, detail.notice_total, message)
	for i in 0 ..< detail.notice_count {
		n := detail.notices[i]
		fmt.printfln("notice %d %d %d", n.line, n.column, int(n.scalar))
	}
	for page, i in view.pages {
		width, height, hex, ok := digest(page.png)
		if !ok {
			fmt.eprintln("render: a page does not decode")
			return 2
		}
		fmt.printfln("page %dx%d:%s", width, height, hex)
		if pages_dir != "" {
			name := fmt.tprintf("%s/page-%d.png", pages_dir, i + 1)
			if os.write_entire_file(name, page.png) != nil {
				return 2
			}
		}
	}
	return 0
}

digest_files :: proc(paths: []string) -> int {
	for path in paths {
		data, err := os.read_entire_file_from_path(path, context.allocator)
		if err != nil {
			fmt.eprintfln("render: cannot read %s", path)
			return 2
		}
		defer delete(data)
		width, height, hex, ok := digest(data)
		if !ok {
			fmt.eprintfln("render: %s does not decode", path)
			return 2
		}
		fmt.printfln("page %dx%d:%s", width, height, hex)
	}
	return 0
}

main :: proc() {
	if len(os.args) > 2 && os.args[1] == "--digest" {
		os.exit(digest_files(os.args[2:]))
	}
	if len(os.args) != 4 && len(os.args) != 5 {
		fmt.eprintln("usage: render COMPILER SCRATCH_ROOT FILE [PAGE_DIR]")
		os.exit(2)
	}
	os.exit(run(os.args[1], os.args[2], os.args[3], os.args[4] if len(os.args) == 5 else ""))
}
