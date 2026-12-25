package slab

// The whole interface, rebuilt from state on every frame. Layout, drawing and mouse
// handling of a thing sit next to each other.

import "core:fmt"
import "core:math"
import "core:strings"
import "core:time"

Hue :: enum u8 {Blue, Purple, Orange, Green, Pink, Cyan, Yellow, Red} // the first six are also the lanes of the graph
Theme :: struct {
	panel, editor, field:           Color,
	hover, selected, line:          Color, // backgrounds of rows
	border, outline, guide, accent: Color, // outline is for fields, which must be found without their text
	thumb, shade:                   Color,
	bright, text, dim, faint:       Color,
	button, button_hot:             Color,
	selection, match, caret:        Color,
	added, modified, deleted:       Color,
	diff, diff_strong:              [2]Color, // old side, new side
	hue:                            [Hue]Color,
	brackets:                       [3]Color,
	tokens:                         [Token_Kind]Color,
}

// All text is at least 4.5:1 on what it is drawn on. test/contrast.py checks it.
DARK := Theme{
	panel = {0x1a, 0x1a, 0x1a, 255}, editor = {0x11, 0x13, 0x15, 255}, field = {0x12, 0x14, 0x16, 255},
	hover = {0x22, 0x23, 0x24, 255}, selected = {0x2c, 0x2e, 0x2f, 255}, line = {0x1b, 0x1e, 0x20, 255},
	border = {0x2a, 0x2c, 0x2c, 255}, outline = {0x68, 0x6c, 0x6e, 255}, guide = {0x26, 0x29, 0x2b, 255}, accent = {0x6f, 0xa3, 0xb8, 255},
	thumb = {0x90, 0x90, 0x90, 110}, shade = {0, 0, 0, 110},
	bright = {0xe6, 0xe8, 0xea, 255}, text = {0xc4, 0xc5, 0xc5, 255}, dim = {0x9c, 0xa0, 0xa0, 255}, faint = {0x8a, 0x8e, 0x90, 255},
	button = {0x21, 0x41, 0x51, 255}, button_hot = {0x2a, 0x52, 0x66, 255},
	selection = {0x27, 0x4a, 0x68, 255}, match = {0x5c, 0x46, 0x18, 255}, caret = {0xe6, 0xed, 0xf3, 255},
	added = {0x7f, 0xb7, 0x85, 255}, modified = {0xc2, 0xa0, 0x70, 255}, deleted = {0xe8, 0x7a, 0x66, 255},
	diff = {{0x3a, 0x1c, 0x1c, 255}, {0x17, 0x30, 0x20, 255}}, diff_strong = {{0x6a, 0x28, 0x28, 255}, {0x20, 0x50, 0x31, 255}},
	hue = {
		.Blue = {0x56, 0xa3, 0xfb, 255}, .Purple = {0xb9, 0x8d, 0xe0, 255}, .Orange = {0xe0, 0x9a, 0x4f, 255}, .Green = {0x6c, 0xc0, 0x8b, 255},
		.Pink = {0xe6, 0x7f, 0x9b, 255}, .Cyan = {0x5f, 0xc4, 0xcf, 255}, .Yellow = {0xd9, 0xc3, 0x4a, 255}, .Red = {0xe8, 0x82, 0x62, 255},
	},
	brackets = {{0xef, 0xcf, 0x34, 255}, {0xc8, 0x82, 0xc5, 255}, {0x56, 0xa3, 0xfb, 255}},
	tokens = {
		.Text = {0xe6, 0xed, 0xf3, 255}, .Keyword = {0xff, 0x7b, 0x72, 255}, .String = {0xa5, 0xd6, 0xff, 255}, .Number = {0x79, 0xc0, 0xff, 255},
		.Comment = {0x9a, 0xa3, 0xad, 255}, .Function = {0xd2, 0xa8, 0xff, 255}, .Type = {0xff, 0xa6, 0x57, 255}, .Const = {0x79, 0xc0, 0xff, 255},
		.Variable = {0xff, 0xa6, 0x57, 255}, .Tag = {0x7e, 0xe7, 0x87, 255}, .Punct = {0xc9, 0xd1, 0xd9, 255},
	},
}
LIGHT := Theme{
	panel = {0xf3, 0xf4, 0xf5, 255}, editor = {0xff, 0xff, 0xff, 255}, field = {0xff, 0xff, 0xff, 255},
	hover = {0xe8, 0xeb, 0xed, 255}, selected = {0xdc, 0xe1, 0xe4, 255}, line = {0xf2, 0xf5, 0xf7, 255},
	border = {0xd6, 0xd9, 0xdb, 255}, outline = {0x84, 0x89, 0x8c, 255}, guide = {0xe3, 0xe6, 0xe8, 255}, accent = {0x2a, 0x6b, 0x8a, 255},
	thumb = {0x50, 0x55, 0x58, 110}, shade = {0x20, 0x28, 0x2c, 50},
	bright = {0x14, 0x16, 0x18, 255}, text = {0x33, 0x37, 0x39, 255}, dim = {0x4d, 0x52, 0x55, 255}, faint = {0x5b, 0x60, 0x64, 255},
	button = {0xbf, 0xd8, 0xe4, 255}, button_hot = {0xab, 0xcb, 0xdb, 255},
	selection = {0xb4, 0xd5, 0xf0, 255}, match = {0xf7, 0xdd, 0x94, 255}, caret = {0x14, 0x16, 0x18, 255},
	added = {0x1c, 0x66, 0x33, 255}, modified = {0x7a, 0x4e, 0x0a, 255}, deleted = {0xa8, 0x2a, 0x1b, 255},
	diff = {{0xff, 0xe9, 0xe7, 255}, {0xdf, 0xf6, 0xe4, 255}}, diff_strong = {{0xff, 0xc9, 0xc4, 255}, {0xa9, 0xe6, 0xb8, 255}},
	hue = {
		.Blue = {0x1a, 0x5f, 0xb8, 255}, .Purple = {0x7d, 0x42, 0xb0, 255}, .Orange = {0x98, 0x4c, 0x05, 255}, .Green = {0x1c, 0x6b, 0x37, 255},
		.Pink = {0xab, 0x2a, 0x55, 255}, .Cyan = {0x0b, 0x64, 0x72, 255}, .Yellow = {0x74, 0x5a, 0x00, 255}, .Red = {0xa8, 0x34, 0x1c, 255},
	},
	brackets = {{0x80, 0x5e, 0x00, 255}, {0x96, 0x32, 0x92, 255}, {0x0b, 0x57, 0xb0, 255}},
	tokens = {
		.Text = {0x1f, 0x23, 0x28, 255}, .Keyword = {0xb8, 0x1c, 0x28, 255}, .String = {0x0a, 0x30, 0x69, 255}, .Number = {0x05, 0x50, 0xae, 255},
		.Comment = {0x54, 0x5d, 0x68, 255}, .Function = {0x72, 0x45, 0xc8, 255}, .Type = {0x8c, 0x35, 0x00, 255}, .Const = {0x05, 0x50, 0xae, 255},
		.Variable = {0x8c, 0x35, 0x00, 255}, .Tag = {0x11, 0x5c, 0x28, 255}, .Punct = {0x1f, 0x23, 0x28, 255},
	},
}
theme := &DARK

LANG_NAMES := [Lang]string{
	.Plain = "Plain Text", .Ts = "TypeScript", .Php = "PHP", .Odin = "Odin", .C = "C", .Go = "Go", .Rust = "Rust", .Swift = "Swift",
	.Python = "Python", .Shell = "Shell", .Json = "JSON", .Css = "CSS", .Html = "HTML", .Sql = "SQL", .Yaml = "YAML", .Markdown = "Markdown",
}

TITLE_H :: 32
TAB_H :: 35
STATUS_H :: 24
ROW_H :: 22

