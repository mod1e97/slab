package slab

// Everything about the open folder that is not text editing: background jobs, git,
// the file tree, project search, file watching and the saved session.
// A job runs on its own thread, owns an arena, and is handed back to the main thread when done.

import "base:runtime"
import "core:fmt"
import "core:hash"
import "core:mem/virtual"
import "core:os"
import "core:slice"
import "core:strconv"
import "core:strings"
import "core:sync"
import "core:sys/posix"
import "core:thread"
import "core:time"
import CF "core:sys/darwin/CoreFoundation"
import FS "core:sys/darwin/FSEvents"

Job_Kind :: enum {Status, Log, Op, Diff, Commit_Files, Files, Search, Blame, Branches}

Change :: struct {
	path, old: string, // relative to the repository
	x, y:      u8,     // index and working tree status letters
}
MAX_LANES :: 24
Commit :: struct {
	hash, refs, author, when_, subject: string,
	parents:  []string,
	up, down: u32, // lanes with a line in the top and bottom half of the row
	join:     u32, // lanes connected sideways to this commit
	lane:     u8,
	files:    ^Job, // when expanded
	open:     bool,
}
Hit :: struct {line, col, len: int, text: string, at: int} // the match starts at text[at]
File_Hits :: struct {path: string, hits: []Hit, closed: bool}

Job :: struct {
	kind:      Job_Kind,
	gen:       int,
	arena:     virtual.Arena,
	repo:      string,
	text:      string, // search needle, commit hash, file path
	match_case: bool,
	n:         int,
	ops:       [dynamic][]string,
	what:      string, // for Op: shown while running
	ok:        bool,
	message:   string,
	changes:   [dynamic]Change,
	marks:     map[string]u8, // path or parent folder -> status letter
	branch:    string,
	upstream:  string,
	ahead, behind: int,
	commits:   [dynamic]Commit,
	files:     [dynamic]string,
	hits:      []File_Hits,
	hit_count: int,
	sides:     [2][]u8,
	args:      [2]string,
}

jobs: struct {
	mutex:   sync.Mutex,
	done:    [dynamic]^Job,
	pending: int, // main thread only
	path_mutex: sync.Mutex,
	login_path: string,
	search_gen: int, // atomic, older searches stop
}

job_make :: proc(kind: Job_Kind) -> ^Job {
	j := new(Job)
	j.kind = kind
	_ = virtual.arena_init_growing(&j.arena)
	a := virtual.arena_allocator(&j.arena)
	j.repo = strings.clone(app.repo, a)
	j.ops.allocator = a
	j.changes.allocator = a
	j.marks.allocator = a
	j.commits.allocator = a
	j.files.allocator = a
	return j
}

job_start :: proc(j: ^Job) {
	if jobs.done.allocator.procedure == nil do jobs.done.allocator = win.ctx.allocator // not the arena of whichever job ends first
	jobs.pending += 1
	thread.run_with_poly_data(j, proc(j: ^Job) {
		context.allocator = virtual.arena_allocator(&j.arena)
		job_run(j)
		sync.lock(&jobs.mutex)
		append(&jobs.done, j)
		sync.unlock(&jobs.mutex)
		wake_main()
	})
}

job_free :: proc(j: ^Job) {
	if j == nil do return
	for c in j.commits do job_free(c.files)
	virtual.arena_destroy(&j.arena)
	free(j)
}

// Runs a program and collects its output. stderr is mixed in when asked for, dropped otherwise.
run :: proc(dir: string, command: []string, with_stderr := false, env: []string = nil) -> (out: []u8, ok: bool) {
	@(static) spawn: sync.Mutex // a pipe must not leak into a process started by another thread
	sync.lock(&spawn)
	r, w, perr := os.pipe()
	if perr != nil {
		sync.unlock(&spawn)
		return
	}
	p, err := os.process_start({working_dir = dir, command = command, env = env, stdout = w, stderr = with_stderr ? w : nil})
	os.close(w)
	sync.unlock(&spawn)
	defer os.close(r)
	if err != nil do return
	buf := make([dynamic]u8, 0, 16*1024)
	for {
		if cap(buf) - len(buf) < 8192 do reserve(&buf, cap(buf)*2)
		n, rerr := os.read(r, raw_data(buf)[len(buf):cap(buf)])
		if n <= 0 || rerr != nil do break
		(^runtime.Raw_Dynamic_Array)(&buf).len += n
	}
	state, _ := os.process_wait(p)
	return buf[:], state.exit_code == 0
}

