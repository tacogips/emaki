#+build darwin
#+test
package rich_layout

import "core:testing"
import CF "core:sys/darwin/CoreFoundation"
import CG "core:sys/darwin/CoreGraphics"
import CT "core:sys/darwin/CoreText"

@(test)
fvar_axes_reads_whole_signed_limits_and_rejects_malformed_tables :: proc(tt: ^testing.T) {
	table := [?]u8{
		0, 1, 0, 0, 0, 16, 0, 2, 0, 2, 0, 20, 0, 1, 0, 12,
		'w', 'g', 'h', 't', 0, 100, 0, 0, 1, 144, 0, 0, 3, 132, 0, 0, 0, 0, 1, 0,
		'o', 'p', 's', 'z', 0xFF, 0xFE, 0, 0, 0, 12, 0, 0, 0, 96, 0, 0, 0, 0, 1, 1,
		1, 2, 0, 0, 1, 144, 0, 0, 0, 12, 0, 0,
	}
	set, ok := fvar_axes(table[:])
	testing.expect(tt, ok && set.count == 2)
	testing.expect_value(tt, set.items[0], Axis_Info{0x6F70737A, -2, 12, 96})
	testing.expect_value(tt, set.items[1], Axis_Info{0x77676874, 100, 400, 900})
	for length in 0 ..< len(table) {
		_, accepted := fvar_axes(table[:length])
		testing.expectf(tt, !accepted, "accepted truncation at %d bytes", length)
	}
	for change in ([]struct {offset: int, value: u8}{
		{1, 2}, {11, 19}, {9, 0}, {9, 33}, {5, 255}, {20, 2}, {23, 1},
	}) {
		bad := table
		bad[change.offset] = change.value
		_, accepted := fvar_axes(bad[:])
		testing.expectf(tt, !accepted, "accepted byte %d changed to %d", change.offset, change.value)
	}
	repeated := table
	copy(repeated[36:40], repeated[16:20])
	_, accepted := fvar_axes(repeated[:])
	testing.expect(tt, !accepted)
}

// The caller keeps font alive for both reads.
check_font_table_axes :: proc(tt: ^testing.T, font: rawptr, size: CG.Float) -> bool {
	if !testing.expect(tt, font != nil) {
		return false
	}
	set, fast := font_table_axes(font)
	if !fast {
		return false
	}
	system, ok := coretext_axes(font)
	testing.expectf(tt, ok && set == system, "fvar differs from CoreText at %v pt: %v vs %v", size, set, system)
	return true
}

@(test)
fvar_whole_axes_match_coretext_for_installed_faces :: proc(tt: ^testing.T) {
	start := cf_ledger_snapshot()
	defer {
		acquired, released := cf_ledger_balance(start, cf_ledger_snapshot())
		testing.expect_value(tt, acquired, released)
	}
	families := cf_made(ct_manager_family_names())
	if !testing.expect(tt, families != nil) {
		return
	}
	defer cf_release(families)

	sizes := [?]CG.Float{9, 16, 24, 96}
	accepted := 0
	for size in sizes {
		font := cf_made(rawptr(CT.FontCreateUIFontForLanguage(.System, size, nil)))
		defer cf_release(font)
		if check_font_table_axes(tt, font, size) {
			accepted += 1
		}
	}

	for index in 0 ..< CF.ArrayGetCount(CF.ArrayRef(families)) {
		// lifetime: families retains the borrowed name until enumeration ends.
		family := rawptr(CF.ArrayGetValueAtIndex(CF.ArrayRef(families), index))
		keys := [1]rawptr{rawptr(CT.kFontFamilyNameAttribute)}
		values := [1]rawptr{family}
		attrs := cf_made(rawptr(CF.DictionaryCreate(nil, &keys[0], &values[0], 1,
			&CF.kTypeDictionaryKeyCallBacks, &CF.kTypeDictionaryValueCallBacks)))
		if !testing.expect(tt, attrs != nil) {
			return
		}
		defer cf_release(attrs)
		query := cf_made(rawptr(CT.FontDescriptorCreateWithAttributes(auto_cast attrs)))
		if !testing.expect(tt, query != nil) {
			return
		}
		defer cf_release(query)
		matches := cf_made(ct_descriptor_matching(query, nil))
		if matches == nil {
			continue
		}
		defer cf_release(matches)
		for member in 0 ..< CF.ArrayGetCount(CF.ArrayRef(matches)) {
			// lifetime: matches retains the descriptor through font creation.
			descriptor := CF.ArrayGetValueAtIndex(CF.ArrayRef(matches), member)
			for size in sizes {
				font := cf_made(rawptr(CT.FontCreateWithFontDescriptor(auto_cast descriptor, size, nil)))
				defer cf_release(font)
				if check_font_table_axes(tt, font, size) {
					accepted += 1
				}
			}
		}
	}
	testing.expect(tt, accepted > 0, "no installed face used the table path")
}
