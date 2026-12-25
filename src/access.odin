package slab

// VoiceOver. AppKit asks for objects, so every item that is on screen gets one when somebody asks. The objects
// only know the id of their item and look everything else up. Nothing here runs until the first question.

import "base:intrinsics"
import "core:strings"
import "core:unicode/utf16"
import "core:unicode/utf8"
import CG "core:sys/darwin/CoreGraphics"
import ObjC "core:sys/darwin/ObjectiveC"
import NS "vendor:darwin/AppKit"

SIDE_LIST :: 1 // ids of the objects that are not an item: the rows and the tabs are inside of them
COMMITS :: 2
PAL_LIST :: 3
FILE_TABS :: 4
VIEW_TABS :: 5

access: struct {
	on:      bool,
	objects: [dynamic]struct {obj: id, item: u64},
	classes: struct {item, text, list, tabs: ObjC.Class},
	press:   u64, // asked for, done by the loop
	menu:    bool,
	// what was told last
	focus:         u64,
	layout:        u64,
	cursor:        [2]int,
	size:          int,
	toggles:       [dynamic]struct {id: u64, on: bool},
	labels, spare: [dynamic]u64,
}

access_object :: proc(item: u64, role: Role = .Button) -> id {
	for o in access.objects do if o.item == item do return o.obj
	if access.classes.item == nil do access_classes()
	class := item <= PAL_LIST ? access.classes.list : item <= VIEW_TABS ? access.classes.tabs : role == .Text || role == .Field ? access.classes.text : access.classes.item
	obj := id(intrinsics.objc_send(^NS.Object, (^NS.Object)(ObjC.class_createInstance(class, 0)), "init"))
	append(&access.objects, type_of(access.objects[0]){obj, item})
	return obj
}

// The items as they are now, and which one an object stands for. It can be gone.
access_item :: proc(self: id) -> ^Item {
	if !access.on || win.redraw {
		access.on = true
		frame_build()
	}
	for o in access.objects do if o.obj == self {
		for &it in items do if it.id == o.item do return &it
	}
	return nil
}

access_array :: proc(list: []id) -> ^NS.Array {
	return len(list) == 0 ? NS.Array.array() : NS.Array.arrayWithObjects_count(raw_data(list), NS.UInteger(len(list)))
}

// What an item is inside of: 0 is the window, else one of the above or a row.
access_up :: proc(it: Item) -> u64 {
	#partial switch it.role {
	case .Row: return it.row < 0 ? PAL_LIST : app.view == .Git && it.row >= app.log_row ? COMMITS : SIDE_LIST
	case .Tab: return it.menu ? FILE_TABS : VIEW_TABS
	}
	if it.row >= 0 do for other in items do if other.role == .Row && other.row == it.row do return other.id
	if it.role == .Button do for other in items do if other.role == .Tab && other.menu && inside(other.r, {it.r.x, it.r.y}) do return other.id // its close button
	return 0
}

access_list :: proc(self: id) -> u64 { // which of the lists an object is
	for o in access.objects do if o.obj == self do return o.item
	return 0
}

access_children :: proc(parent: u64) -> ^NS.Array {
	list := make([dynamic]id, context.temp_allocator)
	seen: [VIEW_TABS + 1]bool
	for it in items {
		up := access_up(it)
		if up == parent do append(&list, access_object(it.id, it.role))
		if parent == 0 && up != 0 && up <= VIEW_TABS && !seen[up] {
			seen[up] = true
			append(&list, access_object(up))
		}
	}
	return access_array(list[:])
}

access_parent :: proc(self: id) -> id {
	it := access_item(self)
	if it == nil do return id(win.view)
	up := access_up(it^)
	return up == 0 ? id(win.view) : access_object(up, .Row)
}

// AppKit counts UTF-16 units, the text is UTF-8
units :: proc(s: string) -> (n: int) {
	for r in s do n += r >= 0x10000 ? 2 : 1
	return
}

unit_offset :: proc(s: string, unit: int) -> int { // the byte where it starts
	n := 0
	for r, i in s {
		if n >= unit do return i
		n += r >= 0x10000 ? 2 : 1
	}
	return len(s)
}

