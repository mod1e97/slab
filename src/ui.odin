package slab

// The whole interface, rebuilt from state on every frame. Layout, drawing and mouse
// handling of a thing sit next to each other.

import "core:fmt"
import "core:hash"
import "core:math"
import "core:os"
import "core:slice"
import "core:strings"
import "core:time"
import "core:unicode/utf8"

Hue :: enum u8 {Blue, Purple, Orange, Green, Pink, Cyan, Yellow, Red} // the first six are also the lanes of the graph
Theme :: struct {
	panel, editor, field:           Color,
	hover, selected, line:          Color, // backgrounds of rows
	border, outline, guide, accent: Color, // outline is for fields, which must be found without their text
	thumb, shade:                   Color,
	bright, text, dim, faint, off:  Color, // off is for icons that cannot be pressed now
	button, button_hot, button_down: Color, // what is on, or pressed
	primary, primary_hot, primary_down, on_primary: Color, // the button to press, and its text
	raised, edge:                   Color, // what lies above the rest
	selection, match, caret:        Color,
	added, modified, deleted:       Color,
	diff, diff_strong:              [2]Color, // old side, new side
	hue:                            [Hue]Color,
	brackets:                       [3]Color,
	tokens:                         [Token_Kind]Color,
	strong:                         bool, // more contrast: what is marked with a color has a line too
}

// All text is at least 4.5:1 on what it is drawn on. test/contrast.py checks it.
DARK := Theme{
	panel = {0x1a, 0x1a, 0x1a, 255}, editor = {0x11, 0x13, 0x15, 255}, field = {0x12, 0x14, 0x16, 255},
	hover = {0x25, 0x27, 0x28, 255}, selected = {0x2e, 0x30, 0x32, 255}, line = {0x1b, 0x1e, 0x20, 255},
	border = {0x34, 0x37, 0x38, 255}, outline = {0x68, 0x6c, 0x6e, 255}, guide = {0x26, 0x29, 0x2b, 255}, accent = {0x6f, 0xa3, 0xb8, 255},
	thumb = {0x90, 0x90, 0x90, 110}, shade = {0, 0, 0, 110},
	bright = {0xe6, 0xe8, 0xea, 255}, text = {0xc4, 0xc5, 0xc5, 255}, dim = {0xa6, 0xaa, 0xab, 255}, faint = {0x95, 0x99, 0x9b, 255}, off = {0x56, 0x5a, 0x5c, 255},
	button = {0x21, 0x41, 0x51, 255}, button_hot = {0x2a, 0x52, 0x66, 255}, button_down = {0x1a, 0x34, 0x42, 255},
	primary = {0x2a, 0x5c, 0x76, 255}, primary_hot = {0x33, 0x6b, 0x88, 255}, primary_down = {0x22, 0x4a, 0x60, 255}, on_primary = {0xff, 0xff, 0xff, 255},
	raised = {0x20, 0x22, 0x24, 255}, edge = {0x44, 0x49, 0x4b, 255},
	selection = {0x1d, 0x3f, 0x5c, 255}, match = {0x4a, 0x37, 0x10, 255}, caret = {0xe6, 0xed, 0xf3, 255},
	added = {0x7f, 0xb7, 0x85, 255}, modified = {0xc2, 0xa0, 0x70, 255}, deleted = {0xe8, 0x7a, 0x66, 255},
	diff = {{0x3a, 0x1c, 0x1c, 255}, {0x17, 0x30, 0x20, 255}}, diff_strong = {{0x62, 0x22, 0x22, 255}, {0x19, 0x44, 0x29, 255}},
	hue = {
		.Blue = {0x56, 0xa3, 0xfb, 255}, .Purple = {0xb9, 0x8d, 0xe0, 255}, .Orange = {0xe0, 0x9a, 0x4f, 255}, .Green = {0x6c, 0xc0, 0x8b, 255},
		.Pink = {0xe6, 0x7f, 0x9b, 255}, .Cyan = {0x5f, 0xc4, 0xcf, 255}, .Yellow = {0xd9, 0xc3, 0x4a, 255}, .Red = {0xe8, 0x82, 0x62, 255},
	},
	brackets = {{0xef, 0xcf, 0x34, 255}, {0xd0, 0x94, 0xce, 255}, {0x64, 0xab, 0xfb, 255}},
	tokens = {
		.Text = {0xe6, 0xed, 0xf3, 255}, .Keyword = {0xff, 0x82, 0x79, 255}, .String = {0xa5, 0xd6, 0xff, 255}, .Number = {0x79, 0xc0, 0xff, 255},
		.Comment = {0x9f, 0xa8, 0xb2, 255}, .Function = {0xd2, 0xa8, 0xff, 255}, .Type = {0xff, 0xa6, 0x57, 255}, .Const = {0x79, 0xc0, 0xff, 255},
		.Variable = {0xff, 0xa6, 0x57, 255}, .Tag = {0x7e, 0xe7, 0x87, 255}, .Punct = {0xc9, 0xd1, 0xd9, 255},
		.Heading = {0x79, 0xc0, 0xff, 255}, .Bold = {0xe6, 0xed, 0xf3, 255}, .Italic = {0xe6, 0xed, 0xf3, 255},
	},
}
LIGHT := Theme{
	panel = {0xf3, 0xf4, 0xf5, 255}, editor = {0xff, 0xff, 0xff, 255}, field = {0xff, 0xff, 0xff, 255},
	hover = {0xe8, 0xeb, 0xed, 255}, selected = {0xdc, 0xe1, 0xe4, 255}, line = {0xf2, 0xf5, 0xf7, 255},
	border = {0xd6, 0xd9, 0xdb, 255}, outline = {0x84, 0x89, 0x8c, 255}, guide = {0xe3, 0xe6, 0xe8, 255}, accent = {0x28, 0x68, 0x87, 255},
	thumb = {0x50, 0x55, 0x58, 110}, shade = {0x20, 0x28, 0x2c, 50},
	bright = {0x14, 0x16, 0x18, 255}, text = {0x33, 0x37, 0x39, 255}, dim = {0x4d, 0x52, 0x55, 255}, faint = {0x5b, 0x60, 0x64, 255}, off = {0xa9, 0xae, 0xb1, 255},
	button = {0xbf, 0xd8, 0xe4, 255}, button_hot = {0xab, 0xcb, 0xdb, 255}, button_down = {0x96, 0xbc, 0xd0, 255},
	primary = {0x28, 0x68, 0x87, 255}, primary_hot = {0x1f, 0x57, 0x73, 255}, primary_down = {0x18, 0x47, 0x5f, 255}, on_primary = {0xff, 0xff, 0xff, 255},
	raised = {0xfb, 0xfc, 0xfc, 255}, edge = {0xbd, 0xc2, 0xc5, 255},
	selection = {0xc0, 0xdc, 0xf4, 255}, match = {0xf7, 0xdd, 0x94, 255}, caret = {0x14, 0x16, 0x18, 255},
	added = {0x1c, 0x66, 0x33, 255}, modified = {0x7a, 0x4e, 0x0a, 255}, deleted = {0xa8, 0x2a, 0x1b, 255},
	diff = {{0xff, 0xe9, 0xe7, 255}, {0xdf, 0xf6, 0xe4, 255}}, diff_strong = {{0xff, 0xc9, 0xc4, 255}, {0xa9, 0xe6, 0xb8, 255}},
	hue = {
		.Blue = {0x1a, 0x5f, 0xb8, 255}, .Purple = {0x7d, 0x42, 0xb0, 255}, .Orange = {0x98, 0x4c, 0x05, 255}, .Green = {0x1c, 0x6b, 0x37, 255},
		.Pink = {0xab, 0x2a, 0x55, 255}, .Cyan = {0x0b, 0x64, 0x72, 255}, .Yellow = {0x74, 0x5a, 0x00, 255}, .Red = {0xa8, 0x34, 0x1c, 255},
	},
	brackets = {{0x76, 0x57, 0x00, 255}, {0x94, 0x31, 0x91, 255}, {0x0b, 0x57, 0xb0, 255}},
	tokens = {
		.Text = {0x1f, 0x23, 0x28, 255}, .Keyword = {0xb4, 0x1a, 0x26, 255}, .String = {0x0a, 0x30, 0x69, 255}, .Number = {0x05, 0x50, 0xae, 255},
		.Comment = {0x54, 0x5d, 0x68, 255}, .Function = {0x68, 0x3b, 0xbe, 255}, .Type = {0x8c, 0x35, 0x00, 255}, .Const = {0x05, 0x50, 0xae, 255},
		.Variable = {0x8c, 0x35, 0x00, 255}, .Tag = {0x11, 0x5c, 0x28, 255}, .Punct = {0x1f, 0x23, 0x28, 255},
		.Heading = {0x05, 0x50, 0xae, 255}, .Bold = {0x1f, 0x23, 0x28, 255}, .Italic = {0x1f, 0x23, 0x28, 255},
	},
}
theme := &DARK

// The colors for the system settings. With more contrast all text moves towards the brightest one, and what
// separates things is as strong as the outline of a field.
theme_set :: proc(dark, contrast: bool) {
	@(static) strong: Theme
	theme = dark ? &DARK : &LIGHT
	if !contrast do return
	MORE :: 0.6
	MORE_HUE :: 0.4 // these must stay apart from each other
	MORE_DARK, MORE_LIGHT :: 0.5, 0.3 // the least that is readable on what is marked
	t := theme^
	t.bright = dark ? {255, 255, 255, 255} : {0, 0, 0, 255}
	more :: proc(c: ^Color, to: Color, much: f32 = MORE_HUE) {
		for i in 0 ..< 3 do c[i] = u8(f32(c[i]) + (f32(to[i]) - f32(c[i]))*much)
	}
	for c in ([]^Color{&t.text, &t.dim, &t.faint, &t.outline, &t.accent}) do more(c, t.bright, MORE)
	t.diff, t.strong = t.diff_strong, true
	for c in ([]^Color{&t.added, &t.modified, &t.deleted}) do more(c, t.bright, dark ? MORE_DARK : MORE_HUE)
	for c in ([]^Color{&t.primary, &t.primary_hot, &t.primary_down}) do more(c, {0, 0, 0, 255}, 0.25)
	t.on_primary = {255, 255, 255, 255}
	for &c in t.hue do more(&c, t.bright)
	for &c in t.brackets do more(&c, t.bright, dark ? MORE_DARK : MORE_LIGHT)
	for &c in t.tokens do more(&c, t.bright, dark ? MORE_DARK : MORE_LIGHT)
	t.border, t.edge, t.guide, t.thumb, t.off = t.outline, t.outline, theme.edge, t.dim, theme.outline
	strong = t
	theme = &strong
}

LANG_NAMES := [Lang]string{
	.Plain = "Plain Text", .Ts = "TypeScript", .Php = "PHP", .Odin = "Odin", .C = "C", .Go = "Go", .Rust = "Rust", .Swift = "Swift",
	.Python = "Python", .Shell = "Shell", .Json = "JSON", .Css = "CSS", .Html = "HTML", .Sql = "SQL", .Yaml = "YAML", .Markdown = "Markdown",
}

TITLE_H :: 32
TAB_H :: 35
STATUS_H :: 24
ROW_H :: 22
SIDE_W :: 340

margin: f32 // how far out of view the lists still go. VoiceOver walks from row to row, and the next one must be there

hot :: proc(r: Rect) -> bool {return inside(intersect(r, gfx.clip), input.mouse)}

clicked :: proc(r: Rect) -> bool {return input.pressed && app.drag == nil && hot(r)}

ui :: proc() {
	focus := app.focus
	items_clear()
	margin = access.on ? 50*ROW_H : 0
	follow_tab()
	if !input.down do app.drag = nil
	w, h := gfx.size.x, gfx.size.y
	fill({0, 0, w, h}, theme.editor)

	// What lies above the rest takes the mouse from it.
	mouse, pressed, right, middle, scroll := input.mouse, input.pressed, input.right_pressed, input.middle_pressed, input.scroll
	if app.focus != .Palette do app.pal_mode = .None // a command went elsewhere
	if app.focus != .Commit || len(app.commit.text) > 0 do app.no_message = false
	pal := app.pal_mode != .None
	if pal do input.mouse, input.pressed, input.right_pressed, input.middle_pressed, input.scroll = {-1, -1}, false, false, false, {}

	// A short message is in the status bar, a longer one and a failure get room above it.
	note := app.notice != "" && !app.notice_bad && app.notice_until != {} && text_width(FONT_SMALL, app.notice) < w*0.45
	bottom := h - STATUS_H
	if app.notice != "" && !note do bottom -= notice_ui({0, TITLE_H, w, bottom - TITLE_H})

	side_w := app.side_hidden ? 0 : min(app.side_w, max(w - 420, 170)) // two sides of a diff need the rest
	fill({0, 0, w, TITLE_H}, theme.panel)
	title := app.root == "" ? "slab" : base_name(app.root)
	if app.multi {
		title = app.git.name
		if app.git.status != nil do title = fmt.tprintf("%s — %s", title, app.git.status.branch_shown)
	}
	text(FONT_UI, title, max((w - text_width(FONT_UI, title))*0.5, 80), 0, TITLE_H, theme.dim, w - 44)
	// left of 80 are the close, minimize and zoom buttons
	if icon_button("sidebar.right", app.side_hidden ? "Show Sidebar" : "Hide Sidebar", {w - 35, 4, 28, 24}, 13, keys = "⌘B") do app.side_hidden = !app.side_hidden
	else if clicked({80, 0, w - 120, TITLE_H}) do win.drag_window = true

	edge := Rect{w - side_w - 3, TITLE_H, 6, bottom - TITLE_H}
	on_edge := false
	if !app.side_hidden {
		by: f32
		if by, on_edge = divider(edge, "Sidebar Edge", w - side_w, w, min(420, w - 170), w - 170); by != 0 do app.side_w = clamp(side_w - by, 170, max(w - 420, 170))
		side_w = min(app.side_w, max(w - 420, 170))
		if clicked(edge) {
			if input.clicks == 2 do app.side_w = SIDE_W
			else do app.drag = &app.side_w
			input.pressed = false
		}
		if app.drag == &app.side_w {
			app.side_w = clamp(w - input.mouse.x, 170, max(w - 420, 170))
			side_w = app.side_w
		}
	}

	main := Rect{0, TITLE_H, w - side_w, bottom - TITLE_H}
	{
		old := push_clip(main); defer gfx.clip = old
		tabs_ui({main.x, main.y, main.w, TAB_H})
		body := Rect{main.x, main.y + TAB_H, main.w, main.h - TAB_H}
		if app.active >= len(app.tabs) do welcome_ui(body)
		else {
			t := app.tabs[app.active]
			if t.buf != nil do editor_ui(t.buf, body)
			else do diff_ui(t.diff, body)
		}
	}
	if side_w > 0 {
		side := Rect{w - side_w, TITLE_H, side_w, bottom - TITLE_H}
		old := push_clip(side)
		fill(side, theme.panel)
		fill({side.x, side.y, 1, side.h}, theme.border)
		side_ui({side.x + 1, side.y, side.w - 1, side.h})
		gfx.clip = old
		dragged := app.drag == &app.side_w || app.drag == nil && hot(edge)
		if dragged do win.cursor = .Resize
		if dragged || on_edge do fill({side.x - 1, side.y, 3, side.h}, theme.accent)
	}
	status_ui({0, h - STATUS_H, w, STATUS_H}, note)
	app.nudge = 0

	if pal do input.mouse, input.pressed, input.right_pressed, input.middle_pressed, input.scroll = mouse, pressed, right, middle, scroll
	if pal {
		win.cursor = .Arrow
		items_clear() // nothing else can be used until it closes
		palette_ui()
	}
	if app.focus == focus do focus_ui()
	else do win.redraw = true // what has it now is drawn in the next frame
	tip_ui()
}

