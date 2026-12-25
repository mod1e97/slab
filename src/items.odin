package slab

// What is on screen: while it is drawn, everything that can be used says where it is, what it is called and
// what state it is in. Tooltips, Tab, the keys of the lists and VoiceOver work from this.

import "core:fmt"
import "core:hash"
import "core:math"
import "core:time"

Role :: enum u8 {Button, Toggle, Tab, Row, Field, Text, Label, Splitter}
Fold :: enum u8 {None, Open, Closed}
Item :: struct {
	r:          Rect,    // the visible part
	id:         u64,     // the same in the next frame
	role:       Role,
	label, tip: string,
	on, off:    bool,
	quiet:      bool,    // a label that is not read out when it appears
	menu:       bool,    // has one on the right button
	fold:       Fold,
	level:      int,     // of a row in its tree, or where a divider is, in percent
	least, most: int,    // where a divider can be
	away:       bool,    // a row out of view, only there for VoiceOver
	row:        int,     // in the list of the sidebar, also for the buttons on a row; -1 elsewhere, -2 and down in the palette
	focus:      Focus,   // of a field
	buf:        ^Buffer, // of a field or the text
}
items: [dynamic]Item
item_row := -1 // for what is added next

@(private = "file") texts: [64*1024]u8 // of the labels. They are also read between frames
@(private = "file") texts_used: int

@(private = "file")
keep :: proc(s: string) -> string {
	n := copy(texts[texts_used:], s)
	defer texts_used += n
	return string(texts[texts_used:][:n])
}

items_clear :: proc() {
	clear(&items)
	texts_used = 0
	item_row = -1
}

add_item :: proc(r: Rect, label: string, role := Role.Button, tip := "", on := false, off := false, loc := #caller_location) -> ^Item {
	@(static) hidden: Item
	seen := intersect(r, gfx.clip)
	away := seen.w < 4 || seen.h < 4
	if away && !(access.on && role == .Row) do return &hidden
	id := u64(loc.line) << 32 | u64(hash.fnv32a(transmute([]u8)tip, hash.fnv32a(transmute([]u8)label)) ~ u32(item_row + 1)*0x9e37_79b1)
	append(&items, Item{r = away ? r : seen, away = away, id = id, role = role, label = keep(label), tip = keep(tip), on = on, off = off, row = item_row})
	return &items[len(items) - 1]
}

focused_item :: proc() -> ^Item {
	for &it in items do switch app.focus {
	case .Control: if it.id == app.control do return &it
	case .List: if it.role == .Row && !it.away && it.row >= 0 && it.row == app.row[app.view] do return &it
	case .Editor: if it.role == .Text do return &it
	case .Find, .Replace, .Search, .Search_With, .Commit, .Palette: if it.role == .Field && it.focus == app.focus do return &it
	}
	return nil
}

focus_item :: proc(it: ^Item) {
	#partial switch it.role {
	case .Field:
		app.focus = it.focus
		if it.buf.single do it.buf.anchor, it.buf.cursor = 0, len(it.buf.text)
	case .Text: app.focus = .Editor
	case .Row:
		if it.row < 0 {
			app.pal_sel = -2 - it.row
			break
		}
		app.focus = .List
		app.row[app.view] = it.row
		app.row_reveal = true
	case:
		app.focus = .Control
		app.control = it.id
		app.control_at = it.r
		app.control_row = it.row >= 0
	}
}

// Tab. A list is one stop, followed by the buttons on its current row.
focus_step :: proc(dir: int) {
	cursor := app.row[app.view]
	seen := false
	for it in items do if it.role == .Row && !it.away && it.row == cursor do seen = true
	if !seen {
		app.row_reveal = true
		frame_build()
	}
	at := focused_item()
	i := at != nil ? int(uintptr(at) - uintptr(&items[0]))/size_of(Item) : dir > 0 ? -1 : 0
	for _ in items {
		i = (i + dir + len(items)) % len(items)
		it := &items[i]
		if it.off || it.role == .Label || it.row >= 0 && it.row != cursor do continue
		focus_item(it)
		return
	}
}

// Does what a click there does.
press :: proc(at: [2]f32, clicks := 1, right := false) {
	mouse := input.mouse
	input.mouse, input.clicks = at, clicks
	input.pressed, input.right_pressed, input.down = !right, right, !right
	frame_build()
	input.down = false
	frame_build()
	if !right do input.mouse = mouse // a menu opens there
	app.by_key = true
}

press_item :: proc(it: Item, clicks := 1, right := false) {
	press({it.r.x + min(it.r.w*0.5, 60), it.r.y + it.r.h*0.5}, clicks, right)
}