git :: proc(dir: string, args: ..string) -> (string, bool) {
	cmd := make([]string, len(args) + 2, context.temp_allocator)
	cmd[0], cmd[1] = "git", "--no-optional-locks"
	copy(cmd[2:], args)
	out, ok := run(dir, cmd)
	return string(out), ok
}

// Hooks and credential helpers expect the PATH of a login shell, which apps opened from the Dock lack.
op_env :: proc() -> []string {
	env, _ := os.environ(context.allocator)
	out := make([dynamic]string)
	sync.guard(&jobs.path_mutex)
	if jobs.login_path == "" && os.get_env("TERM", context.temp_allocator) == "" {
		shell := os.get_env("SHELL", context.temp_allocator)
		text, _ := run("/", {shell == "" ? "/bin/zsh" : shell, "-lic", `printf '<<%s>>' "$PATH"`})
		s := string(text)
		a, b := strings.last_index(s, "<<"), strings.last_index(s, ">>")
		if a >= 0 && b > a do jobs.login_path = strings.clone(s[a + 2:b], runtime.heap_allocator())
	}
	for e in env do if !(jobs.login_path != "" && strings.has_prefix(e, "PATH=")) do append(&out, e)
	if jobs.login_path != "" do append(&out, strings.concatenate({"PATH=", jobs.login_path}))
	append(&out, "GIT_TERMINAL_PROMPT=0", "GIT_OPTIONAL_LOCKS=0", "GIT_LITERAL_PATHSPECS=1", "GIT_LITERAL_PATHSPECS=1", "GIT_EDITOR=true")
	return out[:]
}

job_run :: proc(j: ^Job) {
	switch j.kind {
	case .Status:
		out: string
		out, j.ok = git(j.repo, "status", "--porcelain=v1", "-b", "-z", "-uall", "--ignored=matching")
		if j.ok do parse_status(j, out)
	case .Log:
		out: string
		out, j.ok = git(j.repo, "log", "--branches", "--remotes", "HEAD", "--topo-order", "-n", fmt.aprint(j.n),
			"--format=%H%x1f%P%x1f%D%x1f%an%x1f%ar%x1f%s", "-z")
		if j.ok do parse_log(j, out)
	case .Op:
		env := op_env()
		j.ok = true
		for op in j.ops {
			out, ok := run(j.repo, op, true, env)
			if !ok {
				j.ok = false
				j.message = strings.trim_space(string(out))
				if j.message == "" do j.message = strings.concatenate({strings.join(op[:min(2, len(op))], " "), " failed"})
				break
			}
		}
	case .Diff:
		for arg, i in j.args {
			data: []u8
			if arg == "" do data, _, _ = read_text(j.text)
			else if arg != "-" {
				out, ok := git(j.repo, "show", arg)
				if ok do data = normalize_text(transmute([]u8)out)
			}
			j.sides[i] = slice.clone(data, runtime.heap_allocator())
		}
		j.ok = true
	case .Commit_Files:
		out: string
		out, j.ok = git(j.repo, "show", "--first-parent", "-m", "--format=", "--name-status", "-z", j.text)
		parts := strings.split(out, "\x00")
		for i := 0; i + 1 < len(parts); i += 2 {
			c := Change{x = len(parts[i]) > 0 ? parts[i][0] : 'M', path = parts[i + 1]}
			if (c.x == 'R' || c.x == 'C') && i + 2 < len(parts) {
				c.old = c.path
				c.path = parts[i + 2]
				i += 1
			}
			append(&j.changes, c)
		}
	case .Files:
		list_files(j)
		j.ok = true
	case .Search:
		list_files(j)
		search_files(j)
		j.ok = true
	case .Branches:
		out: string
		out, j.ok = git(j.repo, "for-each-ref", "--sort=-committerdate", "--format=%(refname:short)", "refs/heads", "refs/remotes")
		for s in strings.split_lines(out) do if s != "" && !strings.has_suffix(s, "/HEAD") && s != "origin" do append(&j.files, s)
	case .Blame:
		range := fmt.aprintf("%d,%d", j.n, j.n)
		out: string
		out, j.ok = git(j.repo, "blame", "-p", "-L", range, "--", j.text)
		author, summary: string
		when_: i64
		for l in strings.split_lines(out) {
			if strings.has_prefix(l, "author ") do author = l[7:]
			if strings.has_prefix(l, "author-time ") do when_, _ = strconv.parse_i64(l[12:])
			if strings.has_prefix(l, "summary ") do summary = l[8:]
		}
		if author == "Not Committed Yet" do j.message = "Uncommitted changes"
		else if author != "" do j.message = fmt.aprintf("%s, %s • %s", author, ago(when_), summary)
	}
}

