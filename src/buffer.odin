package slab

// Text is one flat byte array. Moving a few hundred KB per keystroke costs microseconds,
// so there is no rope or piece table. Line starts and lexer states are patched per edit.

import "core:bytes"
import "core:os"
import "core:strings"
import "core:time"
import "core:unicode"
import "core:unicode/utf8"

Edit :: struct {
	pos:      int,
	del, ins: [dynamic]u8,
	group:    int, // edits with the same group undo together
	before:   [2]int, // cursor, anchor
	after:    [2]int,
}

Buffer :: struct {
	path:       string, // absolute, "" for UI fields
	text:       [dynamic]u8,
	lines:      [dynamic]int, // start offset of each line, always at least one
	states:     [dynamic]u8,  // lexer state at each line start
	nest:       [dynamic]i8,  // brackets opened minus closed on each line
	lang:       Lang,
	cursor:     int,
	anchor:     int, // selection is between anchor and cursor
	goal:       int, // column kept while moving vertically, -1 when unset
	scroll:     [2]f32,
	reveal:     bool, // scroll to the cursor on the next frame
	edits:      [dynamic]Edit,
	edit_at:    int, // edits before this index are applied
	group:      int,
	last_edit:  time.Tick,
	dirty:      bool,
	disk_time:  time.Time,
	conflict:   bool, // changed on disk while dirty
	save_error: os.Error, // why the last save failed
	crlf:       bool,
	binary:     bool,
	tabs:       bool, // indent with tabs
	indent:     int,  // spaces per indent
	single:     bool, // UI field: one line
	drawn:      [2]f32, // where the text starts on screen
}

buffer_init :: proc(b: ^Buffer) {
	append(&b.lines, 0)
	append(&b.states, 0)
	append(&b.nest, 0)
	b.goal = -1
	b.tabs, b.indent = true, 4
}

buffer_free :: proc(b: ^Buffer) {
	for e in b.edits {
		delete(e.del)
		delete(e.ins)
	}
	delete(b.edits)
	delete(b.text)
	delete(b.lines)
	delete(b.states)
	delete(b.nest)
	delete(b.path)
	free(b)
}

// Reads a file, turning CRLF into LF when every line uses it. Mixed files keep their \r bytes.
read_text :: proc(path: string, allocator := context.allocator) -> (data: []u8, crlf: bool, err: os.Error) {
	raw := os.read_entire_file(path, allocator) or_return
	return normalize_text(raw), has_crlf(raw), nil
}

has_crlf :: proc(raw: []u8) -> bool {
	nl := bytes.index_byte(raw, '\n')
	if nl <= 0 || raw[nl - 1] != '\r' do return false
	for c, i in raw {
		if c == '\n' && (i == 0 || raw[i - 1] != '\r') do return false
		if c == '\r' && (i + 1 == len(raw) || raw[i + 1] != '\n') do return false
	}
	return true
}

normalize_text :: proc(raw: []u8) -> []u8 { // new memory only when there is something to strip
	if !has_crlf(raw) do return raw
	out := make([]u8, len(raw))
	n := 0
	for c in raw do if c != '\r' {out[n] = c; n += 1}
	return out[:n]
}

is_binary :: proc(data: []u8) -> bool {
	return bytes.index_byte(data[:min(len(data), 8192)], 0) >= 0
}

buffer_open :: proc(path: string) -> (b: ^Buffer, err: os.Error) {
	data, crlf := read_text(path) or_return
	b = new(Buffer)
	buffer_init(b)
	b.path = strings.clone(path)
	b.crlf = crlf
	b.disk_time, _ = os.modification_time_by_path(path)
	b.binary = is_binary(data)
	b.lang = lang_from_path(path)
	if !b.binary {
		append(&b.text, ..data)
		index_lines(b.text[:], &b.lines)
		lex_states(b.lang, b.text[:], b.lines[:], &b.states, &b.nest)
		detect_indent(b)
	}
	delete(data)
	return
}

index_lines :: proc(text: []u8, lines: ^[dynamic]int) {
	clear(lines)
	append(lines, 0)
	i := 0
	for {
		n := bytes.index_byte(text[i:], '\n')
		if n < 0 do break
		i += n + 1
		append(lines, i)
	}
}