// --- widgets

// Applies the wheel, keeps the value in range and handles dragging the thumb. across is sideways.
scroll_in :: proc(r: Rect, value: ^f32, content: f32, across := false) {
	long := across ? r.w : r.h
	limit := max(content - long, 0)
	if hot(r) && app.drag == nil {
		if !across do value^ -= input.scroll.y
		else if abs(input.scroll.x) > abs(input.scroll.y) do value^ -= input.scroll.x
	}
	bar := across ? Rect{r.x, r.y + r.h - 10, r.w, 10} : Rect{r.x + r.w - 10, r.y, 10, r.h}
	if limit > 0 {
		size := max(long*long/content, 28)
		mouse := across ? input.mouse.x - r.x : input.mouse.y - r.y
		if clicked(bar) {
			at := value^/limit*(long - size)
			app.drag = value
			app.drag_from = mouse >= at && mouse < at + size ? mouse - at : size*0.5
			input.pressed = false
		}
		if app.drag == value do value^ = (mouse - app.drag_from)/max(long - size, 1)*limit
	}
	value^ = clamp(value^, 0, limit)
}

// The line at pos (from the top or left of r) can be dragged; a double click goes back to the default.
// Returns whether to highlight it.
// Tab gets to it, then the arrow keys move it. Returns by how much, and whether it has the focus.
divider :: proc(edge: Rect, label: string, pos, size, lo, hi: f32, loc := #caller_location) -> (by: f32, on: bool) {
	it := add_item(edge, label, .Splitter, loc = loc)
	on = app.focus == .Control && app.control == it.id && it.id != 0
	if on && app.nudge != 0 do by = clamp(pos + app.nudge, min(lo, pos), max(hi, pos)) - pos // it can be outside until it is moved
	if by != 0 do win.redraw = true // the item is still where it was
	if on && app.by_key do it.tip = "Arrow keys move it, ↩ puts it back"
	percent :: proc(at, size: f32) -> int {return int(clamp(at/size, 0, 1)*100 + 0.5)}
	it.level, it.least, it.most = percent(pos + by, size), percent(min(lo, pos), size), percent(max(hi, pos), size)
	return by, on && app.by_key
}

drag_split :: proc(r: Rect, pos, lo, hi: f32, split: ^f32, down: bool, label: string) -> bool {
	edge := down ? Rect{r.x, r.y + pos - 4, r.w, 8} : Rect{r.x + pos - 4, r.y, 8, r.h}
	mouse := down ? input.mouse.y - r.y : input.mouse.x - r.x
	by, on := divider(edge, label, pos, down ? r.h : r.w, lo, hi)
	if by != 0 do split^ = clamp((pos + by)/(down ? r.h : r.w), 0.01, 0.99)
	if clicked(edge) {
		input.pressed = false
		if input.clicks == 2 do split^ = 0
		else do app.drag, app.drag_from = split, mouse - pos
	}
	// a click that doesn't move leaves the default alone
	if app.drag == split && abs(mouse - app.drag_from - pos) >= 1 {
		split^ = clamp((mouse - app.drag_from)/(down ? r.h : r.w), 0.01, 0.99)
	}
	if app.drag != split && !(app.drag == nil && hot(edge)) do return on
	win.cursor = down ? .Resize_Down : .Resize
	return true
}

scrollbar :: proc(r: Rect, value: ^f32, content: f32, across := false) { // drawn after the content
	long := across ? r.w : r.h
	limit := content - long
	if limit <= 0 do return
	size := max(long*long/content, 28)
	color := theme.thumb
	if app.drag == value do color.a = 200
	else if !hot(r) do color.a /= 2
	at := value^/limit*(long - size)
	bar := across ? Rect{r.x, r.y + r.h - 10, r.w, 10} : Rect{r.x + r.w - 10, r.y, 10, r.h}
	wide: f32 = app.drag == value || app.drag == nil && hot(bar) ? 8 : 4 // thin, so it covers little, until it is reached for
	fill(across ? Rect{r.x + at, r.y + r.h - wide - 1, size, wide} : Rect{r.x + r.w - wide - 1, r.y + at, wide, size}, color, wide*0.5)
}

// Text that is not the name of something else: VoiceOver reads it when it appears, unless it is quiet.
say :: proc(font: Font_Id, s: string, x, y, h: f32, color: Color, max_x: f32 = max(f32), quiet := false, middle := false, loc := #caller_location) -> f32 {
	end := text(font, s, x, y, h, color, max_x, middle)
	if s != "" do add_item({x, y, end - x, h}, s, .Label, loc = loc).quiet = quiet
	return end
}

icon_button :: proc(name, label: string, r: Rect, size: f32 = 12, on := false, keys := "", off := false, role := Role.Button, loc := #caller_location) -> bool {
	add_item(r, label, role, tip = with_keys(label, keys), on = on, off = off, loc = loc)
	h := hot(r) && !off
	down := h && input.down && app.drag == nil
	if h || on do fill(r, down ? theme.button_down : on ? h ? theme.button_hot : theme.button : theme.selected, 4)
	if on do outline(r, theme.accent, 4, 1)
	icon(name, r, off ? theme.off : h || on ? theme.bright : theme.dim, size)
	return !off && clicked(r)
}

FIELD_LINE :: 18

// A text field. The UI font is proportional, so positions are measured.
field_ui :: proc(b: ^Buffer, r: Rect, focus: Focus, hint: string) {
	on := app.focus == focus
	missing := on && focus == .Commit && app.no_message
	hint := missing ? "Write a commit message first" : hint
	it := add_item(r, hint, .Field)
	it.focus, it.buf = focus, b
	fill(r, theme.field, 4)
	outline(r, missing ? theme.deleted : on ? theme.accent : theme.outline, 4, on ? 2 : 1)
	in_ := Rect{r.x + 7, r.y + 3, r.w - 14, r.h - 6}
	old := push_clip(in_); defer gfx.clip = old
	x_of :: proc(b: ^Buffer, pos: int) -> f32 {
		l := line_at(b, pos)
		return text_width(FONT_UI, string(b.text[b.lines[l]:pos]))
	}
	top := b.single ? in_.y + (in_.h - FIELD_LINE)*0.5 : in_.y + 1
	if inside(r, input.mouse) && inside(old, input.mouse) {
		win.cursor = .IBeam
		if input.pressed && app.drag == nil {
			app.focus = focus
			app.drag = b
		}
	}
	if app.drag == b {
		l := clamp(int((input.mouse.y - top + b.scroll.y)/FIELD_LINE), 0, len(b.lines) - 1)
		x := input.mouse.x - in_.x + b.scroll.x
		pos := b.lines[l]
		for pos < line_end(b, l) && x_of(b, next_pos(b, pos)) - 3 <= x do pos = next_pos(b, pos)
		b.cursor = pos
		if input.pressed {
			if .Shift not_in input.mods do b.anchor = pos
			if input.clicks == 2 do select_word(b, pos)
			if input.clicks == 3 do b.anchor, b.cursor = 0, len(b.text)
			if input.clicks > 1 do app.drag = &app.drag // keep the selection until release
		}
	}
	// keep the cursor in view
	cx := x_of(b, b.cursor)
	cl := line_at(b, b.cursor)
	b.scroll.x = clamp(b.scroll.x, max(cx - in_.w + 4, 0), max(cx - 4, 0))
	if on do b.scroll.y = clamp(b.scroll.y, f32(cl + 1)*FIELD_LINE - in_.h, f32(cl)*FIELD_LINE)
	b.scroll.y = clamp(b.scroll.y, 0, max(f32(len(b.lines))*FIELD_LINE - in_.h, 0))

	if len(b.text) == 0 && !(on && win.marked != "") do text(FONT_UI, hint, in_.x, top, FIELD_LINE, missing ? theme.deleted : theme.faint, in_.x + in_.w)
	b.drawn = {in_.x - b.scroll.x, top - b.scroll.y}
	lo, hi := selection(b)
	for l in 0 ..< len(b.lines) {
		y := top + f32(l)*FIELD_LINE - b.scroll.y
		if y + FIELD_LINE < in_.y || y > in_.y + in_.h do continue
		start, end := b.lines[l], line_end(b, l)
		if on && lo < hi && lo <= end && hi > start {
			x0, x1 := x_of(b, max(lo, start)), x_of(b, min(hi, end))
			fill({in_.x + x0 - b.scroll.x, y, max(x1 - x0, 4), FIELD_LINE}, theme.selection)
		}
		text(FONT_UI, string(b.text[start:end]), in_.x - b.scroll.x, y, FIELD_LINE, theme.bright)
	}
	if on {
		app.caret = {in_.x + cx - b.scroll.x, top + f32(cl)*FIELD_LINE - b.scroll.y, 1, FIELD_LINE}
		if win.marked != "" do marked_ui(FONT_UI)
		else do fill(app.caret, theme.caret)
	}
}

marked_ui :: proc(font: Font_Id) { // text still being composed, drawn over what follows
	c := app.caret
	w := text_width(font, win.marked)
	fill({c.x, c.y, w, c.h}, theme.selected)
	text(font, win.marked, c.x, c.y, c.h, theme.bright)
	fill({c.x, c.y + c.h - 1, w, 1}, theme.bright)
}

mark_color :: proc(m: u8, base: Color) -> Color {
	switch m {
	case 'M', 'T': return theme.modified
	case 'U', 'A', 'R', 'C' + 32: return theme.added
	case 'D', 'C': return theme.deleted
	case '!': return theme.faint
	}
	return base
}

file_icon :: proc(name: string, r: Rect) { // a small colored letter pair says more than a generic glyph
	at := strings.last_index_byte(name, '.')
	ext := name[at + 1:]
	tag, color := "≡", theme.dim
	switch ext {
	case "ts", "mts", "cts": tag, color = "TS", theme.hue[.Blue]
	case "js", "mjs", "cjs": tag, color = "JS", theme.hue[.Yellow]
	case "tsx", "jsx": tag, color = "⚛", theme.hue[.Cyan]
	case "php": tag, color = "<?", theme.hue[.Purple]
	case "json", "jsonc", "lock": tag, color = "{}", theme.hue[.Yellow]
	case "css", "scss": tag, color = "#", theme.hue[.Blue]
	case "html", "vue", "svelte", "xml", "svg": tag, color = "<>", theme.hue[.Orange]
	case "md", "mdx": tag, color = "M↓", theme.hue[.Cyan]
	case "c", "h": tag, color = "C", theme.hue[.Blue]
	case "odin": tag, color = "OD", theme.hue[.Cyan]
	case "go": tag, color = "GO", theme.hue[.Cyan]
	case "rs": tag, color = "RS", theme.hue[.Orange]
	case "swift": tag, color = "SW", theme.hue[.Orange]
	case "metal": tag, color = "MT", theme.hue[.Purple]
	case "py": tag, color = "PY", theme.hue[.Blue]
	case "sh", "bash", "zsh", "env": tag, color = "$", theme.hue[.Green]
	case "yml", "yaml", "toml": tag, color = "Y", theme.hue[.Purple]
	case "sql": tag, color = "DB", theme.hue[.Pink]
	case "png", "jpg", "jpeg", "gif", "webp", "ico", "pdf": tag, color = "▣", theme.hue[.Purple]
	case "gitignore", "gitattributes", "gitmodules": tag, color = "◆", theme.hue[.Red]
	}
	text(FONT_TAG, tag, r.x + (r.w - text_width(FONT_TAG, tag))*0.5, r.y, r.h, color)
}

// --- tabs, status bar, notices

// Files with the same name in different repositories also show the repository.
tab_repo :: proc(tab: Tab) -> string {
	if !app.multi do return ""
	path := tab.buf != nil ? tab.buf.path : tab.diff.path
	for t in app.tabs {
		other := t.buf != nil ? t.buf.path : t.diff.path
		if base_name(other) != base_name(path) do continue
		if r := repo_of(path); r != nil && r != repo_of(other) do return r.name
	}
	return ""
}

TAB_TEXT :: 200 // the longest name, wider ones lose their middle

tabs_ui :: proc(r: Rect) {
	@(static) width_was: f32 // the active tab stays in view when the window, the sidebar or the zoom changes
	if r.w != width_was do app.tab_reveal = true
	width_was = r.w
	r := r
	if len(app.tabs) == 0 do return
	fill(r, theme.panel)
	fill({r.x, r.y + r.h - 1, r.w, 1}, theme.border)
	title :: proc(t: Tab) -> string {return t.buf != nil ? base_name(t.buf.path) : fmt.tprintf("%s (%s)", base_name(t.diff.path), t.diff.label)}
	width :: proc(t: Tab) -> f32 {
		repo := tab_repo(t)
		return math.round(min(text_width(t.preview ? FONT_UI_ITALIC : FONT_UI, title(t)), TAB_TEXT) + (repo == "" ? 0 : text_width(FONT_SMALL, repo) + 8)) + 66
	}
	total, active_x, active_w: f32
	for t, i in app.tabs {
		w := width(t)
		if i == app.active do active_x, active_w = total, w
		total += w
	}
	if total > r.w {
		r.w -= 32
		if icon_button("chevron.down", "Go to File", {r.x + r.w + 4, r.y + 5, 24, 24}, 11, keys = "⌘P") do open_palette(.Files)
	}
	if total > r.w do fill({r.x + r.w, r.y, 1, r.h}, theme.border)
	if app.tab_reveal do app.tab_scroll = clamp(app.tab_scroll, active_x + active_w - r.w, active_x)
	app.tab_reveal = false
	if hot(r) do app.tab_scroll -= abs(input.scroll.x) > abs(input.scroll.y) ? input.scroll.x : input.scroll.y
	app.tab_scroll = clamp(app.tab_scroll, 0, max(total - r.w, 0))
	old := push_clip(r); defer gfx.clip = old

	x := r.x - app.tab_scroll
	close := -1
	for t, i in app.tabs {
		w := width(t)
		tr := Rect{x, r.y, w, r.h}
		x += w
		on := i == app.active
		path := t.buf != nil ? t.buf.path : t.diff.path
		dirty := t.buf != nil && t.buf.dirty
		add_item(tr, dirty ? fmt.tprintf("%s, not saved yet", title(t)) : title(t), .Tab, tip = under(path, app.root) ? path[len(app.root) + 1:] : path, on = on).menu = true
		if on {
			fill(tr, theme.editor)
			fill({tr.x, tr.y, tr.w, 2}, theme.accent)
		} else if hot(tr) do fill({tr.x, tr.y, tr.w, tr.h - 1}, theme.hover)
		fill({tr.x + tr.w - 1, tr.y, 1, tr.h}, theme.border)
		file_icon(base_name(path), {tr.x + 9, tr.y, 18, tr.h})
		color := mark_color(mark_of(path), on ? theme.bright : theme.dim)
		end := text(t.preview ? FONT_UI_ITALIC : FONT_UI, title(t), tr.x + 32, tr.y, tr.h, color, tr.x + 32.5 + TAB_TEXT, middle = true)
		if repo := tab_repo(t); repo != "" do text(FONT_SMALL, repo, end + 8, tr.y, tr.h, theme.dim)
		cr := Rect{tr.x + tr.w - 29, tr.y + 6, 24, 24}
		dot := dirty && !hot(cr) // until the cross is wanted
		cross := on || hot(tr) || access.on
		if dot && !cross do icon("circle.fill", cr, theme.dim, 8)
		else if cross {
			if icon_button(dot ? "circle.fill" : "xmark", fmt.tprintf("Close %s", title(t)), cr, dot ? 8 : 9, keys = on ? "⌘W" : "") {
				close = i
				continue
			}
		}
		if input.middle_pressed && hot(tr) do close = i
		if input.right_pressed && hot(tr) {
			app.active = i
			app.menu = .Tab
		}
		if clicked(tr) {
			app.active = i
			app.seen_tab = nil
			app.focus = .Editor
			if input.clicks == 2 do app.tabs[i].preview = false
		}
	}
	if close >= 0 do close_tab(close)
}

