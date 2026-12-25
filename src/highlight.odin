package slab

// One hand-written lexer for every language, driven by a small table.
// It works a line at a time; the state carried between lines fits in a byte.

import "core:path/filepath"
import "core:strings"

Lang :: enum u8 {Plain, Ts, Php, Odin, C, Go, Rust, Swift, Python, Shell, Json, Css, Html, Sql, Yaml, Markdown}

Token_Kind :: enum u8 {Text, Keyword, String, Number, Comment, Function, Type, Const, Variable, Tag, Punct, Heading, Bold, Italic}
Token :: struct {start, end: int, kind: Token_Kind}

Lang_Info :: struct {
	exts:        string, // space separated, with spaces at both ends
	keywords:    string,
	constants:   string,
	line, line2: string, // line comments
	open, close: string, // block comment
	backtick:    bool,   // multi-line strings in backticks
	multi:       bool,   // ordinary quotes may span lines
	nocase:      bool,
}

LANGS := [Lang]Lang_Info{
	.Plain = {},
	.Ts = {
		exts = " ts tsx js jsx mjs cjs mts cts ",
		keywords = " import export from as default const let var function return if else for while do switch case break continue new delete typeof instanceof in of class extends implements interface type enum namespace declare abstract public private protected readonly static async await yield try catch finally throw void satisfies keyof infer is get set super with debugger ",
		constants = " true false null undefined this NaN Infinity string number boolean any unknown never object bigint symbol ",
		line = "//", open = "/*", close = "*/", backtick = true,
	},
	.Php = {
		exts = " php phtml inc ",
		keywords = " abstract and as break callable case catch class clone const continue declare default do echo else elseif empty enddeclare endfor endforeach endif endswitch endwhile enum extends final finally fn for foreach function global goto if implements include include_once instanceof insteadof interface isset list match namespace new or print private protected public readonly require require_once return static switch throw trait try unset use var while xor yield from ",
		constants = " true false null self parent int float string bool array mixed void object iterable never ",
		line = "//", line2 = "#", open = "/*", close = "*/", multi = true, nocase = true,
	},
	.Odin = {
		exts = " odin ",
		keywords = " package import foreign proc struct union enum bit_set bit_field map dynamic if else when for in not_in switch case break continue fallthrough return defer using do where distinct cast transmute auto_cast or_else or_return or_break or_continue matrix asm context ",
		constants = " true false nil int uint i8 i16 i32 i64 u8 u16 u32 u64 f16 f32 f64 string cstring rawptr bool b8 b32 rune byte any typeid uintptr ",
		line = "//", open = "/*", close = "*/", backtick = true,
	},
	.C = {
		exts = " c h cc cpp cxx hpp hh m mm metal glsl java cs kt zig ",
		keywords = " auto break case class const constexpr continue default delete do else enum extern for friend goto if inline namespace new operator private protected public register return sizeof static struct switch template this throw try catch typedef typename union using virtual volatile while override final package import extends implements interface fun val var fn pub defer comptime ",
		constants = " true false null nullptr NULL int char short long float double void unsigned signed bool size_t uint8_t uint16_t uint32_t uint64_t int8_t int16_t int32_t int64_t ",
		line = "//", open = "/*", close = "*/",
	},
	.Go = {
		exts = " go ",
		keywords = " break case chan const continue default defer else fallthrough for func go goto if import interface map package range return select struct switch type var ",
		constants = " true false nil iota int int8 int16 int32 int64 uint uint8 uint16 uint32 uint64 float32 float64 string bool byte rune error any ",
		line = "//", open = "/*", close = "*/", backtick = true,
	},
	.Rust = {
		exts = " rs ",
		keywords = " as async await break const continue crate dyn else enum extern fn for if impl in let loop match mod move mut pub ref return static struct super trait type unsafe use where while ",
		constants = " true false self Self i8 i16 i32 i64 isize u8 u16 u32 u64 usize f32 f64 bool char str ",
		line = "//", open = "/*", close = "*/",
	},
	.Swift = {
		exts = " swift ",
		keywords = " actor as associatedtype async await break case catch class continue default defer deinit do else enum extension fallthrough fileprivate final for func guard if import in init inout internal is let mutating open operator override private protocol public repeat return static struct subscript super switch throw throws try typealias var weak where while some any ",
		constants = " true false nil self Self ",
		line = "//", open = "/*", close = "*/",
	},
	.Python = {
		exts = " py pyi ",
		keywords = " and as assert async await break class continue def del elif else except finally for from global if import in is lambda match case nonlocal not or pass raise return try while with yield ",
		constants = " True False None self cls int str float bool list dict set tuple bytes ",
		line = "#",
	},
	.Shell = {
		exts = " sh bash zsh fish env ",
		keywords = " if then else elif fi for while until do done case esac in function select return break continue local export readonly declare set unset source alias trap exit shift ",
		constants = " true false ",
		line = "#", multi = true,
	},
	.Json = {exts = " json jsonc json5 lock ", constants = " true false null ", line = "//", open = "/*", close = "*/"},
	.Css = {exts = " css scss less ", keywords = " @media @import @keyframes @layer @apply @theme @use @include @mixin @supports @font-face ", open = "/*", close = "*/"},
	.Html = {exts = " html htm xml svg vue svelte astro plist ", open = "<!--", close = "-->"},
	.Sql = {
		exts = " sql ",
		keywords = " select from where and or not in is as on join left right inner outer full cross group by order having limit offset insert into values update set delete create table alter drop index view primary key foreign references default unique constraint if exists case when then else end union all distinct between like asc desc with begin commit rollback ",
		constants = " null true false int integer bigint varchar text date datetime timestamp boolean decimal ",
		line = "--", open = "/*", close = "*/", multi = true, nocase = true,
	},
	.Yaml = {exts = " yml yaml toml ini conf cfg gitignore dockerignore editorconfig properties ", constants = " true false null yes no ", line = "#"},
	.Markdown = {exts = " md markdown mdx "},
}