detect_indent :: proc(b: ^Buffer) {
	smallest := 8
	for start, i in b.lines[:min(len(b.lines), 500)] {
		l := line_string(b, i)
		if len(l) == 0 do continue
		if l[0] == '\t' {
			b.tabs = true
			return
		}
		n := 0
		for n < len(l) && l[n] == ' ' do n += 1
		if n >= 2 && n < len(l) && l[n] != '*' do smallest = min(smallest, n)
	}
	if smallest < 8 do b.tabs, b.indent = false, smallest
}

error_text :: proc(e: os.Error) -> string {
	#partial switch e in e {
	case os.General_Error: if e == .Not_Exist do return "the file or its folder does not exist"
	}
	return strings.to_lower(os.error_string(e), context.temp_allocator)
}

buffer_save :: proc(b: ^Buffer, force := false) {
	if b.path == "" || b.binary || !(b.dirty || force) do return
	on_disk, err := os.modification_time_by_path(b.path)
	if err == nil && on_disk != b.disk_time && !force {
		b.conflict = true
		return
	}
	out := b.text[:]
	if b.crlf {
		tmp := make([dynamic]u8, 0, len(b.text) + len(b.lines), context.temp_allocator)
		for c in b.text {
			if c == '\n' do append(&tmp, '\r')
			append(&tmp, c)
		}
		out = tmp[:]
	}
	b.save_error = os.write_entire_file(b.path, out) // keeps the inode, so links and permissions survive
	if b.save_error != nil do return
	b.dirty, b.conflict = false, false
	b.disk_time, _ = os.modification_time_by_path(b.path)
}

// Picks up changes made by other programs. Only the differing middle is replaced, as one undoable edit.
buffer_reload :: proc(b: ^Buffer, force := false) {
	on_disk, err := os.modification_time_by_path(b.path)
	if err != nil || b.binary || (on_disk == b.disk_time && !force) do return
	if b.dirty && !force {
		b.conflict = true
		return
	}
	data, crlf, bad := read_text(b.path, context.temp_allocator)
	if bad != nil || is_binary(data) do return
	b.disk_time = on_disk
	b.crlf = crlf
	lo := 0
	for lo < len(data) && lo < len(b.text) && data[lo] == b.text[lo] do lo += 1
	hi_old, hi_new := len(b.text), len(data)
	for hi_old > lo && hi_new > lo && data[hi_new - 1] == b.text[hi_old - 1] {
		hi_old -= 1
		hi_new -= 1
	}
	if lo != hi_old || lo != hi_new {
		shift :: proc(p, lo, hi_old, hi_new: int) -> int {
			return p <= lo ? p : p >= hi_old ? p + hi_new - hi_old : min(p, hi_new)
		}
		c, a := shift(b.cursor, lo, hi_old, hi_new), shift(b.anchor, lo, hi_old, hi_new)
		b.group += 1
		edit(b, lo, hi_old, string(data[lo:hi_new]))
		b.cursor, b.anchor = snap(b, c), snap(b, a)
		b.reveal = false
	}
	b.dirty, b.conflict = false, false
}

snap :: proc(b: ^Buffer, p: int) -> int { // to a rune start
	p := clamp(p, 0, len(b.text))
	for p > 0 && p < len(b.text) && b.text[p] & 0xC0 == 0x80 do p -= 1
	return p
}

// --- lines

line_at :: proc(b: ^Buffer, pos: int) -> int {return line_index(b.lines[:], pos)}

line_index :: proc(lines: []int, pos: int) -> int {
	lo, hi := 0, len(lines)
	for hi - lo > 1 {
		mid := (lo + hi)/2
		if lines[mid] <= pos do lo = mid
		else do hi = mid
	}
	return lo
}

line_end :: proc(b: ^Buffer, line: int) -> int {
	return line + 1 < len(b.lines) ? b.lines[line + 1] - 1 : len(b.text)
}

line_string :: proc(b: ^Buffer, line: int) -> string {
	return string(b.text[b.lines[line]:line_end(b, line)])
}