welcome_ui :: proc(r: Rect) {
	Line :: struct {image, label, keys: string}
	lines := []Line{
		{"doc.text", "Go to File", "⌘P"}, {"magnifyingglass", "Search in Files", "⇧⌘F"}, {"arrow.triangle.branch", "Source Control", "⌃⇧G"},
		{"sidebar.right", app.side_hidden ? "Show Sidebar" : "Hide Sidebar", "⌘B"}, {"folder", "Switch Repository", "⌘R"},
	}
	if app.root == "" do lines = nil
	else if !app.multi do lines = lines[:4]
	LINE :: 30
	w := min(f32(320), r.w - 32)
	x := math.round(r.x + (r.w - w)*0.5)
	y := math.round(r.y + max(r.h*0.44 - (f32(len(lines))*LINE + 68)*0.5, 8))
	end := x + w - 10
	title := app.root == "" ? "slab" : base_name(app.root)
	about := app.root == "" ? "Open a folder to edit, search and commit" : app.root
	if home := os.get_env("HOME", context.temp_allocator); under(about, home) do about = strings.concatenate({"~", about[len(home):]}, context.temp_allocator)
	say(FONT_TITLE, title, x + 10, y, 30, theme.bright, end)
	add_item({x + 10, y + 30, w - 20, 20}, about, .Label)
	text(FONT_UI, about, x + 10, y + 30, 20, theme.dim, end, middle = true)
	y += 60
	if app.root == "" {
		if button("Open a File or Folder…", {x + 10, y + 4, w - 20, 30}, keys = "⌘O") do win.open_dialog = true
		return
	}
	fill({x + 10, y, w - 20, 1}, theme.border)
	y += 8
	for l, i in lines {
		b := Rect{x, y, w, LINE}
		add_item(b, l.label)
		h := hot(b)
		if h do fill(b, input.down ? theme.button_down : theme.selected, 5)
		icon(l.image, {x + 10, y, 18, LINE}, theme.accent, 13)
		text(FONT_UI, l.label, x + 40, y, LINE, h ? theme.bright : theme.text)
		text(FONT_UI, l.keys, end - text_width(FONT_UI, l.keys), y, LINE, theme.dim)
		y += LINE
		if clicked(b) do switch {
		case i == 0: open_palette(.Files)
		case i == 1:
			show_view(.Search)
			app.focus = .Search
		case i == 2: show_view(.Git)
		case i == 3: app.side_hidden = !app.side_hidden
		case i == 4: open_palette(.Repos)
		}
	}
}

fill_selected :: proc(r: Rect) {
	fill(r, theme.selected)
	if theme.strong do outline(r, theme.accent, 0, 2)
}

status_ui :: proc(r: Rect, note: bool) {
	fill(r, theme.panel)
	fill({r.x, r.y, r.w, 1}, theme.border)
	x := r.x + 10
	item :: proc(s, label, tip: string, x: f32, r: Rect, max_w: f32, image := "", loc := #caller_location) -> (end: f32, hit: bool) {
		left: f32 = image == "" ? 7 : 24
		w := min(text_width(FONT_SMALL, s) + left + 7, max_w)
		b := Rect{x, r.y + 1, w, r.h - 1}
		add_item(b, label, tip = tip, loc = loc)
		if hot(b) do fill(b, input.down ? theme.button_down : theme.selected)
		color := hot(b) ? theme.bright : theme.dim
		if image != "" do icon(image, {x + 6, r.y, 14, r.h}, color, 10)
		text(FONT_SMALL, s, x + left, r.y, r.h, color, x + w - 5)
		return x + w, clicked(b)
	}
	if app.multi {
		hit: bool
		x, hit = item(app.git.name, fmt.tprintf("Repository %s", app.git.name), "Switch Repository   ⌘R", x - 6, r, r.w*0.25)
		if hit do open_palette(.Repos)
		x += 6
	}
	if s := app.git.status; s != nil {
		hit: bool
		x, hit = item(s.branch_shown, fmt.tprintf("Branch %s", s.branch_shown), "Switch or Create Branch", x - 6, r, r.w*0.3, "arrow.triangle.branch")
		if hit do open_palette(.Branches)
		if s.upstream != "" && s.joining == .No {
			to_do := s.ahead + s.behind > 0
			say := to_do ? fmt.tprintf("%s%s%s", s.behind > 0 ? fmt.tprintf("↓%d", s.behind) : "", s.ahead*s.behind > 0 ? " " : "", s.ahead > 0 ? fmt.tprintf("↑%d", s.ahead) : "") : "In sync"
			x, hit = item(say, s.behind*s.ahead > 0 ? fmt.tprintf("%d to pull, %d to push", s.behind, s.ahead) : to_do ? fmt.tprintf("%d to %s", s.behind + s.ahead, s.ahead > 0 ? "push" : "pull") : "In sync", fmt.tprintf("Sync Changes with %s", s.upstream), x, r, 90)
			if hit do sync_now()
		}
	}
	if app.op_running != "" do x = say(FONT_SMALL, fmt.tprintf("%s…", app.op_running), x + 7, r.y, r.h, theme.text)
	else if b := active_buffer(); app.leave && b != nil && !b.binary do x = say(FONT_SMALL, "Tab leaves the text", x + 7, r.y, r.h, theme.text)
	if note do x = say(FONT_SMALL, app.notice, x + 7, r.y, r.h, theme.bright)
	if b := active_buffer(); b != nil && !b.binary {
		line := line_at(b, b.cursor)
		lo, hi := selection(b)
		pos := fmt.tprintf("Ln %d, Col %d", line + 1, col_of(line_string(b, line), b.cursor - b.lines[line]) + 1)
		if hi > lo do pos = fmt.tprintf("%s (%d selected)", pos, hi - lo)
		info := fmt.tprintf("%s   %s", b.tabs ? "Tabs" : fmt.tprintf("Spaces: %d", b.indent), b.crlf ? "CRLF" : "LF")
		pos_w := text_width(FONT_SMALL, pos) + 14
		rx := r.x + r.w - 10
		for s in ([]string{LANG_NAMES[b.lang], info}) do if w := text_width(FONT_SMALL, s) + 14; rx - w - pos_w > x + 10 {
			rx -= w
			say(FONT_SMALL, s, rx, r.y, r.h, theme.dim, quiet = true)
		}
		if rx - pos_w > x {
			if _, hit := item(pos, pos, "Go to Line   ⌃G", rx - pos_w - 7, r, pos_w); hit do open_palette(.Files, initial = ":")
		}
	}
}

notice_ui :: proc(area: Rect) -> f32 { // at the bottom of the area. Returns its height
	left: f32 = app.notice_bad ? 40 : 14
	right: f32 = app.notice_bad ? 64 : 38
	shown := app.notice[:app.notice_shown]
	lines := make([dynamic]string, context.temp_allocator)
	for l in strings.split_lines(shown, context.temp_allocator) do append(&lines, ..wrap(FONT_UI, l, area.w - left - right))
	if most := clamp(int(area.h*0.4/18), 3, 12); len(lines) > most { // what failed, and the end of what git said. Copy has it all
		cut := len(lines) - most
		lines[cut] = lines[0]
		lines[cut + 1] = "…"
		remove_range(&lines, 0, cut)
	}
	h := f32(len(lines))*18 + 18
	r := Rect{area.x, area.y + area.h - h, area.w, h}
	fill(r, theme.raised)
	fill({r.x, r.y, r.w, 1}, theme.border)
	if app.notice_bad {
		fill({r.x, r.y, 3, r.h}, theme.deleted)
		icon("exclamationmark.triangle.fill", {r.x + 12, r.y + 9, 18, 18}, theme.deleted, 12)
		if icon_button(app.notice_copied ? "checkmark" : "doc.on.doc", app.notice_copied ? "Copied" : "Copy Message", {r.x + r.w - 58, r.y + 6, 24, 24}, 11) {
			clipboard_set(app.notice)
			app.notice_copied = true
		}
	}
	add_item({r.x + left, r.y, r.w - left - right, r.h}, shown, .Label)
	for l, i in lines do text(i == 0 && strings.contains(shown, "\n") ? FONT_UI_BOLD : FONT_UI, l, r.x + left, r.y + 9 + f32(i)*18, 18, theme.bright, r.x + r.w - right + 4)
	if icon_button("xmark", "Dismiss", {r.x + r.w - 31, r.y + 6, 24, 24}, 9, keys = "esc") do app.notice_until = time.tick_now()
	return h
}

// --- code

// Tokens of one line on the grid. depth is the bracket depth at its start.
code_line :: proc(lang: Lang, s: string, state: u8, x, y: f32, depth: int) {
	tokens := make([dynamic]Token, 0, 64, context.temp_allocator)
	lex_line(lang, s, state, &tokens)
	depth := depth
	col, at := 0, 0
	right := gfx.clip.x + gfx.clip.w
	for t in tokens {
		if x + f32(col)*gfx.cell > right do break
		if t.start > at do col = code_text(s[at:t.start], x, col, y, theme.text)
		if t.kind == .Punct {
			for i in t.start ..< t.end {
				c := s[i]
				color := theme.tokens[.Punct]
				switch c {
				case '(', '[', '{':
					color = theme.brackets[max(depth, 0)%3]
					depth += 1
				case ')', ']', '}':
					depth -= 1
					color = theme.brackets[max(depth, 0)%3]
				}
				col = code_text(s[i:i + 1], x, col, y, color)
			}
		} else {
			font := FONT_CODE
			#partial switch t.kind {
			case .Comment, .Italic: font = FONT_CODE_ITALIC
			case .Bold, .Heading: font = FONT_CODE_BOLD
			}
			col = code_text(s[t.start:t.end], x, col, y, theme.tokens[t.kind], font)
		}
		at = t.end
	}
}

digits :: proc(n: int) -> int {
	d := 1
	for v := n; v >= 10; v /= 10 do d += 1
	return d
}

gutter_width :: proc(lines: int) -> f32 {return f32(max(digits(lines), 3))*gfx.cell + 38}

line_number :: proc(n: int, right, y: f32, color: Color) {
	buf: [20]u8
	s := fmt.bprint(buf[:], n)
	code_text(s, right - f32(len(s))*gfx.cell, 0, y, color)
}

wrap :: proc(font: Font_Id, s: string, w: f32) -> []string {
	lines := make([dynamic]string, context.temp_allocator)
	from, space := 0, -1
	for c, i in s do if c == ' ' {
		if space > from && text_width(font, s[from:i]) > w {
			append(&lines, s[from:space])
			from = space + 1
		}
		space = i
	}
	if space > from && text_width(font, s[from:]) > w {
		append(&lines, s[from:space])
		from = space + 1
	}
	append(&lines, s[from:])
	return lines[:]
}