lang_from_path :: proc(path: string) -> Lang {
	ext := filepath.ext(path)
	key := strings.concatenate({" ", len(ext) > 1 ? strings.to_lower(ext[1:], context.temp_allocator) : "-", " "}, context.temp_allocator)
	for info, lang in LANGS do if strings.contains(info.exts, key) do return lang
	switch filepath.base(path) {
	case "Makefile", "Dockerfile", ".bashrc", ".bash_profile", ".zshrc", ".profile":
		return .Shell
	}
	return .Plain
}

comment_marks :: proc(lang: Lang) -> (open, close: string) {
	i := &LANGS[lang]
	if i.line != "" do return i.line, ""
	return i.open, i.close
}

word_in :: proc(list, word: string) -> bool {
	for i := 0; i < len(list); {
		at := strings.index(list[i:], word)
		if at < 0 do return false
		at += i
		if list[at - 1] == ' ' && list[at + len(word)] == ' ' do return true
		i = at + 1
	}
	return false
}

is_ident :: proc(c: u8) -> bool {
	return c == '_' || c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z' || c >= '0' && c <= '9' || c >= 0x80
}

M_CODE :: 0
M_COMMENT :: 1
M_TEMPLATE :: 2
M_TRIPLE :: 3
M_TEMPLATE_EXPR :: 4 // inside ${ }, brace depth in the high bits
M_DOUBLE :: 5
M_SINGLE :: 6
M_FENCE :: 7

LEX_LIMIT :: 20_000 // bytes per line; the rest of a minified line stays plain

lex_states :: proc(lang: Lang, text: []u8, lines: []int, states: ^[dynamic]u8, nest: ^[dynamic]i8) {
	resize_dynamic_array(states, len(lines))
	resize_dynamic_array(nest, len(lines))
	states[0] = 0
	for i in 0 ..< len(lines) - 1 do states[i + 1] = lex_line(lang, string(text[lines[i]:lines[i + 1] - 1]), states[i], nil, &nest[i])
}