col_of :: proc(s: string, byte_index: int) -> int {
	col := 0
	for i := 0; i < min(byte_index, len(s)); {
		n, cells := next_char(s[i:])
		col += s[i] == '\t' ? TAB_CELLS - col%TAB_CELLS : cells
		i += n
	}
	return col
}

byte_at_col :: proc(s: string, col: f32) -> int { // nearest boundary
	c := 0
	for i := 0; i < len(s); {
		n, w := next_char(s[i:])
		if s[i] == '\t' do w = TAB_CELLS - c%TAB_CELLS
		if f32(c) + f32(w)*0.5 > col do return i
		c += w
		i += n
	}
	return len(s)
}

pos_at :: proc(b: ^Buffer, line: int, col: f32) -> int {
	return b.lines[line] + byte_at_col(line_string(b, line), col)
}

selection :: proc(b: ^Buffer) -> (lo, hi: int) {
	return min(b.cursor, b.anchor), max(b.cursor, b.anchor)
}

// --- editing

raw_replace :: proc(b: ^Buffer, lo, hi: int, s: string) {
	first := line_at(b, lo)
	removed := bytes.count(b.text[lo:hi], {'\n'})
	delta := len(s) - (hi - lo)

	old_len := len(b.text)
	if delta > 0 {
		resize_dynamic_array(&b.text, old_len + delta)
		copy(b.text[hi + delta:], b.text[hi:old_len])
	} else if delta < 0 {
		copy(b.text[hi + delta:], b.text[hi:])
		resize_dynamic_array(&b.text, old_len + delta)
	}
	copy(b.text[lo:], s)

	starts := make([dynamic]int, context.temp_allocator)
	for i in 0 ..< len(s) do if s[i] == '\n' do append(&starts, lo + i + 1)
	remove_range(&b.lines, first + 1, first + 1 + removed)
	remove_range(&b.states, first + 1, first + 1 + removed)
	remove_range(&b.nest, first + 1, first + 1 + removed)
	for &l in b.lines[first + 1:] do l += delta
	inject_at(&b.lines, first + 1, ..starts[:])
	blank := make([]u8, len(starts), context.temp_allocator)
	inject_at(&b.states, first + 1, ..blank)
	inject_at(&b.nest, first + 1, ..transmute([]i8)blank)

	// Re-lex until the states agree with what was there before.
	for l := first; l + 1 < len(b.lines); l += 1 {
		next := lex_line(b.lang, line_string(b, l), b.states[l], nil, &b.nest[l])
		if l >= first + len(starts) && b.states[l + 1] == next do break
		b.states[l + 1] = next
	}
}

// Replaces [lo, hi) and leaves the cursor after the new text. merge joins typing into one undo step.
edit :: proc(b: ^Buffer, lo, hi: int, s: string, merge := false) {
	if lo == hi && s == "" do return
	for len(b.edits) > b.edit_at {
		e := pop(&b.edits)
		delete(e.del)
		delete(e.ins)
	}
	before := [2]int{b.cursor, b.anchor}
	merged := false
	if merge && len(b.edits) > 0 && time.tick_since(b.last_edit) < time.Second {
		e := &b.edits[len(b.edits) - 1]
		if e.group == b.group && lo == hi && lo == e.pos + len(e.ins) && s != "\n" {
			append(&e.ins, s)
			merged = true
		} else if e.group == b.group && s == "" && len(e.ins) == 0 && hi == e.pos {
			inject_at(&e.del, 0, ..b.text[lo:hi])
			e.pos = lo
			merged = true
		}
	}
	if !merged {
		if merge do b.group += 1
		e := Edit{pos = lo, group = b.group, before = before}
		append(&e.del, ..b.text[lo:hi])
		append(&e.ins, s)
		append(&b.edits, e)
	}
	raw_replace(b, lo, hi, s)
	b.cursor = lo + len(s)
	b.anchor = b.cursor
	b.edits[len(b.edits) - 1].after = {b.cursor, b.anchor}
	b.edit_at = len(b.edits)
	touched(b)
}

