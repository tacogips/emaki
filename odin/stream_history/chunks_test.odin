#+test
package emaki_stream_history

import "core:strings"
import "core:testing"

// Every chunk of content, cut from nothing.
cut_all :: proc(content: string, allocator := context.temp_allocator) -> [dynamic]Chunk {
	out := make([dynamic]Chunk, allocator)
	c := split(content, 0, 0)
	append(&out, c)
	for !c.open {
		c = split(content, c.next, next_column(content, c))
		append(&out, c)
	}
	return out
}

@(test)
split_by_hand :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	c := split("a\r\nb\n", 0, 0)
	testing.expect_value(t, c, Chunk{start = 0, end = 5, next = 5, lines = 3, open = true})

	many := strings.repeat("x\n", 33, context.temp_allocator)
	c = split(many, 0, 0)
	testing.expect_value(t, c, Chunk{start = 0, end = 63, next = 64, lines = 32})

	letters := strings.repeat("a", 5000, context.temp_allocator)
	c = split(letters, 0, 0)
	testing.expect_value(t, c.end, 4096)
	testing.expect_value(t, c.next, 4096)
	testing.expect(t, !c.open && c.lines == 1)
	rest := split(letters, c.next, next_column(letters, c))
	testing.expect(t, rest.open && rest.end == 5000 && rest.column == 0)

	spaced := strings.concatenate({letters[:4000], " ", letters[:999]}, context.temp_allocator)
	testing.expect_value(t, split(spaced, 0, 0).end, 4001)

	// A tab at column 4097 % 4 = 1 takes the next chunk on with that column.
	tabbed := strings.concatenate({"\t", letters[:4095], letters[:10]}, context.temp_allocator)
	first := split(tabbed, 0, 0)
	testing.expect_value(t, first.end, 4096)
	// 4 columns for the tab and 4095 letters.
	second := split(tabbed, first.next, next_column(tabbed, first))
	testing.expect_value(t, second.column, u8((4 + 4095) % 4))
}

@(test)
split_keeps_an_open_cr :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	body := strings.repeat("x\n", 31, context.temp_allocator)
	with_cr := strings.concatenate({body, "y\r"}, context.temp_allocator)
	open := split(with_cr, 0, 0)
	testing.expect(t, open.open, "a CR at the end of the content may still get its LF")
	testing.expect_value(t, open.lines, 33)
	testing.expect_value(t, open.end, len(with_cr))

	grown := strings.concatenate({with_cr, "\nz"}, context.temp_allocator)
	cold := cut_all(grown)
	// Resumed from the open chunk, the cut is the cold one.
	resumed := split(grown, open.start, open.column)
	testing.expect_value(t, len(cold), 2)
	if len(cold) == 2 {
		testing.expect_value(t, resumed, cold[0])
		testing.expect_value(t, split(grown, resumed.next, next_column(grown, resumed)), cold[1])
	}
}

@(test)
split_never_cuts_a_cluster :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	clusters := [3]string{"é", "\U0001F468‍\U0001F469‍\U0001F467", "\U0001F1EF\U0001F1F5"}
	letters := strings.repeat("a", 4200, context.temp_allocator)
	for cluster in clusters {
		// Every place at which the cluster straddles byte 4096.
		for before := 4096 - len(cluster) + 1; before < 4096; before += 1 {
			content := strings.concatenate({letters[:before], cluster, letters[:100]}, context.temp_allocator)
			c := split(content, 0, 0)
			testing.expectf(t, c.end == before, "cluster %q at %d was cut at %d", cluster, before, c.end)
		}
	}
}
