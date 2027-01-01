#+build darwin
#+test
package main

@(require) import "core:testing"
@(require) import vs "../vim_status"

when EMAKI_SMOKE {
	@(test)
	test_prompt_emission_requires_prefix_and_body :: proc(t: ^testing.T) {
		for want in ([]string{":w", "/zzzz"}) {
			status := vs.Emit_Stats{count = 2}
			status.runs[0] = {role = .Prefix, length = 1}
			status.runs[0].bytes[0] = want[0]
			status.runs[1] = {role = .Body, length = len(want)-1}
			copy(status.runs[1].bytes[:], transmute([]u8)want[1:])
			testing.expect(t, vim_smoke_prompt_matches(&status, want))
			bad := status
			bad.runs[1].role = .Message
			testing.expect(t, !vim_smoke_prompt_matches(&bad, want))
			bad = status
			bad.runs[0], bad.runs[1] = bad.runs[1], bad.runs[0]
			testing.expect(t, !vim_smoke_prompt_matches(&bad, want))
			bad = status
			bad.runs[1].truncated = true
			testing.expect(t, !vim_smoke_prompt_matches(&bad, want))
			bad = status
			bad.runs[1].bytes[0] = '!'
			testing.expect(t, !vim_smoke_prompt_matches(&bad, want))
			status.count = 1
			testing.expect(t, !vim_smoke_prompt_matches(&status, want))
		}
	}
}