list_key :: proc(k: Key) -> bool {
	row := &app.row[app.view]
	page := max(int(gfx.size.y/ROW_H) - 12, 5)
	to := row^
	switch k.code {
	case KEY_UP: to -= 1
	case KEY_DOWN: to += 1
	case KEY_PAGE_UP: to -= page
	case KEY_PAGE_DOWN: to += page
	case KEY_HOME: to = 0
	case KEY_END: to = app.rows - 1
	}
	app.row_reveal = true
	if to != row^ {
		if k.code == KEY_UP && row^ == 0 && app.view == .Search do app.focus = .Search
		row^ = clamp(to, 0, max(app.rows - 1, 0))
		return true
	}
	frame_build()
	at := focused_item()
	if at == nil do return false
	it := at^
	switch {
	case k.code == KEY_RETURN || k.code == KEY_ENTER:
		press_item(it, clicks = 2, right = .Ctrl in k.mods)
	case k.r == ' ': // only a look
		press_item(it)
		app.focus = .List
	case k.code == KEY_RIGHT && it.fold == .Closed, k.code == KEY_LEFT && it.fold == .Open:
		press({it.r.x + 12, it.r.y + it.r.h*0.5})
		app.focus = .List
	case k.code == KEY_RIGHT && it.fold == .Open: row^ = min(row^ + 1, app.rows - 1)
	case k.code == KEY_LEFT:
		if app.view == .Files {
			for i := row^ - 1; i >= 0; i -= 1 do if app.tree[i].depth < app.tree[row^].depth {
				row^ = i
				break
			}
		} else do #reverse for other in items do if other.role == .Row && other.row < it.row && other.level < it.level {
			row^ = other.row
			break
		}
	case: return false
	}
	return true
}

// Scrolls a list to its keyboard cursor. first is the index of its first row, for two lists in one view.
reveal_row :: proc(list: Rect, scroll: ^f32, first, count: int) {
	i := app.row[app.view] - first
	if !app.row_reveal || i < 0 || i >= count do return
	app.row_reveal = false
	scroll^ = clamp(scroll^, f32(i + 1)*ROW_H - list.h, f32(i)*ROW_H)
}

// After everything is drawn: the focus moves on when what had it is gone, and it is marked after a key.
focus_ui :: proc() {
	it := focused_item()
	if it == nil && app.focus != .Editor && !(app.focus == .List && app.rows > 0 && !app.side_hidden) {
		if app.focus == .Control && app.control_row && app.rows > 0 do app.focus = .List
		else {
			was := app.focus
			app.focus = .Editor
			if was == .Control do for &other in items do if !other.off && other.role != .Row && other.role != .Label && inside(other.r, {app.control_at.x + app.control_at.w*0.5, app.control_at.y + app.control_at.h*0.5}) {
				focus_item(&other)
			}
		}
		it = focused_item()
		win.redraw = true
	}
	if it != nil && app.by_key && (app.focus == .List || app.focus == .Control) do outline(it.r, theme.accent, it.role == .Row || it.role == .Tab ? 0 : 4, 2)
}

// The name of what is under the mouse for a while, or of what Tab went to.
tip_ui :: proc() {
	SOON :: 500 * time.Millisecond
	at: ^Item
	#reverse for &it in items do if it.role != .Label && !it.away && inside(it.r, input.mouse) {
		at = &it
		break
	}
	if app.by_key do at = app.focus == .Control ? focused_item() : nil
	if at == nil || at.tip == "" {
		app.tip = 0
		return
	}
	if at.id != app.tip {
		if app.tip == 0 || app.tip_done do app.tip_from = time.tick_now()
		app.tip = at.id
		app.tip_done = false
	}
	if input.down do app.tip_done = true
	if app.tip_done do return
	if wait := SOON - time.tick_since(app.tip_from); wait > 0 && !app.by_key {
		wake_in(wait)
		return
	}
	w := math.ceil(text_width(FONT_SMALL, at.tip)) + 18
	r := Rect{at.r.x + at.r.w*0.5 - w*0.5, at.r.y + at.r.h + 5, w, 24}
	if at.role == .Row do r.x, r.y = at.r.x - w - 8, at.r.y - 1
	else if at.row >= 0 { // over its own row and not the next one, in front of the buttons there
		r.x = at.r.x
		for it in items do if it.row == at.row && it.role == .Button do r.x = min(r.x, it.r.x)
		r.x, r.y = r.x - w - 6, at.r.y - 1
	}
	else if r.y + r.h > gfx.size.y - 4 do r.y = at.r.y - r.h - 5
	r.x = clamp(r.x, 6, max(gfx.size.x - w - 6, 6))
	floating(r)
	text(FONT_SMALL, at.tip, r.x + 9, r.y, r.h, theme.bright, r.x + r.w)
}

// The background of what lies above the rest.
floating :: proc(r: Rect) {
	shadow(r, theme.shade)
	fill({r.x - 1, r.y - 1, r.w + 2, r.h + 2}, theme.edge, 9)
	fill(r, theme.raised, 8)
}

with_keys :: proc(label, keys: string) -> string {return keys == "" ? label : fmt.tprintf("%s   %s", label, keys)}
