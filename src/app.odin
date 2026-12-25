package slab

// Application state, commands and keyboard shortcuts.

import "core:fmt"
import "core:math"
import "core:mem/virtual"
import "core:os"
import "core:slice"
import "core:strings"
import "core:sync"
import "core:sys/posix"
import "core:time"
import FS "core:sys/darwin/FSEvents"

AUTOSAVE_DELAY :: time.Second
FETCH_EVERY :: 3 * time.Minute

Tab :: struct {
	buf:     ^Buffer, // one of the two is set
	diff:    ^Diff,
	preview: bool, // replaced by the next file opened with a single click
}
View :: enum {Files, Search, Git}
Focus :: enum {Editor, Find, Replace, Search, Search_With, Commit, Palette, List, Control} // the rows of the sidebar, or the button app.control
Palette :: enum {None, Files, Branches, Repos, New_File, New_Folder, Rename}
Pal_Item :: struct {
	label: string,
	score: int,
	all:   bool, // a file of another repository, the label starts with its name
	repo:  ^Repo,
	create: bool, // a branch that is not there yet
}
Menu :: enum {None, Tree, Tab, Change, File, Commit}
Ask :: enum {None, Discard, Discard_All, Trash, Replace_All, Stage, Abort}

app: struct {
	root:         string, // folder shown
	repos:        [dynamic]^Repo,
	git:          ^Repo, // the current one, never nil
	multi:        bool, // the folder is not a repository but holds some
	uses:         int, // counts switches, for the order of the list
	seen_tab:     rawptr, // the tab whose repository was last made current
	state_dir:    string,
	tabs:         [dynamic]Tab,
	active:       int,
	tab_scroll:   f32,
	tab_reveal:   bool,
	closed:       [dynamic]string,
	view:         View,
	side_w:       f32,
	nudge:        f32, // how far the keyboard moves the divider that has the focus
	side_hidden:  bool,
	git_split:    f32, // share of the git panel for the changes above the graph; 0 fits the list
	diff_split:   f32, // share of a diff for the old side; 0 is half
	diff_as:      enum {Fit, Halves, Stacked}, // Fit is halves when there is room for them
	focus:        Focus,
	caret:        Rect, // of the focused text, for input methods
	by_key:       bool, // the last thing used was the keyboard and not the mouse
	control:      u64, // focused button, see items.odin
	control_at:   Rect,
	control_row:  bool, // it is on a row of the sidebar
	tip:          u64, // the item the mouse rests on, since when, and whether it was clicked
	tip_from:     time.Tick,
	tip_done:     bool,
	row:          [View]int, // keyboard cursor in the lists of the sidebar
	row_reveal:   bool,
	rows:         int, // how many the current view has
	zoom:         f32,

	find, replace, search, search_with, commit, pal: Buffer, // text fields
	find_open:    bool,
	match_case:   bool,
	pal_mode:     Palette,
	pal_path:     string, // folder or file the prompt is about
	pal_items:    [dynamic]Pal_Item,
	pal_sel:      int,
	pal_scroll:   f32,
	pal_dirty:    bool,
	pal_back:     Focus, // what had the keyboard before

	expanded:     map[string]bool,
	tree:         [dynamic]Tree_Row,
	tree_arena:   virtual.Arena,
	tree_scroll:  f32,
	tree_reveal:  string, // path to scroll to

	files, branches, results, blame: ^Job,
	all_files:    ^Job, // of every repository, for when the current one has no match
	all_loading:  bool,
	search_all:   bool, // not just the current repository
	op_running:   string,
	leave:        bool, // the last key was esc in the text
	git_scroll, log_scroll, search_scroll: f32,
	git_list_h:   f32,
	git_reveal:   bool, // scroll to the current repository in the list of changes
	searching:    bool,
	search_due:   time.Tick,
	blame_due:    time.Tick,
	blame_key:    [2]int, // buffer address and line the blame is for
	stream:       FS.EventStreamRef,
	disk_files:   bool,

	drag:         rawptr, // what the mouse holds: a scroll value, a buffer, a split, or the sidebar edge
	drag_from:    f32,
	menu:         Menu,
	ask:          Ask,
	target:       string, // path the menu or question is about, or a commit
	picked:       struct {repo: ^Repo, at: int, staged: bool}, // the change on the current row of source control
	log_row:      int, // the first row of the commits in that list
	no_message:   bool, // a commit was asked for without one
	notice:       string,
	notice_until: time.Tick, // zero stays until it is closed
	notice_bad:   bool, // something failed
	notice_shown: int, // bytes. The rest is what git said, for Copy
	notice_copied: bool,
	notice_new:    bool, // VoiceOver says it, also when it is the same as the last one
}

test_clipboard: string

app_init :: proc(target: string) {
	app.state_dir = strings.concatenate({os.get_env("HOME", context.temp_allocator), "/Library/Application Support/slab"})
	if d := os.get_env("SLAB_STATE", context.temp_allocator); d != "" do app.state_dir = strings.clone(d)
	app.side_w = SIDE_W
	app.git = &no_repo
	for f in ([]^Buffer{&app.find, &app.replace, &app.search, &app.search_with, &app.commit, &app.pal}) {
		buffer_init(f)
		f.single = f != &app.commit
	}
	_ = virtual.arena_init_growing(&app.tree_arena, 256*1024)

	path := ""
	if target != "" do path = real_path(target)
	else if last, err := os.read_entire_file(session_path("last"), context.temp_allocator); err == nil do path = string(last)
	file := ""
	if path != "" && !os.is_dir(path) {
		file = path
		path = find_repo(path)
	}
	if path != "" && os.is_dir(path) do set_root(path)
	if file != "" do open_file(file)
	if app.zoom == 0 do app.zoom = 1
}

real_path :: proc(path: string) -> string {
	c := posix.realpath(strings.clone_to_cstring(path, context.temp_allocator))
	if c == nil do return path
	defer posix.free(rawptr(c))
	return strings.clone(string(c), context.temp_allocator)
}

find_repo :: proc(path: string) -> string { // the closest folder with a .git
	for dir := path; dir != ""; dir = dir_name(dir) {
		if os.exists(strings.concatenate({dir, "/.git"}, context.temp_allocator)) do return dir
	}
	return ""
}

set_root :: proc(path: string) {
	path := real_path(path)
	if app.root != "" do session_save()
	for len(app.tabs) > 0 do if !close_tab(0, remember = false) do return
	for k in app.expanded do delete(k)
	clear(&app.expanded)
	for j in ([]^^Job{&app.files, &app.all_files, &app.branches, &app.results, &app.blame}) {
		job_free(j^)
		j^ = nil
	}
	app.all_loading, app.search_all = false, false
	sync.atomic_add(&jobs.search_gen, 1) // a search still running belongs to the old folder
	app.searching = false
	for r in app.repos do repo_free(r)
	clear(&app.repos)
	app.git = &no_repo
	app.uses, app.seen_tab = 0, nil
	delete(app.root)
	app.root = strings.clone(path)
	app.tree_scroll, app.git_scroll, app.log_scroll, app.search_scroll = 0, 0, 0, 0
	repos_scan()
	session_load()
	follow_tab()
	tree_build()
	repos_pump()
	watch_start()
	win.redraw = true
}

