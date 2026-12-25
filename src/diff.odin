package slab

import "base:runtime"
import "core:strings"
import "core:time"

Diff_Row :: struct {l, r: int} // line numbers, -1 is a filler. Equal lines have changed = false.
Diff_Side :: struct {
	text:   []u8,
	lines:  [dynamic]int,
	states: [dynamic]u8,
	nest:   [dynamic]i8,
}
Diff :: struct {
	path:    string, // absolute path of the file, for "open file"
	repo:    string,
	label:   string, // "Working Tree", "Index", short hash
	key:     string, // identifies the tab
	side:    [2]Diff_Side,
	rows:    [dynamic]Diff_Row,
	changed: [dynamic]bool,
	lang:    Lang,
	scroll:  [2]f32,
	anchor:  int, // the selection is between these, in the text of one side
	cursor:  int,
	picked:  int, // that side
	binary:  bool,
	args:    [2]string, // git show arguments for each side, "" reads the working file, "-" is empty
	loaded:  bool,
	jumped:  bool, // scrolled to the first change
	jump:    int, // to the next or the previous one
	at:      int, // the row of the last one
	follow:  bool, // scroll to the cursor
	heard:   [2][dynamic]int, // where the lines of each side are in spoken
	shown:   time.Tick, // since when it is waited for
	spoken:  Buffer, // both sides in one text, for VoiceOver
}

diff_free :: proc(d: ^Diff) {
	diff_clear(d)
	delete(d.rows)
	delete(d.changed)
	delete(d.spoken.text)
	for h in d.heard do delete(h)
	delete(d.spoken.lines)
	delete(d.spoken.states)
	delete(d.spoken.nest)
	for &s in d.side {
		delete(s.lines)
		delete(s.states)
		delete(s.nest)
	}
	delete(d.path)
	delete(d.repo)
	delete(d.label)
	delete(d.key)
	delete(d.args[0])
	delete(d.args[1])
	free(d)
}

diff_clear :: proc(d: ^Diff) {
	for &s in d.side {
		delete(s.text)
		s.text = nil
	}
	clear(&d.rows)
	clear(&d.changed)
	clear(&d.spoken.text)
}

// The row of a line of one side, and the line of the other side there. Fillers belong to the line above.
diff_row :: proc(d: ^Diff, side, line: int) -> (row, other: int) {
	for r, i in d.rows {
		here, there := r.l, r.r
		if side == 1 do here, there = r.r, r.l
		if there >= 0 do other = there
		if here == line do return i, other
	}
	return
}

// Shift and the keys that move the cursor select text, ⌘← and ⌘→ go to a side.
diff_key :: proc(d: ^Diff, k: Key, page: int) -> bool {
	switch k.code {
	case KEY_LEFT, KEY_RIGHT, KEY_UP, KEY_DOWN, KEY_PAGE_UP, KEY_PAGE_DOWN, KEY_HOME, KEY_END:
	case: return false
	}
	if .Ctrl in k.mods do return false
	if len(d.side[d.picked].text) == 0 do d.picked = 1 - d.picked
	s := &d.side[d.picked]
	if top := int(d.scroll.y/gfx.line_h); d.anchor == d.cursor { // from what is in view
		if row, _ := diff_row(d, d.picked, line_index(s.lines[:], d.cursor)); row < top || row > top + page {
			for r in d.rows[min(top + 1, len(d.rows) - 1):] do if n := d.picked == 0 ? r.l : r.r; n >= 0 {
				d.anchor, d.cursor = s.lines[n], s.lines[n]
				break
			}
		}
	}
	if .Shift not_in k.mods {
		to := k.code == KEY_LEFT ? 0 : 1
		if len(d.side[to].text) == 0 do return true
		if to != d.picked {
			_, line := diff_row(d, d.picked, line_index(s.lines[:], d.cursor))
			d.picked = to
			d.cursor = d.side[to].lines[line]
		}
		d.anchor = d.cursor
	} else {
		k := k
		if k.code == KEY_UP || k.code == KEY_DOWN do k.mods -= {.Alt} // which moves lines
		b := Buffer{lines = s.lines, cursor = d.cursor, anchor = d.anchor, goal = -1} // only borrows the text
		b.text = transmute([dynamic]u8)runtime.Raw_Dynamic_Array{raw_data(s.text), len(s.text), len(s.text), runtime.nil_allocator()}
		buffer_key(&b, k, page)
		d.anchor, d.cursor = b.anchor, b.cursor
	}
	d.follow = true
	diff_tell(d)
	return true
}

