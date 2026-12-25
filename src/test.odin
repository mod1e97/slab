package slab

// slab --script FILE [folder]: runs commands without a window, for tests.
// Uses the same event handling, frame building and drawing as the real thing.

import "base:intrinsics"
import "base:runtime"
import "core:fmt"
import "core:image"
import "core:image/png"
import "core:os"
import "core:reflect"
import "core:strconv"
import "core:strings"
import "core:time"
import ObjC "core:sys/darwin/ObjectiveC"
import NS "vendor:darwin/AppKit"

test_confirm: bool // the answer to every question
test_pick: string // what is chosen in every menu

test_run :: proc(script: string) {
	data, err := os.read_entire_file(script, context.allocator)
	if err != nil do fatal("cannot read the script")
	gfx_fit(1440, 900, 2)
	failed := 0

	settle :: proc() { // run background jobs to completion
		deadline := time.tick_add(time.tick_now(), 20 * time.Second)
		for {
			NS.scoped_autoreleasepool()
			app_tick()
			frame_build()
			if win.wake_at != {} && time.tick_diff(win.wake_at, time.tick_now()) >= 0 do win.wake_at = {}
			if jobs.pending == 0 && !app.disk_files && !app.git.stale && !app.git.stale_log && app.search_due == {} && app.blame_due == {} do break
			if time.tick_diff(deadline, time.tick_now()) > 0 do fatal("jobs did not finish")
			time.sleep(2 * time.Millisecond)
		}
	}
	unescape :: proc(s: string) -> string {
		a, _ := strings.replace_all(s, `\n`, "\n")
		b, _ := strings.replace_all(a, `\t`, "\t")
		return b
	}
	settle()
	n := 0
	for raw in strings.split_lines(string(data)) {
		n += 1
		line := strings.trim_left_space(raw)
		if line == "" || line[0] == '#' do continue
		cmd, _, rest := strings.partition(line, " ")
		check :: proc(n: int, what, got, want: string, failed: ^int) {
			if got == want do return
			failed^ += 1
			fmt.printfln("FAIL line %d: %s\n  got  %q\n  want %q", n, what, got, want)
		}
		switch cmd {
		case "size":
			f := strings.fields(rest)
			gfx_fit(f32(parse_uint(f[0])), f32(parse_uint(f[1])), 2)
		case "open": open_path(strings.has_prefix(rest, "/") ? rest : strings.concatenate({app.root, "/", rest}))
		case "type":
			for r in unescape(rest) {
				bytes, w := runtime.encode_rune(r)
				if r == '\n' do handle_key({code = KEY_RETURN})
				else if r == '\t' do handle_key({code = KEY_TAB})
				else do insert_text(string(bytes[:w]))
			}
		case "paste":
			clipboard_set(unescape(rest))
			handle_key({r = 'v', mods = {.Cmd}, code = 9})
		case "key": // key cmd+shift+z [times]
			f := strings.fields(rest)
			k := Key{code = 0xFFFF}
			for part in strings.split(f[0], "+") do switch part {
			case "cmd": k.mods += {.Cmd}
			case "shift": k.mods += {.Shift}
			case "ctrl": k.mods += {.Ctrl}
			case "alt": k.mods += {.Alt}
			case "left": k.code = KEY_LEFT
			case "right": k.code = KEY_RIGHT
			case "up": k.code = KEY_UP
			case "down": k.code = KEY_DOWN
			case "home": k.code = KEY_HOME
			case "end": k.code = KEY_END
			case "pageup": k.code = KEY_PAGE_UP
			case "pagedown": k.code = KEY_PAGE_DOWN
			case "enter": k.code = KEY_RETURN
			case "tab": k.code = KEY_TAB
			case "esc": k.code = KEY_ESCAPE
			case "backspace": k.code = KEY_BACKSPACE
			case "delete": k.code = KEY_DELETE
			case "space": k.r = ' '
			case: k.r = rune(part[0])
			}
			for _ in 0 ..< max(len(f) > 1 ? parse_uint(f[1]) : 1, 1) do handle_key(k)
			win.redraw = false
			frame_build()
			if win.redraw do frame_build()
		case "click", "rclick", "move", "drag", "dclick": // x y; negative x counts from the right edge
			f := strings.fields(rest)
			x, _ := strconv.parse_f32(f[0])
			y, _ := strconv.parse_f32(f[1])
			if x < 0 do x += gfx.size.x
			if y < 0 do y += gfx.size.y
			input.mouse = {x, y}
			app.by_key = false
			switch cmd {
			case "click", "dclick":
				for c in 1 ..= (cmd == "click" ? 1 : 2) {
					input.down, input.pressed, input.clicks = true, true, c
					frame_build()
					input.down, input.released = false, true
					frame_build()
				}
			case "rclick":
				input.right_pressed = true
				frame_build()
			case "drag": // from the last click position
				input.down = true
				frame_build()
				input.down = false
				frame_build()
			case "move": frame_build()
			}
		case "press": // hold the button, for a following drag
			f := strings.fields(rest)
			x, _ := strconv.parse_f32(f[0])
			y, _ := strconv.parse_f32(f[1])
			if x < 0 do x += gfx.size.x
			input.mouse = {x, y}
			input.down, input.pressed, input.clicks = true, true, 1
			frame_build()
		case "scroll":
			dy, _ := strconv.parse_f32(rest)
			input.scroll = {0, -dy}
			frame_build()
		case "expect-focus": // what has the keyboard
			it := focused_item()
			check(n, "focus", it == nil ? "nothing" : fmt.tprintf("%v %s", it.role, it.label), rest, &failed)
		case "expect-item": // role and label of something on screen, then its state
			sb := strings.builder_make(context.temp_allocator)
			found := false
			for it in items {
				s := fmt.tprintf("%v %s%s%s", it.role, it.label, it.on ? " on" : "", it.off ? " off" : "")
				if s == rest do found = true
				fmt.sbprintf(&sb, "%s; ", s)
			}
			check(n, "item", found ? rest : strings.to_string(sb), rest, &failed)
		case "expect-access": // one line of what VoiceOver gets
			sb := strings.builder_make(context.temp_allocator)
			children := intrinsics.objc_send(^NS.Array, test_view(), "accessibilityChildren")
			test_access_tree(children, &sb, 0)
			tree := strings.to_string(sb)
			found := false
			for l in strings.split_lines(tree, context.temp_allocator) do if strings.trim_space(l) == rest do found = true
			check(n, "access", found ? rest : tree, rest, &failed)
		case "expect-rows": // how many VoiceOver is told of, and how many of them it can go to now
			list := (^NS.Object)(access_object(app.pal_mode != .None ? PAL_LIST : strings.has_prefix(rest, "commits ") ? COMMITS : SIDE_LIST))
			got := fmt.tprintf("%d %d", intrinsics.objc_send(int, list, "accessibilityRowCount"), int(intrinsics.objc_send(^NS.Array, list, "accessibilityRows")->count()))
			check(n, "rows", got, strings.trim_prefix(rest, "commits "), &failed)
		case "menu", "expect-menu": // a command of the menu bar, and whether it is enabled
			name, _, want := strings.partition(rest, " ")
			c, _ := reflect.enum_from_name(Command, name)
			ok := command(c, run = cmd == "menu")
			check(n, "menu", ok ? "on" : "off", cmd == "menu" ? "on" : want, &failed)
		case "expect-line": // number and text of a line of the focused text, as VoiceOver reads it
			obj := intrinsics.objc_send(^NS.Object, test_view(), "accessibilityFocusedUIElement")
			l := intrinsics.objc_send(int, obj, "accessibilityInsertionPointLineNumber")
			r := intrinsics.objc_send(NS._NSRange, obj, "accessibilityRangeForLine:", l)
			s := intrinsics.objc_send(^NS.String, obj, "accessibilityStringForRange:", r)
			sel := intrinsics.objc_send(NS._NSRange, obj, "accessibilitySelectedTextRange")
			got := fmt.tprintf("%d %d %d+%d %s", l, r.location, sel.location, sel.length, strings.trim_right_space(s->odinString()))
			check(n, "line", got, rest, &failed)
		case "access-select": // like VoiceOver moves the cursor
			f := strings.fields(rest)
			obj := intrinsics.objc_send(^NS.Object, test_view(), "accessibilityFocusedUIElement")
			intrinsics.objc_send(nil, obj, "setAccessibilitySelectedTextRange:", NS._NSRange{NS.UInteger(parse_uint(f[0])), NS.UInteger(parse_uint(f[1]))})
		case "access-press", "access-focus", "access-open", "access-close", "access-more", "access-less":
			obj: ^NS.Object
			for it in items do if it.label == rest do obj = (^NS.Object)(access_object(it.id, it.role))
			if obj == nil do check(n, cmd, "not there", rest, &failed)
			else do switch cmd {
			case "access-press": intrinsics.objc_send(bool, obj, "accessibilityPerformPress")
			case "access-more": intrinsics.objc_send(bool, obj, "accessibilityPerformIncrement")
			case "access-less": intrinsics.objc_send(bool, obj, "accessibilityPerformDecrement")
			case "access-focus": intrinsics.objc_send(nil, obj, "setAccessibilityFocused:", bool(true))
			case: intrinsics.objc_send(nil, obj, "setAccessibilityDisclosed:", bool(cmd == "access-open"))
			}
			for win.redraw {
				win.redraw = false
				frame_build()
				access_tick()
			}
		case "expect-said": // since the last time this was asked
			access_tick()
			said := strings.join(test_access[:], "; ", context.temp_allocator)
			found := false
			for s in test_access do if s == unescape(rest) do found = true
			check(n, "said", found ? rest : said, rest, &failed)
			clear(&test_access)
		case "case": app.match_case = rest == "on"
		case "theme": theme_set(!strings.has_prefix(rest, "light"), strings.has_suffix(rest, "contrast"))
		case "view": show_view(rest == "git" ? .Git : rest == "search" ? .Search : .Files)
		case "message":
			set_field(&app.commit, unescape(rest))
		case "commit": commit_now()
		case "sync": sync_now()
		case "confirm": test_confirm = rest == "yes"
		case "pick": test_pick = rest
		case "discard": ask_discard(rest == "", rest)
		case "trash": ask_trash(strings.concatenate({app.root, "/", rest}, context.temp_allocator))
		case "rename": open_palette(.Rename, strings.concatenate({app.root, "/", rest}, context.temp_allocator))
		case "restart": // quit and start again with the same folder
			app_shutdown()
			for len(app.tabs) > 0 do close_tab(len(app.tabs) - 1, remember = false)
			clear(&app.expanded)
			for r in app.repos do repo_free(r)
			clear(&app.repos)
			app.git, app.uses, app.seen_tab = &no_repo, 0, nil
			repos_scan()
			session_load()
			follow_tab()
		case "expect-cursor":
			b := active_buffer()
			check(n, "cursor", fmt.tprintf("%d tabs, byte %d", len(app.tabs), b.cursor), rest, &failed)
		case "stage": stage(app.git, {path = rest}, true)
		case "unstage": git_op(app.git, "Unstage", {"reset", "-q", "--", rest})
		case "changes": // open the diff of a changed file
			for c in app.git.status.changes do if c.path == rest do open_change(c, c.y == ' ')
		case "sleep": time.sleep(time.Duration(parse_uint(rest)) * time.Millisecond)
		case "sh":
			out, ok := run(app.root, {"/bin/sh", "-c", rest}, true)
			if !ok {
				failed += 1
				fmt.printfln("FAIL line %d: sh %s\n%s", n, rest, string(out))
			}
			app.disk_files = true
			refresh_git()
		case "wait": settle()
		case "expect": check(n, "text", string(active_buffer().text[:]), unescape(rest), &failed)
		case "expect-sel":
			got := selected_text()
			if b := active_buffer(); b != nil {
				lo, hi := selection(b)
				got = string(b.text[lo:hi])
			} else if d := active_diff(); d != nil {
				lo, hi := diff_selection(d)
				got = string(d.side[d.picked].text[lo:hi])
			}
			check(n, "selection", got, unescape(rest), &failed)
		case "expect-file":
			name, _, want := strings.partition(rest, " ")
			got, _ := os.read_entire_file(strings.concatenate({app.root, "/", name}), context.allocator)
			want, _ = strings.replace_all(want, `\r`, "\r")
			check(n, name, string(got), unescape(want), &failed)
		case "expect-tab": check(n, "tab", len(app.tabs) == 0 ? "none" : base_name(active_buffer() != nil ? active_buffer().path : app.tabs[app.active].diff.path), rest, &failed)
		case "expect-state": check(n, "state", fmt.tprintf("changes=%d ahead=%d hits=%d notice=%s", len(app.git.status.changes), app.git.status.ahead, app.results == nil ? 0 : app.results.hit_count, app.notice), rest, &failed)
		case "expect-repo": check(n, "repo", app.git.path == "" ? "none" : app.git.name, rest, &failed)
		case "expect-message": check(n, "message", string(app.commit.text[:]), rest, &failed)
		case "expect-counts": // of changes, in every repository
			sb := strings.builder_make()
			for r, i in app.repos do fmt.sbprintf(&sb, "%s%s=%d", i > 0 ? " " : "", r.name, change_count(r))
			check(n, "counts", strings.to_string(sb), rest, &failed)
		case "expect-list": // of the palette
			sb := strings.builder_make()
			for p, i in app.pal_items do fmt.sbprintf(&sb, "%s%s", i > 0 ? " " : "", p.label)
			check(n, "list", strings.to_string(sb), rest, &failed)
		case "expect-found": // files with hits
			sb := strings.builder_make()
			for f, i in app.results.hits do fmt.sbprintf(&sb, "%s%s", i > 0 ? " " : "", f.path)
			check(n, "found", strings.to_string(sb), rest, &failed)
		case "expect-splits": check(n, "splits", fmt.tprintf("%.2f %.2f", app.git_split, app.diff_split), rest, &failed)
		case "expect-diff": // l:r pairs, * marks a change
			d := app.tabs[app.active].diff
			sb := strings.builder_make()
			for r, i in d.rows do fmt.sbprintf(&sb, "%s%d:%d%s", i > 0 ? " " : "", r.l, r.r, r.changed ? "*" : "")
			check(n, "diff", strings.to_string(sb), rest, &failed)
		case "bench": // average time to build and render a frame
			settle()
			frame_build()
			t := time.tick_now()
			for _ in 0 ..< 200 do frame_build()
			build := time.duration_milliseconds(time.tick_since(t))/200
			w, h := gfx.px.x, gfx.px.y
			px := make([]u32, w*h)
			t = time.tick_now()
			for _ in 0 ..< 100 do gfx_draw(raw_data(px), w, w, h)
			draw := time.duration_milliseconds(time.tick_since(t))/100
			delete(px)
			fmt.printfln("%s: frame build %.3f ms, %d quads, draw %.2f ms", rest, build, gfx.quad_count, draw)
		case "shot":
			settle()
			screenshot(rest)
		case:
			fatal(fmt.tprintf("line %d: unknown command %s", n, cmd))
		}
		free_all(context.temp_allocator)
	}
	fmt.println(failed == 0 ? "ok" : fmt.tprintf("%d failed", failed))
	os.exit(failed == 0 ? 0 : 1)
}