ago :: proc(unix: i64) -> string {
	s := time.to_unix_seconds(time.now()) - unix
	n, unit := s/60, "minute"
	switch {
	case s < 60: return "just now"
	case s < 3600:
	case s < 86400: n, unit = s/3600, "hour"
	case s < 30*86400: n, unit = s/86400, "day"
	case s < 365*86400: n, unit = s/(30*86400), "month"
	case: n, unit = s/(365*86400), "year"
	}
	return fmt.aprintf("%d %s%s ago", n, unit, n == 1 ? "" : "s")
}

parse_status :: proc(j: ^Job, out: string) {
	parts := strings.split(out, "\x00")
	for i := 0; i < len(parts); i += 1 {
		p := parts[i]
		if len(p) < 4 do continue
		if p[:3] == "## " {
			s := p[3:]
			s = strings.trim_prefix(s, "No commits yet on ")
			if at := strings.last_index(s, " ["); at >= 0 && strings.has_suffix(s, "]") {
				for part in strings.split(s[at + 2:len(s) - 1], ", ") {
					if strings.has_prefix(part, "ahead ") do j.ahead, _ = strconv.parse_int(part[6:])
					if strings.has_prefix(part, "behind ") do j.behind, _ = strconv.parse_int(part[7:])
				}
				s = s[:at]
			}
			if at := strings.index(s, "..."); at >= 0 {
				j.upstream = s[at + 3:]
				s = s[:at]
			}
			j.branch = s
			continue
		}
		c := Change{x = p[0], y = p[1], path = p[3:]}
		if (c.x == 'R' || c.x == 'C' || c.y == 'R') && i + 1 < len(parts) {
			i += 1
			c.old = parts[i]
		}
		path := strings.trim_suffix(c.path, "/")
		if c.x == '!' {
			j.marks[path] = '!'
			continue
		}
		mark := status_letter(c)
		j.marks[path] = mark
		for dir := dir_name(path); dir != ""; dir = dir_name(dir) {
			if old, ok := j.marks[dir]; ok && old != 'U' && old != '!' do break
			j.marks[dir] = mark
		}
		append(&j.changes, c)
	}
	slice.sort_by(j.changes[:], proc(a, b: Change) -> bool {return a.path < b.path})
}

is_conflict :: proc(c: Change) -> bool {
	return c.x == 'U' || c.y == 'U' || c.x == 'A' && c.y == 'A' || c.x == 'D' && c.y == 'D'
}

status_letter :: proc(c: Change) -> u8 {
	if is_conflict(c) do return 'C'
	if c.x == '?' do return 'U'
	return c.y != ' ' ? c.y : c.x
}

// Assigns lanes. A lane keeps its column until its branch ends, so lines stay vertical and only bend at commits.
parse_log :: proc(j: ^Job, out: string) {
	lanes: [MAX_LANES]string // the commit each lane is waiting for
	for record in strings.split(out, "\x00") {
		f := strings.split(record, "\x1f")
		if len(f) != 6 do continue
		c := Commit{hash = f[0], parents = strings.fields(f[1]), refs = f[2], author = f[3], when_ = f[4], subject = f[5]}
		lane := -1
		for hash, i in lanes {
			if hash != "" do c.up |= 1 << uint(i)
			if hash == c.hash {
				if lane < 0 do lane = i
				else do c.join |= 1 << uint(i)
				lanes[i] = ""
			}
		}
		if lane < 0 {
			lane = MAX_LANES - 1
			for hash, i in lanes do if hash == "" {lane = i; break}
		}
		c.lane = u8(lane)
		for parent, n in c.parents {
			at := n == 0 ? lane : -1 // the first parent continues in the same lane
			if at < 0 do for hash, i in lanes do if hash == parent {at = i; break}
			if at < 0 do for hash, i in lanes do if hash == "" && i != lane {at = i; break}
			if at < 0 do continue
			lanes[at] = parent
			if at != lane do c.join |= 1 << uint(at)
		}
		for hash, i in lanes do if hash != "" do c.down |= 1 << uint(i)
		append(&j.commits, c)
	}
}

// --- files

Dir_Entry :: struct {name: string, dir: bool}

