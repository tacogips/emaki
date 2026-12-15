#+build darwin
package main

// Demo content. All strings are literals or live in the Data buffers, which outlive every
// view_load/view_update call (the view copies what it keeps, so nothing here is borrowed
// after the call returns).

import "core:fmt"
import bi "../interaction"

PANEL_COUNT :: 5
MAX_PANEL_ITEMS :: 24
MAX_TOOLBAR :: 16

// Item ids used by the host.
ID_THEME :: u64(1) // toolbar icon button: light/dark
ID_REFRESH :: u64(2) // toolbar icon-label button: refresh the counters
ID_SPIN :: u64(3) // toolbar toggle: spinner on/off
ID_PILL_A :: u64(4)
ID_PILL_B :: u64(5)
ID_CHIP_BASE :: u64(100) // chip for panel k is ID_CHIP_BASE + k
ID_ADD_BASE :: u64(200) // add chip for panel k is ID_ADD_BASE + k

Data :: struct {
	dark:      bool,
	spin_on:   bool,
	pill:      int, // 0 or 1
	refreshes: int,
	value_a:   [24]u8,
	value_b:   [24]u8,
	panels:    [PANEL_COUNT]bi.Panel,
	items:     [PANEL_COUNT][MAX_PANEL_ITEMS]bi.Item,
	toolbar:   [MAX_TOOLBAR * 2]bi.Item,
	ntoolbar:  int,
}

PANEL_TITLES := [PANEL_COUNT]string{"Overview", "Controls", "Badges and chips", "Icons", "Activity"}

data_init :: proc(d: ^Data) {
	d.dark = true
	d.spin_on = true
}

@(private = "file")
put :: proc(list: []bi.Item, n: ^int, it: bi.Item) {
	list[n^] = it
	n^ += 1
}

// data_content fills the arrays in place and returns the Content that borrows them.
data_content :: proc(d: ^Data) -> bi.Content {
	for k in 0 ..< PANEL_COUNT {
		d.panels[k] = bi.Panel {
			id       = u64(k + 1),
			height   = 150 if k != 3 else 190,
			title    = PANEL_TITLES[k],
			subtitle = "Bento panel" if k % 2 == 0 else "",
			has_subtitle = k % 2 == 0,
		}
	}
	va := fmt.bprintf(d.value_a[:], "%d", 1200 + d.refreshes * 7)
	vb := fmt.bprintf(d.value_b[:], "%d.%d%%", 40 + d.refreshes % 50, d.refreshes % 10)

	n := 0
	it := d.items[0][:]
	put(it, &n, bi.Item{kind = .Stat_Tile, id = 1, title = "Requests", label = va, detail = "last hour", description = "Total requests"})
	put(it, &n, bi.Item{kind = .Stat_Tile, id = 2, title = "Error rate", label = vb, tone = .Warning})
	d.panels[0].items = it[:n]

	n = 0
	it = d.items[1][:]
	put(it, &n, bi.Item{kind = .Icon_Button, id = 1, icon = .Search, description = "Search"})
	put(it, &n, bi.Item{kind = .Icon_Button, id = 2, icon = .Menu, selected = true, description = "Selected"})
	put(it, &n, bi.Item{kind = .Icon_Button, id = 3, icon = .Pin, disabled = true, description = "Disabled"})
	put(it, &n, bi.Item{kind = .Icon_Label_Button, id = 4, icon = .Open_Pdf, label = "Open"})
	put(it, &n, bi.Item{kind = .Icon_Label_Button, id = 5, icon = .Run_Ocr, label = "Disabled", disabled = true})
	put(it, &n, bi.Item{kind = .Toggle, id = 6, selected = d.pill == 0, label = "toggle"})
	put(it, &n, bi.Item{kind = .Toggle, id = 7, selected = true, compact = true})
	put(it, &n, bi.Item{kind = .Header_Button, id = 8, label = "Header"})
	put(it, &n, bi.Item{kind = .Sidebar_Toggle, id = 9, collapsed = true})
	d.panels[1].items = it[:n]

	n = 0
	it = d.items[2][:]
	put(it, &n, bi.Item{kind = .Badge, id = 1, label = "Stable", tone = .Positive, icon = .Pin})
	put(it, &n, bi.Item{kind = .Badge, id = 2, label = "Beta", tone = .Accent})
	put(it, &n, bi.Item{kind = .Badge, id = 3, label = "Deprecated", tone = .Warning, icon = .Warning_Triangle})
	put(it, &n, bi.Item{kind = .Chip, id = 4, label = "alpha", removable = true})
	put(it, &n, bi.Item{kind = .Chip, id = 5, label = "beta (fixed)"})
	put(it, &n, bi.Item{kind = .Add_Chip, id = 6, label = "+ add"})
	put(it, &n, bi.Item{kind = .Label, id = 7, label = "日本語のテキストも切り詰められます", tone = .Muted})
	d.panels[2].items = it[:n]

	n = 0
	it = d.items[3][:]
	for ic in 1 ..< int(max(bi.Icon)) + 1 {
		put(it, &n, bi.Item{kind = .Icon_Glyph, id = u64(ic), icon = bi.Icon(ic), width = 28})
	}
	d.panels[3].items = it[:n]

	n = 0
	it = d.items[4][:]
	put(it, &n, bi.Item{kind = .Spinner, id = 1, label = "Working", min_height = 28})
	put(it, &n, bi.Item{kind = .Pill, id = 2, label = "Day", selected = d.pill == 0})
	put(it, &n, bi.Item{kind = .Pill, id = 3, label = "Week", selected = d.pill == 1})
	d.panels[4].items = it[:n]

	t := 0
	tb := d.toolbar[:]
	put(tb, &t, bi.Item{kind = .Icon_Button, id = ID_THEME, icon = .Settings_Gear, description = "Toggle light/dark"})
	put(tb, &t, bi.Item{kind = .Icon_Label_Button, id = ID_REFRESH, icon = .Refresh, label = "Refresh", description = "Refresh counters"})
	put(tb, &t, bi.Item{kind = .Toggle, id = ID_SPIN, selected = d.spin_on, compact = true, description = "Spinner"})
	put(tb, &t, bi.Item{kind = .Pill, id = ID_PILL_A, label = "Day", selected = d.pill == 0})
	put(tb, &t, bi.Item{kind = .Pill, id = ID_PILL_B, label = "Week", selected = d.pill == 1})
	for k in 0 ..< PANEL_COUNT {
		put(tb, &t, bi.Item{kind = .Chip, id = ID_CHIP_BASE + u64(k), label = PANEL_TITLES[k], removable = true, has_target = true, target = u64(k + 1)})
		put(tb, &t, bi.Item{kind = .Add_Chip, id = ID_ADD_BASE + u64(k), label = PANEL_TITLES[k], has_target = true, target = u64(k + 1)})
	}
	d.ntoolbar = t

	return bi.Content{panels = d.panels[:], toolbar = tb[:t]}
}