open_path :: proc(path: string) {
	if os.is_dir(path) do set_root(path)
	else do open_file(path)
}

active_buffer :: proc() -> ^Buffer {
	return app.active < len(app.tabs) ? app.tabs[app.active].buf : nil
}

active_diff :: proc() -> ^Diff {
	return app.active < len(app.tabs) ? app.tabs[app.active].diff : nil
}

open_file :: proc(path: string, preview := false) -> ^Buffer {
	app.focus = .Editor
	app.tab_reveal = true
	app.seen_tab = nil
	for t, i in app.tabs do if t.buf != nil && t.buf.path == path {
		app.active = i
		if !preview do app.tabs[i].preview = false
		return t.buf
	}
	b, err := buffer_open(path)
	if b == nil {
		rel := under(path, app.root) ? path[len(app.root) + 1:] : path
		notify(fmt.tprintf("Could not open %s: %s", rel, error_text(err)), bad = true)
		return nil
	}
	add_tab({buf = b, preview = preview})
	return b
}

add_tab :: proc(t: Tab) {
	app.seen_tab = nil
	app.focus = .Editor
	app.tab_reveal = true
	if t.preview do for old, i in app.tabs do if old.preview && !(old.buf != nil && old.buf.dirty) {
		tab_free(old)
		app.tabs[i] = t
		app.active = i
		return
	}
	at := min(app.active + 1, len(app.tabs))
	inject_at(&app.tabs, at, t)
	app.active = at
}

tab_free :: proc(t: Tab) {
	if t.buf != nil do buffer_free(t.buf)
	if t.diff != nil do diff_free(t.diff)
	app.drag = nil
	app.blame_key = {}
}

close_tab :: proc(i: int, remember := true) -> bool {
	if i >= len(app.tabs) do return true
	t := app.tabs[i]
	if t.buf != nil && t.buf.dirty {
		buffer_save(t.buf)
		if t.buf.dirty { // changed on disk or not writable: the banner explains
			app.active = i
			win.redraw = true
			return false
		}
	}
	if t.buf != nil && remember do append(&app.closed, strings.clone(t.buf.path))
	tab_free(t)
	ordered_remove(&app.tabs, i)
	if app.active > i || app.active >= len(app.tabs) do app.active = max(app.active - 1, 0)
	app.focus = .Editor
	app.tab_reveal = true
	return true
}

open_diff :: proc(rel, old, label, left, right: string, preview := true) {
	key := fmt.tprintf("%s|%s|%s|%s", app.git.path, left, right, rel)
	app.seen_tab = nil
	for t, i in app.tabs do if t.diff != nil && t.diff.key == key {
		app.active = i
		app.tab_reveal = true
		app.focus = .Editor
		return
	}
	d := new(Diff)
	d.repo = strings.clone(app.git.path)
	d.path = strings.concatenate({app.git.path, "/", rel})
	d.label = strings.clone(label)
	d.key = strings.clone(key)
	d.lang = lang_from_path(rel)
	d.args = {strings.clone(left), strings.clone(right)}
	add_tab({diff = d, preview = preview})
	load_diff(d)
}

open_change :: proc(c: Change, staged: bool) {
	if r := repo_find(strings.concatenate({app.git.path, "/", strings.trim_suffix(c.path, "/")}, context.temp_allocator)); r != nil {
		set_repo(r) // one inside this one, whose own changes say more
		return
	}
	if strings.has_suffix(c.path, "/") do return
	old := c.old != "" ? c.old : c.path
	if is_conflict(c) {
		path := strings.concatenate({app.git.path, "/", c.path}, context.temp_allocator)
		if os.exists(path) { // at the first place to look at
			open_file(path)
			if b := active_buffer(); b != nil && b.path == path do for l in 0 ..< len(b.lines) do if is_marker(line_string(b, l)) {
				go_to(b, l, 0, 0)
				break
			}
		}
		if one_sided(c) { // nothing in the file tells; for git a rebase puts your commits on the other side
			ours := app.git.status.joining != .Rebase
			said, then: string
			switch {
			case c.x == c.y: said, then = "Both sides renamed or deleted %s.", "Stage it, then keep the file with the name you want."
			case c.x == 'D' || c.y == 'D': said = (c.x == 'D') == ours ? "You deleted %s and the other side changed it." : "The other side deleted %s and you changed it."
			case: said = (c.x == 'A') == ours ? "Only your side has a file named %s." : "Only the other side has a file named %s."
			}
			notify(fmt.tprintf("%s\n%s", fmt.tprintf(said, c.path), then != "" ? then : "Stage it to keep it, or delete it and stage that."), stay = true)
		}
	} else if staged {
		open_diff(c.path, old, "Index", c.x == 'A' ? "-" : fmt.tprintf("HEAD:%s", old), c.x == 'D' ? "-" : fmt.tprintf(":%s", c.path))
	} else {
		open_diff(c.path, old, "Working Tree", c.x == '?' ? "-" : fmt.tprintf(":%s", c.path), c.y == 'D' ? "-" : "")
	}
}

open_commit_file :: proc(c: ^Commit, f: Change) {
	old := f.old != "" ? f.old : f.path
	open_diff(f.path, old, short_hash(c.hash), f.x == 'A' ? "-" : fmt.tprintf("%s^:%s", c.hash, old), f.x == 'D' ? "-" : fmt.tprintf("%s:%s", c.hash, f.path))
}

go_to :: proc(b: ^Buffer, line, col, length: int) {
	l := clamp(line, 0, len(b.lines) - 1)
	b.anchor = snap(b, min(b.lines[l] + col, line_end(b, l)))
	b.cursor = snap(b, b.anchor + length)
	b.goal = -1
	b.reveal = true
}

notify :: proc(s: string, bad := false, stay := false, more := "") { // a failure stays too
	delete(app.notice)
	app.notice = more == "" ? strings.clone(s) : strings.concatenate({s, "\n\n", more})
	app.notice_shown = len(s)
	app.notice_bad = bad
	app.notice_copied = false
	app.notice_new = true
	app.notice_until = {}
	if !bad && !stay do app.notice_until = time.tick_add(time.tick_now(), 8 * time.Second)
	win.redraw = true
}

save_all :: proc() {
	for t in app.tabs do if t.buf != nil && t.buf.dirty && !t.buf.conflict do buffer_save(t.buf)
}

on_activate :: proc() {
	app.disk_files = true
	refresh_git(app.git) // the others are watched, checking them all each time would cost too much
}

