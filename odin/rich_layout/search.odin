package rich_layout

when ODIN_TEST {
	@(private, thread_local)
	search_hints_disabled: bool
}

// A partition index is correct only if its predecessor satisfies the
// predicate and its successor does not. This also handles duplicate keys.
// lifetime: the caller owns hint and keeps it local to this sorted slice.
@(private)
hinted_search :: #force_inline proc(
	values: []$T, key: uint, hint: ^int,
	$project: proc(T) -> uint, $plain: proc([]T, uint) -> int, $inclusive: bool,
) -> int {
	when ODIN_TEST {
		if search_hints_disabled {return plain(values, key)}
	}
	at := hint^
	if at == len(values) || !search_precedes(project(values[at]), key, inclusive) {
		if at == 0 || search_precedes(project(values[at - 1]), key, inclusive) {
			return at
		}
	} else if at + 1 == len(values) || !search_precedes(project(values[at + 1]), key, inclusive) {
		hint^ = at + 1
		return at + 1
	}
	hint^ = plain(values, key)
	return hint^
}

@(private)
search_precedes :: #force_inline proc(value, key: uint, $inclusive: bool) -> bool {
	when inclusive {return value <= key}
	return value < key
}

@(private)
uint_key :: proc(value: uint) -> uint {return value}

@(private)
stop_key :: proc(value: Stop) -> uint {return value.offset}

@(private)
source_key :: proc(value: Boundary) -> uint {return value.source}

@(private)
display_key :: proc(value: Boundary) -> uint {return value.display}
