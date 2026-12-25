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

Job_Kind :: enum {Replace, Status, Log, Op, Diff, Commit_Files, Files, Search, Blame, Branches}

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
	repo:      string, // the folder it runs in
	names:     []string, // for Files and Search: only these folders in it, each a repository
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
	branch_shown: string, // says when a merge or a rebase is not finished
	unborn:    bool, // no commits yet
	joining:   enum {No, Merge, Rebase}, // stopped halfway, by a conflict most of the time
	upstream:  string,
	ahead, behind: int,
	commits:   [dynamic]Commit,
	files:     [dynamic]string,
	hits:      []File_Hits,
	hit_count: int,
	sides:     [2][]u8,
	args:      [2]string, // for Diff; for Replace what is searched and what replaces it
	changed, failed: int, // files, for Replace. text is one that failed and message says why, n counts matches
}

jobs: struct {
	mutex:   sync.Mutex,
	done:    [dynamic]^Job,
	pending: int, // main thread only
	path_mutex: sync.Mutex,
	login_path: string,
	search_gen: int, // atomic, older searches stop
	writing: bool,   // atomic, a Replace is changing files: not the moment to quit
}

job_make :: proc(kind: Job_Kind, repo: string) -> ^Job {
	j := new(Job)
	j.kind = kind
	_ = virtual.arena_init_growing(&j.arena)
	a := virtual.arena_allocator(&j.arena)
	j.repo = strings.clone(repo, a)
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
	ours := []string{"GIT_TERMINAL_PROMPT=", "GIT_OPTIONAL_LOCKS=", "GIT_LITERAL_PATHSPECS=", "GIT_EDITOR=", "GIT_SEQUENCE_EDITOR=", "PATH="}
	if jobs.login_path == "" do ours = ours[:len(ours) - 1]
	outer: for e in env { // of two with the same name, git would take the first
		for name in ours do if strings.has_prefix(e, name) do continue outer
		append(&out, e)
	}
	if jobs.login_path != "" do append(&out, strings.concatenate({"PATH=", jobs.login_path}))
	append(&out, "GIT_TERMINAL_PROMPT=0", "GIT_OPTIONAL_LOCKS=0", "GIT_LITERAL_PATHSPECS=1", "GIT_EDITOR=true")
	return out[:]
}

