#+build darwin
package rich_layout

// Catalog-aware build entry and the Darwin family snapshot. The pure decision
// logic lives in odin/font_catalog. This file only enumerates CoreText family
// names, resolves a style once before staging and hands the chosen family and
// clamped weight to the existing uncached planner. Nothing here caches layout
// or defines a new cache identity. Callers keep owning font_key and content_key.

import CF "core:sys/darwin/CoreFoundation"
import fc "../font_catalog"

foreign import coretext_families "system:CoreText.framework"

@(default_calling_convention = "c")
foreign coretext_families {
	@(link_name = "CTFontManagerCopyAvailableFontFamilyNames")
	ct_manager_family_names :: proc() -> rawptr ---
}

// Family_Source enumerates installed family names. Names are owned by `a`.
// Tests inject failing or deterministic sources.
Family_Source :: #type proc(a: A) -> (names: []string, err: Error)

// Native_Catalog is a host-owned lazy snapshot. It enumerates at most once per
// successful initialization and keeps provider order. The zero value is empty.
Native_Catalog :: struct {
	catalog:   fc.Catalog,
	ready:     bool,
	attempts:  int,
	successes: int,
}

// Slot_Overrides replaces only the named slot default. A present empty string
// still replaces and therefore resolves to the system face.
Slot_Overrides :: struct {
	sans, serif, mono: Maybe(string),
}

@(private)
free_names :: proc(names: []string, a: A) {
	for name in names {
		if len(name) > 0 {
			delete(name, a)
		}
	}
	if len(names) > 0 {
		delete(names, a)
	}
}

@(private)
map_status :: proc(status: fc.Status) -> Error {
	switch status {
	case .Ok:
		return .None
	case .Invalid_UTF8:
		return .Invalid_Utf8
	case .Overflow:
		return .Overflow
	case .Allocation_Failed:
		return .Out_Of_Memory
	case .Invalid_Color:
		return .Invalid_Data
	}
	return .Invalid_Data
}

// enumerate_families copies every CoreText family name, then releases the
// copied array. Borrowed array elements are copied before the release.
enumerate_families :: proc(a: A) -> (names: []string, err: Error) {
	array := cf_made(ct_manager_family_names())
	if array == nil {
		return nil, .Native
	}
	defer cf_release(array)
	count := int(CF.ArrayGetCount(CF.ArrayRef(array)))
	if count < 0 {
		return nil, .Native
	}
	if count == 0 {
		return nil, .None
	}
	out, make_err := make([]string, count, a)
	if make_err != nil {
		return nil, .Out_Of_Memory
	}
	for index in 0 ..< count {
		value := CF.ArrayGetValueAtIndex(CF.ArrayRef(array), CF.Index(index))
		copied, copy_err := cf_to_owned(value, a)
		if copy_err != .None {
			for name in out[:index] {
				if len(name) > 0 {
					delete(name, a)
				}
			}
			delete(out, a)
			return nil, copy_err
		}
		out[index] = copied
	}
	return out, .None
}

// native_catalog_get returns the owner's catalog, enumerating on first use. A
// failed attempt leaves the owner empty so a later call may retry. The pointer
// stays valid until native_catalog_destroy.
native_catalog_get :: proc(nc: ^Native_Catalog, a: A, source: Family_Source = enumerate_families) -> (^fc.Catalog, Error) {
	if nc == nil {
		return nil, .Invalid_Data
	}
	if nc.ready {
		return &nc.catalog, .None
	}
	nc.attempts += 1
	names, err := source(a)
	if err != .None {
		return nil, err
	}
	defer free_names(names, a)
	staged, status := fc.from_names(names, a)
	if status != .Ok {
		return nil, map_status(status)
	}
	nc.catalog = staged
	nc.ready = true
	nc.successes += 1
	return &nc.catalog, .None
}

// native_catalog_destroy releases the snapshot. It is safe to repeat.
native_catalog_destroy :: proc(nc: ^Native_Catalog) {
	if nc == nil {
		return
	}
	fc.destroy(&nc.catalog)
	nc^ = {}
}

// build_catalog resolves the font style once, then builds through the existing
// uncached planner. The family decision replaces list probing. Weight is
// clamped to [100, 900]. Foreground must be a straight color in [0, 1]. A nil
// catalog takes the first parsed literal, as GPUI does without a catalog.
// On any error the previous plan and every borrow of it stay unchanged.
build_catalog :: proc(
	p: ^Plan,
	w: ^Workspace,
	data: Content,
	options: Options,
	catalog: ^fc.Catalog = nil,
	overrides: Slot_Overrides = {},
) -> Error {
	if p == nil || w == nil || !w.ready {
		return .Invalid_Data
	}
	if err := validate(data, options); err != .None {
		return err
	}
	if fc.validate_color(options.foreground) != .Ok {
		return .Invalid_Data
	}
	sans, serif_name, mono: string
	sans_ptr, serif_ptr, mono_ptr: ^string
	if value, ok := overrides.sans.?; ok {
		sans = value
		sans_ptr = &sans
	}
	if value, ok := overrides.serif.?; ok {
		serif_name = value
		serif_ptr = &serif_name
	}
	if value, ok := overrides.mono.?; ok {
		mono = value
		mono_ptr = &mono
	}
	style, status := fc.resolve_style(catalog, options.font, sans_ptr, serif_ptr, mono_ptr, w.allocator)
	if status != .Ok {
		return map_status(status)
	}
	defer fc.style_destroy(&style)
	adjusted := options
	adjusted.font.weight = style.weight
	return build_with(p, w, data, adjusted, nil, style.family)
}