// Runs once per loop turn, after events and before drawing.
app_tick :: proc() {
	// finished jobs
	done: [dynamic]^Job
	done.allocator = context.temp_allocator
	sync.lock(&jobs.mutex)
	append(&done, ..jobs.done[:])
	clear(&jobs.done)
	sync.unlock(&jobs.mutex)
	for j in done do job_finished(j)

	if app.disk_files {
		app.disk_files = false
		for t in app.tabs do if t.buf != nil do buffer_reload(t.buf)
		repos_scan()
		tree_build()
		job_free(app.files)
		job_free(app.all_files)
		app.files, app.all_files = nil, nil
		if app.pal_mode == .Files do load_files()
		win.redraw = true
	}
	follow_tab()
	repos_pump()

	now := time.tick_now()
	due :: proc(at, now: time.Tick) -> bool {return at != {} && time.tick_diff(at, now) >= 0}

	// autosave a second after the last edit of each buffer
	for t in app.tabs do if b := t.buf; b != nil && b.dirty && !b.conflict {
		left := AUTOSAVE_DELAY - time.tick_diff(b.last_edit, now)
		if left <= 0 {
			buffer_save(b)
			win.redraw = true
			if win.headless do disk_changed(b.path)
		} else do wake_in(left)
	}
	if due(app.search_due, now) do start_search()
	else if app.search_due != {} do wake_in(time.tick_diff(now, app.search_due))

	if app.notice != "" {
		if due(app.notice_until, now) {
			delete(app.notice)
			app.notice = ""
			win.redraw = true
		} else if app.notice_until != {} do wake_in(time.tick_diff(now, app.notice_until))
	}

	// blame the line the cursor rests on
	if b := active_buffer(); b != nil && !b.dirty && !b.binary {
		key := [2]int{int(uintptr(b)), line_at(b, b.cursor) + 1}
		if key != app.blame_key {
			app.blame_key = key
			app.blame_due = time.tick_add(now, 300 * time.Millisecond)
			job_free(app.blame)
			app.blame = nil
			wake_in(300 * time.Millisecond)
		} else if due(app.blame_due, now) {
			app.blame_due = {}
			m := mark_of(b.path)
			if r := repo_of(b.path); r != nil && m != 'U' && m != '!' {
				j := job_make(.Blame, r.path)
				j.n = key[1]
				j.text = strings.clone(b.path, virtual.arena_allocator(&j.arena))
				job_start(j)
			}
		} else if app.blame_due != {} do wake_in(time.tick_diff(now, app.blame_due))
	} else if b != nil && b.dirty {
		app.blame_key = {}
		job_free(app.blame)
		app.blame = nil
	}

	if app.git.status != nil && app.git.status.upstream != "" && !win.headless {
		if app.git.last_fetch == {} || time.tick_diff(app.git.last_fetch, now) >= FETCH_EVERY {
			if app.op_running == "" {
				app.git.last_fetch = now
				git_op(app.git, "Fetch", {"fetch", "--quiet"})
			}
		}
		if app.git.last_fetch != {} do wake_in(max(FETCH_EVERY - time.tick_diff(app.git.last_fetch, now), time.Second))
	}

	// native menus and questions run their own event loop, so they wait until the frame is done
	menu, ask := app.menu, app.ask
	app.menu, app.ask = .None, .None
	if menu != .None do context_menu(menu, strings.clone(menu == .Tab ? active_path() : app.target, context.temp_allocator))
	switch ask {
	case .None:
	case .Trash: ask_trash(app.target)
	case .Replace_All: ask_replace_all()
	case .Stage: ask_stage(app.target)
	case .Abort: ask_abort()
	case .Discard, .Discard_All: ask_discard(ask == .Discard_All, app.target)
	}
}

disk_changed :: proc(path: string) { // by us: the watcher will notice too, but later
	app.disk_files = true
	if r := repo_of(path); r != nil do r.stale = true
}

ask_trash :: proc(path: string) {
	win.redraw = true
	if !confirm(fmt.tprintf("Move “%s” to the Trash?", base_name(path)), "You can restore it from the Trash.", "Move to Trash") do return
	if !move_to_trash(path) {
		notify(fmt.tprintf("Could not move %s to the Trash", base_name(path)), bad = true)
		return
	}
	for i := len(app.tabs) - 1; i >= 0; i -= 1 {
		if b := app.tabs[i].buf; b != nil && (b.path == path || strings.has_prefix(b.path, strings.concatenate({path, "/"}, context.temp_allocator))) {
			b.dirty = false
			close_tab(i, remember = false)
		}
	}
	disk_changed(path)
}

ask_discard :: proc(all: bool, path: string) {
	win.redraw = true
	if app.git.status == nil do return
	restore := make([dynamic]string, context.temp_allocator)
	trash := make([dynamic]string, context.temp_allocator)
	append(&restore, "restore", "--worktree", "--")
	inner := false
	for c in app.git.status.changes do if (all || c.path == path) && !is_conflict(c) {
		if strings.has_suffix(c.path, "/") { // a repository of its own, with work that is nowhere else
			inner = true
			continue
		}
		if c.x == '?' do append(&trash, strings.concatenate({app.git.path, "/", c.path}, context.temp_allocator))
		else if c.y != ' ' do append(&restore, strings.clone(c.path, context.temp_allocator))
	}
	n := len(trash) + len(restore) - 3
	if n == 0 {
		if inner do notify("Nothing was discarded. This is a repository of its own.")
		return
	}
	title := n == 1 ? fmt.tprintf("Discard the changes in “%s”?", base_name(len(trash) == 1 ? trash[0] : restore[3])) : fmt.tprintf("Discard the changes in %d files?", n)
	detail := len(restore) == 3 ? "Untracked files are moved to the Trash." : len(trash) > 0 ? "Edits to tracked files are lost for good. Untracked files are moved to the Trash." : "This cannot be undone."
	if app.multi do detail = fmt.tprintf("In %s. %s", app.git.name, detail)
	if !confirm(title, detail, "Discard", lost = len(restore) > 3) || git_busy() do return
	save_all()
	for t in trash do if !move_to_trash(t) do notify(fmt.tprintf("Could not move %s to the Trash", base_name(t)), bad = true)
	if len(restore) > 3 do git_op(app.git, "Discard", restore[:])
	disk_changed(app.git.path)
}

// Git takes a file in conflict as resolved once it is staged, also when nobody touched it.
ask_stage :: proc(path: string) {
	win.redraw = true
	if app.git.status == nil do return
	save_all()
	path := strings.clone(path, context.temp_allocator)
	marked := make([dynamic]string, context.temp_allocator)
	for c in app.git.status.changes do if is_conflict(c) && (path == "" || path == c.path) {
		data, _ := os.read_entire_file(strings.concatenate({app.git.path, "/", c.path}, context.temp_allocator), context.temp_allocator)
		text := string(data)
		for l in strings.split_lines_iterator(&text) do if strings.has_prefix(l, "<<<<<<< ") || strings.has_prefix(l, ">>>>>>> ") {
			append(&marked, strings.clone(c.path, context.temp_allocator))
			break
		}
	}
	if n := len(marked); n > 0 {
		title := n == 1 ? fmt.tprintf("“%s” still has conflict markers. Stage it anyway?", base_name(marked[0])) : fmt.tprintf("%d files still have conflict markers. Stage them anyway?", n)
		if !confirm(title, "Both versions and the lines with <<<<<<< and >>>>>>> would be committed.", "Stage Anyway") do return
	}
	if path == "" do git_op(app.git, "Stage", {"add", "-A"})
	else do git_op(app.git, "Stage", {"add", "-A", "--", path})
}

ask_abort :: proc() {
	win.redraw = true
	if app.git.status == nil || app.git.status.joining == .No do return
	merge := app.git.status.joining == .Merge
	name := merge ? "Abort Merge" : "Abort Rebase"
	if !confirm(merge ? "Abort the merge?" : "Abort the rebase?", "What you resolved so far is lost. Your commits stay as they were before.", name, lost = true) || git_busy() do return
	save_all()
	git_op(app.git, name, {merge ? "merge" : "rebase", "--abort"})
}