touched :: proc(b: ^Buffer) {
	b.last_edit = time.tick_now()
	b.goal = -1
	b.reveal = true
	b.dirty = true
	if b.path != "" do wake_in(AUTOSAVE_DELAY)
}

undo :: proc(b: ^Buffer) {
	if b.edit_at == 0 do return
	group := b.edits[b.edit_at - 1].group
	for b.edit_at > 0 && b.edits[b.edit_at - 1].group == group {
		b.edit_at -= 1
		e := &b.edits[b.edit_at]
		raw_replace(b, e.pos, e.pos + len(e.ins), string(e.del[:]))
		b.cursor, b.anchor = e.before[0], e.before[1]
	}
	b.group += 1
	touched(b)
}

redo :: proc(b: ^Buffer) {
	if b.edit_at == len(b.edits) do return
	group := b.edits[b.edit_at].group
	for b.edit_at < len(b.edits) && b.edits[b.edit_at].group == group {
		e := &b.edits[b.edit_at]
		raw_replace(b, e.pos, e.pos + len(e.del), string(e.ins[:]))
		b.cursor, b.anchor = e.after[0], e.after[1]
		b.edit_at += 1
	}
	b.group += 1
	touched(b)
}

set_field :: proc(b: ^Buffer, s: string) { // replace everything, forget undo
	raw_replace(b, 0, len(b.text), s)
	for e in b.edits {
		delete(e.del)
		delete(e.ins)
	}
	clear(&b.edits)
	b.edit_at = 0
	b.cursor, b.anchor = len(b.text), 0
}

buffer_insert :: proc(b: ^Buffer, s: string) {
	if b.binary do return
	lo, hi := selection(b)
	s := s
	if b.single do s, _ = strings.replace_all(s, "\n", " ", context.temp_allocator)
	if b.path != "" && lo == hi && len(s) == 1 && lo < len(b.text) && b.text[lo] == s[0] && strings.contains(")]}\"'`", s) && lo > 0 {
		// Typing a closer that is already there steps over it.
		open := b.text[lo - 1]
		pair := s[0] == ')' ? u8('(') : s[0] == ']' ? u8('[') : s[0] == '}' ? u8('{') : s[0]
		if open == pair {
			b.cursor += 1
			b.anchor = b.cursor
			return
		}
	}
	edit(b, lo, hi, s, merge = lo == hi && len(s) <= 4)
	if b.path != "" && lo == hi && len(s) == 1 && strings.contains("([{", s) {
		at_gap := b.cursor == len(b.text) || strings.contains(" \t\n)]},;", string(b.text[b.cursor:b.cursor + 1]))
		if at_gap {
			c := b.cursor
			edit(b, c, c, s == "(" ? ")" : s == "[" ? "]" : "}")
			b.cursor, b.anchor = c, c
		}
	}
}

prev_pos :: proc(b: ^Buffer, p: int) -> int {
	if p == 0 do return 0
	from := p - 1 // back to where a character starts for sure, then forward
	for from > 0 && p - from < 100 && b.text[from] >= 128 do from -= 1
	for {
		n, _ := next_char(string(b.text[from:]))
		if from + n >= p do return from
		from += n
	}
}

next_pos :: proc(b: ^Buffer, p: int) -> int {
	if p >= len(b.text) do return len(b.text)
	n, _ := next_char(string(b.text[p:]))
	return p + n
}

rune_class :: proc(r: rune) -> int {
	if r == '\n' do return 3
	if unicode.is_space(r) do return 0
	if r == '_' || r == '$' || unicode.is_letter(r) || unicode.is_digit(r) do return 1
	return 2
}

word_left :: proc(b: ^Buffer, p: int) -> int {
	p := p
	class := -1
	for p > 0 {
		r, n := utf8.decode_last_rune(b.text[:p])
		c := rune_class(r)
		if class < 0 && c == 3 do return p - n
		if class <= 0 do class = c
		else if c != class do break
		p -= n
	}
	return p
}

word_right :: proc(b: ^Buffer, p: int) -> int {
	p := p
	class := -1
	for p < len(b.text) {
		r, n := utf8.decode_rune(b.text[p:])
		c := rune_class(r)
		if class < 0 && c == 3 do return p + n
		if class <= 0 do class = c
		else if c != class do break
		p += n
	}
	return p
}