hot :: proc(r: Rect) -> bool {return inside(intersect(r, gfx.clip), input.mouse)}

clicked :: proc(r: Rect) -> bool {return input.pressed && app.drag == nil && hot(r)}

ui :: proc() {
	follow_tab()
	if !input.down do app.drag = nil
	w, h := gfx.size.x, gfx.size.y
	fill({0, 0, w, h}, theme.editor)

	// While the palette is open the rest sees no mouse.
	mouse, pressed, right, middle, scroll := input.mouse, input.pressed, input.right_pressed, input.middle_pressed, input.scroll
	pal := app.pal_mode != .None
	if pal do input.mouse, input.pressed, input.right_pressed, input.middle_pressed, input.scroll = {-1, -1}, false, false, false, {}

	side_w := app.side_hidden ? 0 : min(app.side_w, w - 200)
	fill({0, 0, w, TITLE_H}, theme.panel)
	title := app.root == "" ? "slab" : base_name(app.root)
	if app.multi {
		title = app.git.name
		if app.git.status != nil do title = fmt.tprintf("%s — %s", title, app.git.status.branch)
	}
	text(FONT_UI, title, w*0.5 - text_width(FONT_UI, title)*0.5, 0, TITLE_H, theme.dim)
	toggle := Rect{w - 36, 0, 28, TITLE_H}
	icon("sidebar.right", toggle, hot(toggle) ? theme.bright : theme.dim, 13)
	if clicked(toggle) do app.side_hidden = !app.side_hidden
	else if clicked({80, 0, w - 80, TITLE_H}) do win.drag_window = true // left of that are the close, minimize and zoom buttons

	edge := Rect{w - side_w - 3, TITLE_H, 6, h - TITLE_H - STATUS_H}
	if !app.side_hidden {
		if clicked(edge) do app.drag = &app.side_w
		if app.drag == &app.side_w {
			app.side_w = clamp(w - input.mouse.x, 170, w - 300)
			side_w = app.side_w
		}
	}

	main := Rect{0, TITLE_H, w - side_w, h - TITLE_H - STATUS_H}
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
		side := Rect{w - side_w, TITLE_H, side_w, h - TITLE_H - STATUS_H}
		old := push_clip(side)
		fill(side, theme.panel)
		fill({side.x, side.y, 1, side.h}, theme.border)
		side_ui({side.x + 1, side.y, side.w - 1, side.h})
		gfx.clip = old
		if app.drag == &app.side_w || app.drag == nil && hot(edge) {
			fill({side.x - 1, side.y, 3, side.h}, theme.accent)
			win.cursor = .Resize
		}
	}
	status_ui({0, h - STATUS_H, w, STATUS_H})
	if app.notice != "" do notice_ui()

	if pal {
		input.mouse, input.pressed, input.right_pressed, input.middle_pressed, input.scroll = mouse, pressed, right, middle, scroll
		win.cursor = .Arrow
		palette_ui()
	}
}

// --- widgets

// Applies the wheel, keeps the value in range and handles dragging the thumb.
scroll_y :: proc(r: Rect, value: ^f32, content: f32) {
	limit := max(content - r.h, 0)
	if hot(r) && app.drag == nil do value^ -= input.scroll.y
	bar := Rect{r.x + r.w - 10, r.y, 10, r.h}
	if limit > 0 {
		size := max(r.h*r.h/content, 28)
		if clicked(bar) {
			y := r.y + value^/limit*(r.h - size)
			app.drag = value
			app.drag_from = input.mouse.y >= y && input.mouse.y < y + size ? input.mouse.y - y : size*0.5
			input.pressed = false
		}
		if app.drag == value do value^ = (input.mouse.y - app.drag_from - r.y)/max(r.h - size, 1)*limit
	}
	value^ = clamp(value^, 0, limit)
}

// The line at pos (from the top or left of r) can be dragged; a double click goes back to the default.
// Returns whether to highlight it.
drag_split :: proc(r: Rect, pos: f32, split: ^f32, down: bool) -> bool {
	edge := down ? Rect{r.x, r.y + pos - 4, r.w, 8} : Rect{r.x + pos - 4, r.y, 8, r.h}
	mouse := down ? input.mouse.y - r.y : input.mouse.x - r.x
	if clicked(edge) {
		input.pressed = false
		if input.clicks == 2 do split^ = 0
		else do app.drag, app.drag_from = split, mouse - pos
	}
	// a click that doesn't move leaves the default alone
	if app.drag == split && abs(mouse - app.drag_from - pos) >= 1 {
		split^ = clamp((mouse - app.drag_from)/(down ? r.h : r.w), 0.01, 0.99)
	}
	if app.drag != split && !(app.drag == nil && hot(edge)) do return false
	win.cursor = down ? .Resize_Down : .Resize
	return true
}

scrollbar :: proc(r: Rect, value: ^f32, content: f32) { // drawn after the content
	limit := content - r.h
	if limit <= 0 || !(hot(r) || app.drag == value) do return
	size := max(r.h*r.h/content, 28)
	color := theme.thumb
	if app.drag == value do color.a = 200
	fill({r.x + r.w - 9, r.y + value^/limit*(r.h - size), 7, size}, color, 3)
}

icon_button :: proc(name: string, r: Rect, size: f32 = 12, on := false) -> bool {
	h := hot(r)
	if h || on do fill(r, on ? theme.button : theme.selected, 4)
	icon(name, r, h || on ? theme.bright : theme.dim, size)
	return clicked(r)
}