read_dir :: proc(path: string, allocator := context.allocator) -> []Dir_Entry {
	out := make([dynamic]Dir_Entry, allocator)
	d := posix.opendir(strings.clone_to_cstring(path, context.temp_allocator))
	if d == nil do return nil
	defer posix.closedir(d)
	for {
		e := posix.readdir(d)
		if e == nil do break
		name := string(cstring(&e.d_name[0]))
		if name == "." || name == ".." || name == ".git" || name == ".DS_Store" do continue
		dir := e.d_type == .DIR
		if e.d_type == .LNK do dir = os.is_dir(strings.concatenate({path, "/", name}, context.temp_allocator))
		append(&out, Dir_Entry{strings.clone(name, allocator), dir})
	}
	slice.sort_by(out[:], proc(a, b: Dir_Entry) -> bool {
		if a.dir != b.dir do return a.dir
		return less_nocase(a.name, b.name)
	})
	return out[:]
}

lower :: #force_inline proc(c: u8) -> u8 {return c >= 'A' && c <= 'Z' ? c + 32 : c}

less_nocase :: proc(a, b: string) -> bool {
	for i in 0 ..< min(len(a), len(b)) {
		x, y := lower(a[i]), lower(b[i])
		if x != y do return x < y
	}
	return len(a) < len(b)
}

list_files :: proc(j: ^Job) { // j.repo holds the folder here
	if out, ok := git(j.repo, "ls-files", "-z", "-co", "--exclude-standard", "--deduplicate"); ok {
		for len(out) > 0 {
			n := strings.index_byte(out, 0)
			if n < 0 do break
			append(&j.files, out[:n])
			out = out[n + 1:]
		}
		return
	}
	walk :: proc(j: ^Job, rel: string, depth: int) {
		full := rel == "" ? j.repo : strings.concatenate({j.repo, "/", rel})
		for e in read_dir(full) {
			if len(j.files) > 100_000 do return
			path := rel == "" ? e.name : strings.concatenate({rel, "/", e.name})
			if !e.dir do append(&j.files, path)
			else if e.name[0] != '.' && e.name != "node_modules" && depth < 20 do walk(j, path, depth + 1)
		}
	}
	walk(j, "", 0)
}

MAX_HITS :: 5000
MAX_SEARCH_SIZE :: 8*1024*1024

search_files :: proc(j: ^Job) {
	WORKERS :: 6
	Shared :: struct {
		j:       ^Job,
		next:    int,
		count:   int,
		needle:  string,
		results: [][]Hit,
		mutex:   sync.Mutex,
	}
	s := Shared{j = j, needle = j.match_case ? j.text : strings.to_lower(j.text), results = make([][]Hit, len(j.files))}
	work :: proc(s: ^Shared) {
		buf: [dynamic]u8
		buf.allocator = runtime.heap_allocator()
		defer delete(buf)
		hits: [dynamic]Hit
		hits.allocator = runtime.heap_allocator()
		defer delete(hits)
		for {
			i := sync.atomic_add(&s.next, 1)
			if i >= len(s.j.files) || sync.atomic_load(&s.count) >= MAX_HITS do return
			if sync.atomic_load(&jobs.search_gen) != s.j.gen do return
			free_all(context.temp_allocator)
			path := strings.concatenate({s.j.repo, "/", s.j.files[i]}, context.temp_allocator)
			fd := posix.open(strings.clone_to_cstring(path, context.temp_allocator), {.NOFOLLOW}) // a link's target is searched under its own name, or is not ours
			if fd < 0 do continue
			st: posix.stat_t
			size := posix.fstat(fd, &st) == .OK && posix.S_ISREG(st.st_mode) ? int(st.st_size) : 0
			if size > 0 && size < MAX_SEARCH_SIZE {
				resize(&buf, size)
				got := posix.read(fd, raw_data(buf), uint(size))
				resize(&buf, max(int(got), 0))
			} else do clear(&buf)
			posix.close(fd)
			if len(buf) == 0 || is_binary(buf[:]) do continue
			clear(&hits)
			find_all(buf[:], s.needle, s.j.match_case, &hits)
			if len(hits) == 0 do continue
			sync.atomic_add(&s.count, len(hits))
			sync.lock(&s.mutex)
			for &h in hits do h.text = strings.clone(h.text, virtual.arena_allocator(&s.j.arena))
			s.results[i] = slice.clone(hits[:], virtual.arena_allocator(&s.j.arena))
			sync.unlock(&s.mutex)
		}
	}
	workers: [WORKERS]^thread.Thread
	for &w in workers do w = thread.create_and_start_with_poly_data(&s, work)
	for w in workers {
		thread.join(w)
		thread.destroy(w)
	}
	out := make([dynamic]File_Hits)
	for r, i in s.results do if len(r) > 0 do append(&out, File_Hits{path = j.files[i], hits = r})
	slice.sort_by(out[:], proc(a, b: File_Hits) -> bool {return less_nocase(a.path, b.path)})
	j.hits = out[:]
	j.hit_count = s.count
}

