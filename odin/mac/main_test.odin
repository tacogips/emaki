#+build darwin
#+test
package main

import "core:strings"
import "core:testing"
import "core:unicode/utf8"
import msync "sync"

// update_title truncates with align_down: a scalar straddling the limit is dropped whole.
@(test)
test_title_truncation_keeps_valid_utf8 :: proc(t: ^testing.T) {
	for pad in 0 ..< 4 {
		sb := strings.builder_make(context.temp_allocator)
		for _ in 0 ..< 318 + pad {
			strings.write_byte(&sb, 'x')
		}
		strings.write_string(&sb, "猫猫猫") // 3-byte scalars straddle the 320-byte limit
		full := strings.to_string(sb)
		cut := full[:msync.align_down(full, 320, 0)]
		testing.expectf(t, len(cut) <= 320 && utf8.valid_string(cut), "pad %d: cut at %d is invalid", pad, len(cut))
		testing.expectf(t, len(cut) >= 318, "pad %d: dropped more than one scalar (%d)", pad, len(cut))
	}
}

@(test)
test_cli_accepts_documented_forms :: proc(t: ^testing.T) {
	c := parse_cli([]string{"emaki"})
	testing.expect(t, c.ok && c.mode == .Edit && c.path == "", "scratch")

	c = parse_cli([]string{"emaki", "notes.txt"})
	testing.expect(t, c.ok && c.mode == .Edit && c.path == "notes.txt", "file")

	c = parse_cli([]string{"emaki", "--", "-odd name"})
	testing.expect(t, c.ok && c.path == "-odd name", "path after --")

	when EMAKI_SMOKE {
		c = parse_cli([]string{"emaki", "--smoke"})
		testing.expect(t, c.ok && c.mode == .Smoke && c.path == "", "smoke")
	}
}

@(test)
test_cli_rejects_before_io :: proc(t: ^testing.T) {
	cases := [][]string {
		{"emaki", "--bogus"},
		{"emaki", "-s"},
		{"emaki", "--"},
		{"emaki", ""},
		{"emaki", "a", "b"},
		{"emaki", "--smoke", "file"},
		{"emaki", "file", "--smoke"},
		{"emaki", "--", ""},
		{"emaki", "--", "a", "b"},
	}
	for args in cases {
		c := parse_cli(args)
		testing.expectf(t, !c.ok, "%v must be rejected", args)
		testing.expectf(t, c.msg != "", "%v needs a message", args)
	}
}

when EMAKI_SMOKE {
	@(test)
	test_smoke_fixture_has_scrollable_rows :: proc(t: ^testing.T) {
		f, made := smoke_fixture()
		testing.expect(t, made)
		defer delete(f)
		rows := 0
		for b in transmute([]u8)f {
			if b == '\n' {
				rows += 1
			}
		}
		testing.expect_value(t, rows, SMOKE_LINES)
		testing.expect(t, len(f) > 7 && f[:7] == "a😀b\n", "first row has the 4-byte emoji")
	}
}

@(test)
test_cli_boundaries :: proc(t: ^testing.T) {
	// `--` makes a switch-looking token a path, including `--smoke` and `--`
	c := parse_cli([]string{"emaki", "--", "--smoke"})
	testing.expect(t, c.ok && c.mode == .Edit && c.path == "--smoke", "path after -- is literal")
	c = parse_cli([]string{"emaki", "--", "--"})
	testing.expect(t, c.ok && c.path == "--", "-- as the path")
	c = parse_cli([]string{})
	testing.expect(t, c.ok && c.mode == .Edit && c.path == "", "no argv")
	c = parse_cli([]string{"emaki", "メモ 1.txt"})
	testing.expect(t, c.ok && c.path == "メモ 1.txt", "unicode path")
	for a in ([]string{"-", "-x", "--help", "--smoke=1", "--SMOKE"}) {
		c = parse_cli([]string{"emaki", a})
		testing.expectf(t, !c.ok && c.msg != "", "%q must be rejected", a)
	}
	c = parse_cli([]string{"emaki", "--smoke", "x"})
	testing.expect(t, !c.ok && c.path == "", "no path on rejection")

	// Differential: every argv of up to three tokens over a small vocabulary is accepted
	// exactly when it matches the documented grammar.
	vocab := [?]string{"", "--", "--smoke", "-x", "p"}
	args: [4]string
	args[0] = "emaki"
	for n in 0 ..= 3 {
		total := 1
		for _ in 0 ..< n {
			total *= len(vocab)
		}
		for code in 0 ..< total {
			cc := code
			for i in 0 ..< n {
				args[1 + i] = vocab[cc % len(vocab)]
				cc /= len(vocab)
			}
			got := parse_cli(args[:1 + n])
			want := false
			switch n {
			case 0:
				want = true
			case 1:
				a := args[1]
				want = a != "" && a[0] != '-'
				when EMAKI_SMOKE {want = want || a == "--smoke"}
			case 2:
				want = args[1] == "--" && args[2] != ""
			}
			if !testing.expectf(t, got.ok == want, "%v: ok=%v want %v", args[:1 + n], got.ok, want) {
				return
			}
		}
	}
}

when !EMAKI_SMOKE {
	@(test)
	test_cli_shipped_refuses_smoke_flags :: proc(t: ^testing.T) {
		for flag in ([]string{"--smoke", "--smoke-vim", "--smoke-hop"}) {
			for args in ([][]string{
				{"emaki", flag},
				{"emaki", "--vim", flag},
				{"emaki", flag, "file"},
				{"emaki", "file", flag},
			}) {
				c := parse_cli(args)
				testing.expectf(t, !c.ok && c.mode == .Edit && !c.vim && c.path == "", "%v must carry nothing", args)
				testing.expect_value(t, c.msg, "unknown switch")
			}
		}
		c := parse_cli([]string{"emaki", "--", "--smoke"})
		testing.expect(t, c.ok && c.mode == .Edit && c.path == "--smoke")
	}
}