// Moves the cursor of what VoiceOver reads to the one in the diff.
diff_tell :: proc(d: ^Diff) {
	if len(d.spoken.text) == 0 do return
	s := &d.side[d.picked]
	for p, i in ([2]int{d.anchor, d.cursor}) {
		line := line_index(s.lines[:], p)
		at := min(d.heard[d.picked][line] + p - s.lines[line], len(d.spoken.text))
		if i == 0 do d.spoken.anchor = at
		else do d.spoken.cursor = at
	}
}

side_line :: proc(s: ^Diff_Side, i: int) -> string {
	end := i + 1 < len(s.lines) ? s.lines[i + 1] - 1 : len(s.text)
	return string(s.text[s.lines[i]:end])
}

// Takes ownership of both texts.
diff_set :: proc(d: ^Diff, left, right: []u8) {
	diff_clear(d)
	d.anchor, d.cursor = 0, 0
	d.side[0].text, d.side[1].text = left, right
	d.binary = is_binary(left) || is_binary(right)
	if d.binary do return
	for &s in d.side {
		index_lines(s.text, &s.lines)
		if len(s.lines) > 1 && s.lines[len(s.lines) - 1] == len(s.text) do pop(&s.lines) // no phantom last line
		lex_states(d.lang, s.text, s.lines[:], &s.states, &s.nest)
	}

	a := make([]string, len(left) == 0 ? 0 : len(d.side[0].lines), context.temp_allocator)
	b := make([]string, len(right) == 0 ? 0 : len(d.side[1].lines), context.temp_allocator)
	for &s, i in a do s = side_line(&d.side[0], i)
	for &s, i in b do s = side_line(&d.side[1], i)
	keep_a := make([]bool, len(a), context.temp_allocator)
	keep_b := make([]bool, len(b), context.temp_allocator)
	match_lines(a, b, keep_a, keep_b)

	i, j := 0, 0
	for i < len(a) || j < len(b) {
		if i < len(a) && j < len(b) && keep_a[i] && keep_b[j] {
			append(&d.rows, Diff_Row{i, j})
			append(&d.changed, false)
			i += 1
			j += 1
			continue
		}
		// A changed block: pair removed and added lines side by side.
		for {
			l := i < len(a) && !keep_a[i] ? i : -1
			r := j < len(b) && !keep_b[j] ? j : -1
			if l < 0 && r < 0 do break
			append(&d.rows, Diff_Row{l, r})
			append(&d.changed, true)
			if l >= 0 do i += 1
			if r >= 0 do j += 1
		}
	}
}

diff_spoken :: proc(d: ^Diff) -> ^Buffer {
	b := &d.spoken
	if len(b.text) > 0 || len(d.rows) == 0 do return b
	if len(b.lines) == 0 do buffer_init(b)
	for &h, side in d.heard do resize(&h, len(d.side[side].lines))
	for i := 0; i < len(d.rows); {
		end := i + 1
		if d.changed[i] do for end < len(d.rows) && d.changed[end] do end += 1
		for side in 0 ..< (d.changed[i] ? 2 : 1) do for row in d.rows[i:end] {
			n := side == 0 ? row.l : row.r
			if n < 0 do continue
			if d.changed[i] do append(&b.text, side == 0 ? "Removed: " : "Added: ")
			else do d.heard[1][row.r] = len(b.text)
			d.heard[side][n] = len(b.text)
			append(&b.text, side_line(&d.side[side], n))
			append(&b.text, '\n')
		}
		i = end
	}
	index_lines(b.text[:], &b.lines)
	diff_tell(d)
	return b
}