// needle must already be lowercase when match_case is false.
find_next :: proc(text: []u8, needle: string, from: int, match_case: bool) -> int {
	if len(needle) == 0 do return -1
	first := needle[0]
	outer: for i := from; i + len(needle) <= len(text); i += 1 {
		if match_case {
			if text[i] != first do continue
			if string(text[i:][:len(needle)]) == needle do return i
			continue
		}
		if lower(text[i]) != first do continue
		for k in 1 ..< len(needle) do if lower(text[i + k]) != needle[k] do continue outer
		return i
	}
	return -1
}

find_all :: proc(text: []u8, needle: string, match_case: bool, hits: ^[dynamic]Hit) {
	line, line_start, scanned := 0, 0, 0
	for at := find_next(text, needle, 0, match_case); at >= 0; at = find_next(text, needle, at + len(needle), match_case) {
		for i in scanned ..< at do if text[i] == '\n' {
			line += 1
			line_start = i + 1
		}
		scanned = at
		end := at
		for end < len(text) && text[end] != '\n' && end - at < 200 do end += 1
		// Show the match with a little of what precedes it.
		start := line_start
		for start < at && (text[start] == ' ' || text[start] == '\t') do start += 1
		if at - start > 40 do start = at - 30
		for start < at && text[start] & 0xC0 == 0x80 do start += 1
		append(hits, Hit{line = line, col = at - line_start, len = len(needle), text = string(text[start:max(end, at + len(needle))]), at = at - start})
		if len(hits) >= 1000 do return
	}
}

// --- starting jobs from the main thread

refresh_git :: proc(log := true) {
	if app.repo == "" do return
	if app.status_running {
		app.status_again = true
		app.log_again |= log
		return
	}
	app.status_running = true
	job_start(job_make(.Status))
	if log do refresh_log()
}

refresh_log :: proc() {
	if app.repo == "" || app.log_running do return
	app.log_running = true
	j := job_make(.Log)
	j.n = app.log_limit
	job_start(j)
}

// Runs git commands one after the other, stopping at the first failure.
git_busy :: proc() -> bool { // one command at a time, and never drop one silently
	if app.op_running == "" do return false
	notify(fmt.tprintf("%s is still running, try again", app.op_running))
	return true
}

git_op :: proc(what: string, ops: ..[]string) {
	if app.repo == "" || git_busy() do return
	j := job_make(.Op)
	a := virtual.arena_allocator(&j.arena)
	for op in ops {
		copy_ := make([]string, len(op) + 1, a)
		copy_[0] = "git"
		for s, i in op do copy_[i + 1] = strings.clone(s, a)
		append(&j.ops, copy_)
	}
	j.what = strings.clone(what, a)
	delete(app.op_running)
	app.op_running = strings.clone(what)
	job_start(j)
}

start_search :: proc() {
	app.search_due = {}
	gen := sync.atomic_add(&jobs.search_gen, 1) + 1
	needle := string(app.search.text[:])
	if needle == "" || app.root == "" {
		job_free(app.results)
		app.results = nil
		app.searching = false
		return
	}
	j := job_make(.Search)
	a := virtual.arena_allocator(&j.arena)
	j.gen = gen
	j.repo = strings.clone(app.root, a)
	j.text = strings.clone(needle, a)
	j.match_case = app.match_case
	app.searching = true
	job_start(j)
}

can_replace :: proc() -> bool { // only what the list shows, so never while it is out of date
	return app.results != nil && app.results.hit_count > 0 && !app.searching && app.search_due == {}
}