ask_replace_all :: proc() {
	if !can_replace() do return
	j := app.results
	with := string(app.search_with.text[:])
	files := len(j.hits)
	count := j.hit_count >= MAX_HITS ? fmt.tprintf("all matches (more than %d)", MAX_HITS) : fmt.tprintf("%d match%s in %d file%s", j.hit_count, j.hit_count == 1 ? "" : "es", files, files == 1 ? "" : "s")
	title := with == "" ? fmt.tprintf("Delete %s of “%s”?", count, j.text) : fmt.tprintf("Replace %s of “%s” with “%s”?", count, j.text, with)
	where_ := ""
	if len(j.names) > 0 {
		names := make([dynamic]string, context.temp_allocator)
		if j.hit_count >= MAX_HITS do for r in app.repos do append(&names, r.name)
		else do for f in j.hits {
			r := repo_of(strings.concatenate({j.repo, "/", f.path}, context.temp_allocator))
			name := r == nil ? base_name(j.repo) : r.name
			if !slice.contains(names[:], name) do append(&names, name)
		}
		if len(names) == 1 do where_ = fmt.tprintf("In %s. ", names[0])
		else if len(names) <= 8 do where_ = fmt.tprintf("In %d repositories: %s. ", len(names), strings.join(names[:], ", ", context.temp_allocator))
		else do where_ = fmt.tprintf("In %d repositories, such as %s. ", len(names), strings.join(names[:5], ", ", context.temp_allocator))
	} else if app.multi do where_ = fmt.tprintf("In %s. ", base_name(j.repo))
	detail := strings.concatenate({where_, "Only files open in a tab can be undone with ⌘Z."}, context.temp_allocator)
	if confirm(title, detail, with == "" ? "Delete" : "Replace", lost = true) do replace_in_files()
	win.redraw = true
}

reveal_in_finder :: proc(path: string) {
	run("/", {"/usr/bin/open", "-R", path}, env = nil)
}

// The menu of a row or a tab. target is its path, or the commit.
context_menu :: proc(menu: Menu, target: string) {
	win.redraw = true
	names := make([dynamic]string, context.temp_allocator)
	inside := target != app.root && under(target, app.root)
	there := menu != .Commit && os.exists(target)
	switch menu {
	case .None:
	case .Tree: append(&names, "New File…", "New Folder…", "")
	case .Tab: append(&names, "Close", "Close Others", "Close All", "")
	case .Commit: append(&names, "Copy Hash")
	case .File: if there do append(&names, "Open File", "")
	case .Change:
		if there && !os.is_dir(target) do append(&names, "Open File", "")
		_, c := current_change()
		append(&names, app.picked.staged ? "Unstage" : "Stage")
		if !app.picked.staged && !is_conflict(c) do append(&names, "Discard Changes…")
		append(&names, "")
	}
	if there do append(&names, "Reveal in Finder")
	if menu != .Commit do append(&names, "Copy Path")
	if menu != .Commit && inside do append(&names, "Copy Relative Path")
	if menu == .Tree && inside do append(&names, "", "Rename…", "Move to Trash…")
	i := popup_menu(names[:])
	if i < 0 do return
	folder := os.is_dir(target) ? target : dir_name(target)
	switch names[i] {
	case "New File…": open_palette(.New_File, folder)
	case "New Folder…": open_palette(.New_Folder, folder)
	case "Close": close_tab(app.active)
	case "Close Others": command(.Close_Others)
	case "Close All": command(.Close_All)
	case "Copy Hash": clipboard_set(target)
	case "Open File": open_file(target)
	case "Stage": command(.Stage)
	case "Unstage": command(.Unstage)
	case "Discard Changes…": command(.Discard)
	case "Reveal in Finder": reveal_in_finder(target)
	case "Copy Path": clipboard_set(target)
	case "Copy Relative Path":
		r := app.multi ? repo_of(target) : nil
		clipboard_set(target[len(r != nil && target != r.path ? r.path : app.root) + 1:])
	case "Rename…": open_palette(.Rename, target)
	case "Move to Trash…": ask_trash(target)
	}
}

active_path :: proc() -> string { // of the open file or diff
	if app.active >= len(app.tabs) do return ""
	t := app.tabs[app.active]
	return t.buf != nil ? t.buf.path : t.diff.path
}

// Saves everything. Returns false when the user wants to stay.
app_shutdown :: proc() -> bool {
	for sync.atomic_load(&jobs.writing) do time.sleep(time.Millisecond)
	save_all()
	for t in app.tabs do if b := t.buf; b != nil && b.dirty {
		if !confirm(fmt.tprintf("“%s” is not saved", base_name(b.path)), b.conflict ? "It also changed on disk. Overwrite it with your version?" : "The file could not be written. Quit and lose the edits?", b.conflict ? "Overwrite" : "Quit", lost = true) do return false
		if b.conflict do buffer_save(b, force = true)
	}
	if app.root != "" do session_save()
	_ = os.write_entire_file(session_path("size"), transmute([]u8)fmt.tprintf("%d %d", int(f32(gfx.px.x)/gfx.backing), int(f32(gfx.px.y)/gfx.backing)))
	return true
}

// --- palette

load_files :: proc(all := false) {
	if app.root == "" do return
	j := job_make(.Files, all ? app.root : base_dir())
	if all {
		j.names = repo_names(virtual.arena_allocator(&j.arena))
		app.all_loading = true
	}
	job_start(j)
}

open_palette :: proc(mode: Palette, path := "", initial := "") {
	if app.pal_mode == .None do app.pal_back = app.focus
	app.pal_mode = mode
	app.focus = .Palette
	app.pal_sel, app.pal_scroll = 0, 0
	app.pal_dirty = true
	if mode == .Repos do app.pal_sel = 1 // the one before the current one
	delete(app.pal_path)
	app.pal_path = strings.clone(path)
	set_field(&app.pal, initial)
	#partial switch mode {
	case .Files:
		app.pal.anchor = app.pal.cursor
		if app.files == nil do load_files()
	case .Branches: job_start(job_make(.Branches, app.git.path))
	case .Rename:
		name := base_name(path)
		set_field(&app.pal, name)
		if dot := strings.last_index_byte(name, '.'); dot > 0 do app.pal.cursor = dot // select the name, not the extension
	}
}

close_palette :: proc() {
	app.pal_mode = .None
	app.focus = app.pal_back
}

// Subsequence match. Higher is better, -1 is no match. needle is lowercase.
fuzzy :: proc(needle, path: string) -> int {
	name := strings.last_index_byte(path, '/') + 1
	try :: proc(needle, s: string) -> int {
		score, k, run := 0, 0, 0
		for i in 0 ..< len(s) {
			if k == len(needle) do break
			if lower(s[i]) != needle[k] {
				run = 0
				continue
			}
			run += 1
			score += 4 + run*4
			if i == 0 || strings.contains_rune("/_-. ", rune(s[i - 1])) || s[i] <= 'Z' && s[i] >= 'A' && s[i - 1] >= 'a' do score += 12
			k += 1
		}
		return k == len(needle) ? score : -1
	}
	score := try(needle, path[name:])
	if score >= 0 do return score + 1000 - (len(path) - name)
	score = try(needle, path)
	return score < 0 ? -1 : score*2 + 200 - min(len(path), 190)
}