editor_ui :: proc(b: ^Buffer, r: Rect) {
	r := r
	if b.binary {
		s := "This is a binary file, so it is not shown"
		say(FONT_UI, s, r.x + (r.w - text_width(FONT_UI, s))*0.5, r.y, r.h, theme.dim)
		return
	}
	crumbs := under(b.path, app.root) ? b.path[len(app.root) + 1:] : b.path
	nice, _ := strings.replace_all(crumbs, "/", "  ›  ", context.temp_allocator)
	say(FONT_SMALL, nice, r.x + 16, r.y, 22, theme.dim, r.x + r.w - 16, quiet = true, middle = true)
	r.y += 22
	r.h -= 22

	add_item(r, base_name(b.path), .Text).buf = b
	if b.conflict || b.save_error != nil {
		why := b.conflict ? "This file changed on disk while you were editing it" : fmt.tprintf("Not saved: %s", error_text(b.save_error))
		color := b.conflict ? theme.modified : theme.deleted
		buttons: f32 = b.conflict ? 266 : 98
		lines := wrap(FONT_UI, why, r.w - 46)
		stack := b.conflict && r.w < buttons + 4 // one button above the other
		below := text_width(FONT_UI, why) + 50 + buttons > r.w
		if stack do buttons = 134
		bar := Rect{r.x, r.y, r.w, 16 + f32(len(lines))*18 + (below ? stack ? 58 : 29 : 0)}
		fill(bar, theme.panel)
		fill({bar.x, bar.y, 3, bar.h}, color)
		fill({bar.x, bar.y + bar.h - 1, bar.w, 1}, theme.border)
		icon("exclamationmark.triangle.fill", {bar.x + 14, bar.y, 16, 33}, color, 12)
		add_item({bar.x + 38, bar.y, bar.w - 46, 16 + f32(len(lines))*18}, why, .Label)
		for l, i in lines do text(FONT_UI, l, bar.x + 38, bar.y + 8 + f32(i)*18, 18, theme.bright, bar.x + bar.w - 8)
		bx, by := bar.x + bar.w - buttons, bar.y + bar.h - 29
		if b.conflict {
			if button("Use Disk Version", {bx, stack ? by - 29 : by, 126, 24}, tip = "Undo brings your edits back", plain = true) do buffer_reload(b, force = true)
			if button("Keep My Version", {stack ? bx : bx + 132, by, 126, 24}, tip = "Overwrite the file on disk") do buffer_save(b, force = true)
		} else if button("Try Again", {bx, by, 90, 24}, keys = "⌘S", tip = "Save") do buffer_save(b, force = true)
		r.y += bar.h
		r.h -= bar.h
	}
	pad: f32 // room above the first line, so that a match is never behind the panel
	if app.find_open do pad = clamp(find_ui(r), 0, max(r.h - 4*gfx.line_h, 0)) // takes its clicks first, drawn again on top below
	@(static) pad_was: f32
	if pad > pad_was && b.scroll.y <= 0 { // the panel opened over the first lines
		room := int((r.w - min(f32(480), r.w - 32) - 16 - gutter_width(len(b.lines)))/gfx.cell)
		for l in 0 ..< min(int(pad/gfx.line_h) + 1, len(b.lines)) do if s := line_string(b, l); col_of(s, len(s)) > room do b.scroll.y = -pad
	}
	pad_was = pad

	old := push_clip(r); defer gfx.clip = old
	lh, cell := gfx.line_h, gfx.cell
	gutter := gutter_width(len(b.lines))
	tx := r.x + gutter
	tw := r.w - gutter - 14
	content := f32(len(b.lines) - 1)*lh + r.h - lh // the last line can reach the top
	cur_line := line_at(b, b.cursor)

	if b.reveal {
		b.reveal = false
		y := f32(cur_line)*lh
		top_pad := lh * (y < b.scroll.y + 6*lh ? f32(sticky_lines(b, cur_line, nil)) + 1 : 1) + pad
		if y < b.scroll.y - r.h || y > b.scroll.y + 2*r.h do b.scroll.y = y - r.h*0.4 // far away: center it
		else do b.scroll.y = clamp(b.scroll.y, y + 2*lh - r.h, y - top_pad)
		cx := f32(col_of(line_string(b, cur_line), b.cursor - b.lines[cur_line]))*cell
		b.scroll.x = clamp(b.scroll.x, cx + 40 - tw, max(cx - 40, 0))
	}
	b.scroll.y += pad
	scroll_in(r, &b.scroll.y, content + pad)
	b.scroll.y -= pad

	first := clamp(int(b.scroll.y/lh), 0, len(b.lines) - 1)
	last := min(first + int(r.h/lh) + 1, len(b.lines) - 1)
	wide := Rect{tx, r.y, tw, r.h}
	longest := 0
	for l in first ..= last {
		s := line_string(b, l)
		longest = max(longest, len(s) < LEX_LIMIT ? col_of(s, len(s)) : len(s))
	}
	content_w := f32(longest + 4)*cell
	scroll_in(wide, &b.scroll.x, content_w, true)
	b.scroll.y = math.round(b.scroll.y*gfx.scale)/gfx.scale
	b.scroll.x = math.round(b.scroll.x*gfx.scale)/gfx.scale
	x0 := tx - b.scroll.x
	b.drawn = {x0, r.y - b.scroll.y}

	stick: [5]int
	sticks := sticky_lines(b, first, &stick)
	for more := sticks; sticks < len(stick) && more > 0; { // the first line below them can be in one that they cover
		below: [5]int
		if more = sticky_lines(b, min(first + sticks, len(b.lines) - 1), &below); more <= sticks do break
		stick, sticks = below, more
	}
	sticky_h := f32(sticks)*lh

	// mouse
	area := Rect{r.x, r.y, r.w - 10, r.h}
	if hot(area) && app.drag == nil {
		if input.mouse.x >= tx - 6 do win.cursor = .IBeam
		if input.pressed && input.mouse.y < r.y + sticky_h {
			go_to(b, stick[clamp(int((input.mouse.y - r.y)/lh), 0, sticks - 1)], 0, 0)
			app.focus = .Editor
			input.pressed = false
		} else if input.pressed {
			app.focus = .Editor
			app.drag = b
		}
	}
	if app.drag == b {
		line := clamp(int((input.mouse.y - r.y + b.scroll.y)/lh), 0, len(b.lines) - 1)
		pos := pos_at(b, line, max((input.mouse.x - x0)/cell, 0))
		if input.pressed {
			b.group += 1
			b.goal = -1
			b.cursor = pos
			if .Shift not_in input.mods do b.anchor = pos
			switch {
			case input.clicks == 2: select_word(b, pos)
			case input.clicks >= 3 || input.mouse.x < tx - 6: b.anchor, b.cursor = b.lines[line], min(line_end(b, line) + 1, len(b.text))
			}
			if input.clicks > 1 || input.mouse.x < tx - 6 do app.drag = &app.drag
		} else if pos != b.cursor {
			b.cursor = pos
			b.goal = -1
		}
		if input.mouse.y < r.y || input.mouse.y > r.y + r.h { // keep scrolling while held outside
			b.scroll.y += input.mouse.y < r.y ? -lh : lh
			wake_in(16 * time.Millisecond)
		}
		cur_line = line_at(b, b.cursor)
	}

	lo, hi := selection(b)
	focus := app.focus == .Editor
	needle := string(app.find.text[:])
	if !app.match_case do needle = strings.to_lower(needle, context.temp_allocator)
	depth := 0
	for n in b.nest[:first] do depth += int(n)
	bracket, partner := matching_bracket(b)

	conflict := false // between versions of git, not with the disk
	if r := repo_of(b.path); r != nil && r.status != nil do for c in r.status.changes do if is_conflict(c) && c.path == b.path[len(r.path) + 1:] do conflict = true

	text_clip := Rect{tx - 2, r.y, r.x + r.w - tx + 2, r.h}
	guide_indent := 0
	for l in first ..= last {
		y := r.y + f32(l)*lh - b.scroll.y
		s := line_string(b, l)
		start := b.lines[l]
		marker := conflict && is_marker(s)
		if marker do fill({r.x, y, r.w, lh}, theme.button)
		else if l == cur_line && focus && lo == hi do fill({r.x, y, r.w, lh}, theme.line)
		line_number(l + 1, tx - 18, y, l == cur_line ? theme.text : marker ? theme.dim : theme.faint)
		saved := push_clip(text_clip)

		// indentation guides continue through blank lines
		lead := leading_space(s)
		indent := len(lead) == len(s) ? guide_indent : col_of(lead, len(lead))
		guide_indent = indent
		step := b.tabs ? TAB_CELLS : max(b.indent, 2)
		for c := 0; c < indent; c += step do fill({x0 + f32(c)*cell, y, 1, lh}, theme.guide)

		mark_range :: proc(s: string, from, to: int, x, y: f32, color: Color, newline := false) {
			c0, c1 := col_of(s, from), col_of(s, to)
			fill({x + f32(c0)*gfx.cell, y, (f32(c1 - c0) + (newline ? 0.5 : 0))*gfx.cell, gfx.line_h}, color, 2)
		}
		if app.find_open && needle != "" && len(s) < LEX_LIMIT {
			bytes := transmute([]u8)s
			for at := find_next(bytes, needle, 0, app.match_case); at >= 0; at = find_next(bytes, needle, at + len(needle), app.match_case) {
				mark_range(s, at, at + len(needle), x0, y, theme.match)
				if c0 := col_of(s, at); theme.strong do outline({x0 + f32(c0)*cell, y, f32(col_of(s, at + len(needle)) - c0)*cell, lh}, theme.modified, 2, 1)
			}
		}
		if lo < hi && lo <= start + len(s) && hi > start do mark_range(s, max(lo - start, 0), min(hi - start, len(s)), x0, y, theme.selection, hi > start + len(s))
		if theme.strong && app.find_open && needle != "" && hi - lo == len(needle) && lo >= start && hi <= start + len(s) { // the current one
			c0 := col_of(s, lo - start)
			outline({x0 + f32(c0)*cell, y, f32(col_of(s, hi - start) - c0)*cell, lh}, theme.accent, 2, 2)
		}
		for p in ([2]int{bracket, partner}) do if p >= start && p < start + len(s) && partner >= 0 {
			outline({x0 + f32(col_of(s, p - start))*cell - 1, y, cell + 2, lh}, theme.dim, 2, 1)
		}

		if marker do code_text(s, x0, 0, y, theme.bright)
		else do code_line(b.lang, s, b.states[l], x0, y, depth)
		depth += int(b.nest[l])

		if l == cur_line {
			c := col_of(s, b.cursor - start)
			caret := Rect{x0 + f32(c)*cell - 1, y, 2, lh}
			if focus {
				app.caret = caret
				if win.marked != "" do marked_ui(FONT_CODE)
				else do fill(caret, theme.caret)
			}
			if app.blame != nil && app.blame.ok && app.blame.message != "" && app.blame.n == l + 1 && !b.dirty {
				end := x0 + f32(col_of(s, len(s)) + 4)*cell
				right := r.x + r.w - 16
				if right - end >= min(text_width(FONT_SMALL, app.blame.message), 120) do text(FONT_SMALL, app.blame.message, end, y, lh, marker ? theme.dim : theme.faint, right)
			}
		}
		gfx.clip = saved
	}

	if sticks > 0 {
		shadow({r.x, r.y, r.w, sticky_h}, theme.shade)
		fill({r.x, r.y, r.w, sticky_h}, theme.editor)
		for l, i in stick[:sticks] {
			y := r.y + f32(i)*lh
			if hot({r.x, y, r.w - 10, lh}) do fill({r.x, y, r.w, lh}, theme.hover)
			line_number(l + 1, tx - 18, y, theme.faint)
			d := 0
			for n in b.nest[:l] do d += int(n)
			saved := push_clip(text_clip)
			code_line(b.lang, line_string(b, l), b.states[l], x0, y, d)
			gfx.clip = saved
		}
		fill({r.x, r.y + sticky_h, r.w, 1}, theme.border)
	}
	b.scroll.y += pad
	if b.scroll.y > pad || f32(len(b.lines))*lh + pad > r.h do scrollbar(r, &b.scroll.y, content + pad)
	b.scroll.y -= pad
	if content_w > wide.w do fill({r.x, r.y + r.h - 10, r.w, 10}, theme.editor) // no line is behind it
	scrollbar(wide, &b.scroll.x, content_w, true)
	if app.find_open do find_ui(r, draw = true)
}

// The lines that enclose `line`, by indentation, outermost first. Returns how many.
sticky_lines :: proc(b: ^Buffer, line: int, out: ^[5]int) -> int {
	found: [64]int
	n := 0
	indent := max(int)
	// The first line with text below the top decides what is enclosing.
	for l in line ..< min(line + 50, len(b.lines)) {
		s := line_string(b, l)
		if lead := leading_space(s); len(lead) < len(s) {
			indent = col_of(lead, len(lead))
			break
		}
	}
	if indent == max(int) do return 0
	for l := line - 1; l >= 0 && l > line - 8000 && indent > 0 && n < len(found); l -= 1 {
		s := line_string(b, l)
		lead := leading_space(s)
		if len(lead) == len(s) do continue
		c := col_of(lead, len(lead))
		if c >= indent do continue
		first := s[len(lead)]
		if first == '}' || first == ')' || first == ']' || first == '{' { // look further up for the line that opened it
			indent = c + 1
			continue
		}
		indent = c
		found[n] = l
		n += 1
	}
	count := min(n, 5)
	if out != nil do for i in 0 ..< count do out[i] = found[n - 1 - i]
	return count
}

// The bracket next to the cursor and its partner, or -1. Ignores strings, which is good enough for a hint.
// Brackets in strings and comments do not count.
matching_bracket :: proc(b: ^Buffer) -> (at, partner: int) {
	Known :: struct {b: ^Buffer, cursor, size, edit_at, group: int}
	@(static) known: Known // reading a long block again on every frame would be a waste
	@(static) last := [2]int{-1, -1}
	if now := (Known{b, b.cursor, len(b.text), b.edit_at, b.group}); now == known do return last[0], last[1]
	else do known = now
	last = {-1, -1}
	OPEN, CLOSE := "([{", ")]}"
	tokens := make([dynamic]Token, 0, 64, context.temp_allocator)
	for p in ([2]int{b.cursor, b.cursor - 1}) {
		if p < 0 || p >= len(b.text) do continue
		c, step := b.text[p], 1
		other: u8
		if i := strings.index_byte(OPEN, c); i >= 0 do other = CLOSE[i]
		else if i := strings.index_byte(CLOSE, c); i >= 0 do other, step = OPEN[i], -1
		else do continue
		first := line_at(b, p)
		depth := 0
		lines: for l := first; l >= 0 && l < len(b.lines) && abs(b.lines[l] - p) < 100_000; l += step {
			clear(&tokens)
			lex_line(b.lang, line_string(b, l), b.states[l], &tokens)
			for i in 0 ..< len(tokens) {
				t := tokens[step > 0 ? i : len(tokens) - 1 - i]
				if t.kind != .Punct && b.lang != .Plain do continue
				for j in 0 ..< t.end - t.start {
					q := b.lines[l] + (step > 0 ? t.start + j : t.end - 1 - j)
					if (q - p)*step < 0 do continue
					if b.text[q] == c do depth += 1
					else if b.text[q] == other && depth > 0 {
						depth -= 1
						if depth == 0 {
							last = {p, q}
							return p, q
						}
					}
				}
			}
			if depth == 0 do break lines // it is in a string itself
		}
	}
	return -1, -1
}

// Of two buttons next to each other the less likely one is plain.
button :: proc(label: string, r: Rect, enabled := true, keys := "", tip := "", plain := false, loc := #caller_location) -> bool {
	add_item(r, label, tip = with_keys(tip == "" && keys != "" ? label : tip, keys), off = !enabled, loc = loc)
	h := enabled && hot(r)
	down := h && input.down && app.drag == nil
	if !enabled do fill(r, theme.hover, 4)
	else if !plain do fill(r, down ? theme.primary_down : h ? theme.primary_hot : theme.primary, 4)
	else {
		if h do fill(r, down ? theme.line : theme.selected, 4)
		outline(r, theme.outline, 4, 1)
	}
	text(FONT_UI, label, r.x + max((r.w - text_width(FONT_UI, label))*0.5, 4), r.y, r.h, !enabled ? theme.dim : plain ? theme.bright : theme.on_primary, r.x + r.w - 2)
	return enabled && clicked(r)
}

row_hot :: proc(r: Rect) -> bool {
	if app.by_key && (app.focus == .List || app.focus == .Control && app.control_row) do return item_row == app.row[app.view]
	return hot(r)
}

row_clicked :: proc(r: Rect) -> bool {
	if !clicked(r) do return false
	app.focus = .List
	app.row[app.view] = item_row
	return true
}

// The right button on a row opens a menu about a file, or about a commit.
row_menu :: proc(it: ^Item, r: Rect, menu: Menu, dir, name: string) {
	it.menu = true
	if !input.right_pressed || !hot(r) do return
	delete(app.target)
	app.target = dir == "" ? strings.clone(name) : strings.concatenate({dir, "/", name})
	app.menu = menu
	app.row[app.view] = item_row
}