// Replaces one hit, one file, or everything found. Files are matched again as they are now, the results may be old.
// Open files change through their buffer. One hit or one file opens a tab, so it can be undone.
replace_in_files :: proc(only: ^File_Hits = nil, hit: ^Hit = nil) {
	if !can_replace() || git_busy() do return
	j := app.results
	needle := j.match_case ? j.text : strings.to_lower(j.text, context.temp_allocator)
	with := string(app.search_with.text[:])
	paths := make([dynamic]string, context.temp_allocator)
	if only != nil do append(&paths, only.path)
	else if j.hit_count >= MAX_HITS do append(&paths, ..j.files[:]) // the search stopped early, so look everywhere
	else do for f in j.hits do append(&paths, f.path)

	sb: strings.Builder
	strings.builder_init(&sb)
	defer strings.builder_destroy(&sb)
	files, count, failed := 0, 0, 0
	failed_name := ""
	for rel in paths {
		path := strings.concatenate({j.repo, "/", rel}, context.temp_allocator)
		strings.builder_reset(&sb)
		b: ^Buffer
		if only != nil {
			b = open_file(path)
			if b == nil do return
		} else do for t in app.tabs do if t.buf != nil && t.buf.path == path do b = t.buf
		n, ok := 0, false
		if b != nil {
			buffer_reload(b)
			if b.binary do continue
			if !b.conflict {
				first, end: int
				if hit != nil {
					if hit.line < len(b.lines) {
						first = b.lines[hit.line] + hit.col
						end = first + len(needle)
						if end <= len(b.text) && find_next(b.text[:end], needle, first, j.match_case) == first do n = 1
					}
					strings.write_string(&sb, with)
				} else do first, end, n = replace_matches(&sb, b.text[:], needle, with, j.match_case)
				if n == 0 do continue
				s := strings.to_string(sb)
				moved :: proc(p, first, end, size: int) -> int {
					return p <= first ? p : p >= end ? p + size - (end - first) : min(p, first + size)
				}
				c, a := moved(b.cursor, first, end, len(s)), moved(b.anchor, first, end, len(s))
				b.group += 1
				edit(b, first, end, s)
				b.group += 1
				if only == nil {
					b.cursor, b.anchor = snap(b, c), snap(b, a)
					b.reveal = false
				}
				buffer_save(b)
				ok = !b.dirty
			}
		} else {
			cpath := strings.clone_to_cstring(path, context.temp_allocator)
			st: posix.stat_t
			if posix.lstat(cpath, &st) != .OK || !posix.S_ISREG(st.st_mode) || st.st_size >= MAX_SEARCH_SIZE do continue
			raw, err := os.read_entire_file(path, context.allocator)
			defer delete(raw)
			if err == nil {
				if is_binary(raw) do continue
				// raw bytes, so line endings stay as they are
				first := find_next(raw, needle, 0, j.match_case)
				if first < 0 do continue
				strings.write_bytes(&sb, raw[:first])
				end: int
				_, end, n = replace_matches(&sb, raw, needle, with, j.match_case)
				strings.write_bytes(&sb, raw[end:])
				ok = os.write_entire_file(path, sb.buf[:]) == nil
			}
		}
		if ok {
			files += 1
			count += n
		} else {
			failed += 1
			failed_name = rel
		}
	}
	msg := count == 0 ? "Nothing replaced" : fmt.tprintf("Replaced %d match%s in %d file%s", count, count == 1 ? "" : "es", files, files == 1 ? "" : "s")
	if failed == 1 do msg = fmt.tprintf("%s. Could not change %s", msg, failed_name)
	if failed > 1 do msg = fmt.tprintf("%s. Could not change %d files, such as %s", msg, failed, failed_name)
	if count == 0 && failed == 0 do msg = "The files have changed, searching again"
	notify(msg)
	app.disk_files = true
	start_search()
}

load_diff :: proc(d: ^Diff) {
	j := job_make(.Diff)
	a := virtual.arena_allocator(&j.arena)
	j.text = strings.clone(d.path, a)
	j.what = strings.clone(d.key, a)
	j.args = {strings.clone(d.args[0], a), strings.clone(d.args[1], a)}
	job_start(j)
}