palette_update :: proc() {
	app.pal_dirty = false
	clear(&app.pal_items)
	if app.pal_mode == .Repos {
		needle := strings.to_lower(strings.trim_space(string(app.pal.text[:])), context.temp_allocator)
		for r in repos_by_use() {
			score := needle == "" ? 0 : fuzzy(needle, r.name)
			if score >= 0 do append(&app.pal_items, Pal_Item{label = r.name, score = score, repo = r})
		}
		slice.stable_sort_by(app.pal_items[:], proc(a, b: Pal_Item) -> bool {return a.score > b.score})
		app.pal_sel = clamp(app.pal_sel, 0, max(len(app.pal_items) - 1, 0))
		return
	}
	list := app.pal_mode == .Files ? app.files : app.pal_mode == .Branches ? app.branches : nil
	if list == nil do return
	needle, _ := strings.remove_all(strings.to_lower(string(app.pal.text[:]), context.temp_allocator), " ", context.temp_allocator)
	if strings.has_prefix(needle, ":") do return
	if app.pal_mode == .Branches && app.git.status != nil && needle == "" do append(&app.pal_items, Pal_Item{label = app.git.status.branch, score = 2000})
	if app.pal_mode == .Files && needle == "" { // open tabs first
		for t in app.tabs do if t.buf != nil && under(t.buf.path, base_dir()) {
			p := t.buf.path[len(base_dir()) + 1:]
			append(&app.pal_items, Pal_Item{label = p, score = 2000})
		}
	}
	tabs := len(app.pal_items)
	for f in list.files {
		score := needle == "" ? 0 : fuzzy(needle, f)
		if tabs > 0 do for t in app.pal_items[:tabs] do if t.label == f do score = -1
		if score >= 0 do append(&app.pal_items, Pal_Item{label = f, score = score})
	}
	if app.multi && needle != "" && len(app.pal_items) == 0 { // not here, so look in the other repositories
		if app.all_files == nil && !app.all_loading do load_files(all = true)
		if app.all_files != nil do for f in app.all_files.files {
			score := fuzzy(needle, f)
			if score >= 0 do append(&app.pal_items, Pal_Item{label = f, score = score, all = true})
		}
	}
	if needle != "" do slice.stable_sort_by(app.pal_items[:], proc(a, b: Pal_Item) -> bool {return a.score > b.score})
	if len(app.pal_items) > 200 do resize(&app.pal_items, 200)
	if name := strings.trim_space(string(app.pal.text[:])); app.pal_mode == .Branches && name != "" {
		taken := false
		for f in list.files do if f == name do taken = true
		if !taken do append(&app.pal_items, Pal_Item{label = strings.clone(name, virtual.arena_allocator(&list.arena)), create = true})
	}
	app.pal_sel = clamp(app.pal_sel, 0, max(len(app.pal_items) - 1, 0))
}

palette_accept :: proc() {
	if app.pal_dirty do palette_update()
	s := strings.trim_space(strings.clone(string(app.pal.text[:]), context.temp_allocator))
	mode := app.pal_mode
	path := strings.clone(app.pal_path, context.temp_allocator)
	close_palette()
	switch mode {
	case .None:
	case .Files:
		if strings.has_prefix(s, ":") {
			if b := active_buffer(); b != nil && len(s) > 1 do go_to(b, parse_uint(s[1:]) - 1, 0, 0)
		} else if app.pal_sel < len(app.pal_items) {
			item := app.pal_items[app.pal_sel]
			open_file(strings.concatenate({item.all ? app.root : base_dir(), "/", item.label}, context.temp_allocator))
		}
	case .Repos:
		if app.pal_sel < len(app.pal_items) {
			r := app.pal_items[app.pal_sel].repo
			set_repo(r)
			if r.path != app.root && !app.expanded[r.path] do app.expanded[strings.clone(r.path)] = true
			tree_build()
			tree_reveal(r.path)
		}
	case .Branches:
		if app.pal_sel < len(app.pal_items) {
			item := app.pal_items[app.pal_sel]
			remote := strings.has_prefix(item.label, "origin/")
			if item.create do git_op(app.git, "Create Branch", {"switch", "-c", item.label})
			else if app.git.status == nil || item.label != app.git.status.branch {
				save_all()
				git_op(app.git, "Switch", {"switch", remote ? item.label[7:] : item.label})
			}
		}
	case .New_File, .New_Folder, .Rename:
		if s == "" do return
		dir := mode == .Rename ? dir_name(path) : path
		to := strings.concatenate({dir, "/", s}, context.temp_allocator)
		if to == path do return
		// A case-only rename finds the file itself, which is fine.
		if os.exists(to) && !(mode == .Rename && strings.equal_fold(to, path)) {
			notify(fmt.tprintf("%s already exists", s), bad = true)
			return
		}
		made := os.make_directory_all(mode == .New_Folder ? to : dir_name(to))
		#partial switch mode {
		case .New_Folder:
			if made != nil && !os.is_dir(to) {
				notify(fmt.tprintf("Could not create %s: %s", s, error_text(made)), bad = true)
				return
			}
		case .New_File:
			if err := os.write_entire_file(to, []u8{}); err != nil {
				notify(fmt.tprintf("Could not create %s: %s", s, error_text(err)), bad = true)
				return
			}
			open_file(to)
		case .Rename:
			save_all()
			if err := os.rename(path, to); err != nil {
				notify(fmt.tprintf("Could not rename %s: %s", base_name(path), error_text(err)), bad = true)
				return
			}
			under := strings.concatenate({path, "/"}, context.temp_allocator)
			for t in app.tabs do if b := t.buf; b != nil && (b.path == path || strings.has_prefix(b.path, under)) {
				moved := strings.concatenate({to, b.path[len(path):]})
				delete(b.path)
				b.path = moved
			}
		}
		tree_build()
		tree_reveal(to)
		disk_changed(path)
		disk_changed(to)
	}
}

// --- find

// Writes everything from the first to the last match, with the matches replaced. The rest of the text stays as it is.
replace_matches :: proc(sb: ^strings.Builder, text: []u8, needle, with: string, match_case: bool) -> (first, end, n: int) {
	for at := find_next(text, needle, 0, match_case); at >= 0; at = find_next(text, needle, end, match_case) {
		if n == 0 do first = at
		else do strings.write_bytes(sb, text[end:at])
		strings.write_string(sb, with)
		end = at + len(needle)
		n += 1
	}
	return
}