test_access: [dynamic]string // notifications and announcements

test_view :: proc() -> ^NS.Object { // without a window
	@(static) view: ^NS.Object
	if view == nil do view = (^NS.Object)(ObjC.class_createInstance(make_view_class(), 0))
	return view
}

test_access_tree :: proc(list: ^NS.Array, sb: ^strings.Builder, depth: int) {
	str :: proc(s: ^NS.String) -> string {return s == nil ? "" : s->odinString()}
	if list == nil do return
	for i in 0 ..< int(list->count()) {
		obj := (^NS.Object)(list->objectAtIndex(NS.UInteger(i)))
		role := str(intrinsics.objc_send(^NS.String, obj, "accessibilityRole"))
		for _ in 0 ..< depth do strings.write_string(sb, "  ")
		fmt.sbprintf(sb, "%s %s", role, str(intrinsics.objc_send(^NS.String, obj, "accessibilityLabel")))
		switch role {
		case "AXCheckBox", "AXRadioButton": if intrinsics.objc_send(bool, intrinsics.objc_send(^NS.Object, obj, "accessibilityValue"), "boolValue") do strings.write_string(sb, " on")
		case "AXRow":
			if intrinsics.objc_send(bool, obj, "isAccessibilitySelected") do strings.write_string(sb, " selected")
			if intrinsics.objc_send(bool, obj, "isAccessibilityDisclosed") do strings.write_string(sb, " open")
		case "AXSplitter": fmt.sbprintf(sb, " %d", intrinsics.objc_send(int, intrinsics.objc_send(^NS.Object, obj, "accessibilityValue"), "intValue"))
		case "AXTextArea", "AXTextField": fmt.sbprintf(sb, " %d", intrinsics.objc_send(int, obj, "accessibilityNumberOfCharacters"))
		}
		for a in ([][2]cstring{{"accessibilityPerformPress", "press"}, {"accessibilityPerformShowMenu", "menu"}, {"setAccessibilityDisclosed:", "fold"}, {"setAccessibilitySelectedTextRange:", "select"}, {"accessibilityPerformIncrement", "more"}}) {
			if intrinsics.objc_send(bool, obj, "isAccessibilitySelectorAllowed:", ObjC.sel_registerName(a[0])) do fmt.sbprintf(sb, " +%s", a[1])
		}
		strings.write_string(sb, "\n")
		if intrinsics.objc_send(bool, obj, "isAccessibilitySelectorAllowed:", ObjC.sel_registerName("accessibilityChildren")) do test_access_tree(intrinsics.objc_send(^NS.Array, obj, "accessibilityChildren"), sb, depth + 1)
	}
}

screenshot :: proc(path: string) {
	NS.scoped_autoreleasepool()
	w, h := gfx.px.x, gfx.px.y
	px := make([]u32, w*h)
	defer delete(px)
	gfx_draw(raw_data(px), w, w, h)
	rgb := make([][3]u8, w*h)
	defer delete(rgb)
	for p, i in px do rgb[i] = {u8(p >> 16), u8(p >> 8), u8(p)}
	// image.pixels_to_image does not compile in this Odin nightly
	raw := runtime.Raw_Dynamic_Array{raw_data(rgb), len(rgb)*3, len(rgb)*3, runtime.nil_allocator()}
	img := image.Image{width = w, height = h, channels = 3, depth = 8}
	img.pixels = transmute([dynamic]u8)raw
	if err := png.save_to_file(path, &img); err != nil do fmt.println("screenshot failed:", err)
}