job_finished :: proc(j: ^Job) {
	jobs.pending -= 1
	win.redraw = true
	if j.kind != .Search && j.kind != .Files && j.repo != app.repo { // from a folder that was closed
		for s in j.sides do delete(s)
		job_free(j)
		return
	}
	switch j.kind {
	case .Status:
		app.status_running = false
		if j.ok {
			job_free(app.status)
			app.status = j
			for t in app.tabs do if t.diff != nil && t.diff.label != "" && (t.diff.args[1] == "" || strings.has_prefix(t.diff.args[1], ":")) do load_diff(t.diff)
		} else do job_free(j)
		if app.status_again {
			log := app.log_again
			app.status_again, app.log_again = false, false
			refresh_git(log)
		}
	case .Log:
		app.log_running = false
		if !j.ok {
			job_free(j)
			return
		}
		if app.log != nil { // keep commits expanded
			for &old in app.log.commits do if old.open && old.files != nil {
				for &c in j.commits do if c.hash == old.hash {
					c.files, c.open = old.files, true
					old.files = nil
					break
				}
			}
		}
		job_free(app.log)
		app.log = j
	case .Op:
		delete(app.op_running)
		app.op_running = ""
		if !j.ok && j.what != "Fetch" do notify(j.message)
		if j.ok && j.what == "Commit" do set_field(&app.commit, "")
		for t in app.tabs do if t.buf != nil do buffer_reload(t.buf)
		tree_build()
		refresh_git()
		job_free(j)
	case .Diff:
		found := false
		for t in app.tabs do if t.diff != nil && t.diff.key == j.what {
			d := t.diff
			if d.loaded && string(d.side[0].text) == string(j.sides[0]) && string(d.side[1].text) == string(j.sides[1]) do break
			diff_set(d, j.sides[0], j.sides[1])
			d.loaded = true
			found = true
			break
		}
		if !found do for s in j.sides do delete(s)
		job_free(j)
	case .Commit_Files:
		if app.log != nil do for &c in app.log.commits do if c.hash == j.text && c.files == nil {
			c.files = j
			return
		}
		job_free(j)
	case .Files:
		if j.repo != app.root {
			job_free(j)
			return
		}
		job_free(app.files)
		app.files = j
		app.pal_dirty = true
	case .Branches:
		job_free(app.branches)
		app.branches = j
		app.pal_dirty = true
	case .Search:
		if j.gen != sync.atomic_load(&jobs.search_gen) {
			job_free(j)
			return
		}
		if old := app.results; old != nil && old.text == j.text && old.repo == j.repo { // refreshed: keep the place
			for f in old.hits do if f.closed do for &g in j.hits do if g.path == f.path do g.closed = true
		} else do app.search_scroll = 0
		job_free(app.results)
		app.results = j
		app.searching = false
	case .Blame:
		job_free(app.blame)
		app.blame = j
	}
}

// --- tree: the visible rows only, re-read whenever something changes on disk

Tree_Row :: struct {path, name: string, dir, open: bool, depth: int}

tree_build :: proc() {
	free_all(virtual.arena_allocator(&app.tree_arena))
	a := virtual.arena_allocator(&app.tree_arena)
	app.tree = make([dynamic]Tree_Row, a)
	if app.root == "" do return
	walk :: proc(dir: string, depth: int, a: runtime.Allocator) {
		for e in read_dir(dir, a) {
			path := strings.concatenate({dir, "/", e.name}, a)
			open := e.dir && app.expanded[path]
			append(&app.tree, Tree_Row{path, e.name, e.dir, open, depth})
			if open && depth < 40 do walk(path, depth + 1, a)
		}
	}
	walk(app.root, 0, a)
}

tree_toggle :: proc(path: string) {
	if app.expanded[path] {
		key, _ := delete_key(&app.expanded, path)
		delete(key)
	} else do app.expanded[strings.clone(path)] = true
	tree_build()
}

tree_reveal :: proc(path: string) { // opens the parent folders and scrolls there
	if app.root == "" || !strings.has_prefix(path, app.root) || len(path) <= len(app.root) do return
	changed := false
	for dir := dir_name(path); len(dir) > len(app.root); dir = dir_name(dir) {
		if !app.expanded[dir] {
			app.expanded[strings.clone(dir)] = true
			changed = true
		}
	}
	if changed do tree_build()
	app.tree_reveal = true
}

// Status letter for an absolute path, 0 when clean.
mark_of :: proc(path: string) -> u8 {
	if app.status == nil || len(path) <= len(app.repo) + 1 || !strings.has_prefix(path, app.repo) do return 0
	rel := path[len(app.repo) + 1:]
	if m, ok := app.status.marks[rel]; ok do return m
	for dir := dir_name(rel); dir != ""; dir = dir_name(dir) do if app.status.marks[dir] == '!' do return '!'
	return 0
}

// --- watching the folder