find_step :: proc(dir: int) {
	b := active_buffer()
	needle := string(app.find.text[:])
	if needle == "" do return
	if !app.match_case do needle = strings.to_lower(needle, context.temp_allocator)
	if d := active_diff(); d != nil {
		hits, before, after := diff_find(d, needle)
		if len(hits) == 0 do return
		hit := hits[dir > 0 ? after % len(hits) : (before + len(hits) - 1) % len(hits)]
		d.picked = hit.side
		d.anchor, d.cursor = hit.at, hit.at + len(needle)
		d.follow = true
		diff_tell(d)
		return
	}
	if b == nil do return
	lo, hi := selection(b)
	at := -1
	if dir > 0 {
		at = find_next(b.text[:], needle, hi, app.match_case)
		if at < 0 do at = find_next(b.text[:], needle, 0, app.match_case)
	} else {
		last := -1
		for i := find_next(b.text[:], needle, 0, app.match_case); i >= 0; i = find_next(b.text[:], needle, i + len(needle), app.match_case) {
			if i < lo do at = i
			last = i
		}
		if at < 0 do at = last
	}
	if at < 0 do return
	b.anchor, b.cursor = at, at + len(needle)
	b.reveal = true
}

find_live :: proc() { // while typing: stay on the current match when it still fits
	if b := active_buffer(); b != nil {
		b.cursor, _ = selection(b)
		b.anchor = b.cursor
	} else if d := active_diff(); d != nil {
		d.cursor, _ = diff_selection(d)
		d.anchor = d.cursor
	}
	find_step(1)
}

replace_one :: proc(all: bool) {
	b := active_buffer()
	needle := string(app.find.text[:])
	if b == nil || b.binary || needle == "" do return
	if !app.match_case do needle = strings.to_lower(needle, context.temp_allocator)
	with := string(app.replace.text[:])
	if !all {
		lo, hi := selection(b)
		if hi - lo == len(needle) && find_next(b.text[:hi], needle, lo, app.match_case) == lo {
			b.group += 1
			edit(b, lo, hi, with)
			b.group += 1
		}
		find_step(1)
		return
	}
	sb := strings.builder_make(context.temp_allocator)
	first, end, n := replace_matches(&sb, b.text[:], needle, with, app.match_case)
	if n == 0 do return
	b.group += 1
	edit(b, first, end, strings.to_string(sb))
	b.group += 1
	notify(fmt.tprintf("Replaced %d match%s", n, n == 1 ? "" : "es"))
}

// --- git commands

commit_now :: proc() {
	msg := strings.trim_space(string(app.commit.text[:]))
	if msg == "" do set_field(&app.commit, "") // so that the field can say what is missing
	if app.git.status == nil || len(app.git.status.changes) == 0 && app.git.status.joining == .No do return
	join := app.git.status.joining
	next := join == .Merge ? "finish the merge" : join == .Rebase ? "continue the rebase" : "commit"
	names := make([dynamic]string, context.temp_allocator)
	first: Change
	for c in app.git.status.changes do if is_conflict(c) {
		if len(names) == 0 do first = c
		append(&names, strings.clone(c.path, context.temp_allocator))
	}
	if len(names) > 0 {
		open_change(first, false)
		if one_sided(first) do return // it said what to do
		if len(names) == 1 do notify(fmt.tprintf("%s is in conflict. Edit it to what it should be, then stage it and %s.", names[0], next), stay = true)
		else do notify(fmt.tprintf("%d files are in conflict: %s. Edit them to what they should be, then stage them and %s.", len(names), strings.join(names[:], ", ", context.temp_allocator), next), stay = true)
		return
	}
	if msg == "" && join == .No {
		app.no_message = true // the field says so
		app.focus = .Commit
		return
	}
	for t in app.tabs do if t.buf != nil && t.buf.conflict && repo_of(t.buf.path) == app.git {
		open_file(strings.clone(t.buf.path, context.temp_allocator))
		notify(fmt.tprintf("%s changed on disk. Choose which version to keep, then %s.", base_name(t.buf.path), next), bad = true)
		return
	}
	save_all()
	staged := false
	for c in app.git.status.changes do if c.x != ' ' && c.x != '?' do staged = true
	if join != .No { // git has a message for these; what is not staged stays a change
		ops := make([dynamic][]string, context.temp_allocator)
		if msg != "" && (join == .Merge || staged) do append(&ops, []string{"commit", "-m", msg}) // a rebase skips a commit with nothing left in it
		else if join == .Merge do append(&ops, []string{"commit", "--no-edit", "--cleanup=strip"})
		if join == .Rebase do append(&ops, []string{"rebase", "--continue"})
		git_op(app.git, join == .Merge ? "Finish Merge" : "Continue Rebase", ..ops[:])
	} else if staged do git_op(app.git, "Commit", {"commit", "-m", msg})
	else do git_op(app.git, "Commit", {"add", "-A"}, {"commit", "-m", msg}) // smart commit: nothing staged means everything
}

sync_now :: proc() {
	if app.git.status == nil do return
	save_all()
	if app.git.status.upstream == "" do git_op(app.git, "Publish Branch", {"push", "-u", "origin", "HEAD"})
	else do git_op(app.git, "Sync Changes", {"pull"}, {"push"}) // there can be more to pull than the last fetch saw
}

stage :: proc(r: ^Repo, c: Change, on: bool) { // no path is all files
	if on {
		conflict := false
		if r.status != nil do for o in r.status.changes do if is_conflict(o) && (c.path == "" || c.path == o.path) do conflict = true
		if conflict {
			delete(app.target)
			app.target = strings.clone(c.path)
			set_repo(r)
			app.ask = .Stage
			win.redraw = true
			return
		}
		save_all()
		if c.path == "" do git_op(r, "Stage", {"add", "-A"})
		else do git_op(r, "Stage", {"add", "-A", "--", c.path})
	} else if c.old != "" do git_op(r, "Unstage", {"reset", "-q", "--", c.path, c.old})
	else do git_op(r, "Unstage", {"reset", "-q", "--", c.path})
}

// What the commands for one changed file are about: the current row of source control, else the open file or diff.
current_change :: proc() -> (r: ^Repo, c: Change) {
	if app.view == .Git && (app.focus == .List || app.focus == .Control && app.control_row) {
		r = app.picked.repo
		if r == nil || r.status == nil || app.picked.at >= len(r.status.changes) do return nil, {}
		return r, r.status.changes[app.picked.at]
	}
	path := active_path()
	r = repo_of(path)
	if r != nil && r.status != nil do for f in r.status.changes do if f.path == path[min(len(r.path) + 1, len(path)):] do return r, f
	return nil, {}
}

// The commands of the menu bar that have no key everywhere. Without run it only says whether there is something to do.
Command :: enum {New_Folder, Rename, Trash, Reveal, Replace, Replace_All, Replace_In_Files, Match_Case, Commit, Abort, Sync, Branches, Stage, Unstage, Discard, Stage_All, Unstage_All, Discard_All, Refresh, Collapse_All, Side_By_Side, Close_Others, Close_All}