// A text field. The UI font is proportional, so positions are measured.
field_ui :: proc(b: ^Buffer, r: Rect, focus: Focus, hint: string) {
	on := app.focus == focus
	fill(r, on ? theme.accent : theme.outline, 4)
	fill({r.x + 1, r.y + 1, r.w - 2, r.h - 2}, theme.field, 3)
	in_ := Rect{r.x + 7, r.y + 3, r.w - 14, r.h - 6}
	old := push_clip(in_); defer gfx.clip = old
	LINE :: 18
	x_of :: proc(b: ^Buffer, pos: int) -> f32 {
		l := line_at(b, pos)
		return text_width(FONT_UI, string(b.text[b.lines[l]:pos]))
	}
	top := b.single ? in_.y + (in_.h - LINE)*0.5 : in_.y + 1
	if inside(r, input.mouse) && inside(old, input.mouse) {
		win.cursor = .IBeam
		if input.pressed && app.drag == nil {
			app.focus = focus
			app.drag = b
		}
	}
	if app.drag == b {
		l := clamp(int((input.mouse.y - top + b.scroll.y)/LINE), 0, len(b.lines) - 1)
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
	if on do b.scroll.y = clamp(b.scroll.y, f32(cl + 1)*LINE - in_.h, f32(cl)*LINE)
	b.scroll.y = clamp(b.scroll.y, 0, max(f32(len(b.lines))*LINE - in_.h, 0))

	if len(b.text) == 0 && !(on && win.marked != "") do text(FONT_UI, hint, in_.x, top, LINE, theme.faint, in_.x + in_.w)
	lo, hi := selection(b)
	for l in 0 ..< len(b.lines) {
		y := top + f32(l)*LINE - b.scroll.y
		if y + LINE < in_.y || y > in_.y + in_.h do continue
		start, end := b.lines[l], line_end(b, l)
		if on && lo < hi && lo <= end && hi > start {
			x0, x1 := x_of(b, max(lo, start)), x_of(b, min(hi, end))
			fill({in_.x + x0 - b.scroll.x, y, max(x1 - x0, 4), LINE}, theme.selection)
		}
		text(FONT_UI, string(b.text[start:end]), in_.x - b.scroll.x, y, LINE, theme.bright)
	}
	if on {
		app.caret = {in_.x + cx - b.scroll.x, top + f32(cl)*LINE - b.scroll.y, 1, LINE}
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
	case "php": tag, color = "<>", theme.hue[.Purple]
	case "json", "jsonc", "lock": tag, color = "{}", theme.hue[.Yellow]
	case "css", "scss": tag, color = "#", theme.hue[.Blue]
	case "html", "vue", "svelte", "xml", "svg": tag, color = "<>", theme.hue[.Orange]
	case "md", "mdx": tag, color = "M↓", theme.hue[.Cyan]
	case "odin", "c", "h", "go", "rs", "swift", "metal": tag, color = "C", theme.hue[.Blue]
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

tabs_ui :: proc(r: Rect) {
	fill(r, theme.panel)
	fill({r.x, r.y + r.h - 1, r.w, 1}, theme.border)
	width :: proc(t: Tab) -> f32 {
		name := t.buf != nil ? base_name(t.buf.path) : fmt.tprintf("%s (%s)", base_name(t.diff.path), t.diff.label)
		repo := tab_repo(t)
		return math.round(text_width(FONT_UI, name) + (repo == "" ? 0 : text_width(FONT_SMALL, repo) + 8)) + 64
	}
	total: f32
	for t, i in app.tabs {
		w := width(t)
		if i == app.active && app.tab_reveal do app.tab_scroll = clamp(app.tab_scroll, total + w - r.w, total)
		total += w
	}
	app.tab_reveal = false
	if hot(r) do app.tab_scroll -= abs(input.scroll.x) > abs(input.scroll.y) ? input.scroll.x : input.scroll.y
	app.tab_scroll = clamp(app.tab_scroll, 0, max(total - r.w, 0))

	x := r.x - app.tab_scroll
	close := -1
	for t, i in app.tabs {
		w := width(t)
		tr := Rect{x, r.y, w, r.h}
		x += w
		on := i == app.active
		path := t.buf != nil ? t.buf.path : t.diff.path
		if on {
			fill(tr, theme.editor)
			fill({tr.x, tr.y, tr.w, 1}, theme.accent)
		}
		fill({tr.x + tr.w - 1, tr.y, 1, tr.h}, theme.border)
		file_icon(base_name(path), {tr.x + 9, tr.y, 18, tr.h})
		color := mark_color(mark_of(path), on ? theme.bright : theme.dim)
		if t.preview do color.a = 190
		name := t.buf != nil ? base_name(path) : fmt.tprintf("%s (%s)", base_name(path), t.diff.label)
		end := text(FONT_UI, name, tr.x + 32, tr.y, tr.h, color)
		if repo := tab_repo(t); repo != "" do text(FONT_SMALL, repo, end + 8, tr.y, tr.h, theme.dim)
		cr := Rect{tr.x + tr.w - 27, tr.y + 8, 19, 19}
		if t.buf != nil && t.buf.dirty && !hot(cr) do fill({cr.x + 6, cr.y + 6, 8, 8}, theme.text, 4)
		else if on || hot(tr) {
			if icon_button("xmark", cr, 9) {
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
	lines := app.root == "" ? []string{"Open a folder    ⌘O"} : []string{"Go to file    ⌘P", "Search in files    ⇧⌘F", "Source control    ⌃⇧G", "Toggle sidebar    ⌘B", "Switch repository    ⌘R"}
	if app.root != "" && !app.multi do lines = lines[:4]
	y := r.y + r.h*0.5 - f32(len(lines))*14
	for s in lines {
		text(FONT_UI, s, r.x + r.w*0.5 - text_width(FONT_UI, s)*0.5, y, 28, theme.dim)
		y += 28
	}
	if app.root == "" && clicked(r) do win.open_dialog = true
}

status_ui :: proc(r: Rect) {
	fill(r, theme.panel)
	fill({r.x, r.y, r.w, 1}, theme.border)
	x := r.x + 10
	item :: proc(s: string, x: f32, r: Rect) -> (end: f32, hit: bool) {
		w := text_width(FONT_SMALL, s) + 14
		b := Rect{x, r.y + 1, w, r.h - 1}
		if hot(b) do fill(b, theme.selected)
		text(FONT_SMALL, s, x + 7, r.y, r.h, hot(b) ? theme.bright : theme.dim)
		return x + w, clicked(b)
	}
	if app.multi {
		hit: bool
		x, hit = item(app.git.name, x - 7, r)
		if hit do open_palette(.Repos)
		x += 7
	}
	if s := app.git.status; s != nil {
		icon("arrow.triangle.branch", {x, r.y, 14, r.h}, theme.dim, 10)
		hit: bool
		x, hit = item(s.branch, x + 12, r)
		if hit do open_palette(.Branches)
		if s.upstream != "" {
			x, hit = item(fmt.tprintf("↓%d ↑%d", s.behind, s.ahead), x, r)
			if hit do sync_now()
		}
	}
	if app.op_running != "" do text(FONT_SMALL, fmt.tprintf("%s…", app.op_running), x + 7, r.y, r.h, theme.text)
	if b := active_buffer(); b != nil && !b.binary {
		line := line_at(b, b.cursor)
		lo, hi := selection(b)
		pos := fmt.tprintf("Ln %d, Col %d", line + 1, col_of(line_string(b, line), b.cursor - b.lines[line]) + 1)
		if hi > lo do pos = fmt.tprintf("%s (%d selected)", pos, hi - lo)
		info := fmt.tprintf("%s   %s", b.tabs ? "Tabs" : fmt.tprintf("Spaces: %d", b.indent), b.crlf ? "CRLF" : "LF")
		lang := LANG_NAMES[b.lang]
		rx := r.x + r.w - 10
		rx -= text_width(FONT_SMALL, lang) + 14
		text(FONT_SMALL, lang, rx, r.y, r.h, theme.dim)
		rx -= text_width(FONT_SMALL, info) + 14
		text(FONT_SMALL, info, rx, r.y, r.h, theme.dim)
		rx -= text_width(FONT_SMALL, pos) + 14
		_, hit := item(pos, rx - 7, r)
		if hit do open_palette(.Files, initial = ":")
	}
}

notice_ui :: proc() {
	lines := strings.split_lines(app.notice, context.temp_allocator)
	if len(lines) > 12 do lines = lines[len(lines) - 12:]
	w: f32 = 260
	for l in lines do w = max(w, text_width(FONT_UI, l) + 56)
	w = min(w, gfx.size.x - 40)
	h := f32(len(lines))*18 + 18
	r := Rect{gfx.size.x - w - 16, gfx.size.y - STATUS_H - h - 14, w, h}
	fill({r.x - 1, r.y - 1, r.w + 2, r.h + 2}, theme.accent, 7)
	fill(r, theme.selected, 6)
	for l, i in lines do text(FONT_UI, l, r.x + 14, r.y + 9 + f32(i)*18, 18, theme.bright, r.x + r.w - 34)
	if inside(r, input.mouse) && input.pressed do app.notice_until = time.tick_now()
	icon("xmark", {r.x + r.w - 28, r.y + 7, 20, 20}, theme.dim, 9)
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
		} else do col = code_text(s[t.start:t.end], x, col, y, theme.tokens[t.kind])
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

editor_ui :: proc(b: ^Buffer, r: Rect) {
	r := r
	if b.binary {
		s := "This file is binary, so it is not shown."
		text(FONT_UI, s, r.x + (r.w - text_width(FONT_UI, s))*0.5, r.y, r.h, theme.dim)
		return
	}
	crumbs := under(b.path, app.root) ? b.path[len(app.root) + 1:] : b.path
	nice, _ := strings.replace_all(crumbs, "/", "  ›  ", context.temp_allocator)
	text(FONT_SMALL, nice, r.x + 16, r.y, 22, theme.dim, r.x + r.w - 16)
	r.y += 22
	r.h -= 22

	if b.conflict || b.save_error {
		bar := Rect{r.x, r.y, r.w, 32}
		fill(bar, theme.match)
		text(FONT_UI, b.conflict ? "This file changed on disk while you were editing it." : "This file could not be saved.", bar.x + 16, bar.y, bar.h, theme.bright)
		reload := Rect{bar.x + bar.w - 250, bar.y + 4, 90, 24}
		keep := Rect{bar.x + bar.w - 150, bar.y + 4, 136, 24}
		if b.conflict {
			if button("Load disk", reload) do buffer_reload(b, force = true)
			if button("Keep mine", keep) do buffer_save(b, force = true)
		} else if button("Try again", keep) do buffer_save(b, force = true)
		r.y += 32
		r.h -= 32
	}
	if app.find_open do find_ui(r) // takes its clicks first, drawn again on top below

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
		top_pad := lh * (y < b.scroll.y + 6*lh ? f32(sticky_lines(b, cur_line, nil)) + 1 : 1)
		if y < b.scroll.y - r.h || y > b.scroll.y + 2*r.h do b.scroll.y = y - r.h*0.4 // far away: center it
		else do b.scroll.y = clamp(b.scroll.y, y + 2*lh - r.h, y - top_pad)
		cx := f32(col_of(line_string(b, cur_line), b.cursor - b.lines[cur_line]))*cell
		b.scroll.x = clamp(b.scroll.x, cx + 40 - tw, max(cx - 40, 0))
	}
	scroll_y(r, &b.scroll.y, content)
	if hot(r) && abs(input.scroll.x) > abs(input.scroll.y) do b.scroll.x -= input.scroll.x
	b.scroll.x = max(b.scroll.x, 0)

	first := clamp(int(b.scroll.y/lh), 0, len(b.lines) - 1)
	last := min(first + int(r.h/lh) + 1, len(b.lines) - 1)
	{ // no sideways scrolling past the longest visible line
		longest := 0
		for l in first ..= last do longest = max(longest, line_end(b, l) - b.lines[l])
		b.scroll.x = min(b.scroll.x, max(f32(longest + 4)*cell - tw, 0))
	}
	b.scroll.y = math.round(b.scroll.y*gfx.scale)/gfx.scale
	b.scroll.x = math.round(b.scroll.x*gfx.scale)/gfx.scale
	x0 := tx - b.scroll.x

	stick: [5]int
	sticks := sticky_lines(b, first, &stick)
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

	text_clip := Rect{tx - 2, r.y, r.x + r.w - tx + 2, r.h}
	guide_indent := 0
	for l in first ..= last {
		y := r.y + f32(l)*lh - b.scroll.y
		s := line_string(b, l)
		start := b.lines[l]
		if l == cur_line && focus && lo == hi do fill({r.x, y, r.w, lh}, theme.line)
		line_number(l + 1, tx - 18, y, l == cur_line ? theme.text : theme.faint)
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
			}
		}
		if lo < hi && lo <= start + len(s) && hi > start do mark_range(s, max(lo - start, 0), min(hi - start, len(s)), x0, y, theme.selection, hi > start + len(s))
		for p in ([2]int{bracket, partner}) do if p >= start && p < start + len(s) && partner >= 0 do mark_range(s, p - start, p - start + 1, x0, y, theme.selected)

		code_line(b.lang, s, b.states[l], x0, y, depth)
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
				text(FONT_SMALL, app.blame.message, end, y, lh, theme.faint, r.x + r.w - 16)
			}
		}
		gfx.clip = saved
	}

	if sticks > 0 {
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
	scrollbar(r, &b.scroll.y, content)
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
matching_bracket :: proc(b: ^Buffer) -> (at, partner: int) {
	OPEN, CLOSE := "([{", ")]}"
	for p in ([2]int{b.cursor, b.cursor - 1}) {
		if p < 0 || p >= len(b.text) do continue
		if i := strings.index_byte(OPEN, b.text[p]); i >= 0 {
			depth := 0
			for q in p ..< min(p + 100_000, len(b.text)) {
				if b.text[q] == OPEN[i] do depth += 1
				if b.text[q] == CLOSE[i] {
					depth -= 1
					if depth == 0 do return p, q
				}
			}
		} else if i := strings.index_byte(CLOSE, b.text[p]); i >= 0 {
			depth := 0
			for q := p; q >= max(p - 100_000, 0); q -= 1 {
				if b.text[q] == CLOSE[i] do depth += 1
				if b.text[q] == OPEN[i] {
					depth -= 1
					if depth == 0 do return p, q
				}
			}
		}
	}
	return -1, -1
}

button :: proc(label: string, r: Rect, enabled := true) -> bool {
	fill(r, enabled && hot(r) ? theme.button_hot : theme.button, 4)
	text(FONT_UI, label, r.x + (r.w - text_width(FONT_UI, label))*0.5, r.y, r.h, enabled ? theme.bright : theme.dim, r.x + r.w)
	return enabled && clicked(r)
}

// Called twice per frame: once for input before the text sees the mouse, once to draw above it.
find_ui :: proc(r: Rect, draw := false) {
	w := min(f32(430), r.w - 30)
	p := Rect{r.x + r.w - w - 18, r.y + 4, w, 70}
	saved := input
	count := gfx.quad_count
	drag := app.drag
	if draw do input.pressed = false
	defer {
		if draw do input = saved
		else {
			gfx.quad_count = count
			if inside(p, input.mouse) do input.pressed, input.scroll = false, {}
		}
	}
	if draw && inside(p, input.mouse) do win.cursor = .Arrow
	_ = drag
	fill({p.x - 1, p.y - 1, p.w + 2, p.h + 2}, theme.border, 7)
	fill(p, theme.panel, 6)
	fw := p.w - 172
	field_ui(&app.find, {p.x + 8, p.y + 7, fw, 26}, .Find, "Find")
	field_ui(&app.replace, {p.x + 8, p.y + 37, fw, 26}, .Replace, "Replace")
	x := p.x + fw + 14
	if draw {
		b := active_buffer()
		needle := string(app.find.text[:])
		if !app.match_case do needle = strings.to_lower(needle, context.temp_allocator)
		n, at := 0, 0
		lo, _ := selection(b)
		for i := find_next(b.text[:], needle, 0, app.match_case); i >= 0 && n < 1000; i = find_next(b.text[:], needle, i + len(needle), app.match_case) {
			n += 1
			if i == lo do at = n
		}
		s := needle == "" ? "" : n == 0 ? "No results" : at > 0 ? fmt.tprintf("%d of %d", at, n) : fmt.tprintf("%d found", n)
		text(FONT_SMALL, s, x, p.y + 7, 26, n == 0 ? theme.modified : theme.dim, x + 66)
	}
	if icon_button("textformat", {p.x + p.w - 90, p.y + 9, 20, 22}, 11, app.match_case) {
		app.match_case = !app.match_case
		find_live()
		if app.results != nil do start_search()
	}
	if icon_button("chevron.up", {p.x + p.w - 68, p.y + 9, 20, 22}, 10) do find_step(-1)
	if icon_button("chevron.down", {p.x + p.w - 47, p.y + 9, 20, 22}, 10) do find_step(1)
	if icon_button("xmark", {p.x + p.w - 26, p.y + 9, 20, 22}, 10) {
		app.find_open = false
		app.focus = .Editor
	}
	if button("Replace", {x, p.y + 39, 66, 22}) do replace_one(false)
	if button("All", {x + 72, p.y + 39, 40, 22}) do replace_one(true)
}

// --- side-by-side diff

diff_ui :: proc(d: ^Diff, r: Rect) {
	r := r
	changes := 0
	for c, i in d.changed do if c && (i == 0 || !d.changed[i - 1]) do changes += 1
	head := Rect{r.x, r.y, r.w, 28}
	rel := under(d.path, app.multi ? app.root : d.repo) ? d.path[len(app.multi ? app.root : d.repo) + 1:] : d.path
	text(FONT_SMALL, fmt.tprintf("%s   %s   %d change%s", rel, d.label, changes, changes == 1 ? "" : "s"), r.x + 16, r.y, 28, theme.dim, r.x + r.w - 110)
	jump := 0
	if icon_button("chevron.up", {r.x + r.w - 92, r.y + 3, 24, 22}, 11) do jump = -1
	if icon_button("chevron.down", {r.x + r.w - 66, r.y + 3, 24, 22}, 11) do jump = 1
	open := icon_button("doc.text", {r.x + r.w - 36, r.y + 3, 24, 22}, 11)
	fill({r.x, r.y + 27, r.w, 1}, theme.border)
	_ = head
	r.y += 28
	r.h -= 28
	if !d.loaded do return
	if d.binary {
		s := "Binary file"
		text(FONT_UI, s, r.x + (r.w - text_width(FONT_UI, s))*0.5, r.y, r.h, theme.dim)
		return
	}
	lh := gfx.line_h
	content := f32(len(d.rows))*lh + r.h*0.5
	at_row := clamp(int(d.scroll.y/lh) + 3, 0, max(len(d.rows) - 1, 0))
	if !d.jumped && len(d.rows) > 0 {
		d.jumped = true
		jump, at_row = 1, -1
	}
	if jump != 0 {
		for i := at_row + jump; i >= 0 && i < len(d.rows); i += jump {
			if d.changed[i] && (i == 0 || !d.changed[i - 1]) && (at_row < 0 || i != at_row) {
				d.scroll.y = f32(i - 3)*lh
				break
			}
		}
	}
	old := push_clip(r); defer gfx.clip = old
	scroll_y(r, &d.scroll.y, content)
	if hot(r) && abs(input.scroll.x) > abs(input.scroll.y) do d.scroll.x -= input.scroll.x
	half_of :: proc(w: f32) -> f32 {
		return math.floor(clamp(w*(app.diff_split > 0 ? app.diff_split : 0.5), min(150, w*0.5), max(w - 150, w*0.5)))
	}
	on_split := drag_split(r, half_of(r.w), &app.diff_split, false)
	half := half_of(r.w)
	gutter := gutter_width(max(len(d.side[0].lines), len(d.side[1].lines))) - 8
	first := clamp(int(d.scroll.y/lh), 0, max(len(d.rows) - 1, 0))
	last := min(first + int(r.h/lh) + 1, len(d.rows) - 1)
	longest := 0
	for row in d.rows[first:last + 1] {
		if row.l >= 0 do longest = max(longest, len(side_line(&d.side[0], row.l)))
		if row.r >= 0 do longest = max(longest, len(side_line(&d.side[1], row.r)))
	}
	d.scroll.x = clamp(d.scroll.x, 0, max(f32(longest + 4)*gfx.cell - min(half, r.w - half) + gutter, 0))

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
	for i in first ..= last {
		row := d.rows[i]
		y := math.round((r.y + f32(i)*lh - d.scroll.y)*gfx.scale)/gfx.scale
		lines: [2]string
		if row.l >= 0 do lines[0] = side_line(&d.side[0], row.l)
		if row.r >= 0 do lines[1] = side_line(&d.side[1], row.r)
		diff_lo, diff_hi: [2]int
		paired := d.changed[i] && row.l >= 0 && row.r >= 0
		if paired do diff_lo[0], diff_hi[0], diff_lo[1], diff_hi[1] = line_change(lines[0], lines[1])
		for side in 0 ..< 2 {
			n := side == 0 ? row.l : row.r
			x := r.x + f32(side)*half
			w := side == 0 ? half : r.w - half
			if n < 0 {
				fill({x, y, w, lh}, theme.line)
				continue
			}
			if d.changed[i] do fill({x, y, w, lh}, theme.diff[side])
			line_number(n + 1, x + gutter - 14, y, d.changed[i] ? theme.dim : theme.faint)
			saved := push_clip({x + gutter, r.y, w - gutter, r.h})
			tx := x + gutter - d.scroll.x
			s := lines[side]
			if paired && diff_hi[side] > diff_lo[side] {
				c0, c1 := col_of(s, diff_lo[side]), col_of(s, diff_hi[side])
				fill({tx + f32(c0)*gfx.cell, y, f32(c1 - c0)*gfx.cell, lh}, theme.diff_strong[side], 2)
			}
			code_line(d.lang, s, d.side[side].states[n], tx, y, depth[side])
			depth[side] += int(d.side[side].nest[n])
			gfx.clip = saved
		}
		if clicked({r.x, y, r.w - 10, lh}) && input.clicks == 2 && row.r >= 0 {
			if b := open_file(strings.clone(d.path, context.temp_allocator)); b != nil do go_to(b, row.r, 0, 0)
			return
		}
	}
	if on_split do fill({r.x + half - 1, r.y, 3, r.h}, theme.accent)
	else do fill({r.x + half, r.y, 1, r.h}, theme.border)
	scrollbar(r, &d.scroll.y, content)
	if open do open_file(strings.clone(d.path, context.temp_allocator))
}

// --- sidebar

side_ui :: proc(r: Rect) {
	icons := [View]string{.Files = "doc.on.doc", .Search = "magnifyingglass", .Git = "arrow.triangle.branch"}
	x := r.x + 8
	for name, v in icons {
		b := Rect{x, r.y, 38, TAB_H}
		on := app.view == v
		icon(name, b, on || hot(b) ? theme.bright : theme.dim, 14)
		if on do fill({b.x + 6, b.y + b.h - 2, b.w - 12, 2}, theme.accent)
		changes := 0
		if v == .Git do for repo in app.repos do changes += change_count(repo)
		if changes > 0 {
			s := fmt.tprint(min(changes, 999))
			w := max(text_width(FONT_TAG, s) + 7, 14)
			fill({b.x + 22, b.y + 17, w, 13}, theme.button_hot, 6)
			text(FONT_TAG, s, b.x + 22 + (w - text_width(FONT_TAG, s))*0.5, b.y + 17, 13, theme.bright)
			x += max(w - 14, 0)
		}
		if clicked(b) {
			app.view = v
			if v == .Search do app.focus = .Search
		}
		x += 40
	}
	fill({r.x, r.y + TAB_H - 1, r.w, 1}, theme.border)
	body := Rect{r.x, r.y + TAB_H, r.w, r.h - TAB_H}
	old := push_clip(body); defer gfx.clip = old
	switch app.view {
	case .Files: tree_ui(body)
	case .Search: search_ui(body)
	case .Git: git_ui(body)
	}
}

section :: proc(title: string, r: Rect) {
	text(FONT_TAG, title, r.x + 12, r.y, r.h, theme.text, r.x + r.w)
}

tree_ui :: proc(r: Rect) {
	if app.root == "" {
		if button("Open Folder", {r.x + 14, r.y + 14, r.w - 28, 28}) do win.open_dialog = true
		return
	}
	head := Rect{r.x, r.y, r.w, 26}
	section(strings.to_upper(base_name(app.root), context.temp_allocator), head)
	if icon_button("doc.badge.plus", {r.x + r.w - 82, r.y + 2, 24, 22}, 12) do open_palette(.New_File, base_dir())
	if icon_button("folder.badge.plus", {r.x + r.w - 56, r.y + 2, 24, 22}, 12) do open_palette(.New_Folder, base_dir())
	if icon_button("rectangle.compress.vertical", {r.x + r.w - 30, r.y + 2, 24, 22}, 11) {
		for k in app.expanded do delete(k)
		clear(&app.expanded)
		tree_build()
	}
	list := Rect{r.x, r.y + 26, r.w, r.h - 26}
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
		}
		delete(app.tree_reveal)
		app.tree_reveal = ""
	}
	content := f32(len(app.tree))*ROW_H + 40
	scroll_y(list, &app.tree_scroll, content)
	first := max(int(app.tree_scroll/ROW_H), 0)
	toggle, target := "", app.root
	for i in first ..< min(first + int(list.h/ROW_H) + 2, len(app.tree)) {
		row := app.tree[i]
		rr := Rect{list.x, list.y + f32(i)*ROW_H - app.tree_scroll, list.w, ROW_H}
		if row.path == open_path do fill(rr, theme.selected)
		else if hot(rr) do fill(rr, theme.hover)
		x := rr.x + 10 + f32(row.depth)*12
		for d in 0 ..< row.depth do fill({rr.x + 17 + f32(d)*12, rr.y, 1, rr.h}, theme.border)
		mark := mark_of(row.path)
		if row.dir do icon(row.open ? "chevron.down" : "chevron.right", {x, rr.y, 14, rr.h}, theme.dim, 9)
		else do file_icon(row.name, {x - 1, rr.y, 18, rr.h})
		right := rr.x + rr.w - 14
		if mark != 0 && mark != '!' {
			color := mark_color(mark, theme.dim)
			if row.dir do fill({right - 7, rr.y + 8, 6, 6}, color, 3)
			else do text(FONT_TAG, letter(mark), right - 8, rr.y, rr.h, color)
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
		text(FONT_UI, row.name, x + 21, rr.y, rr.h, color, right)
		if input.right_pressed && hot(rr) do target = row.path
		if clicked(rr) {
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

letter :: proc(m: u8) -> string {
	LETTERS := "ABCDEFGHIJKLMNOPQRSTUVWXYZ"
	return m >= 'A' && m <= 'Z' ? LETTERS[m - 'A':][:1] : "?"
}

REPLACE_ICON :: "arrow.2.squarepath"

search_ui :: proc(r: Rect) {
	section("SEARCH", {r.x, r.y, r.w, 26})
	hint := "Search in files"
	if app.multi {
		hint = app.search_all ? "Search in all repositories" : fmt.tprintf("Search in %s", app.git.name)
		all := Rect{r.x + r.w - 84, r.y + 3, 74, 20}
		if app.search_all || hot(all) do fill(all, app.search_all ? theme.button : theme.selected, 4)
		text(FONT_SMALL, "All repos", all.x + (all.w - text_width(FONT_SMALL, "All repos"))*0.5, all.y, all.h, app.search_all || hot(all) ? theme.bright : theme.dim)
		if clicked(all) {
			app.search_all = !app.search_all
			start_search()
		}
	}
	field_ui(&app.search, {r.x + 10, r.y + 28, r.w - 50, 28}, .Search, hint)
	if icon_button("textformat", {r.x + r.w - 34, r.y + 30, 24, 24}, 12, app.match_case) {
		app.match_case = !app.match_case
		start_search()
	}
	field_ui(&app.search_with, {r.x + 10, r.y + 60, r.w - 50, 28}, .Search_With, "Replace with")
	info := ""
	if app.results != nil {
		n := app.results.hit_count
		info = n == 0 ? "No results" : fmt.tprintf("%d%s results in %d files", n, n >= MAX_HITS ? "+" : "", len(app.results.hits))
		if app.multi do info = fmt.tprintf("%s in %s", info, len(app.results.names) > 0 ? "all repos" : base_name(app.results.repo))
	}
	if app.searching && app.results == nil do info = "Searching…"
	text(FONT_SMALL, info, r.x + 12, r.y + 94, 22, theme.dim, r.x + r.w - 100)
	if app.results == nil do return
	ready := can_replace()
	if app.results.hit_count > 0 && button("Replace All", {r.x + r.w - 94, r.y + 94, 84, 22}, ready) do app.ask = .Replace_All

	list := Rect{r.x, r.y + 120, r.w, r.h - 120}
	old := push_clip(list); defer gfx.clip = old
	rows := 0
	for f in app.results.hits do rows += 1 + (f.closed ? 0 : len(f.hits))
	content := f32(rows)*ROW_H + 40
	scroll_y(list, &app.search_scroll, content)
	y := list.y - app.search_scroll
	for &f in app.results.hits {
		rr := Rect{list.x, y, list.w, ROW_H}
		y += ROW_H
		if rr.y > list.y + list.h do break
		if rr.y + ROW_H > list.y {
			if hot(rr) do fill(rr, theme.hover)
			icon(f.closed ? "chevron.right" : "chevron.down", {rr.x + 6, rr.y, 14, rr.h}, theme.dim, 9)
			file_icon(base_name(f.path), {rr.x + 22, rr.y, 18, rr.h})
			end := text(FONT_UI, base_name(f.path), rr.x + 44, rr.y, rr.h, theme.text, rr.x + rr.w - 50)
			count := fmt.tprint(len(f.hits))
			text(FONT_SMALL, dir_name(f.path), end + 8, rr.y, rr.h, theme.dim, rr.x + rr.w - 44)
			if ready && hot(rr) {
				if icon_button(REPLACE_ICON, {rr.x + rr.w - 32, rr.y + 1, 22, 20}, 11) {
					replace_in_files(&f)
					input.pressed = false
				}
			} else do text(FONT_SMALL, count, rr.x + rr.w - 16 - text_width(FONT_SMALL, count), rr.y, rr.h, theme.dim)
			if clicked(rr) do f.closed = !f.closed
		}
		if f.closed do continue
		if y + f32(len(f.hits))*ROW_H < list.y { // skip files above the view
			y += f32(len(f.hits))*ROW_H
			continue
		}
		for &h in f.hits {
			rr = {list.x, y, list.w, ROW_H}
			y += ROW_H
			if rr.y + ROW_H < list.y do continue
			if rr.y > list.y + list.h do break
			if hot(rr) do fill(rr, theme.hover)
			x := rr.x + 40
			right := rr.x + rr.w - 14
			if ready && hot(rr) {
				right -= 20
				if icon_button(REPLACE_ICON, {rr.x + rr.w - 32, rr.y + 1, 22, 20}, 11) {
					replace_in_files(&f, &h)
					input.pressed = false
				}
			}
			x0 := x + text_width(FONT_UI, h.text[:h.at])
			fill({x0, rr.y + 3, text_width(FONT_UI, h.text[h.at:h.at + h.len]), rr.h - 6}, theme.match, 2)
			text(FONT_UI, h.text, x, rr.y, rr.h, theme.text, right)
			if clicked(rr) {
				path := strings.concatenate({app.results.repo, "/", f.path}, context.temp_allocator)
				if b := open_file(path, preview = input.clicks < 2); b != nil do go_to(b, h.line, h.col, h.len)
			}
		}
	}
	scrollbar(list, &app.search_scroll, content)
	all := app.search_all // opening a result may switch repositories, which is no reason to narrow the search
	follow_tab()
	app.search_all = all
}

// --- source control

git_ui :: proc(r: Rect) {
	if app.git.path == "" {
		text(FONT_UI, "This folder is not a git repository.", r.x + 14, r.y + 8, 24, theme.dim, r.x + r.w - 10)
		return
	}
	if app.multi {
		head := Rect{r.x, r.y, r.w - 34, 26}
		end := text(FONT_UI, app.git.name, r.x + 12, r.y, 26, theme.bright, head.x + head.w - 24)
		icon("chevron.down", {end + 6, r.y, 12, 26}, hot(head) ? theme.bright : theme.dim, 9)
		if clicked(head) do open_palette(.Repos)
	} else do section("SOURCE CONTROL", {r.x, r.y, r.w, 26})
	if icon_button("arrow.clockwise", {r.x + r.w - 30, r.y + 2, 24, 22}, 11) {
		if app.git.status != nil && app.git.status.upstream != "" do git_op(app.git, "Fetch", {"fetch"})
		refresh_git(app.git)
	}
	@(static) loading: Job
	st := app.git.status
	if st == nil {
		if !app.multi do return
		st = &loading // the others can be shown already
	}
	y := r.y + 28
	lines := clamp(len(app.commit.lines), 1, 8)
	fh := f32(lines)*18 + 10
	field_ui(&app.commit, {r.x + 10, y, r.w - 20, fh}, .Commit, app.multi ? fmt.tprintf("Message (⌘↩ to commit %s)", app.git.name) : fmt.tprintf("Message (⌘↩ to commit on “%s”)", st.branch))
	y += fh + 8

	br := Rect{r.x + 10, y, r.w - 20, 28}
	idle := app.op_running == ""
	switch {
	case !idle && app.op_running != "Fetch": button(fmt.tprintf("%s…", app.op_running), br, false)
	case len(st.changes) > 0: if button("✓ Commit", br, idle) do commit_now()
	case st.upstream == "" && st.branch != "" && app.git.log != nil && !strings.contains(st.branch, " "): if button("Publish Branch", br, idle) do sync_now()
	case st.ahead + st.behind > 0:
		if button(fmt.tprintf("Sync Changes  %s%s", st.behind > 0 ? fmt.tprintf("%d↓ ", st.behind) : "", st.ahead > 0 ? fmt.tprintf("%d↑", st.ahead) : ""), br, idle) do sync_now()
	case: button("✓ Commit", br, false)
	}
	y += 36

	// Every repository with changes, in a fixed order. Doing something in one makes it the current one.
	count_groups :: proc(r: ^Repo) -> (n: [2]int) { // staged, not staged
		if r.status != nil do for c in r.status.changes {
			if c.x != ' ' && c.x != '?' && !is_conflict(c) do n[0] += 1
			if c.y != ' ' || is_conflict(c) do n[1] += 1
		}
		return
	}
	rows := 0
	for repo in app.repos {
		n := count_groups(repo)
		if n == {} do continue
		if app.multi {
			if repo == app.git && app.git_reveal { // two rows, so its first group shows too
				top := f32(rows)*ROW_H
				if top < app.git_scroll || top + ROW_H*2 > app.git_scroll + app.git_list_h do app.git_scroll = top
			}
			rows += 1
			if repo.folded do continue
		}
		for count in n do if count > 0 do rows += count + 1
	}
	if app.git.status != nil do app.git_reveal = false
	content := f32(rows)*ROW_H
	left := r.y + r.h - y
	list_h :: proc(left, content: f32) -> f32 { // always leaves room for a few commits
		if content == 0 do return 0
		return app.git_split > 0 ? clamp(app.git_split*left - 6, ROW_H*2, max(left - 33 - ROW_H*3, ROW_H*2)) : min(content, left*0.5)
	}
	on_split := rows > 0 && drag_split({r.x, y, r.w, left}, list_h(left, content) + 6, &app.git_split, true)
	list := Rect{r.x, y, r.w, list_h(left, content)}
	app.git_list_h = list.h
	if rows > 0 {
		old := push_clip(list)
		scroll_y(list, &app.git_scroll, content)
		ry := list.y - app.git_scroll
		pending := app.git_reveal
		for repo in app.repos {
			counts := count_groups(repo)
			if counts == {} do continue
			if app.multi {
				hr := Rect{list.x, ry, list.w, ROW_H}
				ry += ROW_H
				current := repo == app.git
				fill(hr, current || hot(hr) ? theme.selected : theme.hover)
				fold := Rect{hr.x + 4, hr.y, 18, hr.h}
				icon(repo.folded ? "chevron.right" : "chevron.down", fold, theme.dim, 9)
				count := fmt.tprint(len(repo.status.changes))
				cx := hr.x + hr.w - 18 - text_width(FONT_SMALL, count)
				text(FONT_SMALL, count, cx, hr.y, hr.h, mark_color('M', theme.dim))
				end := text(FONT_UI, repo.name, hr.x + 24, hr.y, hr.h, current ? theme.bright : theme.text, cx - 8)
				if end + 24 < cx do text(FONT_SMALL, repo.status.branch, end + 8, hr.y, hr.h, theme.dim, cx - 8)
				if clicked(hr) {
					if current || hot(fold) do repo.folded = !repo.folded
					else do set_repo(repo)
				}
				if repo.folded do continue
			}
			for group in 0 ..< 2 {
				count := counts[group]
				if count == 0 do continue
				hr := Rect{list.x, ry, list.w, ROW_H}
				ry += ROW_H
				text(FONT_UI, group == 0 ? "Staged Changes" : "Changes", hr.x + 12, hr.y, hr.h, theme.text)
				n := fmt.tprint(count)
				nw := text_width(FONT_SMALL, n)
				fill({hr.x + hr.w - 23 - nw, hr.y + 3, nw + 10, 16}, theme.selected, 8)
				text(FONT_SMALL, n, hr.x + hr.w - 18 - nw, hr.y, hr.h, theme.text)
				if hot(hr) {
					bx := hr.x + hr.w - 54 - nw
					if group == 0 {
						if icon_button("minus", {bx, hr.y + 1, 22, 20}, 11) do git_op(repo, "Unstage", {"reset", "-q"})
					} else {
						if icon_button("plus", {bx, hr.y + 1, 22, 20}, 11) {
							save_all()
							git_op(repo, "Stage", {"add", "-A"})
						}
						if icon_button("arrow.uturn.backward", {bx - 24, hr.y + 1, 22, 20}, 11) {
							set_repo(repo)
							app.ask = .Discard_All
						}
					}
				}
				for c in repo.status.changes {
					in_index := c.x != ' ' && c.x != '?' && !is_conflict(c)
					if group == 0 ? !in_index : c.y == ' ' && !is_conflict(c) do continue
					rr := Rect{list.x, ry, list.w, ROW_H}
					ry += ROW_H
					if rr.y + ROW_H < list.y || rr.y > list.y + list.h do continue
					h := hot(rr)
					if h do fill(rr, theme.hover)
					mark := group == 0 ? c.x : status_letter(c)
					color := mark_color(mark, theme.text)
					path := strings.trim_suffix(c.path, "/") // a repository in this one that is not ignored
					file_icon(base_name(path), {rr.x + 12, rr.y, 18, rr.h})
					right := rr.x + rr.w - (h ? 76 : 30)
					end := text(FONT_UI, base_name(path), rr.x + 34, rr.y, rr.h, color, right)
					if end + 16 < right do text(FONT_SMALL, dir_name(path), end + 8, rr.y, rr.h, theme.dim, right)
					text(FONT_TAG, letter(mark), rr.x + rr.w - 21, rr.y, rr.h, color)
					if h {
						bx := rr.x + rr.w - 48
						if group == 0 {
							if icon_button("minus", {bx, rr.y + 1, 22, 20}, 11) {
								if c.old != "" do git_op(repo, "Unstage", {"reset", "-q", "--", c.path, c.old})
								else do git_op(repo, "Unstage", {"reset", "-q", "--", c.path})
								input.pressed = false
							}
						} else {
							if icon_button("plus", {bx, rr.y + 1, 22, 20}, 11) {
								save_all()
								git_op(repo, "Stage", {"add", "-A", "--", c.path})
								input.pressed = false
							}
							if icon_button("arrow.uturn.backward", {bx - 24, rr.y + 1, 22, 20}, 11) {
								delete(app.target)
								app.target = strings.clone(c.path)
								set_repo(repo)
								app.ask = .Discard
								input.pressed = false
							}
						}
					}
					if clicked(rr) {
						set_repo(repo)
						open_change(c, group == 0)
					}
				}
			}
		}
		app.git_reveal = pending // what was clicked here is in view
		scrollbar(list, &app.git_scroll, content)
		gfx.clip = old
	}
	y += list.h + 6
	fill({r.x, y, r.w, 1}, theme.border)
	section("GRAPH", {r.x, y + 1, r.w, 26})
	graph_ui({r.x, y + 27, r.w, r.y + r.h - y - 27})
	if on_split do fill({r.x, y - 1, r.w, 3}, theme.accent)
}

graph_ui :: proc(r: Rect) {
	if app.git.log == nil do return
	old := push_clip(r); defer gfx.clip = old
	rows := 0
	for c in app.git.log.commits do rows += 1 + (c.open && c.files != nil ? len(c.files.changes) : 0)
	content := f32(rows)*ROW_H + 20
	scroll_y(r, &app.log_scroll, content)
	if len(app.git.log.commits) == app.git.log_limit && app.log_scroll > content - r.h - 400 && !app.git.log_running {
		app.git.log_limit *= 2
		refresh_git(app.git)
	}
	STEP :: 11
	lane_x :: proc(r: Rect, lane: int) -> f32 {return r.x + 16 + f32(lane)*STEP}
	y := r.y - app.log_scroll
	for &c in app.git.log.commits {
		rr := Rect{r.x, y, r.w, ROW_H}
		files := c.open && c.files != nil ? len(c.files.changes) : 0
		y += f32(1 + files)*ROW_H
		if y < r.y do continue
		if rr.y > r.y + r.h do break
		if hot(rr) do fill(rr, theme.hover)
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

		x := lane_x(r, width) + 14
		right := r.x + r.w - 12
		refs := strings.split(c.refs, ", ", context.temp_allocator)
		pills: f32
		names := make([dynamic]string, context.temp_allocator)
		if c.refs != "" do for ref in refs {
			name := strings.trim_prefix(strings.trim_prefix(ref, "HEAD -> "), "tag: ")
			if strings.has_suffix(name, "/HEAD") || len(names) == 3 do continue
			append(&names, name)
			pills += min(text_width(FONT_SMALL, name), 130) + 16
		}
		pills = min(pills, (right - x)*0.6)
		text(FONT_UI, c.subject, x, rr.y, rr.h, is_head ? theme.bright : theme.text, right - pills - 4)
		px := right - pills
		for name in names {
			w := min(text_width(FONT_SMALL, name), 130) + 12
			if px + 24 > right do break
			w = min(w, right - px)
			fill({px, rr.y + 3, w, ROW_H - 6}, strings.contains(name, "/") ? theme.hue[.Purple] : theme.hue[.Blue], 8)
			text(FONT_SMALL, name, px + 6, rr.y, rr.h, theme.editor, px + w - 4)
			px += w + 4
		}
		if hot(rr) && app.drag == nil {
			delete(win.tip)
			win.tip = strings.clone(fmt.tprintf("%s   %s, %s", short_hash(c.hash), c.author, c.when_))
			tip_ui(rr)
		}
		if clicked(rr) {
			c.open = !c.open
			if c.open && c.files == nil {
				j := job_make(.Commit_Files, app.git.path)
				j.text = strings.clone(c.hash)
				job_start(j)
			}
		}
		for i in 0 ..< files {
			f := c.files.changes[i]
			fr := Rect{r.x, rr.y + f32(i + 1)*ROW_H, r.w, ROW_H}
			if hot(fr) do fill(fr, theme.hover)
			for l in 0 ..< MAX_LANES do if c.down & (1 << uint(l)) != 0 do fill({lane_x(r, l) - 1, fr.y, 2, ROW_H}, theme.hue[Hue(l%6)])
			m := mark_color(f.x == 'A' ? 'U' : f.x, theme.text)
			file_icon(base_name(f.path), {x, fr.y, 18, fr.h})
			end := text(FONT_UI, base_name(f.path), x + 22, fr.y, fr.h, theme.text, right - 16)
			if end + 16 < right - 16 do text(FONT_SMALL, dir_name(f.path), end + 8, fr.y, fr.h, theme.dim, right - 16)
			text(FONT_TAG, letter(f.x), right - 8, fr.y, fr.h, m)
			if clicked(fr) do open_commit_file(&c, f)
		}
	}
	scrollbar(r, &app.log_scroll, content)
}

// Author and date of the hovered commit, to the left of the sidebar.
tip_ui :: proc(row: Rect) {
	saved := gfx.clip
	gfx.clip = {0, 0, gfx.size.x, gfx.size.y}
	defer gfx.clip = saved
	w := text_width(FONT_SMALL, win.tip) + 20
	r := Rect{row.x - w - 6, row.y - 1, w, ROW_H + 2}
	fill({r.x - 1, r.y - 1, r.w + 2, r.h + 2}, theme.border, 6)
	fill(r, theme.selected, 5)
	text(FONT_SMALL, win.tip, r.x + 10, r.y, r.h, theme.bright)
}

// --- palette

palette_ui :: proc() {
	if app.pal_dirty do palette_update()
	w := min(f32(620), gfx.size.x - 40)
	list_mode := app.pal_mode == .Files || app.pal_mode == .Branches || app.pal_mode == .Repos
	SHOWN :: 14
	rows := list_mode ? min(len(app.pal_items), SHOWN) : 0
	p := Rect{(gfx.size.x - w)*0.5, 6, w, 44 + (rows > 0 ? f32(rows)*24 + 6 : 0)}
	fill({p.x - 1, p.y - 1, p.w + 2, p.h + 2}, theme.faint, 9)
	fill(p, theme.panel, 8)
	hint := ""
	switch app.pal_mode {
	case .None:
	case .Files: hint = app.files == nil && app.root != "" ? "Listing files…" : app.multi ? fmt.tprintf("Go to file in %s, or :line", app.git.name) : "Go to file, or :line"
	case .Repos: hint = "Switch to a repository"
	case .Branches: hint = "Switch to a branch, or type a new name"
	case .New_File: hint = fmt.tprintf("New file in %s", base_name(app.pal_path))
	case .New_Folder: hint = fmt.tprintf("New folder in %s", base_name(app.pal_path))
	case .Rename: hint = "New name"
	}
	field_ui(&app.pal, {p.x + 8, p.y + 8, p.w - 16, 28}, .Palette, hint)
	list := Rect{p.x, p.y + 42, p.w, f32(rows)*24}
	if rows > 0 {
		old := push_clip(list)
		content := f32(len(app.pal_items))*24
		scroll_y(list, &app.pal_scroll, content)
		if input.scroll == {} && app.drag == nil do app.pal_scroll = clamp(app.pal_scroll, f32(app.pal_sel + 1)*24 - list.h, f32(app.pal_sel)*24)
		pick := -1
		for item, i in app.pal_items {
			rr := Rect{list.x + 6, list.y + f32(i)*24 - app.pal_scroll, list.w - 12, 24}
			if rr.y + 24 < list.y || rr.y > list.y + list.h do continue
			if i == app.pal_sel do fill(rr, theme.button, 4)
			else if hot(rr) do fill(rr, theme.selected, 4)
			if app.pal_mode == .Files {
				file_icon(base_name(item.label), {rr.x + 6, rr.y, 18, rr.h})
				end := text(FONT_UI, base_name(item.label), rr.x + 30, rr.y, rr.h, theme.bright, rr.x + rr.w - 10)
				text(FONT_SMALL, dir_name(item.label), end + 10, rr.y, rr.h, theme.dim, rr.x + rr.w - 10)
			} else if app.pal_mode == .Repos {
				end := text(FONT_UI, item.label, rr.x + 12, rr.y, rr.h, theme.bright, rr.x + rr.w - 10)
				if s := item.repo.status; s != nil do text(FONT_SMALL, len(s.changes) == 0 ? s.branch : fmt.tprintf("%s, %d changed", s.branch, len(s.changes)), end + 10, rr.y, rr.h, theme.dim, rr.x + rr.w - 10)
			} else do text(FONT_UI, item.label, rr.x + 12, rr.y, rr.h, theme.bright, rr.x + rr.w - 10)
			if clicked(rr) do pick = i
		}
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