// Myers' greedy diff. Marks the lines of a and b that are common, in order.
match_lines :: proc(a, b: []string, keep_a, keep_b: []bool) {
	lo := 0
	for lo < len(a) && lo < len(b) && a[lo] == b[lo] {
		keep_a[lo], keep_b[lo] = true, true
		lo += 1
	}
	ea, eb := len(a), len(b)
	for ea > lo && eb > lo && a[ea - 1] == b[eb - 1] {
		ea -= 1
		eb -= 1
		keep_a[ea], keep_b[eb] = true, true
	}
	a, b := a[lo:ea], b[lo:eb]
	keep_a, keep_b := keep_a[lo:ea], keep_b[lo:eb]
	n, m := len(a), len(b)
	if n == 0 || m == 0 do return

	// Compare lines as ids, not strings.
	ids := make(map[string]int, context.temp_allocator)
	intern :: proc(ids: ^map[string]int, lines: []string) -> []int {
		out := make([]int, len(lines), context.temp_allocator)
		for s, i in lines {
			id, ok := ids[s]
			if !ok {
				id = len(ids)
				ids[s] = id
			}
			out[i] = id
		}
		return out
	}
	x_ids, y_ids := intern(&ids, a), intern(&ids, b)

	MAX_D :: 3000 // beyond this the files have little in common: show one replaced block
	limit := min(n + m, MAX_D)
	v := make([]int, 2*limit + 3, context.temp_allocator)
	trace := make([dynamic][]int, context.temp_allocator)
	mid := limit + 1
	found := -1
	search: for d in 0 ..= limit {
		for k := -d; k <= d; k += 2 {
			x := k == -d || k != d && v[mid + k - 1] < v[mid + k + 1] ? v[mid + k + 1] : v[mid + k - 1] + 1
			y := x - k
			for x < n && y < m && x_ids[x] == y_ids[y] {
				x += 1
				y += 1
			}
			v[mid + k] = x
			if x >= n && y >= m {
				found = d
				break search
			}
		}
		row := make([]int, 2*d + 1, context.temp_allocator) // furthest x for k in -d..d
		copy(row, v[mid - d:mid + d + 1])
		append(&trace, row)
	}
	if found < 0 do return

	x, y := n, m
	for d := found; d >= 0; d -= 1 {
		k := x - y
		px, py := 0, 0
		if d > 0 {
			prev := trace[d - 1]
			at :: proc(row: []int, d, k: int) -> int {return k < -d || k > d ? -1 : row[k + d]}
			down := k == -d || k != d && at(prev, d - 1, k - 1) < at(prev, d - 1, k + 1)
			pk := down ? k + 1 : k - 1
			px = at(prev, d - 1, pk)
			py = px - pk
		}
		for x > px && y > py && x > 0 && y > 0 && x_ids[x - 1] == y_ids[y - 1] {
			x -= 1
			y -= 1
			keep_a[x], keep_b[y] = true, true
		}
		x, y = px, py
	}
}

// The part of two paired lines that differs, as byte ranges on rune boundaries.
line_change :: proc(l, r: string) -> (llo, lhi, rlo, rhi: int) {
	for llo < len(l) && llo < len(r) && l[llo] == r[llo] do llo += 1
	for llo > 0 && llo < len(l) && l[llo] & 0xC0 == 0x80 do llo -= 1
	lhi, rhi = len(l), len(r)
	for lhi > llo && rhi > llo && l[lhi - 1] == r[rhi - 1] {
		lhi -= 1
		rhi -= 1
	}
	for lhi < len(l) && l[lhi] & 0xC0 == 0x80 {
		lhi += 1
		rhi += 1
	}
	return llo, lhi, llo, rhi
}

short_hash :: proc(h: string) -> string {return h[:min(len(h), 7)]}

base_name :: proc(path: string) -> string {
	at := strings.last_index_byte(path, '/')
	return path[at + 1:]
}

dir_name :: proc(path: string) -> string {
	at := strings.last_index_byte(path, '/')
	return at < 0 ? "" : path[:at]
}