command :: proc(c: Command, run := true) -> (ok: bool) {
	if run && app.pal_mode != .None do close_palette()
	path: string // the selected row of the tree when that has the keyboard, else the open file
	if app.focus == .List && app.view == .Files {
		if i := app.row[.Files]; i < len(app.tree) do path = app.tree[i].path
	} else if b := active_buffer(); b != nil do path = b.path
	path = strings.clone(path, context.temp_allocator)
	st := app.git.status
	switch c {
	case .New_Folder:
		if ok = app.root != ""; ok && run do open_palette(.New_Folder, path == "" ? base_dir() : os.is_dir(path) ? path : dir_name(path))
	case .Rename:
		if ok = path != ""; ok && run do open_palette(.Rename, path)
	case .Trash:
		if ok = path != ""; ok && run do ask_trash(path)
	case .Reveal:
		if path == "" do path = strings.clone(active_path(), context.temp_allocator)
		if ok = path != ""; ok && run do reveal_in_finder(path)
	case .Replace, .Replace_All:
		b := active_buffer()
		if ok = app.find_open && b != nil && !b.binary && len(app.find.text) > 0; ok && run do replace_one(c == .Replace_All)
	case .Replace_In_Files:
		if ok = app.view == .Search && !app.side_hidden && can_replace(); ok && run do ask_replace_all()
	case .Match_Case:
		if ok = app.find_open || app.view == .Search && !app.side_hidden; ok && run {
			app.match_case = !app.match_case
			if app.find_open do find_live()
			if app.results != nil do start_search()
		}
	case .Commit:
		if ok = st != nil && (len(st.changes) > 0 || st.joining != .No); ok && run {
			show_view(.Git)
			commit_now()
		}
	case .Abort:
		if ok = st != nil && st.joining != .No; ok && run do app.ask, win.redraw = .Abort, true
	case .Sync:
		if ok = st != nil && st.joining == .No; ok && run do sync_now()
	case .Branches:
		if ok = st != nil; ok && run do open_palette(.Branches)
	case .Stage, .Unstage, .Discard:
		r, f := current_change()
		if ok = r != nil && (c == .Stage ? f.y != ' ' : !is_conflict(f) && (c == .Discard ? f.y != ' ' : f.x != ' ' && f.x != '?')); ok && run {
			if c == .Discard {
				delete(app.target)
				app.target = strings.clone(f.path)
				set_repo(r)
				app.ask = .Discard
			} else do stage(r, f, c == .Stage)
		}
	case .Refresh:
		if ok = app.git.path != ""; ok && run {
			if st != nil && st.upstream != "" do git_op(app.git, "Fetch", {"fetch"})
			refresh_git(app.git)
		}
	case .Collapse_All:
		if ok = app.view == .Files && !app.side_hidden && len(app.expanded) > 0; ok && run {
			for k in app.expanded do delete(k)
			clear(&app.expanded)
			tree_build()
		}
	case .Side_By_Side:
		d := active_diff()
		if ok = d != nil && d.both; ok && run {
			halves := !diff_halves(d)
			app.diff_as = halves == d.roomy ? .Fit : halves ? .Halves : .Stacked // what would fit anyway is not a choice
		}
	case .Close_Others:
		if ok = len(app.tabs) > 1; ok && run do for i := len(app.tabs) - 1; i >= 0; i -= 1 do if i != app.active do close_tab(i)
	case .Close_All:
		if ok = len(app.tabs) > 0; ok && run do for i := len(app.tabs) - 1; i >= 0; i -= 1 do close_tab(i)
	case .Stage_All, .Discard_All, .Unstage_All:
		if st != nil do for f in st.changes {
			if c == .Unstage_All ? f.x != ' ' && f.x != '?' && !is_conflict(f) : f.y != ' ' do ok = true
		}
		if !ok || !run do break
		if c == .Discard_All do ask_discard(true, "")
		else if c == .Unstage_All do git_op(app.git, "Unstage", {"reset", "-q"})
		else do stage(app.git, {}, true)
	}
	return
}

// Whether a key of the menu bar has something to do now.
key_applies :: proc(k: Key) -> bool {
	b := active_buffer()
	d := active_diff()
	switch k.r {
	case 'n', 'p', 'e': return app.root != ""
	case 'r': return app.multi
	case 's': return b != nil && (b.dirty || b.conflict || b.save_error != nil)
	case 't': return len(app.closed) > 0
	case '/': return b != nil && !b.binary && app.focus == .Editor
	case 'f', 'h': return .Shift in k.mods ? app.root != "" : b != nil ? !b.binary : d != nil && d.loaded && !d.binary
	case 'g':
		if .Ctrl in k.mods do return .Shift in k.mods ? app.root != "" : b != nil && !b.binary
		if d != nil && !app.find_open {
			for row in d.rows do if row.changed do return true
			return false
		}
		return (b != nil || d != nil) && len(app.find.text) > 0
	case 'z':
		f := focused()
		return f != nil && (.Shift in k.mods ? f.edit_at < len(f.edits) : f.edit_at > 0)
	case 'x', 'v': return focused() != nil && !focused().binary
	case 'c', 'a': return d != nil || focused() != nil && !focused().binary
	case '\t': return len(app.tabs) > 1
	}
	return true
}

// --- keyboard

focused :: proc() -> ^Buffer {
	switch app.focus {
	case .Editor:
	case .Find: return &app.find
	case .Replace: return &app.replace
	case .Search: return &app.search
	case .Search_With: return &app.search_with
	case .Commit: return &app.commit
	case .Palette: return &app.pal
	case .List, .Control: return nil
	}
	return active_buffer()
}

field_changed :: proc() {
	#partial switch app.focus {
	case .Find: find_live()
	case .Search:
		app.search_due = time.tick_add(time.tick_now(), 120 * time.Millisecond)
		wake_in(120 * time.Millisecond)
	case .Palette:
		app.pal_dirty = true
		app.pal_sel, app.pal_scroll = 0, 0
	case .Editor: if app.active < len(app.tabs) do app.tabs[app.active].preview = false
	}
}

insert_text :: proc(s: string) {
	b := focused()
	if b == nil || s == "" do return
	buffer_insert(b, s)
	field_changed()
}

selected_text :: proc() -> string { // one line of it, to seed a search
	s: string
	if b := active_buffer(); b != nil {
		lo, hi := selection(b)
		s = string(b.text[lo:hi])
	} else if d := active_diff(); d != nil {
		lo, hi := diff_selection(d)
		s = string(d.side[d.picked].text[lo:hi])
	}
	return strings.contains(s, "\n") ? "" : strings.clone(s, context.temp_allocator)
}

show_view :: proc(v: View) {
	app.view = v
	app.side_hidden = false
}

zoom :: proc(to: f32) {
	was := gfx.line_h
	app.zoom = clamp(math.round(to*15), 9, 45)/15 // a step is one point of the code
	gfx_fit(f32(gfx.px.x)/gfx.backing, f32(gfx.px.y)/gfx.backing, gfx.backing)
	for t in app.tabs { // the same line stays on top
		if t.buf != nil do t.buf.scroll *= gfx.line_h/was
		if t.diff != nil do t.diff.scroll *= gfx.line_h/was
	}
}