find_ui :: proc(r: Rect, draw := false) -> f32 { // the height it covers
	d := active_diff() // which can't be changed, so there is nothing to replace, and has the panel above it
	w := min(f32(480), r.w - (d != nil ? 8 : 32))
	narrow := w < 380 // the buttons go below the fields
	p := Rect{r.x + r.w - w - (d != nil ? 4 : 16), d != nil ? r.y : r.y + 6, w, narrow ? d != nil ? 70 : 132 : d != nil ? 40 : 70}
	if d != nil && app.focus == .Replace do app.focus = .Find
	saved := input
	quads, known := gfx.quad_count, len(items)
	if draw do input.pressed = false
	defer {
		if draw do input = saved
		else {
			gfx.quad_count = quads
			resize(&items, known)
			if inside(p, input.mouse) do input.pressed, input.scroll = false, {}
		}
	}
	if draw && inside(p, input.mouse) do win.cursor = .Arrow
	if d != nil do fill({r.x, r.y, r.w, p.h}, theme.panel)
	else do floating(p)
	fw := narrow ? p.w - 16 : p.w - 204
	field_ui(&app.find, {p.x + 8, p.y + 7, fw, 26}, .Find, "Find")
	if d == nil do field_ui(&app.replace, {p.x + 8, narrow ? p.y + 68 : p.y + 37, fw, 26}, .Replace, "Replace with")
	x := narrow ? p.x + 14 : p.x + fw + 16
	top := narrow ? p.y + 38 : p.y + 8 // of the arrows
	low := narrow ? p.y + 101 : p.y + 38
	@(static) found, at: int // by the last frame
	if draw {
		b := active_buffer()
		needle := string(app.find.text[:])
		if !app.match_case do needle = strings.to_lower(needle, context.temp_allocator)
		lo, hi := selection(b != nil ? b : &app.find)
		Known :: struct {b: ^Buffer, lo, size, edit_at, group: int, needle: u32, match_case: bool}
		@(static) known: Known // a big file is only searched again when something changed
		if d != nil {
			known = {}
			hits, before, after := diff_find(d, needle)
			lo, hi = diff_selection(d)
			found, at = min(len(hits), 1000), after == before + 1 && hi - lo == len(needle) ? after : 0
		} else if now := (Known{b, lo, len(b.text), b.edit_at, b.group, hash.fnv32a(app.find.text[:]), app.match_case}); now != known {
			known = now
			found, at = 0, 0
			for i := find_next(b.text[:], needle, 0, app.match_case); i >= 0 && found < 1000; i = find_next(b.text[:], needle, i + len(needle), app.match_case) {
				found += 1
				if i == lo do at = found
			}
		}
		more := found == 1000 ? "+" : ""
		s := needle == "" ? "" : found == 0 ? "No matches" : at > 0 ? fmt.tprintf("%d of %d%s", at, found, more) : fmt.tprintf("%d%s found", found, more)
		say(FONT_SMALL, s, x, top - 1, 26, found == 0 ? theme.modified : theme.dim, x + 78)
	}
	if narrow do x = p.x + 8
	if d == nil && button("Replace", {x, low, 78, 24}, found > 0, "↩") do replace_one(false)
	if d == nil && button("Replace All", {x + 84, low, 96, 24}, found > 0, "⌘↩", plain = true) do replace_one(true)
	if icon_button("textformat", "Match Case", {p.x + p.w - 108, top, 24, 24}, 11, app.match_case, role = .Toggle) {
		app.match_case = !app.match_case
		find_live()
		if app.results != nil do start_search()
	}
	if icon_button("chevron.up", "Previous Match", {p.x + p.w - 82, top, 24, 24}, 10, keys = "⇧⌘G", off = found == 0) do find_step(-1)
	if icon_button("chevron.down", "Next Match", {p.x + p.w - 57, top, 24, 24}, 10, keys = "⌘G", off = found == 0) do find_step(1)
	if icon_button("xmark", "Close", {p.x + p.w - 32, top, 24, 24}, 10, keys = "esc") {
		app.find_open = false
		app.focus = .Editor
	}
	return p.h + (d != nil ? 1 : 6)
}

// --- diff: both sides next to each other, or stacked where they don't fit

diff_ui :: proc(d: ^Diff, r: Rect) {
	r := r
	changes := 0
	for row, i in d.rows do if row.changed && (i == 0 || !d.rows[i - 1].changed) do changes += 1
	rel := under(d.path, app.multi ? app.root : d.repo) ? d.path[len(app.multi ? app.root : d.repo) + 1:] : d.path
	add_item(r, fmt.tprintf("%s, %s, %d change%s", rel, d.label, changes, changes == 1 ? "" : "s"), .Text).buf = access.on && d.loaded && !d.binary ? diff_spoken(d) : nil
	what := !d.loaded ? d.label : d.binary ? fmt.tprintf("%s  ·  binary", d.label) : changes == 0 ? fmt.tprintf("%s  ·  no differences", d.label) : fmt.tprintf("%s  ·  %d change%s", d.label, changes, changes == 1 ? "" : "s")
	gutter := gutter_width(max(len(d.side[0].lines), len(d.side[1].lines)))
	// Halves are for when the lines around changes fit in them, or get 120 columns, or when asked for. A new or a deleted file has only one side.
	roomy := gutter + f32(min(d.longest, 120) + 1)*gfx.cell <= r.w*0.5
	both := d.loaded && !d.binary && len(d.side[0].text) > 0 && len(d.side[1].text) > 0
	stacked := !both || (app.diff_as == .Fit ? !roomy : app.diff_as == .Stacked)
	right := r.x + r.w - (both ? 134 : 106)
	name_right := max(right - text_width(FONT_SMALL, what) - 16, r.x + 16 + (right - r.x - 16)*0.4)
	x := text(FONT_UI, base_name(rel), r.x + 16, r.y, 30, theme.bright, name_right, middle = true)
	if s := dir_name(rel); s != "" && s != "." && x + 40 < name_right do x = text(FONT_SMALL, s, x + 8, r.y, 30, theme.dim, name_right, middle = true)
	text(FONT_SMALL, what, x + 16, r.y, 30, theme.dim, right)
	jump := d.jump
	d.jump = 0
	if both && icon_button("rectangle.split.2x1", "Side by Side", {r.x + r.w - 122, r.y + 3, 24, 24}, 11, !stacked, role = .Toggle) {
		stacked = !stacked
		app.diff_as = stacked == !roomy ? .Fit : stacked ? .Stacked : .Halves
	}
	if icon_button("chevron.up", "Previous Change", {r.x + r.w - 94, r.y + 3, 24, 24}, 11, keys = app.find_open ? "" : "⇧⌘G", off = changes == 0) do jump = -1
	if icon_button("chevron.down", "Next Change", {r.x + r.w - 68, r.y + 3, 24, 24}, 11, keys = app.find_open ? "" : "⌘G", off = changes == 0) do jump = 1
	open := icon_button("doc.text", "Open File", {r.x + r.w - 36, r.y + 3, 24, 24}, 11, keys = "↩")
	fill({r.x, r.y + 29, r.w, 1}, theme.border)
	r.y += 30
	r.h -= 30
	if !d.loaded { // only said when it takes long enough to be noticed
		if d.shown == {} do d.shown = time.tick_now()
		if wait := 200*time.Millisecond - time.tick_since(d.shown); wait > 0 do wake_in(wait)
		else do say(FONT_UI, "Loading…", r.x + 16, r.y, 30, theme.dim)
		return
	}
	if d.binary {
		s := "This is a binary file, so it is not shown"
		say(FONT_UI, s, r.x + (r.w - text_width(FONT_UI, s))*0.5, r.y, r.h, theme.dim)
		if open do open_file(strings.clone(d.path, context.temp_allocator))
		return
	}
	if app.find_open {
		find_ui(r)
		h := find_ui(r, draw = true)
		r.y += h
		r.h -= h
		fill({r.x, r.y - 1, r.w, 1}, theme.border)
	}
	needle := app.find_open ? string(app.find.text[:]) : ""
	if !app.match_case do needle = strings.to_lower(needle, context.temp_allocator)
	lh := gfx.line_h
	if stacked != d.stacked && len(d.rows) > 0 { // the same lines stay in view
		list := d.lists[stacked ? 1 : 0][:]
		same :: proc(list: []Diff_Row, row: Diff_Row) -> int {
			for r, i in list do if row.r >= 0 ? r.r == row.r : r.l == row.l do return i
			return 0
		}
		top := clamp(int(d.scroll.y/lh), 0, len(d.rows) - 1)
		d.scroll.y += f32(same(list, d.rows[top]) - top)*lh
		if d.at >= 0 && d.at < len(d.rows) do d.at = same(list, d.rows[d.at])
		d.rows, d.stacked = list, stacked
	}
	fits := int((r.h - 10)/lh) // rows, above the scrollbar
	limit := f32(max(len(d.rows) <= fits ? 0 : len(d.rows) - fits/2, 0))*lh // the last row can go up to the middle
	content := limit + r.h
	bar: f32 = limit > 0 ? 10 : 0 // the text is not below the scrollbar
	opened := !d.jumped && len(d.rows) > 0
	if opened {
		d.jumped = true
		d.at, jump = -1, 1
	} else if top := int(d.scroll.y/lh); d.at < top || d.at > top + fits do d.at = jump > 0 ? top - 1 : top // it was scrolled away
	moved := false
	if jump != 0 do for i := d.at + jump; i >= 0 && i < len(d.rows); i += jump {
		if !d.rows[i].changed || i > 0 && d.rows[i - 1].changed do continue
		d.at = i
		d.scroll.y = opened && i < fits - 3 ? 0 : f32(i - 3)*lh
		d.picked = d.rows[i].r >= 0 ? 1 : 0
		d.cursor = d.side[d.picked].lines[d.picked == 1 ? d.rows[i].r : d.rows[i].l]
		d.anchor = d.cursor
		diff_tell(d)
		moved = true
		break
	}
	old := push_clip(r); defer gfx.clip = old
	if d.follow {
		row, _ := diff_row(d, d.picked, line_index(d.side[d.picked].lines[:], d.cursor))
		d.scroll.y = clamp(d.scroll.y, f32(row + 2)*lh - r.h, f32(row)*lh)
	}
	scroll_in(r, &d.scroll.y, content)
	half_of :: proc(w: f32) -> f32 {
		return math.floor(clamp(w*(app.diff_split > 0 ? app.diff_split : 0.5), min(150, w*0.5), max(w - 150, w*0.5)))
	}
	on_split := !stacked && drag_split(r, half_of(r.w), min(150, r.w*0.5), max(r.w - 150, r.w*0.5), &app.diff_split, false, "Old and New Side")
	half := stacked ? 0 : half_of(r.w)
	room := [2]f32{(stacked ? r.w - bar : half - 8) - gutter, r.w - half - bar - gutter} // of the text
	first := clamp(int(d.scroll.y/lh), 0, max(len(d.rows) - 1, 0))
	last := min(first + int(r.h/lh) + 1, len(d.rows) - 1)
	longest := 0
	for row in d.rows[first:last + 1] do for n, side in ([2]int{row.l, row.r}) do if n >= 0 {
		s := side_line(&d.side[side], n)
		longest = max(longest, len(s) < LEX_LIMIT ? col_of(s, len(s)) : len(s))
	}
	wide := r.w + max(f32(longest + 1)*gfx.cell - min(room[0], room[1]), 0)
	if moved { // to what is different, which can be far into a long line
		d.scroll.x = 0
		row := d.rows[d.at]
		l, r := row.l >= 0 ? row.l : row.pair, row.r >= 0 ? row.r : row.pair
		if l >= 0 && r >= 0 {
			s := [2]string{side_line(&d.side[0], l), side_line(&d.side[1], r)}
			lo, hi: [2]int
			lo[0], hi[0], lo[1], hi[1] = line_change(s[0], s[1])
			c0, c1 := f32(col_of(s[d.picked], lo[d.picked]) - 4)*gfx.cell, f32(col_of(s[d.picked], hi[d.picked]) + 2)*gfx.cell
			d.scroll.x = max(min(c0, c1 - room[d.picked]), 0)
		}
	}
	if d.follow {
		s := &d.side[d.picked]
		line := line_index(s.lines[:], d.cursor)
		x := f32(col_of(side_line(s, line), d.cursor - s.lines[line]))*gfx.cell
		d.scroll.x = clamp(d.scroll.x, x + gfx.cell*4 - room[d.picked], max(x - gfx.cell*4, 0))
		d.follow = false
	}
	scroll_in({r.x, r.y, r.w - bar, r.h}, &d.scroll.x, wide - bar, true)

	depth: [2]int
	if first < len(d.rows) do for side in 0 ..< 2 {
		upto := 0
		for row in d.rows[first:] {
			n := side == 0 ? row.l : row.r
			if n >= 0 {
				upto = n
				break
			}
		}
		for n in d.side[side].nest[:upto] do depth[side] += int(n)
	}
	if len(d.rows) > 0 do diff_mouse(d, {r.x, r.y, r.w - bar, r.h}, half, gutter)
	for i in first ..= last {
		row := d.rows[i]
		y := math.round((r.y + f32(i)*lh - d.scroll.y)*gfx.scale)/gfx.scale
		lines: [2]string
		pair := [2]int{row.l >= 0 ? row.l : row.pair, row.r >= 0 ? row.r : row.pair}
		for n, side in pair do if n >= 0 do lines[side] = side_line(&d.side[side], n)
		diff_lo, diff_hi: [2]int
		paired := row.changed && pair[0] >= 0 && pair[1] >= 0
		if paired do diff_lo[0], diff_hi[0], diff_lo[1], diff_hi[1] = line_change(lines[0], lines[1])
		for side in 0 ..< 2 {
			n := side == 0 ? row.l : row.r
			x := r.x + f32(side)*half
			w := side == 0 && !stacked ? half : r.w - half
			if stacked && (n < 0 || !row.changed && side != d.picked) { // a line that is the same is there once
				if n >= 0 do depth[side] += int(d.side[side].nest[n])
				continue
			}
			if n < 0 {
				fill({x, y, w, lh}, theme.line)
				continue
			}
			if row.changed do fill({x, y, w, lh}, theme.diff[side])
			line_number((stacked && !row.changed ? row.r : n) + 1, x + gutter - 26, y, row.changed ? theme.dim : theme.faint)
			if row.changed do code_text(side == 0 ? "−" : "+", x + gutter - 18, 0, y, side == 0 ? theme.deleted : theme.added)
			saved := push_clip({x + gutter, r.y, room[side], r.h})
			tx := x + gutter - d.scroll.x
			s := lines[side]
			if paired && diff_hi[side] > diff_lo[side] {
				c0, c1 := col_of(s, diff_lo[side]), col_of(s, diff_hi[side])
				fill({tx + f32(c0)*gfx.cell, y, f32(c1 - c0)*gfx.cell, lh}, theme.diff_strong[side], 2)
				if theme.strong do fill({tx + f32(c0)*gfx.cell, y + lh - 2, f32(c1 - c0)*gfx.cell, 2}, side == 0 ? theme.deleted : theme.added)
			}
			if needle != "" && len(s) < LEX_LIMIT {
				for at := find_next(transmute([]u8)s, needle, 0, app.match_case); at >= 0; at = find_next(transmute([]u8)s, needle, at + len(needle), app.match_case) {
					c0, c1 := col_of(s, at), col_of(s, at + len(needle))
					fill({tx + f32(c0)*gfx.cell, y, f32(c1 - c0)*gfx.cell, lh}, theme.match, 2)
					outline({tx + f32(c0)*gfx.cell, y, f32(c1 - c0)*gfx.cell, lh}, theme.modified, 2, 1) // red and green are too close to it
				}
			}
			if lo, hi := diff_selection(d); side == d.picked && lo < hi {
				start := d.side[side].lines[n]
				if lo <= start + len(s) && hi > start {
					c0, c1 := col_of(s, max(lo - start, 0)), col_of(s, min(hi - start, len(s)))
					fill({tx + f32(c0)*gfx.cell, y, f32(c1 - c0 + (hi > start + len(s) ? 1 : 0))*gfx.cell, lh}, theme.selection)
					if needle != "" && hi - lo == len(needle) do outline({tx + f32(c0)*gfx.cell, y, f32(c1 - c0)*gfx.cell, lh}, theme.accent, 2, theme.strong ? 2 : 1) // the current one
				}
			}
			code_line(d.lang, s, d.side[side].states[n], tx, y, depth[side])
			depth[side] += int(d.side[side].nest[n])
			if at := d.cursor - d.side[side].lines[n]; app.by_key && app.focus == .Editor && side == d.picked && at >= 0 && at <= len(s) {
				fill({tx + f32(col_of(s, at))*gfx.cell - 1, y, 2, lh}, theme.caret)
			}
			gfx.clip = saved
		}
	}
	if on_split do fill({r.x + half - 1, r.y, 3, r.h}, theme.accent)
	else if !stacked do fill({r.x + half, r.y, 1, r.h}, theme.border)
	if wide > r.w do fill({r.x, r.y + r.h - 10, r.w, 10}, theme.editor)
	scrollbar(r, &d.scroll.y, content)
	scrollbar({r.x, r.y, r.w - bar, r.h}, &d.scroll.x, wide - bar, true)
	if open do open_file(strings.clone(d.path, context.temp_allocator))
}

