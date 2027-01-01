#+build darwin
#+test
package main

import "core:testing"
import "../editor"

@(test)
test_cli_vim_default_off_and_opt_in :: proc(t: ^testing.T) {
	c := parse_cli([]string{"emaki"})
	testing.expect(t, c.ok && !c.vim, "Vim is off by default")
	when EMAKI_SMOKE {testing.expect(t, !c.smoke_vim, "Vim smoke is off by default")}
	c = parse_cli([]string{"emaki", "notes.txt"})
	testing.expect(t, c.ok && !c.vim && c.path == "notes.txt", "a path does not enable Vim")
	when EMAKI_SMOKE {
		c = parse_cli([]string{"emaki", "--smoke"})
		testing.expect(t, c.ok && !c.vim && c.mode == .Smoke && !c.smoke_vim, "--smoke is unchanged")
	}

	c = parse_cli([]string{"emaki", "--vim"})
	testing.expect(t, c.ok && c.vim && c.path == "" && c.mode == .Edit, "--vim scratch")
	c = parse_cli([]string{"emaki", "--vim", "notes.txt"})
	testing.expect(t, c.ok && c.vim && c.path == "notes.txt", "--vim PATH")
	c = parse_cli([]string{"emaki", "--vim", "--", "-odd"})
	testing.expect(t, c.ok && c.vim && c.path == "-odd", "--vim -- PATH")
	c = parse_cli([]string{"emaki", "--", "--vim"})
	testing.expect(t, c.ok && !c.vim && c.path == "--vim", "--vim after -- is a literal path")
	when EMAKI_SMOKE {
		c = parse_cli([]string{"emaki", "--smoke-vim"})
		testing.expect(t, c.ok && c.vim && c.smoke_vim && c.mode == .Smoke && c.path == "", "--smoke-vim")
	}
}

@(test)
test_cli_vim_rejections_before_io :: proc(t: ^testing.T) {
	cases := [][]string {
		{"emaki", "--vim", "--vim"},
		{"emaki", "--vim", "--smoke"},
		{"emaki", "--vim", "--smoke-vim"},
		{"emaki", "--smoke-vim", "--vim"},
		{"emaki", "--smoke-vim", "file"},
		{"emaki", "file", "--smoke-vim"},
		{"emaki", "--smoke", "--smoke-vim"},
		{"emaki", "--vim", "--"},
		{"emaki", "--vim", ""},
		{"emaki", "--vim", "a", "b"},
		{"emaki", "--vim", "--bogus"},
		{"emaki", "file", "--vim"},
		{"emaki", "--", "a", "--vim"},
	}
	for args in cases {
		c := parse_cli(args)
		testing.expectf(t, !c.ok && c.msg != "" && !c.vim, "%v must be rejected", args)
		when EMAKI_SMOKE {testing.expectf(t, !c.smoke_vim, "%v must not retain Vim smoke", args)}
		testing.expectf(t, c.path == "", "%v must not retain a path", args)
	}
}

@(test)
test_vim_config_reaches_the_engine_before_init :: proc(t: ^testing.T) {
	// The CLI result maps to cfg.vim_enabled before engine_init, for scratch and files alike.
	for vim_on in ([]bool{false, true}) {
		cfg := editor.config_default()
		testing.expect(t, !cfg.vim_enabled, "the engine default is off")
		cfg.vim_enabled = vim_on
		e: editor.Engine
		testing.expect_value(t, editor.engine_init(&e, "abc\n", cfg), editor.Error.None)
		testing.expect_value(t, editor.engine_vim_enabled(&e), vim_on)
		// Vim starts in Normal: text is forbidden until Insert; disabled never forbids.
		testing.expect_value(t, editor.engine_allows_text_input(&e), !vim_on)
		editor.engine_destroy(&e)
	}
}