handle_key :: proc(k: Key) -> bool {
	cmd, shift, ctrl, alt := .Cmd in k.mods, .Shift in k.mods, .Ctrl in k.mods, .Alt in k.mods
	b := active_buffer()
	app.by_key = true
	leave := app.leave // esc and then Tab goes on from the text, where Tab alone indents
	app.leave = k.code == KEY_ESCAPE && app.focus == .Editor

	if k.code == KEY_ESCAPE {
		if app.notice != "" do app.notice_until = time.tick_now()
		if app.pal_mode != .None do close_palette()
		else if app.focus != .Editor {
			if app.focus == .Find || app.focus == .Replace do app.find_open = false
			app.focus = .Editor
		} else if app.find_open do app.find_open = false
		else if b != nil do b.anchor = b.cursor
		else if d := active_diff(); d != nil do d.anchor = d.cursor
		return true
	}
	if ctrl && k.code == KEY_TAB {
		if n := len(app.tabs); n > 0 do app.active = (app.active + (shift ? n - 1 : 1)) % n
		app.focus = .Editor
		app.tab_reveal = true
		return true
	}
	if ctrl && !cmd do switch k.r {
	case 'g':
		if shift {
			show_view(.Git)
			app.focus = .List
		} else do open_palette(.Files, initial = ":")
		return true
	}
	if cmd && !ctrl do switch k.r {
	case 'p': open_palette(.Files); return true
	case 'o':
		if p := choose_folder(); p != "" do open_path(p)
		return true
	case 'n':
		if app.root != "" do open_palette(.New_File, base_dir())
		else do notify("Open a folder first. The new file goes in it.")
		return true
	case 'r':
		if app.multi do open_palette(.Repos)
		else do notify("Open a folder with several repositories in it to switch between them")
		return true
	case 's':
		if b != nil do buffer_save(b)
		if b != nil && win.headless do disk_changed(b.path)
		return true
	case 'w':
		if len(app.tabs) > 0 do close_tab(app.active)
		else do win.quit = true
		return true
	case 't':
		if !shift do break
		for len(app.closed) > 0 {
			p := pop(&app.closed)
			defer delete(p)
			if os.is_file(p) {
				open_file(p)
				break
			}
		}
		return true
	case 'b':
		if shift do break
		if app.pal_mode != .None do close_palette()
		app.side_hidden = !app.side_hidden
		return true
	case 'e':
		if !shift do break
		show_view(.Files)
		app.focus = .List
		return true
	case 'f':
		if shift {
			show_view(.Search)
			if s := selected_text(); s != "" {
				set_field(&app.search, s)
				start_search()
			}
			app.search.anchor, app.search.cursor = 0, len(app.search.text)
			app.focus = .Search
			return true
		}
		if !key_applies(k) do return true
		if s := selected_text(); s != "" && app.focus == .Editor do set_field(&app.find, s)
		app.find.anchor, app.find.cursor = 0, len(app.find.text)
		app.find_open = true
		app.focus = .Find
		return true
	case 'h':
		if !shift do break
		show_view(.Search)
		if s := selected_text(); s != "" {
			set_field(&app.search, s)
			start_search()
		}
		app.search.anchor, app.search.cursor = 0, len(app.search.text)
		app.search_with.anchor, app.search_with.cursor = 0, len(app.search_with.text)
		app.focus = len(app.search.text) == 0 ? .Search : .Search_With
		return true
	case 'g':
		if d := active_diff(); d != nil && !app.find_open do d.jump = shift ? -1 : 1
		else do find_step(shift ? -1 : 1)
		return true
	case '=', '+': zoom(app.zoom + 1.0/15); return true
	case '-': zoom(app.zoom - 1.0/15); return true
	case '0': zoom(1); return true
	case '1' ..= '9':
		i := int(k.r - '1')
		if k.r == '9' do i = len(app.tabs) - 1
		if i >= 0 && i < len(app.tabs) do app.active = i
		app.focus = .Editor
		app.tab_reveal = true
		return true
	}

	#partial switch app.focus {
	case .Palette:
		switch k.code {
		case KEY_RETURN, KEY_ENTER: palette_accept(); return true
		case KEY_UP: app.pal_sel = max(app.pal_sel - 1, 0); return true
		case KEY_DOWN: app.pal_sel = min(app.pal_sel + 1, max(len(app.pal_items) - 1, 0)); return true
		case KEY_TAB: return true
		}
	case .Find, .Replace:
		switch k.code {
		case KEY_RETURN, KEY_ENTER:
			if app.focus == .Find do find_step(shift ? -1 : 1)
			else do replace_one(cmd || alt)
			return true
		}
	case .Search, .Search_With:
		switch k.code {
		case KEY_RETURN, KEY_ENTER:
			if app.focus == .Search_With && (cmd || alt) {
				if !git_busy() && can_replace() do app.ask = .Replace_All
			} else do start_search()
			return true
		case KEY_DOWN:
			if app.rows == 0 do break
			app.focus = .List
			app.row_reveal = true
			return true
		}
	case .Commit:
		switch k.code {
		case KEY_RETURN, KEY_ENTER: if cmd {commit_now(); return true}
		}
	case .List: if list_key(k) do return true
	case .Control:
		if app.control_row && (k.code == KEY_UP || k.code == KEY_DOWN) {
			app.focus = .List
			return list_key(k)
		}
		at := focused_item()
		if at != nil && at.role == .Splitter do switch k.code {
		case KEY_LEFT, KEY_UP: app.nudge -= 16; return true
		case KEY_RIGHT, KEY_DOWN: app.nudge += 16; return true
		case KEY_RETURN, KEY_ENTER: press_item(at^, clicks = 2); return true
		}
		if k.code == KEY_RETURN || k.code == KEY_ENTER || k.r == ' ' {
			if at != nil do press_item(at^, right = ctrl && at.menu)
			return true
		}
	case .Editor:
		if d := active_diff(); d != nil {
			page := gfx.size.y - 160
			if cmd && !d.binary do switch k.r {
			case 'c':
				if lo, hi := diff_selection(d); lo < hi do clipboard_set(string(d.side[d.picked].text[lo:hi]))
				return true
			case 'a':
				if len(d.side[1].text) == 0 do d.picked = 0
				else if d.anchor == d.cursor do d.picked = 1 // the new side, unless something on the old one is selected
				d.anchor, d.cursor = 0, len(d.side[d.picked].text)
				return true
			}
			if !d.binary && len(d.rows) > 0 && (shift || cmd && (k.code == KEY_LEFT || k.code == KEY_RIGHT)) && diff_key(d, k, int(page/gfx.line_h)) do return true
			switch k.code {
			case KEY_LEFT: d.scroll.x -= gfx.cell*4; return true
			case KEY_RIGHT: d.scroll.x += gfx.cell*4; return true
			case KEY_DOWN: d.scroll.y += gfx.line_h; return true
			case KEY_UP: d.scroll.y -= gfx.line_h; return true
			case KEY_PAGE_DOWN: d.scroll.y += page; return true
			case KEY_PAGE_UP: d.scroll.y -= page; return true
			case KEY_HOME: d.scroll.y = 0; return true
			case KEY_END: d.scroll.y = f32(len(d.rows))*gfx.line_h; return true
			case KEY_RETURN, KEY_ENTER: open_file(strings.clone(d.path, context.temp_allocator)); return true
			}
		}
	}
	if k.code == KEY_TAB && app.focus != .Palette && (app.focus != .Editor || b == nil || b.binary || leave) {
		if len(items) > 0 do focus_step(shift ? -1 : 1)
		return true
	}

	f := focused()
	if f == nil do return false
	changed := len(f.edits)
	at := f.edit_at
	size := len(f.text)
	used := buffer_key(f, k, max(int((gfx.size.y - 120)/gfx.line_h) - 2, 1))
	if used && (len(f.edits) != changed || f.edit_at != at || len(f.text) != size) do field_changed()
	return used
}