diff_selection :: proc(d: ^Diff) -> (lo, hi: int) {return min(d.anchor, d.cursor), max(d.anchor, d.cursor)}

// Selects text on one side, as in the editor.
diff_mouse :: proc(d: ^Diff, r: Rect, half, gutter: f32) {
	at := clamp(int((input.mouse.y - r.y + d.scroll.y)/gfx.line_h), 0, len(d.rows) - 1)
	side := d.stacked ? d.rows[at].r < 0 ? 0 : 1 : input.mouse.x < r.x + half ? 0 : 1
	start := input.pressed && app.drag == nil && hot(r)
	if start {
		app.focus = .Editor
		app.drag = &d.cursor
	}
	if app.drag == &d.cursor do side = start ? side : d.picked
	left := r.x + f32(side)*half + gutter // of the text
	if hot(r) && app.drag == nil && input.mouse.x >= left - 6 || app.drag == &d.cursor do win.cursor = .IBeam
	if app.drag != &d.cursor do return
	if start && side != d.picked do d.picked, d.anchor, d.cursor = side, 0, 0

	s := &d.side[side]
	line := -1
	for i := at; i >= 0 && line < 0; i -= 1 do line = side == 0 ? d.rows[i].l : d.rows[i].r // fillers belong to the line above
	pos := 0
	if line >= 0 do pos = s.lines[line] + byte_at_col(side_line(s, line), max((input.mouse.x - left + d.scroll.x)/gfx.cell, 0))
	d.cursor = pos
	if start {
		if .Shift not_in input.mods do d.anchor = pos
		if input.clicks == 2 do d.anchor, d.cursor = word_at(s.text, pos)
		if line >= 0 && (input.clicks >= 3 || input.mouse.x < left - 6) {
			d.anchor, d.cursor = s.lines[line], min(s.lines[line] + len(side_line(s, line)) + 1, len(s.text))
		}
		if input.clicks > 1 || input.mouse.x < left - 6 do app.drag = &app.drag // keep it until release
	} else if input.mouse.y < r.y || input.mouse.y > r.y + r.h {
		d.scroll.y += input.mouse.y < r.y ? -gfx.line_h : gfx.line_h
		wake_in(16 * time.Millisecond)
	}
}

// --- sidebar

side_ui :: proc(r: Rect) {
	VIEWS :: [View][3]string{.Files = {"doc.on.doc", "Files", "⇧⌘E"}, .Search = {"magnifyingglass", "Search", "⇧⌘F"}, .Git = {"arrow.triangle.branch", "Source Control", "⌃⇧G"}}
	x := r.x + 8
	for view, v in VIEWS {
		b := Rect{x, r.y, 38, TAB_H}
		on := app.view == v
		changes := 0
		if v == .Git do for repo in app.repos do changes += change_count(repo)
		count := fmt.tprintf("%d%s", min(changes, 999), changes > 999 ? "+" : "")
		count_w := max(text_width(FONT_TAG, count) + 8, 15)
		if changes > 0 do b.w += count_w + 1
		add_item(b, changes > 0 ? fmt.tprintf("%s, %d change%s", view[1], changes, changes == 1 ? "" : "s") : view[1], .Tab, tip = with_keys(view[1], view[2]), on = on)
		if hot(b) && !on do fill({b.x, b.y + 5, b.w, b.h - 10}, theme.selected, 4)
		icon(view[0], {b.x, b.y, 38, b.h}, on || hot(b) ? theme.bright : theme.dim, 14)
		if on do fill({b.x + 6, b.y + b.h - 3, b.w - 12, 2}, theme.accent)
		if changes > 0 {
			fill({b.x + 32, b.y + 10, count_w, 15}, theme.button_hot, 7)
			text(FONT_TAG, count, b.x + 32 + (count_w - text_width(FONT_TAG, count))*0.5, b.y + 10, 15, theme.bright)
		}
		if clicked(b) {
			app.view = v
			if v == .Search do app.focus = .Search
		}
		x += b.w + 2
	}
	fill({r.x, r.y + TAB_H - 1, r.w, 1}, theme.border)
	body := Rect{r.x, r.y + TAB_H, r.w, r.h - TAB_H}
	old := push_clip(body); defer gfx.clip = old
	app.rows = 0
	view := app.view
	switch view {
	case .Files: tree_ui(body)
	case .Search: search_ui(body)
	case .Git: git_ui(body)
	}
	item_row = -1
	app.row[view] = clamp(app.row[view], 0, max(app.rows - 1, 0))
}

section :: proc(title: string, r: Rect) {
	say(FONT_UI_BOLD, title, r.x + 12, r.y, r.h, theme.text, r.x + r.w, quiet = true)
}

tree_ui :: proc(r: Rect) {
	if app.root == "" {
		say(FONT_UI, "No folder is open", r.x + 12, r.y + 8, 24, theme.dim, r.x + r.w - 10)
		return
	}
	section(base_name(app.root), {r.x, r.y, r.w - 86, 28})
	if icon_button("doc.badge.plus", "New File", {r.x + r.w - 82, r.y + 2, 24, 24}, 12, keys = "⌘N") do open_palette(.New_File, base_dir())
	if icon_button("folder.badge.plus", "New Folder", {r.x + r.w - 56, r.y + 2, 24, 24}, 12) do open_palette(.New_Folder, base_dir())
	if icon_button("rectangle.compress.vertical", "Collapse All Folders", {r.x + r.w - 30, r.y + 2, 24, 24}, 11) do command(.Collapse_All)
	list := Rect{r.x, r.y + 28, r.w, r.h - 28}
	old := push_clip(list); defer gfx.clip = old
	open_path := ""
	if app.active < len(app.tabs) {
		t := app.tabs[app.active]
		open_path = t.buf != nil ? t.buf.path : t.diff.path
	}
	if app.tree_reveal != "" {
		for row, i in app.tree do if row.path == app.tree_reveal {
			y := f32(i)*ROW_H
			if app.multi && repo_find(row.path) != nil do app.tree_scroll = y // its files are below it
			else if y < app.tree_scroll || y > app.tree_scroll + list.h - ROW_H do app.tree_scroll = y - list.h*0.4
			app.row[.Files] = i
		}
		delete(app.tree_reveal)
		app.tree_reveal = ""
	}
	app.rows = len(app.tree)
	if app.rows == 0 do say(FONT_UI, "This folder is empty", list.x + 12, list.y, 24, theme.dim, list.x + list.w - 8)
	reveal_row(list, &app.tree_scroll, 0, app.rows)
	content := f32(len(app.tree))*ROW_H + 40
	scroll_in(list, &app.tree_scroll, content)
	first := max(int((app.tree_scroll - margin)/ROW_H), 0)
	toggle, target := "", app.root
	for i in first ..< min(int((app.tree_scroll + list.h + margin)/ROW_H) + 2, len(app.tree)) {
		row := app.tree[i]
		rr := Rect{list.x, list.y + f32(i)*ROW_H - app.tree_scroll, list.w, ROW_H}
		mark := mark_of(row.path)
		item_row = i
		it := add_item(rr, mark == 0 ? row.name : fmt.tprintf("%s, %s", row.name, mark_word(mark)), .Row, on = row.path == open_path)
		it.level = row.depth
		it.menu = true
		if row.dir do it.fold = row.open ? .Open : .Closed
		if row.path == open_path do fill_selected(rr)
		else if row_hot(rr) do fill(rr, theme.hover)
		x := rr.x + 10 + f32(row.depth)*12
		for d in 0 ..< row.depth do fill({rr.x + 17 + f32(d)*12, rr.y, 1, rr.h}, theme.border)
		if row.dir do icon(row.open ? "chevron.down" : "chevron.right", {x, rr.y, 14, rr.h}, theme.dim, 9)
		else do file_icon(row.name, {x - 1, rr.y, 18, rr.h})
		right := rr.x + rr.w - 14
		if mark != 0 && mark != '!' {
			text(FONT_TAG, letter(mark), right - 8, rr.y, rr.h, mark_color(mark, theme.dim))
			right -= 16
		}
		color := mark_color(mark, theme.text)
		if app.multi && row.dir do if repo := repo_find(row.path); repo != nil {
			if repo == app.git do color = theme.bright
			if n := change_count(repo); n > 0 {
				count := fmt.tprint(n)
				right -= text_width(FONT_SMALL, count)
				text(FONT_SMALL, count, right, rr.y, rr.h, mark_color('M', theme.dim))
				right -= 8
			}
		}
		text(FONT_UI, row.name, x + 21, rr.y, rr.h, color, right, middle = true)
		if input.right_pressed && hot(rr) {
			target = row.path
			app.row[.Files] = i
		}
		if row_clicked(rr) {
			if row.dir do toggle = row.path
			else do open_file(strings.clone(row.path, context.temp_allocator), preview = input.clicks < 2)
		}
	}
	if input.right_pressed && hot(list) {
		delete(app.target)
		app.target = strings.clone(target)
		app.menu = .Tree
	}
	scrollbar(list, &app.tree_scroll, content)
	if toggle != "" do tree_toggle(strings.clone(toggle, context.temp_allocator))
}

mark_word :: proc(m: u8) -> string {
	switch m {
	case 'M': return "modified"
	case 'T': return "type changed"
	case 'U': return "untracked"
	case 'A': return "added"
	case 'D': return "deleted"
	case 'R': return "renamed"
	case 'C': return "in conflict"
	case '!': return "ignored"
	}
	return "changed"
}

letter :: proc(m: u8) -> string {
	LETTERS := "ABCDEFGHIJKLMNOPQRSTUVWXYZ"
	return m >= 'A' && m <= 'Z' ? LETTERS[m - 'A':][:1] : "?"
}

// Where a file's name has to end so that some of its folder can be read behind it.
name_end :: proc(path: string, x, right: f32) -> f32 {
	folder := dir_name(path)
	if folder == "" || folder == "." do return right
	return max(right - min(text_width(FONT_SMALL, folder) + 8, (right - x)*0.35), x)
}

REPLACE_ICON :: "arrow.2.squarepath"

search_ui :: proc(r: Rect) {
	section("Search", {r.x, r.y, r.w, 28})
	hint := "Search in files"
	if app.multi {
		hint = app.search_all ? "Search in all repositories" : fmt.tprintf("Search in %s", app.git.name)
		title := r.w < 200 ? "All" : "All Repositories"
		all := Rect{r.x + r.w - 10, r.y + 2, math.ceil(text_width(FONT_SMALL, title)) + 16, 22}
		all.x -= all.w
		add_item(all, "All Repositories", .Toggle, tip = "Search in every repository of the folder", on = app.search_all)
		if app.search_all || hot(all) do fill(all, app.search_all ? theme.button : theme.selected, 4)
		outline(all, app.search_all ? theme.accent : theme.outline, 4, 1)
		text(FONT_SMALL, title, all.x + 8, all.y, all.h, app.search_all || hot(all) ? theme.bright : theme.dim)
		if clicked(all) {
			app.search_all = !app.search_all
			if !app.by_key do app.focus = .Search
			start_search()
		}
	}
	field_ui(&app.search, {r.x + 10, r.y + 28, r.w - 50, 28}, .Search, hint)
	field_ui(&app.search_with, {r.x + 10, r.y + 60, r.w - 20, 28}, .Search_With, "Replace with")
	if icon_button("textformat", "Match Case", {r.x + r.w - 34, r.y + 30, 24, 24}, 12, app.match_case, role = .Toggle) {
		app.match_case = !app.match_case
		start_search()
	}
	info := ""
	if app.results != nil {
		n, files := app.results.hit_count, len(app.results.hits)
		info = n == 0 ? "No matches" : fmt.tprintf("%d%s match%s in %d file%s", min(n, MAX_HITS), n >= MAX_HITS ? "+" : "", n == 1 ? "" : "es", files, files == 1 ? "" : "s")
		if app.multi do info = fmt.tprintf("%s in %s", info, len(app.results.names) > 0 ? "all repositories" : base_name(app.results.repo))
	}
	for at := strings.last_index(info, " in "); at > 0 && text_width(FONT_SMALL, info) > r.w - 122; at = strings.last_index(info, " in ") do info = info[:at] // in a narrow sidebar
	if at := strings.index(info, " match"); at > 0 && text_width(FONT_SMALL, info) > r.w - 122 do info = info[:at]
	if app.searching && app.results == nil do info = "Searching…"
	if app.op_running == "Replace" do info = "Replacing…"
	say(FONT_SMALL, info, r.x + 12, r.y + 94, 24, theme.dim, r.x + r.w - (app.results != nil && app.results.hit_count > 0 ? 110 : 10))
	if app.results == nil do return
	ready := can_replace()
	if app.results.hit_count > 0 && button("Replace All", {r.x + r.w - 104, r.y + 94, 94, 24}, ready, "⌘↩", plain = true) do app.ask = .Replace_All

	list := Rect{r.x, r.y + 122, r.w, r.h - 122}
	old := push_clip(list); defer gfx.clip = old
	most := 0
	for f in app.results.hits {
		app.rows += 1 + (f.closed ? 0 : len(f.hits))
		for h in f.hits do most = max(most, h.line + 1)
	}
	reveal_row(list, &app.search_scroll, 0, app.rows)
	content := f32(app.rows)*ROW_H + 40
	scroll_in(list, &app.search_scroll, content)
	hit_x := 24 + math.round(f32(max(digits(most), 2))*text_width(FONT_MONO, "0"))
	i := -1
	for &f in app.results.hits {
		i += 1
		rr := Rect{list.x, list.y + f32(i)*ROW_H - app.search_scroll, list.w, ROW_H}
		if rr.y > list.y + list.h + margin do break
		if rr.y + ROW_H > list.y - margin {
			item_row = i
			it := add_item(rr, fmt.tprintf("%s, %d match%s", f.path, len(f.hits), len(f.hits) == 1 ? "" : "es"), .Row)
			it.fold = f.closed ? .Closed : .Open
			row_menu(it, rr, .File, app.results.repo, f.path)
			on := row_hot(rr)
			if on do fill(rr, theme.hover)
			icon(f.closed ? "chevron.right" : "chevron.down", {rr.x + 6, rr.y, 14, rr.h}, theme.dim, 9)
			file_icon(base_name(f.path), {rr.x + 22, rr.y, 18, rr.h})
			end := text(FONT_UI, base_name(f.path), rr.x + 44, rr.y, rr.h, theme.text, name_end(f.path, rr.x + 44, rr.x + rr.w - 44), middle = true)
			count := fmt.tprint(len(f.hits))
			text(FONT_SMALL, dir_name(f.path), end + 8, rr.y, rr.h, theme.dim, rr.x + rr.w - 44, middle = true)
			if ready && on {
				if icon_button(REPLACE_ICON, "Replace in This File", {rr.x + rr.w - 34, rr.y, 24, 22}, 11) {
					replace_in_files(&f)
					input.pressed = false
				}
			} else do text(FONT_SMALL, count, rr.x + rr.w - 16 - text_width(FONT_SMALL, count), rr.y, rr.h, theme.dim)
			if row_clicked(rr) do f.closed = !f.closed
		}
		if f.closed do continue
		if rr.y + f32(len(f.hits) + 1)*ROW_H < list.y - margin { // skip files above the view
			i += len(f.hits)
			continue
		}
		for &h in f.hits {
			i += 1
			rr = {list.x, list.y + f32(i)*ROW_H - app.search_scroll, list.w, ROW_H}
			if rr.y + ROW_H < list.y - margin do continue
			if rr.y > list.y + list.h + margin do break
			item_row = i
			it := add_item(rr, fmt.tprintf("Line %d: %s", h.line + 1, h.text), .Row)
			it.level = 1
			row_menu(it, rr, .File, app.results.repo, f.path)
			on := row_hot(rr)
			if on do fill(rr, theme.hover)
			x := rr.x + hit_x + 10
			right := rr.x + rr.w - 14
			if ready && on {
				right -= 24
				if icon_button(REPLACE_ICON, "Replace Match", {rr.x + rr.w - 34, rr.y, 24, 22}, 11) {
					replace_in_files(&f, &h)
					input.pressed = false
				}
			}
			line := fmt.tprint(h.line + 1)
			text(FONT_MONO, line, rr.x + hit_x - text_width(FONT_MONO, line), rr.y, rr.h, theme.faint)
			from := 0 // what is found is always in view, so a long line may start later
			for from < h.at && x + text_width(FONT_MONO, h.text[from:h.at + h.len]) > right - 16 {
				_, n := utf8.decode_rune_in_string(h.text[from:])
				from += n
				if from == n do x = text(FONT_MONO, "…", x, rr.y, rr.h, theme.dim)
			}
			x0 := x + text_width(FONT_MONO, h.text[from:h.at])
			if x0 < right do fill({x0, rr.y + 2, min(text_width(FONT_MONO, h.text[h.at:h.at + h.len]), right - x0), rr.h - 4}, theme.match, 2)
			text(FONT_MONO, h.text[from:], x, rr.y, rr.h, theme.text, right)
			if row_clicked(rr) {
				path := strings.concatenate({app.results.repo, "/", f.path}, context.temp_allocator)
				if b := open_file(path, preview = input.clicks < 2); b != nil do go_to(b, h.line, h.col, h.len)
			}
		}
	}
	scrollbar(list, &app.search_scroll, content)
	follow_tab()
}