// Appends the tokens of one line to out (when not nil) and returns the state for the next line.
lex_line :: proc(lang: Lang, line: string, state: u8, out: ^[dynamic]Token, nest: ^i8 = nil) -> u8 {
	open := 0
	defer if nest != nil do nest^ = i8(clamp(open, -100, 100))
	put :: proc(out: ^[dynamic]Token, start, end: int, kind: Token_Kind) {
		if out == nil || start >= end do return
		if n := len(out); n > 0 && out[n - 1].kind == kind && out[n - 1].end == start do out[n - 1].end = end
		else do append(out, Token{start, end, kind})
	}
	s := line[:min(len(line), LEX_LIMIT)]
	defer if len(line) > LEX_LIMIT do put(out, LEX_LIMIT, len(line), .Text)
	info := &LANGS[lang]
	if lang == .Plain {
		put(out, 0, len(s), .Text)
		return 0
	}
	if lang == .Markdown {
		t := strings.trim_left_space(s)
		if strings.has_prefix(t, "```") {
			put(out, 0, len(s), .Comment)
			return state == M_FENCE ? M_CODE : M_FENCE
		}
		if state == M_FENCE {
			put(out, 0, len(s), .String)
			return state
		}
		if h := strings.trim_left(t, "#"); len(h) < len(t) && len(t) - len(h) <= 6 && (h == "" || h[0] == ' ' || h[0] == '\t') { // not #tag
			put(out, 0, len(s), .Heading)
			return 0
		}
		from := 0
		for i := 0; i < len(s); {
			c := s[i]
			if c != '`' && c != '*' && c != '_' {
				i += 1
				continue
			}
			n := 1 // `code`, *italic*, **bold**, the same with _
			for i + n < len(s) && s[i + n] == c do n += 1
			mark := s[i:i + n]
			end := i + n < len(s) ? strings.index(s[i + n:], mark) : -1
			if c != '`' && (n > 3 || end <= 0 || s[i + n] == ' ' || s[i + n + end - 1] == ' ' || c == '_' && (i > 0 && is_ident(s[i - 1]) || i + 2*n + end < len(s) && is_ident(s[i + 2*n + end]))) do end = -1
			if end < 0 {
				i += n
				continue
			}
			put(out, from, i, .Text)
			from = i + 2*n + end
			put(out, i, from, c == '`' ? .String : n == 1 ? .Italic : .Bold)
			i = from
		}
		put(out, from, len(s), .Text)
		return 0
	}

	mode, depth := state & 7, state >> 3
	i := 0
	prev: u8 = 0 // last significant character
	for i < len(s) {
		start := i
		switch mode {
		case M_COMMENT:
			end := strings.index(s[i:], info.close)
			if end < 0 {
				put(out, i, len(s), .Comment)
				return state & 7 == M_COMMENT ? state : M_COMMENT
			}
			i += end + len(info.close)
			put(out, start, i, .Comment)
			mode = M_CODE
			continue
		case M_TRIPLE:
			end := strings.index(s[i:], `"""`)
			if end < 0 {
				put(out, i, len(s), .String)
				return M_TRIPLE
			}
			i += end + 3
			put(out, start, i, .String)
			mode = M_CODE
			continue
		case M_TEMPLATE, M_DOUBLE, M_SINGLE:
			quote: u8 = mode == M_TEMPLATE ? '`' : mode == M_DOUBLE ? '"' : '\''
			closed := false
			for i < len(s) {
				if s[i] == '\\' && !(mode == M_TEMPLATE && lang != .Ts) {
					i += 2
					continue
				}
				if s[i] == quote {
					i += 1
					closed = true
					break
				}
				if mode == M_TEMPLATE && lang == .Ts && s[i] == '$' && i + 1 < len(s) && s[i + 1] == '{' do break
				i += 1
			}
			i = min(i, len(s))
			put(out, start, i, .String)
			prev = '"'
			if closed do mode = M_CODE
			else if i < len(s) {
				put(out, i, i + 2, .Keyword)
				i += 2
				mode, depth = M_TEMPLATE_EXPR, 0
				prev = 0
			}
			continue
		}

		c := s[i]
		if c == ' ' || c == '\t' {
			for i < len(s) && (s[i] == ' ' || s[i] == '\t') do i += 1
			continue
		}
		rest := s[i:]
		if info.line != "" && strings.has_prefix(rest, info.line) || info.line2 != "" && strings.has_prefix(rest, info.line2) && !strings.has_prefix(rest, "#[") {
			// In shell and YAML a # only starts a comment after a space.
			if c != '#' || i == 0 || s[i - 1] == ' ' || s[i - 1] == '\t' || lang == .Php || lang == .Python {
				put(out, i, len(s), .Comment)
				i = len(s)
				break
			}
		}
		if info.open != "" && strings.has_prefix(rest, info.open) {
			mode = M_COMMENT
			i += len(info.open)
			put(out, start, i, .Comment)
			if depth > 0 || state & 7 == M_TEMPLATE_EXPR do depth = 0
			continue
		}
		if mode == M_TEMPLATE_EXPR {
			if c == '{' do depth = min(depth + 1, 31)
			if c == '}' {
				if depth == 0 {
					put(out, i, i + 1, .Keyword)
					i += 1
					mode = M_TEMPLATE
					continue
				}
				depth -= 1
			}
		}

		switch {
		case c == '"' && strings.has_prefix(rest, `"""`) && (lang == .Python || lang == .Swift):
			i += 3
			put(out, start, i, .String)
			mode = M_TRIPLE
			continue
		case c == '`' && info.backtick && mode == M_CODE:
			i += 1
			put(out, start, i, .String)
			mode = M_TEMPLATE
			continue
		case (c == '"' || c == '\'') && info.multi:
			i += 1
			put(out, start, i, .String)
			mode = c == '"' ? M_DOUBLE : M_SINGLE
			continue
		case c == '"' || c == '\'' || c == '`':
			j := i + 1
			for j < len(s) && s[j] != c do j += s[j] == '\\' ? 2 : 1
			if j >= len(s) || lang == .Rust && c == '\'' && j - i > 4 { // an apostrophe in JSX text, or a Rust lifetime
				put(out, i, i + 1, .Text)
				i += 1
				continue
			}
			i = j + 1
			// JSON and object keys read better in another color.
			kind := Token_Kind.String
			if lang == .Json && strings.has_prefix(strings.trim_left_space(s[i:]), ":") do kind = .Tag
			put(out, start, i, kind)
			prev = '"'
			continue
		case c == '/' && lang == .Ts && (prev == 0 || strings.contains_rune("(,=:[!&|?{};>", rune(prev))):
			j := i + 1
			class := false
			for j < len(s) && (s[j] != '/' || class) {
				if s[j] == '[' do class = true
				if s[j] == ']' do class = false
				j += s[j] == '\\' ? 2 : 1
			}
			if j < len(s) {
				j += 1
				for j < len(s) && is_ident(s[j]) do j += 1
				put(out, i, j, .String)
				i = j
				prev = '"'
				continue
			}
		case c == '<' && (lang == .Ts || lang == .Html || lang == .Php) && !is_ident(prev) && prev != ')' && len(rest) > 1:
			j := rest[1] == '/' ? 2 : 1
			if j < len(rest) && (rest[j] >= 'a' && rest[j] <= 'z' || rest[j] >= 'A' && rest[j] <= 'Z') {
				put(out, i, i + j, .Punct)
				i += j
				start = i
				for i < len(s) && (is_ident(s[i]) || s[i] == '-' || s[i] == '.' || s[i] == ':') do i += 1
				put(out, start, i, .Tag)
				prev = 'a'
				continue
			}
		case c >= '0' && c <= '9':
			for i < len(s) && (is_ident(s[i]) || s[i] == '.' && i + 1 < len(s) && s[i + 1] >= '0' && s[i + 1] <= '9') do i += 1
			put(out, start, i, .Number)
			prev = '0'
			continue
		case c == '$' && (lang == .Php || lang == .Shell):
			i += 1
			for i < len(s) && is_ident(s[i]) do i += 1
			put(out, start, i, .Variable)
			prev = 'a'
			continue
		case is_ident(c) || c == '$' || c == '@' && lang == .Css:
			i += 1
			for i < len(s) && (is_ident(s[i]) || s[i] == '$' || s[i] == '-' && (lang == .Css || lang == .Html || lang == .Yaml)) do i += 1
			word := s[start:i]
			look := word
			if info.nocase do look = strings.to_lower(word, context.temp_allocator)
			after := strings.trim_left_space(s[i:])
			kind := Token_Kind.Text
			member := prev == '.' || prev == '>' && lang == .Php
			switch {
			case out == nil: // only the state matters
			case !member && word_in(info.constants, look): kind = .Const
			case !member && word_in(info.keywords, look): kind = .Keyword
			case (lang == .Yaml || lang == .Css) && (strings.has_prefix(after, ":") || strings.has_prefix(after, "=")): kind = .Const
			case lang == .Html && strings.has_prefix(after, "="): kind = .Const
			case lang == .Odin && strings.has_prefix(after, ":: proc"), strings.has_prefix(after, "("): kind = .Function
			case lang == .Yaml || lang == .Css || lang == .Html || lang == .Json || lang == .Shell:
			case strings.to_upper(word, context.temp_allocator) == word && len(word) > 1: kind = .Const
			case word[0] >= 'A' && word[0] <= 'Z': kind = .Type
			}
			put(out, start, i, kind)
			prev = 'a'
			continue
		}
		switch c {
		case '(', '[', '{': open += 1
		case ')', ']', '}': open -= 1
		}
		i += 1
		put(out, start, i, strings.contains_rune("=!<>+-*/%&|?:^~", rune(c)) ? .Keyword : .Punct)
		prev = c
	}
	switch mode {
	case M_TEMPLATE_EXPR: return M_TEMPLATE_EXPR | depth << 3
	case M_CODE: return M_CODE
	}
	return mode
}
