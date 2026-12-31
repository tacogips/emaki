#+test
package key_rules

import "core:testing"

@(test)
control_table :: proc(t: ^testing.T) {
	cases := [?]struct {value: string, control: Control}{
		{"", .Text}, {"a", .Text}, {"\r", .Newline}, {"\n", .Newline}, {"\r\n", .Newline},
		{"\x03", .Newline}, {"\t", .Tab}, {"\x01", .Other}, {"\x7f", .Other},
		{"\u0085", .Other}, {"\uf700", .Other}, {"a\r", .Text}, {"か", .Text},
	}
	for row in cases {
		testing.expect_value(t, control_text(row.value), row.control)
	}
}
