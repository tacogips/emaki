#+build darwin
package main

// Compares Lean rows with the production probe through the public Source.
//
// usage: vectors CHILD VECTORS WORK_DIR

import "core:fmt"
import "core:os"
import "core:strings"
import ff "../../../odin/ffmpeg_source"

fail :: proc(message: string) {
	fmt.eprintfln("VECTORS FAIL %s", message)
	os.exit(1)
}

main :: proc() {
	if len(os.args) != 4 {
		os.exit(2)
	}
	provider: ff.Provider
	src, source_error := ff.source(&provider, os.args[1], os.args[1], context.allocator)
	if source_error != .None {
		fail("source")
	}
	data, read_error := os.read_entire_file_from_path(os.args[2], context.allocator)
	if read_error != nil {
		fail("cannot read vectors")
	}
	defer delete(data)
	path := fmt.aprintf("%s/vector.mkv", os.args[3])
	defer delete(path)

	text := string(data)
	rows := 0
	for line in strings.split_lines_iterator(&text) {
		if line == "" {
			continue
		}
		f := strings.fields(line)
		defer delete(f)
		if len(f) != 5 || f[0] != "rate" || f[3] != "=" {
			fail(line)
		}
		script := fmt.aprintf(
			`probe
{{"streams":[{{"width":1,"height":1,"avg_frame_rate":"%s/%s","duration":"1"}}]}}`,
			f[1],
			f[2],
		)
		defer delete(script)
		if os.write_entire_file_from_string(path, script) != nil {
			fail("cannot write script")
		}
		info, probe_error := src.probe(src.ctx, path, {}, nil)
		got := fmt.tprintf("%d", info.rate)
		if probe_error != .None || got != f[4] {
			fmt.eprintfln("%s: production gave %s %v", line, got, probe_error)
			fail("mismatch")
		}
		rows += 1
		free_all(context.temp_allocator)
	}
	counts := ff.stats(&provider)
	if rows == 0 || counts.spawned != u64(rows) || counts.reaped != u64(rows) || counts.unresolved != 0 {
		fail("child accounting")
	}
	fmt.printfln("VECTORS OK rows=%d", rows)
}