// --- source control

git_ui :: proc(r: Rect) {
	if app.git.path == "" {
		say(FONT_UI, app.root == "" ? "No folder is open" : "This folder is not a git repository", r.x + 12, r.y + 8, 24, theme.dim, r.x + r.w - 10)
		return
	}
	if app.multi {
		head := Rect{r.x + 4, r.y + 2, r.w - 40, 24}
		add_item(head, fmt.tprintf("Repository %s", app.git.name), tip = "Switch Repository   ⌘R")
		if hot(head) do fill(head, theme.selected, 4)
		end := text(FONT_UI_BOLD, app.git.name, r.x + 12, r.y, 28, theme.bright, head.x + head.w - 24)
		icon("chevron.down", {end + 6, r.y, 12, 28}, hot(head) ? theme.bright : theme.dim, 9)
		if clicked(head) do open_palette(.Repos)
	} else do section("Source Control", {r.x, r.y, r.w - 34, 28})
	st := app.git.status
	remote := st != nil && st.upstream != ""
	if icon_button("arrow.clockwise", remote ? "Fetch and Refresh" : "Refresh", {r.x + r.w - 30, r.y + 2, 24, 24}, 11) do command(.Refresh)
	@(static) loading: Job
	if st == nil {
		if app.git.failed {
			say(FONT_UI, "Git could not read this repository", r.x + 12, r.y + 32, 24, theme.deleted, r.x + r.w - 10)
			if button("Try Again", {r.x + 12, r.y + 62, 90, 26}) do refresh_git(app.git)
		} else if !app.multi do say(FONT_UI, "Reading the repository…", r.x + 12, r.y + 32, 24, theme.dim, r.x + r.w - 10)
		if !app.multi || app.git.failed do return
		st = &loading // the others can be shown already
	}
	y := r.y + 30
	lines := clamp(len(app.commit.lines), 1, 8)
	fh := f32(lines)*18 + 10
	field_ui(&app.commit, {r.x + 10, y, r.w - 20, fh}, .Commit, st.joining != .No ? "Message (optional)" : app.multi ? fmt.tprintf("Message (⌘↩ to commit %s)", app.git.name) : fmt.tprintf("Message (⌘↩ to commit on “%s”)", st.branch))
	y += fh + 8

	// Every repository with changes, in a fixed order. Doing something in one makes it the current one.
	count_groups :: proc(r: ^Repo) -> (n: [2]int) { // staged, not staged
		if r.status != nil do for c in r.status.changes {
			if c.x != ' ' && c.x != '?' && !is_conflict(c) do n[0] += 1
			if c.y != ' ' || is_conflict(c) do n[1] += 1
		}
		return
	}

	br := Rect{r.x + 10, y, r.w - 20, 28}
	idle := app.op_running == ""
	ab := Rect{br.x, br.y + 34, br.w, br.h} // below when there is no room next to it
	if st.joining != .No && br.w >= 230 {
		br.w -= 76
		ab = {br.x + br.w + 8, br.y, 68, br.h}
	}
	switch {
	case !idle && app.op_running != "Fetch": button(fmt.tprintf("%s…", app.op_running), br, false)
	case slice.any_of_proc(st.changes[:], is_conflict):
		n := 0
		for c in st.changes do if is_conflict(c) do n += 1
		if button(n == 1 ? "Resolve Conflict" : fmt.tprintf("Resolve %d Conflicts", n), br, tip = n == 1 ? "Edit the file, then stage it" : "Edit the files, then stage them") do commit_now()
	case st.joining != .No:
		if button(st.joining == .Merge ? "Finish Merge" : "Continue Rebase", br, idle, "⌘↩", st.joining == .Merge ? "Commit the merge, with what is staged" : "Commit what is staged and go on") do commit_now()
	case len(st.changes) > 0:
		staged := count_groups(app.git)[0] > 0
		if button(staged ? "Commit Staged" : "Commit All", br, idle, "⌘↩", staged ? "Commit what is staged" : "Nothing is staged, so every change is committed") do commit_now()
	case st.upstream == "" && st.branch != "" && app.git.log != nil && !strings.contains(st.branch, " "): if button("Publish Branch", br, idle, tip = "Push to origin and track it") do sync_now()
	case st.ahead + st.behind > 0:
		if button(fmt.tprintf("Sync Changes  %s%s", st.behind > 0 ? fmt.tprintf("↓%d ", st.behind) : "", st.ahead > 0 ? fmt.tprintf("↑%d", st.ahead) : ""), br, idle, tip = "Pull, then push") do sync_now()
	case: button(app.multi ? fmt.tprintf("No Changes in %s", app.git.name) : "Nothing to Commit", br, false)
	}
	if st.joining != .No {
		if button("Abort", ab, idle, tip = st.joining == .Merge ? "Go back to before the merge" : "Go back to before the rebase", plain = true) do command(.Abort)
		y = ab.y
	}
	y += 36

	open: ^Diff // its row is marked
	if app.active < len(app.tabs) do open = app.tabs[app.active].diff
	rows := 0
	for repo in app.repos {
		n := count_groups(repo)
		if n == {} do continue
		if app.multi {
			if repo == app.git && app.git_reveal { // two rows, so its first group shows too
				top := f32(rows)*ROW_H
				if top < app.git_scroll || top + ROW_H*2 > app.git_scroll + app.git_list_h do app.git_scroll = top
				app.row[.Git] = rows
			}
			rows += 1
			if repo.folded do continue
		}
		for count, group in n do if count > 0 do rows += (repo.shut[group] ? 0 : count) + 1
	}
	if app.git.status != nil do app.git_reveal = false
	app.rows = rows
	content := f32(rows)*ROW_H
	left := r.y + r.h - y
	list_h :: proc(left, content: f32) -> f32 { // always leaves room for a few commits
		if content == 0 do return 0
		return app.git_split > 0 ? clamp(app.git_split*left - 6, ROW_H*2, max(left - 33 - ROW_H*3, ROW_H*2)) : min(content, left*0.5)
	}
	on_split := rows > 0 && drag_split({r.x, y, r.w, left}, list_h(left, content) + 6, ROW_H*2 + 6, max(left - 33 - ROW_H*3, ROW_H*2) + 6, &app.git_split, true, "Changes and Graph")
	list := Rect{r.x, y, r.w, list_h(left, content)}
	app.git_list_h = list.h
	if rows > 0 {
		old := push_clip(list)
		reveal_row(list, &app.git_scroll, 0, rows)
		scroll_in(list, &app.git_scroll, content)
		item_row = -1
		pending := app.git_reveal
		next_row :: proc(list: Rect) -> Rect {
			item_row += 1
			return {list.x, list.y + f32(item_row)*ROW_H - app.git_scroll, list.w, ROW_H}
		}
		for repo in app.repos {
			counts := count_groups(repo)
			if counts == {} do continue
			if app.multi {
				hr := next_row(list)
				current := repo == app.git
				count := fmt.tprint(len(repo.status.changes))
				add_item(hr, fmt.tprintf("Repository %s, %s changed", repo.name, count), .Row, on = current).fold = repo.folded ? .Closed : .Open
				fill(hr, current || row_hot(hr) ? theme.selected : theme.hover)
				fold := Rect{hr.x + 4, hr.y, 18, hr.h}
				icon(repo.folded ? "chevron.right" : "chevron.down", fold, theme.dim, 9)
				cx := repo.folded ? hr.x + hr.w - 18 - text_width(FONT_SMALL, count) : hr.x + hr.w - 10
				if repo.folded do text(FONT_SMALL, count, cx, hr.y, hr.h, mark_color('M', theme.dim))
				end := text(FONT_UI_BOLD, repo.name, hr.x + 24, hr.y, hr.h, current ? theme.bright : theme.text, cx - 8)
				if end + 24 < cx do text(FONT_SMALL, repo.status.branch_shown, end + 8, hr.y, hr.h, theme.dim, cx - 8)
				if row_clicked(hr) {
					if current || hot(fold) do repo.folded = !repo.folded
					else do set_repo(repo)
				}
				if repo.folded do continue
			}
			for group in 0 ..< 2 {
				count := counts[group]
				if count == 0 do continue
				hr := next_row(list)
				title := group == 0 ? "Staged Changes" : "Changes"
				it := add_item(hr, fmt.tprintf("%s, %d", title, count), .Row)
				it.level = app.multi ? 1 : 0
				it.fold = repo.shut[group] ? .Closed : .Open
				if row_hot(hr) do fill(hr, theme.hover)
				icon(repo.shut[group] ? "chevron.right" : "chevron.down", {hr.x + 4, hr.y, 18, hr.h}, theme.dim, 9)
				text(app.multi ? FONT_UI : FONT_UI_BOLD, title, hr.x + 24, hr.y, hr.h, app.multi ? theme.dim : theme.text) // below a name in bold
				n := fmt.tprint(count)
				nw := text_width(FONT_SMALL, n)
				fill({hr.x + hr.w - 23 - nw, hr.y + 3, nw + 10, 16}, theme.selected, 8)
				text(FONT_SMALL, n, hr.x + hr.w - 18 - nw, hr.y, hr.h, theme.text)
				if row_hot(hr) {
					bx := hr.x + hr.w - 54 - nw
					if group == 0 {
						if icon_button("minus", "Unstage All", {bx, hr.y, 24, 22}, 11) {
							git_op(repo, "Unstage", {"reset", "-q"})
							input.pressed = false
						}
					} else {
						if icon_button("arrow.uturn.backward", "Discard All Changes…", {bx - 25, hr.y, 24, 22}, 11) {
							set_repo(repo)
							app.ask = .Discard_All
							input.pressed = false
						}
						if icon_button("plus", "Stage All", {bx, hr.y, 24, 22}, 11) {
							stage(repo, {}, true)
							input.pressed = false
						}
					}
				}
				if row_clicked(hr) do repo.shut[group] = !repo.shut[group]
				if repo.shut[group] do continue
				for c, at in repo.status.changes {
					in_index := c.x != ' ' && c.x != '?' && !is_conflict(c)
					if group == 0 ? !in_index : c.y == ' ' && !is_conflict(c) do continue
					rr := next_row(list)
					if item_row == app.row[.Git] do app.picked = {repo, at, group == 0}
					if rr.y + ROW_H < list.y - margin || rr.y > list.y + list.h + margin do continue
					mark := group == 0 ? c.x : status_letter(c)
					color := mark_color(mark, theme.text)
					path := strings.trim_suffix(c.path, "/") // a repository in this one that is not ignored
					name := base_name(path)
					on := open != nil && open.repo == repo.path && open.label == (group == 0 ? "Index" : "Working Tree") && under(open.path, repo.path) && open.path[len(repo.path) + 1:] == path
					line := add_item(rr, fmt.tprintf("%s, %s", path, mark_word(mark)), .Row, on = on)
					line.level = app.multi ? 2 : 1
					row_menu(line, rr, .Change, repo.path, path)
					if app.menu == .Change && item_row == app.row[.Git] do app.picked, app.focus = {repo, at, group == 0}, .List
					h := row_hot(rr)
					if on do fill_selected(rr)
					else if h do fill(rr, theme.hover)
					file_icon(name, {rr.x + 12, rr.y, 18, rr.h})
					right := rr.x + rr.w - (h ? 78 : 30)
					end := text(FONT_UI, name, rr.x + 34, rr.y, rr.h, color, name_end(path, rr.x + 34, right), middle = true)
					if end + 16 < right do text(FONT_SMALL, dir_name(path), end + 8, rr.y, rr.h, theme.dim, right, middle = true)
					text(FONT_TAG, letter(mark), rr.x + rr.w - 21, rr.y, rr.h, color)
					if h {
						bx := rr.x + rr.w - 49
						if group == 0 {
							if icon_button("minus", fmt.tprintf("Unstage %s", name), {bx, rr.y, 24, 22}, 11) {
								stage(repo, c, false)
								input.pressed = false
							}
						} else {
							if !is_conflict(c) && icon_button("arrow.uturn.backward", fmt.tprintf("Discard Changes in %s…", name), {bx - 25, rr.y, 24, 22}, 11) {
								delete(app.target)
								app.target = strings.clone(c.path)
								set_repo(repo)
								app.ask = .Discard
								input.pressed = false
							}
							if icon_button("plus", fmt.tprintf("Stage %s", name), {bx, rr.y, 24, 22}, 11) {
								stage(repo, c, true)
								input.pressed = false
							}
						}
					}
					if row_clicked(rr) {
						set_repo(repo)
						open_change(c, group == 0)
					}
				}
			}
		}
		item_row = -1
		app.git_reveal = pending // what was clicked here is in view
		scrollbar(list, &app.git_scroll, content)
		gfx.clip = old
	} else if st != &loading {
		say(FONT_UI, app.multi ? "No changes in any repository" : "No changes", r.x + 12, y - 4, ROW_H, theme.dim, r.x + r.w - 10)
		y += ROW_H - 4
	}
	y += list.h + 6
	fill({r.x, y, r.w, 1}, theme.border)
	section("Graph", {r.x, y + 1, r.w, 26})
	graph_ui({r.x, y + 27, r.w, r.y + r.h - y - 27})
	if on_split do fill({r.x, y - 1, r.w, 3}, theme.accent)
}