word_at :: proc(text: []u8, p: int) -> (lo, hi: int) {
	lo, hi = p, p
	r, _ := utf8.decode_rune(text[p:])
	class := p < len(text) ? rune_class(r) : 3
	if class == 3 && p > 0 {
		r, _ = utf8.decode_last_rune(text[:p])
		class = rune_class(r)
	}
	for lo > 0 {
		q, n := utf8.decode_last_rune(text[:lo])
		if rune_class(q) != class do break
		lo -= n
	}
	for hi < len(text) {
		q, n := utf8.decode_rune(text[hi:])
		if rune_class(q) != class do break
		hi += n
	}
	return
}

select_word :: proc(b: ^Buffer, p: int) {b.anchor, b.cursor = word_at(b.text[:], p)}

selected_lines :: proc(b: ^Buffer) -> (first, last: int) {
	lo, hi := selection(b)
	first, last = line_at(b, lo), line_at(b, hi)
	if last > first && hi == b.lines[last] do last -= 1
	return
}

leading_space :: proc(s: string) -> string {
	n := 0
	for n < len(s) && (s[n] == ' ' || s[n] == '\t') do n += 1
	return s[:n]
}

@(rodata)
SPACES := "                "

indent_string :: proc(b: ^Buffer) -> string {
	return b.tabs ? "\t" : SPACES[:b.indent]
}

// Rewrites whole lines as one edit and keeps them selected.
rewrite_lines :: proc(b: ^Buffer, first, last: int, s: string, keep_selection := true) {
	b.group += 1
	lo, hi := b.lines[first], line_end(b, last)
	cur_from_end := hi - b.cursor
	edit(b, lo, hi, s)
	if keep_selection do b.anchor, b.cursor = lo, lo + len(s)
	else do b.cursor = clamp(lo + len(s) - cur_from_end, lo, lo + len(s)); if !keep_selection do b.anchor = b.cursor
	b.edits[len(b.edits) - 1].after = {b.cursor, b.anchor}
	b.group += 1
}

indent_lines :: proc(b: ^Buffer, out: bool) {
	first, last := selected_lines(b)
	sb := strings.builder_make(context.temp_allocator)
	unit := indent_string(b)
	for l in first ..= last {
		s := line_string(b, l)
		if l > first do strings.write_byte(&sb, '\n')
		if out {
			if strings.has_prefix(s, "\t") do s = s[1:]
			else do for i := 0; i < b.indent && strings.has_prefix(s, " "); i += 1 do s = s[1:]
		} else if len(s) > 0 {
			strings.write_string(&sb, unit)
		}
		strings.write_string(&sb, s)
	}
	rewrite_lines(b, first, last, strings.to_string(sb), first != last || b.cursor != b.anchor)
}

toggle_comment :: proc(b: ^Buffer) {
	open, close := comment_marks(b.lang)
	if open == "" do return
	first, last := selected_lines(b)
	all := true
	smallest := max(int)
	for l in first ..= last {
		s := line_string(b, l)
		t := strings.trim_space(s)
		if t == "" do continue
		if !strings.has_prefix(t, open) do all = false
		smallest = min(smallest, len(leading_space(s)))
	}
	sb := strings.builder_make(context.temp_allocator)
	for l in first ..= last {
		s := line_string(b, l)
		if l > first do strings.write_byte(&sb, '\n')
		if strings.trim_space(s) == "" {
			strings.write_string(&sb, s)
			continue
		}
		if all {
			at := strings.index(s, open)
			rest := s[at + len(open):]
			if strings.has_prefix(rest, " ") do rest = rest[1:]
			if close != "" {
				t := strings.trim_right_space(rest)
				if strings.has_suffix(t, close) do rest = strings.trim_right_space(t[:len(t) - len(close)])
			}
			strings.write_string(&sb, s[:at])
			strings.write_string(&sb, rest)
		} else {
			strings.write_string(&sb, s[:smallest])
			strings.write_string(&sb, open)
			strings.write_byte(&sb, ' ')
			strings.write_string(&sb, s[smallest:])
			if close != "" {
				strings.write_byte(&sb, ' ')
				strings.write_string(&sb, close)
			}
		}
	}
	rewrite_lines(b, first, last, strings.to_string(sb), first != last)
}