watch_start :: proc() {
	if app.stream != nil {
		FS.EventStreamStop(app.stream)
		FS.EventStreamInvalidate(app.stream)
		FS.EventStreamRelease(app.stream)
		app.stream = nil
	}
	if app.root == "" || win.headless do return
	paths := [2]CF.StringRef{cfstr(app.root), nil}
	n: CF.Index = 1
	if app.repo != "" && app.repo != app.root { // the .git folder lives above
		git_dir := strings.concatenate({app.repo, "/.git"}, context.temp_allocator)
		paths[1] = cfstr(git_dir)
		n = 2
	}
	list := CF.ArrayCreate(nil, (^rawptr)(&paths[0]), n, &CF.kTypeArrayCallBacks)
	app.stream = FS.EventStreamCreate(nil, proc "c" (stream: FS.ConstFSEventStreamRef, info: rawptr, count: uint, paths: rawptr, flags: ^FS.EventStreamEventFlags, ids: ^FS.EventStreamEventId) {
		context = win.ctx
		list := ([^]cstring)(paths)
		for i in 0 ..< count {
			p := string(list[i])
			if at := strings.index(p, "/.git/"); at >= 0 {
				rest := p[at + 6:]
				if strings.has_prefix(rest, "objects") || strings.has_prefix(rest, "logs") || strings.has_prefix(rest, "hooks") do continue
				app.disk_git = true
			} else do app.disk_files = true
		}
		if app.disk_files || app.disk_git do wake_main()
	}, nil, list, ~FS.EventStreamEventId(0), 0.25, {.NoDefer})
	FS.EventStreamScheduleWithRunLoop(app.stream, CF.RunLoopGetMain(), CF.StringRef(CF.kRunLoopCommonModes))
	FS.EventStreamStart(app.stream)
}

// --- session: one small text file per folder, plus the name of the last folder

session_path :: proc(name: string) -> string {
	dir := app.state_dir
	os.make_directory_all(dir)
	return strings.concatenate({dir, "/", name}, context.temp_allocator)
}

folder_session :: proc() -> string {
	return session_path(fmt.tprintf("%016x", hash.fnv64a(transmute([]u8)app.root)))
}

session_save :: proc() {
	sb := strings.builder_make(context.temp_allocator)
	fmt.sbprintf(&sb, "root %s\nwidth %d\nzoom %f\nhidden %v\nview %d\ngit_split %f\ndiff_split %f\n", app.root, int(app.side_w), gfx.code_size, app.side_hidden, int(app.view), app.git_split, app.diff_split)
	for t, i in app.tabs do if t.buf != nil && t.buf.path != "" {
		fmt.sbprintf(&sb, "tab %d %d %d %s\n", i == app.active ? 1 : 0, t.buf.cursor, int(t.buf.scroll.y), t.buf.path)
	}
	for path in app.expanded do fmt.sbprintf(&sb, "open %s\n", path)
	_ = os.write_entire_file(folder_session(), sb.buf[:])
	_ = os.write_entire_file(session_path("last"), transmute([]u8)app.root)
}

session_load :: proc() {
	data, err := os.read_entire_file(folder_session(), context.temp_allocator)
	if err != nil do return
	active := 0
	for line in strings.split_lines(string(data), context.temp_allocator) {
		at := strings.index_byte(line, ' ')
		if at < 0 do continue
		value := line[at + 1:]
		switch line[:at] {
		case "width": app.side_w = clamp(f32(parse_uint(value)), 170, 900)
		case "zoom":
			z, _ := strconv.parse_f32(value)
			if z >= 8 && z <= 40 do app.saved_zoom = z
		case "git_split", "diff_split":
			f, _ := strconv.parse_f32(value)
			(line[:at] == "git_split" ? &app.git_split : &app.diff_split)^ = f > 0 && f < 1 ? f : 0
		case "hidden": app.side_hidden = value == "true"
		case "view": app.view = View(clamp(parse_uint(value), 0, len(View) - 1))
		case "open": app.expanded[strings.clone(value)] = true
		case "tab":
			f := strings.split_n(value, " ", 4, context.temp_allocator)
			if len(f) != 4 || !os.is_file(f[3]) do continue
			b := buffer_open(f[3])
			if b == nil do continue
			b.cursor = snap(b, parse_uint(f[1]))
			b.anchor = b.cursor
			b.scroll.y = f32(parse_uint(f[2]))
			append(&app.tabs, Tab{buf = b})
			if f[0] == "1" do active = len(app.tabs) - 1
		}
	}
	app.active = active
}

parse_uint :: proc(s: string) -> int {
	n := 0
	for c in s {
		if c < '0' || c > '9' do break
		n = n*10 + int(c - '0')
	}
	return n
}