unit_range :: proc(b: ^Buffer, lo, hi: int) -> NS._NSRange {
	text := string(b.text[:])
	return {NS.UInteger(units(text[:lo])), NS.UInteger(units(text[lo:hi]))}
}

byte_range :: proc(b: ^Buffer, r: NS._NSRange) -> (lo, hi: int) {
	text := string(b.text[:])
	lo = unit_offset(text, int(min(r.location, NS.UInteger(len(text)))))
	return lo, lo + unit_offset(text[lo:], int(min(r.length, NS.UInteger(len(text)))))
}

access_string :: proc(s: string) -> ^NS.String { // also with zeros and broken UTF-8, always as long as units() says
	u := make([]u16, len(s) + 1, context.temp_allocator)
	n := utf16.encode_string(u, s)
	str := intrinsics.objc_send(^NS.String, NS.String, "alloc")
	str = intrinsics.objc_send(^NS.String, str, "initWithCharacters:length:", raw_data(u), NS.UInteger(n))
	return intrinsics.objc_send(^NS.String, str, "autorelease")
}

access_buffer :: proc(self: id) -> ^Buffer {
	@(static) none: Buffer
	if len(none.lines) == 0 do buffer_init(&none)
	it := access_item(self)
	return it == nil || it.buf == nil ? &none : it.buf
}