move_lines :: proc(b: ^Buffer, dir: int, duplicate: bool) {
	first, last := selected_lines(b)
	block := strings.clone(string(b.text[b.lines[first]:line_end(b, last)]), context.temp_allocator)
	c, a := b.cursor - b.lines[first], b.anchor - b.lines[first]
	base := b.lines[first]
	b.group += 1
	if duplicate {
		at := line_end(b, last)
		edit(b, at, at, strings.concatenate({"\n", block}, context.temp_allocator))
		if dir > 0 do base = at + 1
	} else if dir < 0 {
		if first == 0 do return
		above := strings.clone(line_string(b, first - 1), context.temp_allocator)
		base = b.lines[first - 1]
		edit(b, base, line_end(b, last), strings.concatenate({block, "\n", above}, context.temp_allocator))
	} else {
		if last + 1 >= len(b.lines) do return
		below := strings.clone(line_string(b, last + 1), context.temp_allocator)
		edit(b, base, line_end(b, last + 1), strings.concatenate({below, "\n", block}, context.temp_allocator))
		base += len(below) + 1
	}
	b.cursor, b.anchor = base + c, base + a
	b.edits[len(b.edits) - 1].after = {b.cursor, b.anchor}
	b.group += 1
}

new_line :: proc(b: ^Buffer) {
	lo, hi := selection(b)
	line := line_at(b, lo)
	s := line_string(b, line)
	at := lo - b.lines[line]
	lead := leading_space(s)
	if len(lead) > at do lead = lead[:at]
	prev := at > 0 ? s[at - 1] : 0
	opens := prev == '{' || prev == '(' || prev == '['
	next := hi < len(b.text) ? b.text[hi] : 0
	closes := opens && (next == '}' || next == ')' || next == ']')
	head := strings.concatenate({"\n", lead, opens ? indent_string(b) : ""}, context.temp_allocator)
	tail := closes ? strings.concatenate({"\n", lead}, context.temp_allocator) : ""
	b.group += 1
	edit(b, lo, hi, strings.concatenate({head, tail}, context.temp_allocator))
	b.cursor = lo + len(head)
	b.anchor = b.cursor
	b.edits[len(b.edits) - 1].after = {b.cursor, b.anchor}
	b.group += 1
}