job_run :: proc(j: ^Job) {
	switch j.kind {
	case .Replace:
		replace_closed(j)
		sync.atomic_store(&jobs.writing, false)
	case .Status:
		out: string
		out, j.ok = git(j.repo, "status", "--porcelain=v1", "-b", "-z", "-uall", "--ignored=matching")
		if !j.ok do break
		parse_status(j, out)
		dir := strings.concatenate({j.repo, "/.git"})
		if link, err := os.read_entire_file(dir, context.allocator); err == nil { // a worktree or a submodule has a file that says where it is
			dir = strings.trim_space(strings.trim_prefix(string(link), "gitdir: "))
			if !strings.has_prefix(dir, "/") do dir = strings.concatenate({j.repo, "/", dir})
		}
		if os.exists(strings.concatenate({dir, "/MERGE_HEAD"})) do j.joining, j.branch_shown = .Merge, fmt.aprintf("%s, merging", j.branch)
		for name in ([]string{"/rebase-merge/head-name", "/rebase-apply/head-name"}) {
			if ref, err := os.read_entire_file(strings.concatenate({dir, name}), context.allocator); err == nil {
				j.joining = .Rebase
				j.branch = strings.trim_prefix(strings.trim_space(string(ref)), "refs/heads/")
				j.branch_shown = fmt.aprintf("%s, rebasing", j.branch)
			}
		}
	case .Log:
		out: string
		out, j.ok = git(j.repo, "log", "--branches", "--remotes", "HEAD", "--topo-order", "--decorate=full", "-n", fmt.aprint(j.n),
			"--format=%H%x1f%P%x1f%D%x1f%an%x1f%at%x1f%s", "-z")
		if j.ok do parse_log(j, out)
	case .Op:
		env := op_env()
		j.ok = true
		for op in j.ops {
			out, ok := run(j.repo, op, true, env)
			if !ok && strings.contains(string(out), "divergent branches") { // nothing says how to join them, so merge, as git always did
				out, ok = run(j.repo, {"git", "pull", "--no-rebase"}, true, env)
			}
			if !ok {
				j.ok = false
				j.message = strings.trim_space(string(out))
				if j.message == "" do j.message = strings.concatenate({strings.join(op[:min(2, len(op))], " "), " failed"})
				if j.what == "Commit" && len(j.ops) == 2 do run(j.repo, {"git", "reset", "-q"}, true, env) // nothing was staged before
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
		gone: map[string]bool // git still lists what was only deleted from disk
		for name in (len(j.names) > 0 ? j.names : []string{""}) {
			out, _ := git(name == "" ? j.repo : strings.concatenate({j.repo, "/", name}), "ls-files", "-z", "-d")
			for path in strings.split_iterator(&out, "\x00") do if path != "" do gone[name == "" ? path : strings.concatenate({name, "/", path})] = true
		}
		if len(gone) > 0 {
			n := 0
			for path in j.files do if !gone[path] {
				j.files[n] = path
				n += 1
			}
			resize(&j.files, n)
		}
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
			named := strings.trim_prefix(s, "No commits yet on ")
			s, j.unborn = named, len(named) < len(s)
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
			j.branch = s == "HEAD (no branch)" ? "no branch" : s
			j.branch_shown = j.branch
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

one_sided :: proc(c: Change) -> bool { // a conflict about whether there is a file, not about what is in it
	return is_conflict(c) && (c.x != c.y || c.x == 'D')
}

is_marker :: proc(line: string) -> bool { // what git writes around the two versions
	for m in ([]string{"<<<<<<< ", "||||||| ", ">>>>>>> "}) do if strings.has_prefix(line, m) do return true
	return line == "=======" || line == "|||||||"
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
		unix, _ := strconv.parse_i64(f[4])
		c := Commit{hash = f[0], parents = strings.fields(f[1]), refs = f[2], author = f[3], when_ = ago(unix), subject = f[5]}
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

list_files :: proc(j: ^Job) {
	list :: proc(j: ^Job, name: string, files: ^[dynamic]string) { // paths start with the name, if there is one
		dir := name == "" ? j.repo : strings.concatenate({j.repo, "/", name})
		if out, ok := git(dir, "ls-files", "-z", "-co", "--exclude-standard", "--deduplicate"); ok {
			for len(out) > 0 {
				n := strings.index_byte(out, 0)
				if n < 0 do break
				if n > 0 && out[n - 1] != '/' do append(files, name == "" ? out[:n] : strings.concatenate({name, "/", out[:n]}))
				out = out[n + 1:]
			}
			return
		}
		walk :: proc(j: ^Job, rel: string, files: ^[dynamic]string, depth: int) {
			full := rel == "" ? j.repo : strings.concatenate({j.repo, "/", rel})
			for e in read_dir(full) {
				if len(files) > 100_000 do return
				path := rel == "" ? e.name : strings.concatenate({rel, "/", e.name})
				if !e.dir do append(files, path)
				else if e.name[0] != '.' && e.name != "node_modules" && depth < 20 do walk(j, path, files, depth + 1)
			}
		}
		walk(j, name, files, 0)
	}
	if len(j.names) == 0 {
		list(j, "", &j.files)
		return
	}
	// starting git takes longer than the listing, so ask several at once
	Shared :: struct {j: ^Job, next: int, lists: [][dynamic]string}
	s := Shared{j = j, lists = make([][dynamic]string, len(j.names))}
	workers: [6]^thread.Thread
	for &w in workers do w = thread.create_and_start_with_poly_data(&s, proc(s: ^Shared) {
		context.allocator = virtual.arena_allocator(&s.j.arena)
		for {
			i := sync.atomic_add(&s.next, 1)
			if i >= len(s.lists) do return
			if s.j.kind == .Search && sync.atomic_load(&jobs.search_gen) != s.j.gen do return
			s.lists[i] = make([dynamic]string)
			list(s.j, s.j.names[i], &s.lists[i])
		}
	})
	for w in workers {
		thread.join(w)
		thread.destroy(w)
	}
	for l in s.lists do append(&j.files, ..l[:])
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
		if len(hits) >= MAX_HITS do return // hit_count then says there may be more
	}
}

// --- starting jobs from the main thread

// Asks for a new status, and a new graph if history may have changed. nil is every repository.
refresh_git :: proc(only: ^Repo = nil, log := true) {
	for r in app.repos do if only == nil || r == only {
		r.stale = true
		r.stale_log |= log
	}
	repos_pump()
}

// Starts the git jobs that are due: the current repository first, the others a few at a time.
// Only the current one needs its graph, the others get theirs when they are switched to.
repos_pump :: proc() {
	AT_ONCE :: 4
	running := 0
	for r in app.repos do if r.running do running += 1
	start :: proc(r: ^Repo) {
		r.stale, r.running = false, true
		job_start(job_make(.Status, r.path))
	}
	g := app.git
	if g.stale && !g.running {
		start(g)
		running += 1
	}
	if g.stale_log && !g.log_running {
		g.stale_log, g.log_running = false, true
		j := job_make(.Log, g.path)
		j.n = g.log_limit
		job_start(j)
	}
	if g.running && g.status == nil do return
	for r in app.repos do if r.stale && !r.running && running < AT_ONCE {
		start(r)
		running += 1
	}
}

// The common ways to fail in plain words, "" for the others.
git_reason :: proc(said: string) -> string {
	KNOWN :: [][2]string{
		{"would be overwritten", "It would overwrite files that you changed. Commit or discard those changes first."},
		{"cannot pull with rebase", "A pull that rebases needs all changes to be committed. Commit or discard them first."},
		{"mark them as resolved using git add", "Going on needs all changes to be staged. Stage or discard the others first."},
		{"[rejected]", "There are new commits on the other side. Sync again to get them first."},
		{"Could not resolve host", "The server was not found. Check the internet connection."},
		{"Connection refused", "The server did not answer. Check the internet connection."},
		{"timed out", "The server did not answer. Check the internet connection."},
		{"Authentication failed", "The server did not accept the sign-in. Sign in with git in a terminal, then try again."},
		{"could not read Username", "The server wants a sign-in. Sign in with git in a terminal, then try again."},
		{"Permission denied (publickey", "The server did not accept the SSH key."},
		{"'origin' does not appear to be a git repository", "This repository has no remote yet. Add one with “git remote add origin URL”."},
		{"does not appear to be a git repository", "There is no repository at the address of the remote. See it with “git remote -v”."},
		{"epository not found", "There is no repository at the address of the remote, or you may not see it. Check it with “git remote -v”."},
		{"unable to auto-detect email", "Git does not know who you are. Set user.name and user.email with “git config”."},
		{"index.lock", "Another git command is running here. Try again when it is done."},
	}
	for k in KNOWN do if strings.contains(said, k[0]) do return k[1]
	return ""
}

// Runs git commands one after the other, stopping at the first failure.
git_busy :: proc() -> bool { // one command at a time, and never drop one silently
	if app.op_running == "" do return false
	notify(fmt.tprintf("%s is still running. Try again when it is done.", app.op_running))
	return true
}

git_op :: proc(r: ^Repo, what: string, ops: ..[]string) {
	if r.path == "" || git_busy() do return
	set_repo(r)
	j := job_make(.Op, r.path)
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

// Searches the current repository or all of them, or the same place as an earlier search.
start_search :: proc(like: ^Job = nil) {
	app.search_due = {}
	gen := sync.atomic_add(&jobs.search_gen, 1) + 1
	needle := string(app.search.text[:])
	if needle == "" || app.root == "" {
		job_free(app.results)
		app.results = nil
		app.searching = false
		return
	}
	wide := like != nil ? len(like.names) > 0 : app.multi && app.search_all
	j := job_make(.Search, like != nil ? like.repo : wide ? app.root : base_dir())
	a := virtual.arena_allocator(&j.arena)
	j.gen = gen
	if wide do j.names = repo_names(a)
	j.text = strings.clone(needle, a)
	j.match_case = app.match_case
	app.searching = true
	job_start(j)
}

can_replace :: proc() -> bool { // only what the list shows, so never while it is out of date
	return app.results != nil && app.results.hit_count > 0 && app.op_running == "" && !app.searching && app.search_due == {}
}

// Replaces one hit, one file, or everything found. Files are matched again as they are now, the results may be old.
// Open files change through their buffer, the others in a job. One hit or one file opens a tab, so it can be undone.
replace_in_files :: proc(only: ^File_Hits = nil, hit: ^Hit = nil) {
	if git_busy() || !can_replace() do return
	from := app.results
	j := job_make(.Replace, from.repo)
	a := virtual.arena_allocator(&j.arena)
	j.match_case = from.match_case
	needle := j.match_case ? strings.clone(from.text, a) : strings.to_lower(from.text, a)
	with := strings.clone(string(app.search_with.text[:]), a)
	j.args = {needle, with}
	if len(from.names) > 0 do j.names = repo_names(a)
	paths := make([dynamic]string, context.temp_allocator)
	if only != nil do append(&paths, only.path)
	else if from.hit_count >= MAX_HITS do append(&paths, ..from.files[:]) // the search stopped early, so look everywhere
	else do for f in from.hits do append(&paths, f.path)

	sb: strings.Builder
	strings.builder_init(&sb)
	defer strings.builder_destroy(&sb)
	for rel in paths {
		path := strings.concatenate({j.repo, "/", rel}, context.temp_allocator)
		strings.builder_reset(&sb)
		b: ^Buffer
		if only != nil {
			b = open_file(path)
			if b == nil {
				job_free(j)
				return
			}
		} else do for t in app.tabs do if t.buf != nil && t.buf.path == path do b = t.buf
		if b == nil {
			append(&j.files, strings.clone(rel, a))
			continue
		}
		buffer_reload(b)
		if b.binary do continue
		n := 0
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
			cursor, anchor := moved(b.cursor, first, end, len(s)), moved(b.anchor, first, end, len(s))
			b.group += 1
			edit(b, first, end, s)
			b.group += 1
			if only == nil {
				b.cursor, b.anchor = snap(b, cursor), snap(b, anchor)
				b.reveal = false
			}
			buffer_save(b)
		}
		if b.conflict || b.dirty {
			j.failed += 1
			j.text, j.message = strings.clone(rel, a), strings.clone(b.save_error != nil ? error_text(b.save_error) : "it changed on disk", a)
		} else {
			j.changed += 1
			j.n += n
		}
	}
	if len(j.files) == 0 {
		replace_done(j)
		return
	}
	delete(app.op_running)
	app.op_running = strings.clone("Replace")
	sync.atomic_store(&jobs.writing, true)
	job_start(j)
}

replace_closed :: proc(j: ^Job) { // the files that are not open, on a thread
	sb: strings.Builder
	strings.builder_init(&sb, runtime.heap_allocator())
	defer strings.builder_destroy(&sb)
	needle, with := j.args[0], j.args[1]
	for rel in j.files {
		path := strings.concatenate({j.repo, "/", rel})
		strings.builder_reset(&sb)
		n := 0
		cpath := strings.clone_to_cstring(path, context.temp_allocator)
		st: posix.stat_t
		if posix.lstat(cpath, &st) != .OK || !posix.S_ISREG(st.st_mode) || st.st_size >= MAX_SEARCH_SIZE do continue
		raw, err := os.read_entire_file(path, runtime.heap_allocator())
		defer delete(raw, runtime.heap_allocator())
		if err == nil {
			if is_binary(raw) do continue
			// raw bytes, so line endings stay as they are
			first := find_next(raw, needle, 0, j.match_case)
			if first < 0 do continue
			strings.write_bytes(&sb, raw[:first])
			end: int
			_, end, n = replace_matches(&sb, raw, needle, with, j.match_case)
			strings.write_bytes(&sb, raw[end:])
			err = os.write_entire_file(path, sb.buf[:])
		}
		if err != nil {
			j.failed += 1
			j.text, j.message = rel, strings.clone(error_text(err))
			continue
		}
		j.changed += 1
		j.n += n
	}
}

replace_done :: proc(j: ^Job) {
	count, files, failed := j.n, j.changed, j.failed
	msg := count == 0 ? "Nothing replaced" : fmt.tprintf("Replaced %d match%s in %d file%s", count, count == 1 ? "" : "es", files, files == 1 ? "" : "s")
	if failed == 1 do msg = fmt.tprintf("%s. Could not change %s: %s.", msg, j.text, j.message)
	if failed > 1 do msg = fmt.tprintf("%s. Could not change %d files, such as %s: %s.", msg, failed, j.text, j.message)
	if count == 0 && failed == 0 do msg = "The files have changed. Searching again."
	notify(msg, bad = failed > 0)
	app.disk_files = true
	refresh_git(len(j.names) > 0 ? nil : repo_of(j.repo), log = false)
	if app.results != nil do start_search(app.results)
	job_free(j)
}

load_diff :: proc(d: ^Diff) {
	j := job_make(.Diff, d.repo)
	a := virtual.arena_allocator(&j.arena)
	j.text = strings.clone(d.path, a)
	j.what = strings.clone(d.key, a)
	j.args = {strings.clone(d.args[0], a), strings.clone(d.args[1], a)}
	job_start(j)
}

job_finished :: proc(j: ^Job) {
	jobs.pending -= 1
	win.redraw = true
	r := repo_find(j.repo)
	switch j.kind {
	case .Replace:
		delete(app.op_running)
		app.op_running = ""
		replace_done(j)
	case .Status:
		if r == nil { // from a folder that was closed
			job_free(j)
			return
		}
		r.running = false
		r.failed = !j.ok
		app.pal_dirty = true // the branches show the current one
		if !j.ok {
			job_free(j)
			return
		}
		if app.notice_until == {} && !app.notice_bad && r.status != nil && slice.any_of_proc(r.status.changes[:], is_conflict) && !slice.any_of_proc(j.changes[:], is_conflict) {
			app.notice_until = time.tick_now() // it was about the conflicts, solved outside the app
		}
		job_free(r.status)
		r.status = j
		if b := active_buffer(); b != nil && repo_of(b.path) == r && app.blame_key != {} && app.blame_due == {} do app.blame_due = time.tick_now() // it may be committed now
		for t in app.tabs do if d := t.diff; d != nil && d.repo == r.path && (d.args[1] == "" || strings.has_prefix(d.args[1], ":")) do load_diff(d)
	case .Log:
		if r != nil do r.log_running, r.log_failed = false, !j.ok
		if r == nil || !j.ok {
			job_free(j)
			return
		}
		if r.log != nil { // keep commits expanded
			for &old in r.log.commits do if old.open && old.files != nil {
				for &c in j.commits do if c.hash == old.hash {
					c.files, c.open = old.files, true
					old.files = nil
					break
				}
			}
		}
		job_free(r.log)
		r.log = j
	case .Op:
		delete(app.op_running)
		app.op_running = ""
		if j.ok && j.what != "Fetch" && app.notice_until == {} do app.notice_until = time.tick_now()
		if !j.ok && !(j.what == "Fetch" && len(j.ops[0]) == 3) { // the one nobody asked for is quiet
			where_ := app.multi ? fmt.tprintf(" in %s", r != nil ? r.name : base_name(j.repo)) : ""
			if strings.contains(j.message, "CONFLICT") do notify(fmt.tprintf("Both sides changed the same files%s\nResolve those marked with C and stage them to go on.", where_), stay = true)
			else if why := git_reason(j.message); why != "" do notify(fmt.tprintf("%s failed%s\n%s", j.what, where_, why), bad = true, more = j.message)
			else do notify(fmt.tprintf("%s failed%s\n%s", j.what, where_, j.message), bad = true)
		}
		if j.ok && (j.what == "Commit" || j.what == "Finish Merge" || j.what == "Continue Rebase") && r != nil {
			if r == app.git do set_field(&app.commit, "")
			delete(r.draft)
			r.draft = ""
		}
		for t in app.tabs do if t.buf != nil do buffer_reload(t.buf)
		tree_build()
		if r != nil do refresh_git(r)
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
		if r != nil && r.log != nil do for &c in r.log.commits do if c.hash == j.text && c.files == nil {
			c.files = j
			return
		}
		job_free(j)
	case .Files:
		wide := len(j.names) > 0
		if j.repo != (wide ? app.root : base_dir()) {
			job_free(j)
			return
		}
		if wide do app.all_loading = false
		list := wide ? &app.all_files : &app.files
		job_free(list^)
		list^ = j
		app.pal_dirty = true
	case .Branches:
		if r == nil || r != app.git {
			job_free(j)
			return
		}
		job_free(app.branches)
		app.branches = j
		app.pal_dirty = true
	case .Search:
		if j.gen != sync.atomic_load(&jobs.search_gen) {
			job_free(j)
			return
		}
		if old := app.results; old != nil && old.text == j.text && old.repo == j.repo && len(old.names) == len(j.names) { // refreshed: keep the place
			for f in old.hits do if f.closed do for &g in j.hits do if g.path == f.path do g.closed = true
		} else do app.search_scroll = 0
		job_free(app.results)
		app.results = j
		app.searching = false
	case .Blame:
		if b := active_buffer(); b == nil || b.path != j.text || app.blame_key[1] != j.n {
			job_free(j)
			return
		}
		job_free(app.blame)
		app.blame = j
	}
}

// --- repositories: the folder and those inside it, or else the one it is in

Repo :: struct {
	path:         string,
	name:         string, // to show: the folder, or the path when two have the same
	log_failed:   bool, // the history could not be read, or there is none
	status, log:  ^Job,
	stale, stale_log, running, log_running: bool,
	log_limit:    int,
	folded:       bool, // in the list of changes
	shut:         [2]bool, // its staged changes, the others
	failed:       bool, // the last git status
	draft:        string, // commit message, while another repository is current
	used:         int, // higher is more recent, 0 is never
	last_fetch:   time.Tick,
}

no_repo: Repo // current when there is none, so app.git is never nil

under :: proc(path, dir: string) -> bool {
	return dir != "" && strings.has_prefix(path, dir) && (len(path) == len(dir) || path[len(dir)] == '/')
}

repo_of :: proc(path: string) -> ^Repo {
	#reverse for r in app.repos do if under(path, r.path) do return r // the outer one is first, so it is tried last
	return nil
}

repo_find :: proc(path: string) -> ^Repo {
	for r in app.repos do if r.path == path do return r
	return nil
}

repo_names :: proc(a: runtime.Allocator) -> []string { // paths in the open folder, "" is the folder itself
	names := make([]string, len(app.repos), a)
	for r, i in app.repos do names[i] = strings.clone(strings.trim_prefix(r.path[len(app.root):], "/"), a)
	return names
}

repos_by_use :: proc() -> []^Repo { // then those with changes, then by name
	out := slice.clone(app.repos[:], context.temp_allocator)
	slice.stable_sort_by(out, proc(a, b: ^Repo) -> bool {
		if a.used != b.used do return a.used > b.used
		return change_count(a) > 0 && change_count(b) == 0
	})
	return out
}

change_count :: proc(r: ^Repo) -> int {return r.status == nil ? 0 : len(r.status.changes)}

base_dir :: proc() -> string { // what "go to file", search and "new file" are about
	return app.multi ? app.git.path : app.root
}

repo_free :: proc(r: ^Repo) {
	job_free(r.status)
	job_free(r.log)
	delete(r.path)
	delete(r.name)
	delete(r.draft)
	free(r)
}

// Finds the repositories again, keeping what is known about those that are still there.
repos_scan :: proc() {
	paths := make([dynamic]string, context.temp_allocator)
	has_git :: proc(dir: string) -> bool {return os.exists(strings.concatenate({dir, "/.git"}, context.temp_allocator))}
	if app.root != "" && has_git(app.root) { // it and those up to two folders down, also in ignored folders
		append(&paths, app.root)
		for e in read_dir(app.root, context.temp_allocator) do if e.dir && e.name[0] != '.' && e.name != "node_modules" && e.name != "vendor" {
			dir := strings.concatenate({app.root, "/", e.name}, context.temp_allocator)
			if has_git(dir) do append(&paths, dir)
			else do for sub in read_dir(dir, context.temp_allocator) do if sub.dir {
				path := strings.concatenate({dir, "/", sub.name}, context.temp_allocator)
				if has_git(path) do append(&paths, path)
			}
		}
		app.multi = len(paths) > 1
	} else if app.root != "" {
		for e in read_dir(app.root, context.temp_allocator) do if e.dir {
			path := strings.concatenate({app.root, "/", e.name}, context.temp_allocator)
			if has_git(path) do append(&paths, path)
		}
		app.multi = len(paths) > 0
	}
	// Last, because a folder of repositories can itself be inside a repository, which ignores it.
	if len(paths) == 0 do if repo := find_repo(app.root); repo != "" do append(&paths, repo)
	same := len(paths) == len(app.repos)
	if same do for r, i in app.repos do if r.path != paths[i] do same = false
	if same do return

	old := slice.clone(app.repos[:], context.temp_allocator)
	clear(&app.repos)
	for path in paths {
		r: ^Repo
		for &o in old do if o != nil && o.path == path {
			r = o
			o = nil
		}
		if r == nil {
			r = new(Repo)
			r.path = strings.clone(path)
			r.stale, r.stale_log = true, true
			r.log_limit = 200
		}
		append(&app.repos, r)
	}
	for r in app.repos {
		same_name := 0
		for o in app.repos do if base_name(o.path) == base_name(r.path) do same_name += 1
		delete(r.name)
		r.name = strings.clone(same_name > 1 && under(r.path, app.root) && r.path != app.root ? r.path[len(app.root) + 1:] : base_name(r.path))
	}
	for o in old do if o != nil {
		if o == app.git {
			app.git = &no_repo
			set_field(&app.commit, "")
		}
		repo_free(o)
	}
	app.pal_dirty = true
	if app.git == &no_repo do app.seen_tab = nil // take the one of the open tab, or the first
}

set_repo :: proc(r: ^Repo) {
	if r == app.git do return
	if app.git != &no_repo {
		delete(app.git.draft)
		app.git.draft = strings.clone(string(app.commit.text[:]))
	}
	app.git = r
	app.uses += 1
	r.used = app.uses
	set_field(&app.commit, r.draft)
	app.commit.anchor = app.commit.cursor
	app.log_scroll = 0
	app.git_reveal = true
	job_free(app.files)
	job_free(app.branches)
	app.files, app.branches = nil, nil
	win.redraw = true
	wake_main() // the next turn starts the jobs it needs
}

active_tab :: proc() -> rawptr {
	if app.active >= len(app.tabs) do return nil
	t := app.tabs[app.active]
	return t.buf != nil ? rawptr(t.buf) : rawptr(t.diff)
}

// The repository of a tab becomes the current one when the tab does. Picking another after that is fine.
follow_tab :: proc() {
	if tab := active_tab(); tab != app.seen_tab {
		app.seen_tab = tab
		if tab != nil {
			t := app.tabs[app.active]
			if r := repo_of(t.buf != nil ? t.buf.path : t.diff.path); r != nil do set_repo(r)
			if t.buf != nil do tree_reveal(t.buf.path)
		}
	}
	if app.git == &no_repo && len(app.repos) > 0 do set_repo(app.repos[0])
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
	if app.root == "" || !under(path, app.root) || path == app.root do return
	changed := false
	for dir := dir_name(path); len(dir) > len(app.root); dir = dir_name(dir) {
		if !app.expanded[dir] {
			app.expanded[strings.clone(dir)] = true
			changed = true
		}
	}
	if changed do tree_build()
	delete(app.tree_reveal)
	app.tree_reveal = strings.clone(path)
}

// Status letter for an absolute path, 0 when clean.
mark_of :: proc(path: string) -> u8 {
	r := repo_of(path)
	return r == nil ? 0 : mark_in(r, path)
}

mark_in :: proc(r: ^Repo, path: string) -> u8 {
	if r.status == nil || path == r.path do return 0
	rel := path[len(r.path) + 1:]
	if m, ok := r.status.marks[rel]; ok do return m
	for dir := dir_name(rel); dir != ""; dir = dir_name(dir) do if r.status.marks[dir] == '!' do return '!'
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
	if !app.multi && app.git.path != "" && app.git.path != app.root { // the .git folder lives above
		git_dir := strings.concatenate({app.git.path, "/.git"}, context.temp_allocator)
		paths[1] = cfstr(git_dir)
		n = 2
	}
	list := CF.ArrayCreate(nil, (^rawptr)(&paths[0]), n, &CF.kTypeArrayCallBacks)
	app.stream = FS.EventStreamCreate(nil, proc "c" (stream: FS.ConstFSEventStreamRef, info: rawptr, count: uint, paths: rawptr, flags: ^FS.EventStreamEventFlags, ids: ^FS.EventStreamEventId) {
		context = win.ctx
		list := ([^]cstring)(paths)
		flags := ([^]FS.EventStreamEventFlags)(flags)
		wake := false
		for i in 0 ..< count {
			p := string(list[i])
			r := repo_of(p)
			lost := flags[i] & {.MustScanSubDirs, .UserDropped, .KernelDropped} != {} // anything below may have changed
			if at := strings.index(p, "/.git/"); at >= 0 {
				rest := p[at + 6:]
				if strings.has_prefix(rest, "objects") || strings.has_prefix(rest, "logs") || strings.has_prefix(rest, "hooks") do continue
				if r != nil do r.stale, r.stale_log = true, true
				if strings.has_prefix(rest, "modules/") && !strings.contains(rest, "/objects") && !strings.contains(rest, "/logs") {
					for o in app.repos do o.stale, o.stale_log = true, true // of a submodule, kept in the outer repository
				}
			} else {
				app.disk_files = true
				if r != nil do r.stale = true
			}
			// a repository that the outer one does not ignore, such as a submodule, is a change there too
			if r != nil && r != app.repos[0] && under(r.path, app.repos[0].path) && mark_in(app.repos[0], r.path) != '!' do app.repos[0].stale = true
			if lost do for o in app.repos do if r == nil || o == r do o.stale, o.stale_log = true, true
			wake = true
		}
		if wake do wake_main()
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
	fmt.sbprintf(&sb, "root %s\nwidth %d\nzoom %f\nhidden %v\nview %d\ngit_split %f\ndiff_split %f\ndiff_as %d\n", app.root, int(app.side_w), app.zoom*15, app.side_hidden, int(app.view), app.git_split, app.diff_split, int(app.diff_as))
	for t, i in app.tabs do if t.buf != nil && t.buf.path != "" {
		fmt.sbprintf(&sb, "tab %d %d %d %s\n", i == app.active ? 1 : 0, t.buf.cursor, int(max(t.buf.scroll.y, 0)), t.buf.path)
	}
	for path in app.expanded do fmt.sbprintf(&sb, "open %s\n", path)
	if app.multi do for r in app.repos do if r.folded do fmt.sbprintf(&sb, "fold %s\n", r.path)
	if app.multi do for r in repos_by_use() do if r.used > 0 do fmt.sbprintf(&sb, "repo %s\n", r.path)
	_ = os.write_entire_file(folder_session(), sb.buf[:])
	_ = os.write_entire_file(session_path("last"), transmute([]u8)app.root)
}

session_load :: proc() {
	data, err := os.read_entire_file(folder_session(), context.temp_allocator)
	if err != nil do return
	active := 0
	repo: ^Repo
	used := 1000
	for line in strings.split_lines(string(data), context.temp_allocator) {
		at := strings.index_byte(line, ' ')
		if at < 0 do continue
		value := line[at + 1:]
		switch line[:at] {
		case "width": app.side_w = clamp(f32(parse_uint(value)), 170, 900)
		case "zoom":
			z, _ := strconv.parse_f32(value)
			if z >= 8 && z <= 40 do app.zoom = z/15 // the size of the code
		case "git_split", "diff_split":
			f, _ := strconv.parse_f32(value)
			(line[:at] == "git_split" ? &app.git_split : &app.diff_split)^ = f > 0 && f < 1 ? f : 0
		case "diff_as": app.diff_as = type_of(app.diff_as)(clamp(parse_uint(value), 0, 2))
		case "hidden": app.side_hidden = value == "true"
		case "view": app.view = View(clamp(parse_uint(value), 0, len(View) - 1))
		case "repo": // most recently used first
			if r := repo_find(value); r != nil {
				if repo == nil do repo = r
				r.used = used
				used -= 1
			}
		case "fold": if r := repo_find(value); r != nil do r.folded = true
		case "open": app.expanded[strings.clone(value)] = true
		case "tab":
			f := strings.split_n(value, " ", 4, context.temp_allocator)
			if len(f) != 4 || !os.is_file(f[3]) do continue
			b, _ := buffer_open(f[3])
			if b == nil do continue
			b.cursor = snap(b, parse_uint(f[1]))
			b.anchor = b.cursor
			b.scroll.y = f32(parse_uint(f[2]))
			append(&app.tabs, Tab{buf = b})
			if f[0] == "1" do active = len(app.tabs) - 1
		}
	}
	app.active = active
	if repo != nil {
		app.uses = 1000
		set_repo(repo)
		app.seen_tab = active_tab() // the tab may be from another one, that is how it was left
	}
}

parse_uint :: proc(s: string) -> int {
	n := 0
	for c in s {
		if c < '0' || c > '9' do break
		n = n*10 + int(c - '0')
	}
	return n
}