access_classes :: proc() {
	add :: proc(cls: ObjC.Class, name: cstring, imp: rawptr, types: cstring) {
		ObjC.class_addMethod(cls, ObjC.sel_registerName(name), auto_cast imp, types)
	}
	base :: proc(name: cstring) -> ObjC.Class { // what all have
		cls := ObjC.objc_allocateClassPair(ObjC.objc_getClass("NSAccessibilityElement"), name, 0)
		add(cls, "accessibilityParent", rawptr(proc "c" (self: id, cmd: SEL) -> id {
			context = win.ctx
			return access_parent(self)
		}), "@@:")
		// AppKit offers every action and attribute on everything. This leaves what the item can do.
		add(cls, "isAccessibilitySelectorAllowed:", rawptr(proc "c" (self: id, cmd, sel: SEL) -> bool {
			context = win.ctx
			class := ObjC.object_getClass(self)
			own := ObjC.class_getInstanceMethod(class, sel) != ObjC.class_getInstanceMethod(ObjC.class_getSuperclass(class), sel)
			name := string(ObjC.sel_getName(sel))
			if !own do for part in ([]string{"Perform", "Text", "Range", "Rows", "Disclos", "Selected", "Value", "Children", "Help"}) do if strings.contains(name, part) do return false
			it := access_item(self)
			if it == nil || class != access.classes.item do return true
			switch name {
			case "accessibilityPerformPress": return it.role != .Label && it.role != .Splitter
			case "setAccessibilityFocused:": return it.role != .Label
			case "accessibilityPerformIncrement", "accessibilityPerformDecrement", "accessibilityOrientation", "accessibilityMinValue", "accessibilityMaxValue": return it.role == .Splitter
			case "accessibilityPerformShowMenu": return it.menu
			case "isAccessibilityDisclosed", "setAccessibilityDisclosed:": return it.fold != .None
			case "accessibilityDisclosureLevel", "accessibilityIndex", "isAccessibilitySelected": return it.role == .Row
			case "accessibilityChildren": return it.role == .Row || it.role == .Tab // a tab has its Close button
			case "accessibilityValue": return it.role == .Toggle || it.role == .Tab || it.role == .Label || it.role == .Splitter
			}
			return true
		}), "c@::")
		return cls
	}
	label :: proc "c" (self: id, cmd: SEL) -> ^NS.String {
		context = win.ctx
		it := access_item(self)
		return it == nil ? nil : access_string(it.label)
	}
	frame :: proc "c" (self: id, cmd: SEL) -> CG.Rect {
		context = win.ctx
		it := access_item(self)
		return it == nil ? {} : screen_rect(it.r)
	}
	focused :: proc "c" (self: id, cmd: SEL) -> bool {
		context = win.ctx
		it := access_item(self)
		return it != nil && it == focused_item()
	}
	set_focused :: proc "c" (self: id, cmd: SEL, on: bool) {
		context = win.ctx
		it := access_item(self)
		if it == nil || it.off || it.role == .Label || !on do return
		focus_item(it)
		access_changed()
	}

	move :: proc "c" (self: id, by: f32) -> bool { // a divider
		context = win.ctx
		it := access_item(self)
		if it == nil || it.role != .Splitter do return false
		focus_item(it)
		app.nudge = by
		access_changed()
		return true
	}

	{ // buttons, tabs, rows and the text that only says something
		cls := base("SlabItem")
		add(cls, "accessibilityLabel", rawptr(label), "@@:")
		add(cls, "accessibilityFrame", rawptr(frame), "{CGRect={CGPoint=dd}{CGSize=dd}}@:")
		add(cls, "isAccessibilityFocused", rawptr(focused), "c@:")
		add(cls, "setAccessibilityFocused:", rawptr(set_focused), "v@:c")
		add(cls, "accessibilityRole", rawptr(proc "c" (self: id, cmd: SEL) -> ^NS.String {
			context = win.ctx
			it := access_item(self)
			if it != nil do #partial switch it.role {
			case .Toggle: return NS.AT("AXCheckBox")
			case .Tab: return NS.AT("AXRadioButton")
			case .Row: return NS.AT("AXRow")
			case .Label: return NS.AT("AXStaticText")
			case .Splitter: return NS.AT("AXSplitter")
			}
			return NS.AT("AXButton")
		}), "@@:")
		add(cls, "accessibilitySubrole", rawptr(proc "c" (self: id, cmd: SEL) -> ^NS.String {
			context = win.ctx
			it := access_item(self)
			if it != nil do #partial switch it.role {
			case .Tab: return NS.AT("AXTabButton")
			case .Row: return NS.AT("AXOutlineRow")
			}
			return nil
		}), "@@:")
		add(cls, "accessibilityValue", rawptr(proc "c" (self: id, cmd: SEL) -> id {
			context = win.ctx
			it := access_item(self)
			if it != nil do #partial switch it.role {
			case .Toggle, .Tab: return id(NS.Number.numberWithBool(it.on))
			case .Label: return id(access_string(it.label))
			case .Splitter: return id(NS.Number.numberWithInt(i32(it.level)))
			}
			return nil
		}), "@@:")
		add(cls, "accessibilityMinValue", rawptr(proc "c" (self: id, cmd: SEL) -> id {
			context = win.ctx
			it := access_item(self)
			return id(NS.Number.numberWithInt(it == nil ? 0 : i32(it.least)))
		}), "@@:")
		add(cls, "accessibilityMaxValue", rawptr(proc "c" (self: id, cmd: SEL) -> id {
			context = win.ctx
			it := access_item(self)
			return id(NS.Number.numberWithInt(it == nil ? 100 : i32(it.most)))
		}), "@@:")
		add(cls, "accessibilityOrientation", rawptr(proc "c" (self: id, cmd: SEL) -> int {
			context = win.ctx
			it := access_item(self)
			return it == nil || it.role != .Splitter ? 0 : it.r.h > it.r.w ? 1 : 2 // vertical, horizontal
		}), "q@:")
		add(cls, "accessibilityHelp", rawptr(proc "c" (self: id, cmd: SEL) -> ^NS.String {
			context = win.ctx
			it := access_item(self)
			return it == nil || it.tip == it.label ? nil : access_string(it.tip)
		}), "@@:")
		add(cls, "isAccessibilityEnabled", rawptr(proc "c" (self: id, cmd: SEL) -> bool {
			context = win.ctx
			it := access_item(self)
			return it != nil && !it.off
		}), "c@:")
		add(cls, "isAccessibilitySelected", rawptr(proc "c" (self: id, cmd: SEL) -> bool {
			context = win.ctx
			it := access_item(self)
			return it != nil && (it.role == .Row && it.row >= 0 ? it.row == app.row[app.view] : it.on)
		}), "c@:")
		add(cls, "isAccessibilityDisclosed", rawptr(proc "c" (self: id, cmd: SEL) -> bool {
			context = win.ctx
			it := access_item(self)
			return it != nil && it.fold == .Open
		}), "c@:")
		add(cls, "setAccessibilityDisclosed:", rawptr(proc "c" (self: id, cmd: SEL, open: bool) {
			context = win.ctx
			it := access_item(self)
			if it == nil || it.fold == .None || (it.fold == .Open) == open do return
			access.press, access.menu = it.id, false
			access_changed()
		}), "v@:c")
		add(cls, "accessibilityDisclosureLevel", rawptr(proc "c" (self: id, cmd: SEL) -> int {
			context = win.ctx
			it := access_item(self)
			return it == nil ? 0 : it.level
		}), "q@:")
		add(cls, "accessibilityIndex", rawptr(proc "c" (self: id, cmd: SEL) -> int {
			context = win.ctx
			it := access_item(self)
			return it == nil ? 0 : it.row < 0 ? -2 - it.row : access_up(it^) == COMMITS ? it.row - app.log_row : it.row
		}), "q@:")
		add(cls, "accessibilityChildren", rawptr(proc "c" (self: id, cmd: SEL) -> ^NS.Array {
			context = win.ctx
			it := access_item(self)
			return it == nil || it.role != .Row && it.role != .Tab ? nil : access_children(it.id)
		}), "@@:")
		// The loop does it, because a menu or a question would keep VoiceOver waiting.
		add(cls, "accessibilityPerformPress", rawptr(proc "c" (self: id, cmd: SEL) -> bool {
			context = win.ctx
			it := access_item(self)
			if it == nil || it.off || it.role == .Label do return false
			access.press, access.menu = it.id, false
			access_changed()
			return true
		}), "c@:")
		add(cls, "accessibilityPerformIncrement", rawptr(proc "c" (self: id, cmd: SEL) -> bool {return move(self, 16)}), "c@:")
		add(cls, "accessibilityPerformDecrement", rawptr(proc "c" (self: id, cmd: SEL) -> bool {return move(self, -16)}), "c@:")
		add(cls, "accessibilityPerformShowMenu", rawptr(proc "c" (self: id, cmd: SEL) -> bool {
			context = win.ctx
			it := access_item(self)
			if it == nil || !it.menu do return false
			access.press, access.menu = it.id, true
			access_changed()
			return true
		}), "c@:")
		ObjC.objc_registerClassPair(cls)
		access.classes.item = cls
	}

	children :: proc "c" (self: id, cmd: SEL) -> ^NS.Array {
		context = win.ctx
		access_item(self)
		for o in access.objects do if o.obj == self do return access_children(o.item)
		return nil
	}
	around :: proc "c" (self: id, cmd: SEL) -> CG.Rect { // all that is in it
		context = win.ctx
		access_item(self)
		r: Rect
		for o in access.objects do if o.obj == self do for it in items do if !it.away && access_up(it) == o.item {
			if r == {} do r = it.r
			lo := [2]f32{min(r.x, it.r.x), min(r.y, it.r.y)}
			r = {lo.x, lo.y, max(r.x + r.w, it.r.x + it.r.w) - lo.x, max(r.y + r.h, it.r.y + it.r.h) - lo.y}
		}
		return screen_rect(r)
	}

	{ // the open files, and the views of the sidebar
		cls := base("SlabTabs")
		add(cls, "accessibilityRole", rawptr(proc "c" (self: id, cmd: SEL) -> ^NS.String {return NS.AT("AXTabGroup")}), "@@:")
		add(cls, "accessibilityLabel", rawptr(proc "c" (self: id, cmd: SEL) -> ^NS.String {
			context = win.ctx
			for o in access.objects do if o.obj == self && o.item == FILE_TABS do return NS.AT("Open Files")
			return NS.AT("Sidebar")
		}), "@@:")
		for name in ([]cstring{"accessibilityChildren", "accessibilityTabs"}) do add(cls, name, rawptr(children), "@@:")
		add(cls, "accessibilityFrame", rawptr(around), "{CGRect={CGPoint=dd}{CGSize=dd}}@:")
		ObjC.objc_registerClassPair(cls)
		access.classes.tabs = cls
	}

	{ // the lists
		cls := base("SlabList")
		add(cls, "accessibilityRole", rawptr(proc "c" (self: id, cmd: SEL) -> ^NS.String {return NS.AT("AXOutline")}), "@@:")
		add(cls, "accessibilityLabel", rawptr(proc "c" (self: id, cmd: SEL) -> ^NS.String {
			context = win.ctx
			switch access_list(self) {
			case PAL_LIST: return NS.AT("Results")
			case COMMITS: return NS.AT("Commits")
			}
			switch app.view {
			case .Files: return NS.AT("Files")
			case .Search: return NS.AT("Search Results")
			case .Git: return NS.AT("Changes")
			}
			return nil
		}), "@@:")
		for name in ([]cstring{"accessibilityChildren", "accessibilityRows"}) do add(cls, name, rawptr(children), "@@:")
		add(cls, "accessibilityVisibleRows", rawptr(proc "c" (self: id, cmd: SEL) -> ^NS.Array {
			context = win.ctx
			access_item(self)
			list := make([dynamic]id, context.temp_allocator)
			for it in items do if it.role == .Row && !it.away && access_up(it) == access_list(self) do append(&list, access_object(it.id, .Row))
			return access_array(list[:])
		}), "@@:")
		add(cls, "accessibilityRowCount", rawptr(proc "c" (self: id, cmd: SEL) -> int { // the rows far away are not in the array
			context = win.ctx
			access_item(self)
			switch access_list(self) {
			case PAL_LIST: return len(app.pal_items)
			case COMMITS: return app.rows - app.log_row
			}
			return app.view == .Git ? app.log_row : app.rows
		}), "q@:")
		add(cls, "accessibilitySelectedRows", rawptr(proc "c" (self: id, cmd: SEL) -> ^NS.Array {
			context = win.ctx
			access_item(self)
			list := make([dynamic]id, context.temp_allocator)
			for it in items do if it.role == .Row && access_up(it) == access_list(self) && (it.row < 0 ? it.on : it.row == app.row[app.view]) do append(&list, access_object(it.id, .Row))
			return access_array(list[:])
		}), "@@:")
		add(cls, "accessibilityFrame", rawptr(around), "{CGRect={CGPoint=dd}{CGSize=dd}}@:")
		ObjC.objc_registerClassPair(cls)
		access.classes.list = cls
	}

	{ // the editor, a diff and the fields
		RANGE :: "{_NSRange=QQ}"
		cls := base("SlabText")
		add(cls, "accessibilityLabel", rawptr(label), "@@:")
		add(cls, "accessibilityFrame", rawptr(frame), "{CGRect={CGPoint=dd}{CGSize=dd}}@:")
		add(cls, "isAccessibilityFocused", rawptr(focused), "c@:")
		add(cls, "setAccessibilityFocused:", rawptr(set_focused), "v@:c")
		add(cls, "accessibilityRole", rawptr(proc "c" (self: id, cmd: SEL) -> ^NS.String {
			context = win.ctx
			return access_buffer(self).single ? NS.AT("AXTextField") : NS.AT("AXTextArea")
		}), "@@:")
		add(cls, "accessibilityValue", rawptr(proc "c" (self: id, cmd: SEL) -> id {
			context = win.ctx
			return id(access_string(string(access_buffer(self).text[:])))
		}), "@@:")
		add(cls, "accessibilityNumberOfCharacters", rawptr(proc "c" (self: id, cmd: SEL) -> int {
			context = win.ctx
			return units(string(access_buffer(self).text[:]))
		}), "q@:")
		add(cls, "accessibilitySelectedText", rawptr(proc "c" (self: id, cmd: SEL) -> ^NS.String {
			context = win.ctx
			b := access_buffer(self)
			lo, hi := selection(b)
			return access_string(string(b.text[lo:hi]))
		}), "@@:")
		add(cls, "setAccessibilitySelectedText:", rawptr(proc "c" (self: id, cmd: SEL, s: ^NS.String) { // dictation
			context = win.ctx
			it := access_item(self)
			if it == nil || it.buf == nil || s == nil || it.role == .Text && it.buf != active_buffer() do return
			focus_item_keep(it)
			insert_text(strings.clone(s->odinString(), context.temp_allocator))
			access_changed()
		}), "v@:@")
		add(cls, "accessibilitySelectedTextRange", rawptr(proc "c" (self: id, cmd: SEL) -> NS._NSRange {
			context = win.ctx
			b := access_buffer(self)
			lo, hi := selection(b)
			return unit_range(b, lo, hi)
		}), RANGE + "@:")
		add(cls, "setAccessibilitySelectedTextRange:", rawptr(proc "c" (self: id, cmd: SEL, r: NS._NSRange) {
			context = win.ctx
			b := access_buffer(self)
			b.anchor, b.cursor = byte_range(b, r)
			b.goal = -1
			b.group += 1
			b.reveal = true
			if d := active_diff(); d != nil && b == &d.spoken do diff_heard(d)
			access_changed()
		}), "v@:" + RANGE)
		add(cls, "accessibilityInsertionPointLineNumber", rawptr(proc "c" (self: id, cmd: SEL) -> int {
			context = win.ctx
			b := access_buffer(self)
			return line_at(b, b.cursor)
		}), "q@:")
		add(cls, "accessibilityVisibleCharacterRange", rawptr(proc "c" (self: id, cmd: SEL) -> NS._NSRange {
			context = win.ctx
			b := access_buffer(self)
			it := access_item(self)
			if it == nil || it.role == .Field || b.drawn == {} do return unit_range(b, 0, len(b.text))
			first := clamp(int((it.r.y - b.drawn.y)/gfx.line_h), 0, len(b.lines) - 1)
			last := clamp(int((it.r.y + it.r.h - b.drawn.y)/gfx.line_h), 0, len(b.lines) - 1)
			return unit_range(b, b.lines[first], line_end(b, last))
		}), RANGE + "@:")
		add(cls, "accessibilityLineForIndex:", rawptr(proc "c" (self: id, cmd: SEL, i: int) -> int {
			context = win.ctx
			b := access_buffer(self)
			return line_at(b, unit_offset(string(b.text[:]), i))
		}), "q@:q")
		add(cls, "accessibilityRangeForLine:", rawptr(proc "c" (self: id, cmd: SEL, line: int) -> NS._NSRange {
			context = win.ctx
			b := access_buffer(self)
			if line < 0 || line >= len(b.lines) do return {}
			return unit_range(b, b.lines[line], line + 1 < len(b.lines) ? b.lines[line + 1] : len(b.text))
		}), RANGE + "@:q")
		add(cls, "accessibilityRangeForIndex:", rawptr(proc "c" (self: id, cmd: SEL, i: int) -> NS._NSRange {
			context = win.ctx
			b := access_buffer(self)
			at := unit_offset(string(b.text[:]), i)
			return unit_range(b, at, next_pos(b, at))
		}), RANGE + "@:q")
		add(cls, "accessibilityStringForRange:", rawptr(proc "c" (self: id, cmd: SEL, r: NS._NSRange) -> ^NS.String {
			context = win.ctx
			b := access_buffer(self)
			lo, hi := byte_range(b, r)
			return access_string(string(b.text[lo:hi]))
		}), "@@:" + RANGE)
		add(cls, "accessibilityAttributedStringForRange:", rawptr(proc "c" (self: id, cmd: SEL, r: NS._NSRange) -> id {
			context = win.ctx
			b := access_buffer(self)
			lo, hi := byte_range(b, r)
			s := intrinsics.objc_send(^NS.AttributedString, NS.AttributedString, "alloc")
			s = intrinsics.objc_send(^NS.AttributedString, s, "initWithString:", access_string(string(b.text[lo:hi])))
			return id(intrinsics.objc_send(^NS.AttributedString, s, "autorelease"))
		}), "@@:" + RANGE)
		add(cls, "accessibilityFrameForRange:", rawptr(proc "c" (self: id, cmd: SEL, r: NS._NSRange) -> CG.Rect {
			context = win.ctx
			it := access_item(self)
			if it == nil do return {}
			b := access_buffer(self)
			if b.drawn == {} do return screen_rect(it.r) // a diff
			lo, hi := byte_range(b, r)
			l0, l1 := line_at(b, lo), line_at(b, hi)
			h, x0, x1: f32
			x1 = it.r.x + it.r.w - b.drawn.x
			if it.role == .Field {
				h = FIELD_LINE
				if l0 == l1 do x0, x1 = text_width(FONT_UI, string(b.text[b.lines[l0]:lo])), text_width(FONT_UI, string(b.text[b.lines[l0]:hi]))
			} else {
				h = gfx.line_h
				s := line_string(b, l0)
				if l0 == l1 do x0, x1 = f32(col_of(s, lo - b.lines[l0]))*gfx.cell, f32(col_of(s, hi - b.lines[l0]))*gfx.cell
			}
			return screen_rect({b.drawn.x + x0, b.drawn.y + f32(l0)*h, max(x1 - x0, 1), f32(l1 - l0 + 1)*h})
		}), "{CGRect={CGPoint=dd}{CGSize=dd}}@:" + RANGE)
		ObjC.objc_registerClassPair(cls)
		access.classes.text = cls
	}
}