// Keys shared by the editor and every text field. Returns false when the key means nothing here.
buffer_key :: proc(b: ^Buffer, k: Key, page: int) -> bool {
	shift, cmd, alt, ctrl := .Shift in k.mods, .Cmd in k.mods, .Alt in k.mods, .Ctrl in k.mods
	lo, hi := selection(b)
	line := line_at(b, b.cursor)
	to := -1
	vertical := 0

	switch k.code {
	case KEY_LEFT:
		if ctrl do return false
		if cmd {
			home := b.lines[line] + len(leading_space(line_string(b, line)))
			to = b.cursor == home ? b.lines[line] : home
		} else if alt do to = word_left(b, b.cursor)
		else if lo != hi && !shift do to = lo
		else do to = prev_pos(b, b.cursor)
	case KEY_RIGHT:
		if ctrl do return false
		if cmd do to = line_end(b, line)
		else if alt do to = word_right(b, b.cursor)
		else if lo != hi && !shift do to = hi
		else do to = next_pos(b, b.cursor)
	case KEY_UP, KEY_DOWN:
		dir := k.code == KEY_UP ? -1 : 1
		if b.single || ctrl do return false
		if alt {
			if cmd do return false
			move_lines(b, dir, shift)
			return true
		}
		if cmd do to = dir < 0 ? 0 : len(b.text)
		else do vertical = dir
	case KEY_PAGE_UP: vertical = -page
	case KEY_PAGE_DOWN: vertical = page
	case KEY_HOME: to = 0
	case KEY_END: to = len(b.text)
	case KEY_BACKSPACE, KEY_DELETE:
		if b.binary do return true
		if lo == hi {
			if k.code == KEY_DELETE do hi = alt ? word_right(b, hi) : next_pos(b, hi)
			else if cmd do lo = lo == b.lines[line] ? prev_pos(b, lo) : b.lines[line]
			else if alt do lo = word_left(b, lo)
			else {
				lo = prev_pos(b, lo)
				if b.path != "" && hi < len(b.text) && hi > lo { // an empty pair goes together
					p := [2]u8{b.text[lo], b.text[hi]}
					if p == {'(', ')'} || p == {'[', ']'} || p == {'{', '}'} do hi += 1
				}
			}
			edit(b, lo, hi, "", merge = true)
		} else {
			b.group += 1
			edit(b, lo, hi, "")
		}
		return true
	case KEY_RETURN, KEY_ENTER:
		if b.single || b.binary do return false
		if cmd { // new line below, or above with shift
			b.cursor = shift ? b.lines[line] : line_end(b, line)
			b.anchor = b.cursor
			if shift {
				lead := strings.clone(leading_space(line_string(b, line)), context.temp_allocator)
				at := b.cursor
				edit(b, at, at, strings.concatenate({lead, "\n"}, context.temp_allocator))
				b.cursor = at + len(lead)
				b.anchor = b.cursor
				return true
			}
		}
		new_line(b)
		return true
	case KEY_TAB:
		if b.single || b.binary || ctrl || cmd do return false
		if shift || line_at(b, lo) != line_at(b, hi) do indent_lines(b, shift)
		else if b.tabs do edit(b, lo, hi, "\t")
		else {
			col := col_of(line_string(b, line), lo - b.lines[line])
			edit(b, lo, hi, SPACES[:b.indent - col%b.indent])
		}
		return true
	case:
		if ctrl && !cmd {
			switch k.r {
			case 'a', 1: to = b.lines[line]
			case 'e', 5: to = line_end(b, line)
			case: return false
			}
			break
		}
		if !cmd || ctrl do return false
		switch k.r {
		case 'a':
			b.anchor, b.cursor = 0, len(b.text)
			return true
		case 'c', 'x':
			whole := lo == hi
			if whole {
				if b.single do return true
				lo, hi = b.lines[line], min(line_end(b, line) + 1, len(b.text))
			}
			clipboard_set(string(b.text[lo:hi]))
			if k.r == 'x' && !b.binary {
				b.group += 1
				edit(b, lo, hi, "")
			}
			return true
		case 'v':
			if b.binary do return true
			s, _ := strings.replace_all(clipboard_get(), "\r\n", "\n", context.temp_allocator)
			if b.single do s, _ = strings.replace_all(s, "\n", " ", context.temp_allocator)
			b.group += 1
			edit(b, lo, hi, s)
			return true
		case 'z':
			if shift do redo(b)
			else do undo(b)
			return true
		case 'l':
			if b.single do return false
			b.anchor = b.lines[line_at(b, lo)]
			b.cursor = min(line_end(b, line_at(b, hi)) + 1, len(b.text))
			return true
		case 'd':
			if b.single do return false
			if lo == hi do select_word(b, b.cursor)
			return true
		case 'k':
			if !shift || b.single do return false
			first, last := selected_lines(b)
			b.group += 1
			end := min(line_end(b, last) + 1, len(b.text))
			start := b.lines[first]
			if end == len(b.text) && start > 0 && line_end(b, last) == end do start -= 1
			edit(b, start, end, "")
			return true
		case '/':
			if b.single do return false
			toggle_comment(b)
			return true
		}
		return false
	}

	goal := -1
	if vertical != 0 {
		if b.goal < 0 do b.goal = col_of(line_string(b, line), b.cursor - b.lines[line])
		goal = b.goal
		target := line + vertical
		if target < 0 do to = 0
		else if target >= len(b.lines) do to = len(b.text)
		else do to = pos_at(b, target, f32(goal))
	}
	b.cursor = to
	if !shift do b.anchor = to
	b.goal = goal
	b.reveal = true
	b.group += 1
	return true
}