ref_names :: proc(refs: string) -> string { // as people write them
	s := refs
	for p in ([]string{"HEAD -> ", "tag: ", "refs/heads/", "refs/remotes/", "refs/tags/"}) do s, _ = strings.remove_all(s, p, context.temp_allocator)
	return s
}

graph_ui :: proc(r: Rect) {
	above := app.rows // the changes are part of the same list for the keyboard
	app.log_row = above
	if app.git.log == nil {
		if app.git.log_failed do say(FONT_UI, app.git.status != nil && app.git.status.unborn ? "No commits yet" : "Git could not read the history", r.x + 12, r.y, 24, theme.dim, r.x + r.w - 8)
		return
	}
	old := push_clip(r); defer gfx.clip = old
	rows := 0
	for c in app.git.log.commits do rows += c.open ? 2 + (c.files != nil ? len(c.files.changes) : 0) : 1
	app.rows += rows
	if rows == 0 do say(FONT_UI, "No commits yet", r.x + 12, r.y, 24, theme.dim, r.x + r.w - 8)
	reveal_row(r, &app.log_scroll, above, rows)
	content := f32(rows)*ROW_H + 20
	scroll_in(r, &app.log_scroll, content)
	if len(app.git.log.commits) == app.git.log_limit && app.log_scroll > content - r.h - 400 && !app.git.log_running {
		app.git.log_limit *= 2
		refresh_git(app.git)
	}
	STEP :: 11
	lanes: u32 // subjects line up, but only up to the fourth lane
	for c in app.git.log.commits do lanes |= c.up | c.down
	common := 0
	for i in 0 ..< 4 do if lanes & (1 << uint(i)) != 0 do common = i
	lane_x :: proc(r: Rect, lane: int) -> f32 {return r.x + 16 + f32(lane)*STEP}
	y := r.y - app.log_scroll
	i := above
	for &c in app.git.log.commits {
		rr := Rect{r.x, y, r.w, ROW_H}
		files := c.open && c.files != nil ? len(c.files.changes) : 0
		below := c.open ? 1 + files : 0 // who and when, then the files
		y += f32(1 + below)*ROW_H
		item_row = i
		i += 1 + below
		if y < r.y - margin do continue
		if rr.y > r.y + r.h + margin do break
		it := add_item(rr, fmt.tprintf("%s, %s, %s", c.subject, c.author, c.when_), .Row, tip = fmt.tprintf("%s   %s, %s%s%s", short_hash(c.hash), c.author, c.when_, c.refs == "" ? "" : "   ", ref_names(c.refs)))
		it.fold = c.open ? .Open : .Closed
		row_menu(it, rr, .Commit, "", c.hash)
		if row_hot(rr) do fill(rr, theme.hover)
		mid := rr.y + ROW_H*0.5
		lane := int(c.lane)
		width := lane
		for i in 0 ..< MAX_LANES {
			bit := u32(1) << uint(i)
			color := theme.hue[Hue(i%6)]
			x := lane_x(r, i)
			if c.up & bit != 0 do fill({x - 1, rr.y, 2, ROW_H*0.5 + 1}, color)
			if c.down & bit != 0 do fill({x - 1, mid - 1, 2, ROW_H*0.5 + 1}, color)
			if c.join & bit != 0 {
				x0, x1 := min(x, lane_x(r, lane)), max(x, lane_x(r, lane))
				fill({x0, mid - 1, x1 - x0 + 1, 2}, color)
			}
			if (c.up | c.down) & bit != 0 do width = max(width, i)
		}
		cx := lane_x(r, lane)
		color := theme.hue[Hue(lane%6)]
		is_head := strings.has_prefix(c.refs, "HEAD")
		size: f32 = is_head ? 12 : 9
		fill({cx - size*0.5, mid - size*0.5, size, size}, color, size*0.5)
		if is_head do fill({cx - 3, mid - 3, 6, 6}, theme.panel, 3)

		x := lane_x(r, max(width, common)) + 14
		edge := r.x + r.w - 12
		right := edge
		refs := strings.split(c.refs, ", ", context.temp_allocator)
		pills: f32
		more := 0
		Pill :: struct {name: string, hue: Hue}
		names := make([dynamic]Pill, context.temp_allocator)
		if c.refs != "" do for ref in refs {
			name := ref_names(ref)
			if strings.has_suffix(name, "/HEAD") do continue
			hue := Hue(.Blue)
			if strings.contains(ref, "refs/remotes/") do hue = .Purple
			else if strings.contains(ref, "refs/tags/") do hue = .Green
			w := min(text_width(FONT_SMALL, name), 130) + 16
			if len(names) == 3 || len(names) > 0 && pills + w > (right - x)*0.6 {
				more += 1
				continue
			}
			append(&names, Pill{name, hue})
			pills += w
		}
		pills = min(pills - 4, (right - x)*0.6) // no gap after the last one
		more_s := fmt.tprintf("+%d", more)
		if more > 0 {
			right -= text_width(FONT_SMALL, more_s) + 6
			text(FONT_SMALL, more_s, right + 6, rr.y, rr.h, theme.dim)
		}
		text(FONT_UI, c.subject, x, rr.y, rr.h, is_head ? theme.bright : theme.text, right - max(pills, 0) - 4)
		px := right - pills
		for p in names {
			name := p.name
			w := min(text_width(FONT_SMALL, name), 130) + 12
			if px + 24 > right do break
			w = min(w, right - px)
			fill({px, rr.y + 3, w, ROW_H - 6}, theme.hue[p.hue], 8)
			text(FONT_SMALL, name, px + 6, rr.y, rr.h, theme.editor, px + w - 4)
			px += w + 4
		}
		if row_clicked(rr) {
			c.open = !c.open
			if c.open && c.files == nil {
				j := job_make(.Commit_Files, app.git.path)
				j.text = strings.clone(c.hash)
				job_start(j)
			}
		}
		if c.open {
			ir := Rect{r.x, rr.y + ROW_H, r.w, ROW_H}
			item_row += 1
			it := add_item(ir, fmt.tprintf("%s, %s, %s", c.author, c.when_, short_hash(c.hash)), .Row, tip = "Copy Hash")
			it.level = 1
			if row_hot(ir) do fill(ir, theme.hover)
			for l in 0 ..< MAX_LANES do if c.down & (1 << uint(l)) != 0 do fill({lane_x(r, l) - 1, ir.y, 2, ROW_H}, theme.hue[Hue(l%6)])
			end := edge - text_width(FONT_MONO, short_hash(c.hash))
			text(FONT_MONO, short_hash(c.hash), end, ir.y, ir.h, theme.dim)
			text(FONT_SMALL, fmt.tprintf("%s, %s", c.author, c.when_), x, ir.y, ir.h, theme.dim, end - 8)
			if row_clicked(ir) {
				clipboard_set(c.hash)
				notify(fmt.tprintf("Copied %s", short_hash(c.hash)))
			}
		}
		for f, n in (files > 0 ? c.files.changes[:] : nil) {
			fr := Rect{r.x, rr.y + f32(n + 2)*ROW_H, r.w, ROW_H}
			item_row += 1
			it := add_item(fr, fmt.tprintf("%s, %s", f.path, mark_word(f.x)), .Row)
			it.level = 1
			row_menu(it, fr, .File, app.git.path, f.path)
			if row_hot(fr) do fill(fr, theme.hover)
			for l in 0 ..< MAX_LANES do if c.down & (1 << uint(l)) != 0 do fill({lane_x(r, l) - 1, fr.y, 2, ROW_H}, theme.hue[Hue(l%6)])
			m := mark_color(f.x == 'A' ? 'U' : f.x, theme.text)
			file_icon(base_name(f.path), {x, fr.y, 18, fr.h})
			end := text(FONT_UI, base_name(f.path), x + 22, fr.y, fr.h, theme.text, name_end(f.path, x + 22, edge - 16), middle = true)
			if end + 16 < edge - 16 do text(FONT_SMALL, dir_name(f.path), end + 8, fr.y, fr.h, theme.dim, edge - 16, middle = true)
			text(FONT_TAG, letter(f.x), edge - 8, fr.y, fr.h, m)
			if row_clicked(fr) do open_commit_file(&c, f)
		}
	}
	scrollbar(r, &app.log_scroll, content)
}

// --- palette

palette_ui :: proc() {
	if app.pal_dirty do palette_update()
	w := min(f32(620), gfx.size.x - 40)
	list_mode := app.pal_mode == .Files || app.pal_mode == .Branches || app.pal_mode == .Repos
	SHOWN :: 14
	PAL_ROW :: 24
	typed := strings.trim_space(string(app.pal.text[:]))
	hint, note := "", ""
	switch app.pal_mode {
	case .None:
	case .Files:
		hint = app.multi ? fmt.tprintf("Go to file in %s, or :line", app.git.name) : "Go to file, or :line"
		if strings.has_prefix(typed, ":") {
			b := active_buffer()
			note = b == nil ? "No file is open" : len(typed) == 1 ? fmt.tprintf("Type a line from 1 to %d", len(b.lines)) : fmt.tprintf("Go to line %d", clamp(parse_uint(typed[1:]), 1, len(b.lines)))
		} else if app.files == nil && app.root != "" do note = "Listing files…"
		else do note = app.root == "" ? "No folder is open" : "No matching files"
	case .Repos: hint, note = "Switch to a repository", "No matching repositories"
	case .Branches: hint, note = "Switch to a branch, or type a new name", app.branches == nil ? "Listing branches…" : "No other branches"
	case .New_File: hint = fmt.tprintf("New file in %s", base_name(app.pal_path))
	case .New_Folder: hint = fmt.tprintf("New folder in %s", base_name(app.pal_path))
	case .Rename: hint = fmt.tprintf("New name for %s", base_name(app.pal_path))
	}
	rows := list_mode ? clamp(len(app.pal_items), 1, SHOWN) : 0
	p := Rect{math.round((gfx.size.x - w)*0.5), TITLE_H + 8, w, 44 + (rows > 0 ? f32(rows)*PAL_ROW + 6 : 0)}
	floating(p)
	field_ui(&app.pal, {p.x + 8, p.y + 8, p.w - 16, 28}, .Palette, hint)
	list := Rect{p.x, p.y + 42, p.w, f32(rows)*PAL_ROW}
	if list_mode && len(app.pal_items) == 0 do say(FONT_UI, note, list.x + 18, list.y, PAL_ROW, theme.dim, list.x + list.w - 16)
	else if rows > 0 {
		old := push_clip(list)
		content := f32(len(app.pal_items))*PAL_ROW
		scroll_in(list, &app.pal_scroll, content)
		if input.scroll == {} && app.drag == nil do app.pal_scroll = clamp(app.pal_scroll, f32(app.pal_sel + 1)*PAL_ROW - list.h, f32(app.pal_sel)*PAL_ROW)
		needle, _ := strings.remove_all(strings.to_lower(typed, context.temp_allocator), " ", context.temp_allocator)
		pick := -1
		for item, i in app.pal_items {
			rr := Rect{list.x + 6, list.y + f32(i)*PAL_ROW - app.pal_scroll, list.w - 12, PAL_ROW}
			if rr.y + PAL_ROW < list.y - margin || rr.y > list.y + list.h + margin do continue
			right := rr.x + rr.w - 10
			on := i == app.pal_sel
			if on || hot(rr) do fill(rr, on ? theme.selected : theme.hover, 4)
			if on do fill({rr.x, rr.y + 4, 3, rr.h - 8}, theme.accent, 1)
			label, more := item.label, ""
			#partial switch app.pal_mode {
			case .Files:
				file_icon(base_name(label), {rr.x + 6, rr.y, 18, rr.h})
				name := strings.last_index_byte(label, '/') + 1
				at := marks_of(needle, label)
				end := marked_text(FONT_UI, label[name:], at[name:], rr.x + 30, rr, theme.bright, theme.accent, right) // underlined too
				if name > 0 do marked_text(FONT_SMALL, label[:name - 1], at[:], end + 10, rr, theme.dim, theme.accent, right)
			case .Repos:
				if s := item.repo.status; s != nil do more = len(s.changes) == 0 ? s.branch_shown : fmt.tprintf("%s, %d changed", s.branch_shown, len(s.changes))
				if item.repo == app.git do more = more == "" ? "current" : fmt.tprintf("%s, current", more)
			case .Branches:
				if item.create do label = fmt.tprintf("Create branch “%s”", item.label)
				else if app.git.status != nil && item.label == app.git.status.branch do more = "current"
			}
			if app.pal_mode != .Files {
				at := marks_of(item.create ? "" : needle, label)
				end := marked_text(FONT_UI, label, at[:], rr.x + 12, rr, theme.bright, theme.accent, right)
				text(FONT_SMALL, more, end + 10, rr.y, rr.h, theme.dim, right)
			}
			item_row = -2 - i
			add_item(rr, more == "" ? label : fmt.tprintf("%s, %s", label, more), .Row, on = on)
			if clicked(rr) do pick = i
		}
		item_row = -1
		scrollbar(list, &app.pal_scroll, content)
		gfx.clip = old
		if pick >= 0 {
			app.pal_sel = pick
			palette_accept()
			return
		}
	}
	if input.pressed && !inside(p, input.mouse) do close_palette()
}

marks_of :: proc(needle, label: string) -> (at: [1024]bool) {
	if needle == "" || len(label) > len(at) do return
	for from in ([2]int{strings.last_index_byte(label, '/') + 1, 0}) {
		at = {}
		k := 0
		for i in from ..< len(label) do if k < len(needle) && lower(label[i]) == needle[k] {
			at[i] = true
			k += 1
		}
		if k == len(needle) do return
	}
	return {}
}

marked_text :: proc(font: Font_Id, s: string, at: []bool, x: f32, r: Rect, color, mark: Color, right: f32) -> f32 {
	if text_width(font, s) > right - x || len(s) > len(at) do return text(font, s, x, r.y, r.h, color, right, middle = true)
	x := x
	for i := 0; i < len(s); {
		end := i + 1
		for end < len(s) && at[end] == at[i] do end += 1
		if at[i] do fill({x, r.y + r.h - 5, text_width(font, s[i:end]), 1}, theme.accent)
		x = text(font, s[i:end], x, r.y, r.h, at[i] ? mark : color)
		i = end
	}
	return x
}