focus_item_keep :: proc(it: ^Item) { // without selecting what is in the field
	anchor, cursor := it.buf.anchor, it.buf.cursor
	focus_item(it)
	it.buf.anchor, it.buf.cursor = anchor, cursor
}

access_changed :: proc() {
	app.by_key = true
	win.redraw = true
	wake_main()
}

// After a frame: does what was asked for, and tells what is new since the last one.
access_tick :: proc() {
	if !access.on do return
	if access.press != 0 {
		id := access.press
		access.press = 0
		for &it in items do if it.id == id && it.away {
			focus_item(&it)
			frame_build()
			break
		}
		for it in items do if it.id == id {
			if it.fold != .None && !access.menu do press({it.r.x + 12, it.r.y + it.r.h*0.5})
			else do press_item(it, right = access.menu)
			break
		}
		win.redraw = true
		return
	}
	layout: u64
	#reverse for o, i in access.objects {
		found := o.item <= VIEW_TABS
		for it in items do if it.id == o.item do found = true
		if found do continue
		intrinsics.objc_send(nil, (^NS.Object)(o.obj), "release")
		unordered_remove(&access.objects, i)
	}
	for it in items do layout = layout*31 + it.id
	if layout != access.layout {
		access.layout = layout
		access_post(id(win.view), NS.AccessibilityLayoutChangedNotification)
	}
	for it in items do if it.role == .Toggle && it.id != access.focus { // the focused one is below
		for t in access.toggles do if t.id == it.id && t.on != it.on do access_post(access_object(it.id, it.role), NS.AccessibilityValueChangedNotification)
	}
	clear(&access.toggles)
	for it in items do if it.role == .Toggle do append(&access.toggles, type_of(access.toggles[0]){it.id, it.on})
	if it := focused_item(); it != nil {
		obj := access_object(it.id, it.role)
		cursor: [2]int
		size := it.role == .Splitter ? it.level : int(it.on)
		if it.buf != nil do cursor, size = {it.buf.anchor, it.buf.cursor}, len(it.buf.text)
		if it.id != access.focus do access_post(obj, NS.AccessibilityFocusedUIElementChangedNotification)
		else {
			if size != access.size do access_post(obj, NS.AccessibilityValueChangedNotification)
			if cursor != access.cursor do access_post(obj, NS.AccessibilitySelectedTextChangedNotification)
		}
		access.focus, access.cursor, access.size = it.id, cursor, size
	}
	// text that appeared, and the row that was picked while typing in the palette
	clear(&access.spare)
	outer: for it in items {
		if it.role != .Label && !(it.role == .Row && it.row < 0 && it.on) do continue
		append(&access.spare, it.id)
		if it.quiet do continue
		again := app.notice_new && app.notice != "" && it.label == app.notice[:app.notice_shown]
		if !again do for old in access.labels do if old == it.id do continue outer
		access_say(it.label)
	}
	app.notice_new = false
	access.labels, access.spare = access.spare, access.labels
}

access_post :: proc(obj: id, what: ^NS.String) {
	if win.headless do append(&test_access, strings.clone(what->odinString()))
	else do NS.AccessibilityPostNotification(obj, NS.AccessibilityNotificationName(what))
}

access_say :: proc(s: string) {
	if win.headless {
		append(&test_access, strings.clone(s))
		return
	}
	keys := [2]id{id(NS.AccessibilityAnnouncementKey), id(NS.AccessibilityPriorityKey)}
	values := [2]id{id(access_string(s)), id(NS.Number.numberWithInt(50))}
	info := NS.Dictionary.dictionaryWithObjects_forKeys(access_array(values[:]), access_array(keys[:]))
	NS.AccessibilityPostNotificationWithUserInfo(id(NS.Application.sharedApplication()), NS.AccessibilityNotificationName(NS.AccessibilityAnnouncementRequestedNotification), info)
}
