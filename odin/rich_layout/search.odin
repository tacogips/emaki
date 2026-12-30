package rich_layout

when ODIN_TEST {
	@(private, thread_local)
	search_hints_disabled: bool
}

// A partition index is correct only if its predecessor satisfies the
// predicate and its successor does not. This also handles duplicate keys.
// Only partition indices in [0, len(values)] can index the adjacent keys.
// Clamp the saved index before use, even when the slice has changed.
// lifetime: the caller owns the cursor for the duration of the search.
@(private)
hinted_search :: #force_inline proc(
	values: []$T, key: uint, hint: ^int,
	$project: proc(T) -> uint, $plain: proc([]T, uint) -> int, $inclusive: bool,
) -> int {
	when ODIN_TEST {
		if search_hints_disabled {return plain(values, key)}
	}
	at := clamp(hint^, 0, len(values))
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
