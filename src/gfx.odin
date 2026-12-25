package slab

// Everything on screen is a list of Quads (solid, rounded, or a glyph from the atlas) that the CPU
// draws into one of two surfaces shared with the window server. Metal would cost 10 to 60 MB more
// and a shader compile, for frames that take a few milliseconds here.
// Layout is in points; quads are in pixels.

import "base:intrinsics"
import "core:hash"
import "core:math"
import "core:slice"
import "core:strings"
import "core:time"
import "core:unicode/utf8"
import CF "core:sys/darwin/CoreFoundation"
import CG "core:sys/darwin/CoreGraphics"
import CT "core:sys/darwin/CoreText"
import NS "vendor:darwin/AppKit"
import CA "vendor:darwin/QuartzCore"

foreign import IOSurface "system:IOSurface.framework"
@(default_calling_convention = "c")
foreign IOSurface {
	IOSurfaceCreate :: proc(properties: ^NS.Dictionary) -> rawptr ---
	IOSurfaceLock :: proc(s: rawptr, options: u32, seed: ^u32) -> i32 ---
	IOSurfaceUnlock :: proc(s: rawptr, options: u32, seed: ^u32) -> i32 ---
	IOSurfaceGetBaseAddress :: proc(s: rawptr) -> rawptr ---
	IOSurfaceGetBytesPerRow :: proc(s: rawptr) -> int ---
	IOSurfaceIsInUse :: proc(s: rawptr) -> b8 ---
}

@(objc_class = "CATransaction")
CA_Transaction :: struct {using _: NS.Object}

Rect :: struct {x, y, w, h: f32}
Color :: [4]u8
Quad :: struct {
	rect:   [4]f32,
	uv:     [4]u16, // of a glyph; a box has only x, the width of its outline, or y, how far its shadow fades
	color:  Color,
	radius: f32,    // above zero with uv.z: a glyph in color. Below zero: the box goes on outside rect, by uv pixels on the left, top, right and bottom
}
#assert(size_of(Quad) == 32)

ATLAS_SIZE :: 1024
MAX_QUADS :: 96 * 1024

Font :: struct {
	ct:        CT.FontRef,
	ascent:    f32, // pixels
	descent:   f32,
	glyphs:    [128]CG.Glyph,
	advances:  [128]f32,
}
Font_Id :: distinct u16
FONT_CODE :: Font_Id(0)
FONT_UI :: Font_Id(1)
FONT_UI_BOLD :: Font_Id(2)
FONT_SMALL :: Font_Id(3)
FONT_TAG :: Font_Id(4)
FONT_MONO :: Font_Id(5) // code in lists
FONT_UI_ITALIC :: Font_Id(6)
FONT_TITLE :: Font_Id(7)
FONT_CODE_ITALIC :: Font_Id(8) // comments
FONT_CODE_BOLD :: Font_Id(9) // headings of Markdown

Glyph_Key :: struct {font: Font_Id, glyph: CG.Glyph}
Glyph_Slot :: struct {u, v, w, h: u16, ox, oy: f32, color: bool} // in color a pixel is four bytes of the atlas
Emoji_Key :: struct {hash: u64, font: Font_Id}
Emoji :: struct {slot: Glyph_Slot, advance: f32}
Rune_Glyph :: struct {font: Font_Id, glyph: CG.Glyph, advance: f32, color: bool}
Icon_Key :: struct {name: string, size: f32}

gfx: struct {
	layer:         ^CA.Layer,
	surfaces:      [2]rawptr, // the back one is drawn, then handed to the window server
	surface_size:  [2]int,
	back:          int,
	atlas:         [ATLAS_SIZE*ATLAS_SIZE]u8,
	quads:         [MAX_QUADS]Quad,
	quad_count:    int,
	clip:          Rect,
	backing:       f32,    // pixels per point of the screen
	scale:         f32,    // pixels per unit: with the zoom. Everything is laid out in units
	size:          [2]f32, // units
	px:            [2]int,
	fonts:         [dynamic]CT.FontRef, // indexed by Font_Id, fallbacks appended
	base:          [10]Font,
	cell:          f32, // code cell width in units
	line_h:        f32, // code line height in units
	glyphs:        map[Glyph_Key]Glyph_Slot,
	runes:         map[u64]Rune_Glyph,
	ligatures:     map[[8]u8][8]CG.Glyph,
	icons:         map[Icon_Key]Glyph_Slot,
	emoji:         map[Emoji_Key]Emoji,
	pack_x, pack_y, pack_h: int,
	atlas_full:    bool,
	scratch:       CG.ContextRef,
	scratch_px:    [^]u8,
	scratch_rgba:  CG.ContextRef,
	scratch_rgba_px: [^]u8,
}

SCRATCH_W :: 512
SCRATCH_H :: 128

cfstr :: proc(s: string) -> CF.StringRef {
	return CF.StringCreateWithBytes(nil, raw_data(s), CF.Index(len(s)), CF.StringEncoding(0x08000100), false)
}

gfx_init :: proc(layer: ^CA.Layer) {
	gfx.layer = layer
	layer->setOpaque(true)
	intrinsics.objc_send(nil, layer, "setContentsGravity:", NS.AT("topLeft"))

	gray := CG.ColorSpaceCreateDeviceGray()
	gfx.scratch = CG.BitmapContextCreate(nil, SCRATCH_W, SCRATCH_H, 8, SCRATCH_W, gray, {})
	gfx.scratch_px = ([^]u8)(CG.BitmapContextGetData(gfx.scratch))
	CG.ContextSetGrayFillColor(gfx.scratch, 1, 1)
	CG.ContextSetShouldSmoothFonts(gfx.scratch, false)
}

// Called at startup, on zoom, and when the window moves to a display with another scale.
// Lays out a window of w x h points. The zoom applies as far as the interface still fits.
gfx_fit :: proc(w, h, backing: f32) {
	scale := backing*clamp(min(app.zoom, w/420, h/280), 0.6, 3)
	if scale != gfx.scale do gfx_set_fonts(scale)
	gfx.backing = backing
	gfx.px = {int(math.round(w*backing)), int(math.round(h*backing))}
	gfx.size = {f32(gfx.px.x), f32(gfx.px.y)}/scale
}

gfx_set_fonts :: proc(scale: f32) {
	for f in gfx.fonts do CF.Release(CF.TypeRef(f))
	clear(&gfx.fonts)
	clear(&gfx.runes)
	clear(&gfx.ligatures)
	atlas_reset()
	gfx.scale = scale

	make_font :: proc(ct: CT.FontRef, slot: int) {
		append(&gfx.fonts, ct)
		f := &gfx.base[slot]
		f.ct = ct
		f.ascent = f32(CT.FontGetAscent(ct))
		f.descent = f32(CT.FontGetDescent(ct))
		chars: [128]CF.UniChar
		for i in 32 ..< 127 do chars[i] = CF.UniChar(i)
		adv: [128]CG.Size
		CT.FontGetGlyphsForCharacters(ct, &chars[0], &f.glyphs[0], 128)
		CT.FontGetAdvancesForGlyphs(ct, .Horizontal, &f.glyphs[0], &adv[0], 128)
		for a, i in adv do f.advances[i] = f32(a.width)
	}
	code_font :: proc(name, instead: string, size: CG.Float) -> CT.FontRef {
		want := cfstr(name); defer CF.Release(CF.TypeRef(want))
		ct := CT.FontCreateWithName(want, size, nil)
		got := CT.FontCopyPostScriptName(ct); defer CF.Release(CF.TypeRef(got))
		if CF.Equal(CF.TypeRef(want), CF.TypeRef(got)) do return ct
		CF.Release(CF.TypeRef(ct)) // not installed, and what CoreText picks is not monospaced
		other := cfstr(instead); defer CF.Release(CF.TypeRef(other))
		return CT.FontCreateWithName(other, size, nil)
	}
	s := CG.Float(scale)
	make_font(code_font("JetBrainsMono-Regular", "Menlo-Regular", 15 * s), 0)
	make_font(CT.FontCreateUIFontForLanguage(.System, 13 * s, nil), 1)
	make_font(CT.FontCreateUIFontForLanguage(.EmphasizedSystem, 13 * s, nil), 2)
	make_font(CT.FontCreateUIFontForLanguage(.System, 11.5 * s, nil), 3)
	make_font(code_font("JetBrainsMono-Bold", "Menlo-Bold", 11 * s), 4)
	make_font(code_font("JetBrainsMono-Regular", "Menlo-Regular", 12 * s), 5)
	ui := gfx.base[1].ct
	italic := CT.FontCreateCopyWithSymbolicTraits(ui, 0, nil, {.Italic}, {.Italic})
	make_font(italic != nil ? italic : CT.FontRef(CF.Retain(CF.TypeRef(ui))), 6)
	make_font(CT.FontCreateUIFontForLanguage(.EmphasizedSystem, 22 * s, nil), 7)
	make_font(code_font("JetBrainsMono-Italic", "Menlo-Italic", 15 * s), 8)
	make_font(code_font("JetBrainsMono-Bold", "Menlo-Bold", 15 * s), 9)

	code := &gfx.base[0]
	gfx.cell = code.advances['0'] / scale
	gfx.line_h = math.round((code.ascent + code.descent) * 1.16) / scale
}

atlas_reset :: proc() {
	clear(&gfx.glyphs)
	clear(&gfx.icons)
	clear(&gfx.emoji)
	gfx.pack_x, gfx.pack_y, gfx.pack_h = 0, 0, 0
	gfx.atlas_full = false
}

atlas_put :: proc(px: [^]u8, stride, w, h: int) -> (slot: Glyph_Slot, ok: bool) {
	if gfx.pack_x + w + 1 > ATLAS_SIZE {
		gfx.pack_x = 0
		gfx.pack_y += gfx.pack_h + 1
		gfx.pack_h = 0
	}
	if gfx.pack_y + h > ATLAS_SIZE {
		gfx.atlas_full = true // the frame is rebuilt after a reset, see frame_build
		return
	}
	for row in 0 ..< h do copy(gfx.atlas[(gfx.pack_y + row)*ATLAS_SIZE + gfx.pack_x:][:w], px[row*stride:][:w])
	slot = {u = u16(gfx.pack_x), v = u16(gfx.pack_y), w = u16(w), h = u16(h)}
	gfx.pack_x += w + 1
	gfx.pack_h = max(gfx.pack_h, h)
	return slot, true
}

glyph_slot :: proc(font: Font_Id, glyph: CG.Glyph) -> Glyph_Slot {
	key := Glyph_Key{font, glyph}
	if slot, ok := gfx.glyphs[key]; ok do return slot
	g := glyph
	ct := gfx.fonts[font]
	bb := CT.FontGetBoundingRectsForGlyphs(ct, .Horizontal, &g, nil, 1)
	slot: Glyph_Slot
	if bb.size.width > 0 && bb.size.height > 0 {
		x0 := math.floor(f32(bb.origin.x)) - 1
		y0 := math.floor(f32(bb.origin.y)) - 1
		w := min(int(math.ceil(f32(bb.origin.x + bb.size.width)) + 1 - x0), SCRATCH_W)
		h := min(int(math.ceil(f32(bb.origin.y + bb.size.height)) + 1 - y0), SCRATCH_H)
		for row in SCRATCH_H - h ..< SCRATCH_H do slice.zero(gfx.scratch_px[row*SCRATCH_W:][:w])
		pos := CG.Point{CG.Float(-x0), CG.Float(-y0)}
		CT.FontDrawGlyphs(ct, &g, &pos, 1, gfx.scratch)
		ok: bool
		slot, ok = atlas_put(gfx.scratch_px[(SCRATCH_H - h)*SCRATCH_W:], SCRATCH_W, w, h)
		if !ok do return {}
		slot.ox = x0
		slot.oy = -(y0 + f32(h))
	}
	gfx.glyphs[key] = slot
	return slot
}

rune_glyph :: proc(font: Font_Id, r: rune) -> Rune_Glyph {
	if r < 128 {
		f := &gfx.base[font]
		return {font, f.glyphs[r], f.advances[r], false}
	}
	key := u64(font) << 32 | u64(r)
	if g, ok := gfx.runes[key]; ok do return g
	bytes, n := utf8.encode_rune(r)
	s := cfstr(string(bytes[:n]))
	defer CF.Release(CF.TypeRef(s))
	units: [2]CF.UniChar
	count: CF.Index = 1
	if r >= 0x10000 {
		units = {CF.UniChar(0xD800 + (r - 0x10000) >> 10), CF.UniChar(0xDC00 + (r - 0x10000) & 0x3FF)}
		count = 2
	} else {
		units[0] = CF.UniChar(r)
	}
	out := Rune_Glyph{font = font}
	glyphs: [2]CG.Glyph
	if !CT.FontGetGlyphsForCharacters(gfx.fonts[font], &units[0], &glyphs[0], count) {
		ct := CT.FontCreateForString(gfx.fonts[font], s, {0, count})
		found := -1
		for f, i in gfx.fonts do if CF.Equal(CF.TypeRef(f), CF.TypeRef(ct)) {found = i; break}
		if found < 0 {
			found = len(gfx.fonts)
			append(&gfx.fonts, ct)
		} else {
			CF.Release(CF.TypeRef(ct))
		}
		out.font = Font_Id(found)
		CT.FontGetGlyphsForCharacters(gfx.fonts[found], &units[0], &glyphs[0], count)
	}
	out.glyph = glyphs[0]
	adv: CG.Size
	CT.FontGetAdvancesForGlyphs(gfx.fonts[out.font], .Horizontal, &out.glyph, &adv, 1)
	out.advance = f32(adv.width)
	out.color = .ColorGlyphs in CT.FontGetSymbolicTraits(gfx.fonts[out.font])
	gfx.runes[key] = out
	return out
}

scratch_rgba :: proc() -> [^]u8 { // cleared
	if gfx.scratch_rgba == nil {
		gfx.scratch_rgba = CG.BitmapContextCreate(nil, 128, 128, 8, 128*4, CG.ColorSpaceCreateDeviceRGB(), transmute(CG.BitmapInfo)u32(1)) // premultiplied last
		gfx.scratch_rgba_px = ([^]u8)(CG.BitmapContextGetData(gfx.scratch_rgba))
	}
	slice.zero(gfx.scratch_rgba_px[:128*128*4])
	return gfx.scratch_rgba_px
}

// How many bytes belong to the first character of s, and its cells in code. Accents belong to the letter before
// them, and an emoji can be several joined ones, with a skin tone, or a pair of letters that make a flag.
next_char :: proc(s: string) -> (n, cells: int) {
	if len(s) == 1 || s[0] < 128 && s[1] < 128 do return 1, 1
	is_flag :: proc(r: rune) -> bool {return r >= 0x1F1E6 && r <= 0x1F1FF}
	first: rune
	first, n = utf8.decode_rune_in_string(s)
	cells = rune_cells(first)
	if first < ' ' do return
	last := first
	for n < len(s) && s[n] >= 128 {
		r, size := utf8.decode_rune_in_string(s[n:])
		joins := rune_cells(r) == 0 || r >= 0x1F3FB && r <= 0x1F3FF || last == 0x200D && r > 0x2190 || last == first && is_flag(first) && is_flag(r)
		if !joins do break
		if r == 0xFE0F do cells = 2 // the one in color
		last = r
		n += size
	}
	return
}

// The first character of s in color, drawn as a whole. ok is false for all that is not an emoji.
emoji :: proc(font: Font_Id, s: string) -> (e: Emoji, ok: bool) {
	r, _ := utf8.decode_rune_in_string(s)
	if !rune_glyph(font, r).color && !strings.contains(s, "\uFE0F") do return
	key := Emoji_Key{hash.fnv64a(transmute([]u8)s), font}
	if e, ok = gfx.emoji[key]; ok do return e, e.advance > 0

	str := cfstr(s); defer CF.Release(CF.TypeRef(str))
	k, v := rawptr(CT.kFontAttributeName), rawptr(gfx.fonts[font])
	attrs := CF.DictionaryCreate(nil, &k, &v, 1, &CF.kTypeDictionaryKeyCallBacks, &CF.kTypeDictionaryValueCallBacks)
	defer CF.Release(CF.TypeRef(attrs))
	as := CF.AttributedStringCreate(nil, str, attrs); defer CF.Release(CF.TypeRef(as))
	line := CT.LineCreateWithAttributedString(as); defer CF.Release(CF.TypeRef(line))
	ascent, descent: CG.Float
	width := f32(CT.LineGetTypographicBounds(line, &ascent, &descent, nil))
	w, h := min(int(math.ceil(width)) + 2, 128), min(int(math.ceil(f32(ascent + descent))) + 2, 128)
	px := scratch_rgba()
	CG.ContextSetTextPosition(gfx.scratch_rgba, 1, math.ceil(descent) + 1)
	CT.LineDraw(line, gfx.scratch_rgba)
	px = px[(128 - h)*128*4:]
	colored := false // or a character that only comes in black, which is drawn like text
	for y in 0 ..< h do for x in 0 ..< w {
		p := px[(y*128 + x)*4:]
		if p[0] | p[1] | p[2] != 0 do colored = true
		p[0], p[2] = p[2], p[0] // as on screen
	}
	if colored {
		e.slot, ok = atlas_put(px, 128*4, w*4, h)
		if !ok do return
		e.slot.w, e.slot.color = u16(w), true
		e.slot.ox, e.slot.oy = -1, f32(math.ceil(descent)) + 1 - f32(h)
		e.advance = width
	}
	gfx.emoji[key] = e
	return e, colored
}

// --- quads

intersect :: proc(a, b: Rect) -> Rect {
	x0, y0 := max(a.x, b.x), max(a.y, b.y)
	x1, y1 := min(a.x + a.w, b.x + b.w), min(a.y + a.h, b.y + b.h)
	return {x0, y0, max(x1 - x0, 0), max(y1 - y0, 0)}
}

inside :: proc(r: Rect, p: [2]f32) -> bool {
	return p.x >= r.x && p.x < r.x + r.w && p.y >= r.y && p.y < r.y + r.h
}

// Usage: old := push_clip(r); defer gfx.clip = old
push_clip :: proc(r: Rect) -> Rect {
	old := gfx.clip
	gfx.clip = intersect(old, r)
	return old
}

fill :: proc(r: Rect, color: Color, radius: f32 = 0) {
	c := intersect(r, gfx.clip)
	if c.w <= 0 || c.h <= 0 || gfx.quad_count == MAX_QUADS do return
	s := gfx.scale
	x0, y0 := math.round(c.x*s), math.round(c.y*s)
	x1, y1 := math.round((c.x + c.w)*s), math.round((c.y + c.h)*s)
	q := Quad{rect = {x0, y0, x1 - x0, y1 - y0}, color = color, radius = radius*s}
	if radius > 0 {
		cut := [4]f32{x0 - math.round(r.x*s), y0 - math.round(r.y*s), math.round((r.x + r.w)*s) - x1, math.round((r.y + r.h)*s) - y1}
		if cut != {} {
			q.radius = -q.radius
			for c, i in cut do q.uv[i] = u16(clamp(c, 0, 4096))
		}
	}
	gfx.quads[gfx.quad_count] = q
	gfx.quad_count += 1
}

outline :: proc(r: Rect, color: Color, radius, width: f32) {
	if c := intersect(r, gfx.clip); c != r { // partly out of view: the sides that are left, without the round corners
		if c.w <= 0 || c.h <= 0 do return
		fill({r.x, r.y, r.w, width}, color)
		fill({r.x, r.y + r.h - width, r.w, width}, color)
		fill({r.x, r.y, width, r.h}, color)
		fill({r.x + r.w - width, r.y, width, r.h}, color)
		return
	}
	if gfx.quad_count == MAX_QUADS do return
	s := gfx.scale
	x0, y0, x1, y1 := math.round(r.x*s), math.round(r.y*s), math.round((r.x + r.w)*s), math.round((r.y + r.h)*s)
	gfx.quads[gfx.quad_count] = {rect = {x0, y0, x1 - x0, y1 - y0}, uv = {u16(max(math.round(width*s), 1)), 0, 0, 0}, color = color, radius = radius*s}
	gfx.quad_count += 1
}

// Around r only: what casts it has to be drawn on top.
shadow :: proc(r: Rect, color: Color) {
	if gfx.quad_count == MAX_QUADS do return
	BLUR :: 24
	OUT :: 16 // the rest is behind r, so that there is no edge where the shadow begins
	s := gfx.scale
	gfx.quads[gfx.quad_count] = {rect = [4]f32{r.x - OUT, r.y - OUT + 4, r.w + 2*OUT, r.h + 2*OUT}*s, uv = {0, u16(BLUR*s), 0, 0}, color = color, radius = BLUR*s}
	gfx.quad_count += 1
}

// x, y in pixels
put_slot :: proc(slot: Glyph_Slot, x, y: f32, color: Color) {
	if slot.w == 0 || gfx.quad_count == MAX_QUADS do return
	s := gfx.scale
	x0, y0 := math.round(x), math.round(y)
	x1, y1 := x0 + f32(slot.w), y0 + f32(slot.h)
	cx0, cy0 := max(x0, math.round(gfx.clip.x*s)), max(y0, math.round(gfx.clip.y*s))
	cx1, cy1 := min(x1, math.round((gfx.clip.x + gfx.clip.w)*s)), min(y1, math.round((gfx.clip.y + gfx.clip.h)*s))
	if cx1 <= cx0 || cy1 <= cy0 do return
	gfx.quads[gfx.quad_count] = {
		rect  = {cx0, cy0, cx1 - cx0, cy1 - cy0},
		uv    = {slot.u + u16(cx0 - x0)*(slot.color ? 4 : 1), slot.v + u16(cy0 - y0), u16(cx1 - cx0), u16(cy1 - cy0)},
		color = color,
		radius = slot.color ? 1 : 0,
	}
	gfx.quad_count += 1
}

// Baseline that centers a font in a row, in pixels.
baseline :: proc(font: Font_Id, y, h: f32) -> f32 {
	f := &gfx.base[font]
	return math.round((y + h*0.5)*gfx.scale + (f.ascent - f.descent)*0.5)
}

text_width :: proc(font: Font_Id, s: string) -> f32 {
	w: f32
	for i := 0; i < len(s); {
		n, _ := next_char(s[i:])
		w += char_width(font, s[i:i + n])
		i += n
	}
	return w / gfx.scale
}

char_width :: proc(font: Font_Id, s: string) -> (w: f32) { // in pixels
	if s[0] < ' ' do return 0
	if len(s) == 1 do return rune_glyph(font, rune(s[0])).advance
	if e, ok := emoji(font, s); ok do return e.advance
	for r in s do w += rune_glyph(font, r).advance
	return
}

// Draws one character, x and base in pixels.
draw_char :: proc(font: Font_Id, s: string, x, base: f32, color: Color, room: f32 = 0) {
	if len(s) > 1 do if e, ok := emoji(font, s); ok {
		put_slot(e.slot, x + max(room - e.advance, 0)*0.5 + e.slot.ox, base + e.slot.oy, color)
		return
	}
	x := x
	for r in s {
		g := rune_glyph(font, r)
		slot := glyph_slot(g.font, g.glyph)
		put_slot(slot, x + slot.ox, base + slot.oy, color)
		x += g.advance
	}
}

// Draws one line vertically centered in [y, y+h]. What does not fit before max_x becomes an ellipsis, at the
// end or, for the names of files, in front of the last characters. Returns the end x.
text :: proc(font: Font_Id, s: string, x, y, h: f32, color: Color, max_x: f32 = max(f32), middle := false) -> f32 {
	base := baseline(font, y, h)
	pen := x * gfx.scale
	limit := max_x == max(f32) ? max_x : max_x*gfx.scale
	dots := rune_glyph(font, '…')
	fits := limit == max(f32) || pen + text_width(font, s)*gfx.scale <= limit
	tail := len(s) // where the text goes on after the ellipsis
	if !fits && middle {
		room := (limit - pen - dots.advance)*0.45
		rest := text_width(font, s)*gfx.scale
		for i := 0; i < len(s) && rest > room; {
			n, _ := next_char(s[i:])
			rest -= char_width(font, s[i:i + n])
			i += n
			tail = i
		}
		limit -= rest
	}
	for i := 0; i < len(s); {
		n, _ := next_char(s[i:])
		c := s[i:i + n]
		w := char_width(font, c)
		if !fits && i < tail && pen + w + dots.advance > limit {
			if pen + dots.advance <= limit {
				slot := glyph_slot(dots.font, dots.glyph)
				put_slot(slot, pen + slot.ox, base + slot.oy, color)
				pen += dots.advance
			}
			if tail < len(s) do return text(font, s[tail:], pen/gfx.scale, y, h, color)
			break
		}
		if c[0] >= ' ' do draw_char(font, c, pen, base, color)
		pen += w
		i += n
	}
	return pen / gfx.scale
}

is_ligature_char :: proc(c: u8) -> bool {
	switch c {
	case '=', '!', '<', '>', '-', '&', '|', ':', '+', '*', '/', '.', '?', '~', '#', '%', '^', '_', '$', ';', '\\', '@':
		return true
	}
	return false
}

// JetBrains Mono ligatures replace glyphs one for one, so a shaped run is just other glyph ids per cell.
ligature_glyphs :: proc(s: string) -> [8]CG.Glyph {
	key: [8]u8
	copy(key[:], s)
	if g, ok := gfx.ligatures[key]; ok do return g
	out: [8]CG.Glyph
	for i in 0 ..< len(s) do out[i] = gfx.base[0].glyphs[s[i]]
	str := cfstr(s); defer CF.Release(CF.TypeRef(str))
	k, v := rawptr(CT.kFontAttributeName), rawptr(gfx.base[0].ct)
	attrs := CF.DictionaryCreate(nil, &k, &v, 1, &CF.kTypeDictionaryKeyCallBacks, &CF.kTypeDictionaryValueCallBacks)
	defer CF.Release(CF.TypeRef(attrs))
	as := CF.AttributedStringCreate(nil, str, attrs); defer CF.Release(CF.TypeRef(as))
	line := CT.LineCreateWithAttributedString(as); defer CF.Release(CF.TypeRef(line))
	runs := CT.LineGetGlyphRuns(line)
	if CF.ArrayGetCount(runs) == 1 {
		run := CT.RunRef(CF.ArrayGetValueAtIndex(runs, 0))
		if int(CT.RunGetGlyphCount(run)) == len(s) do CT.RunGetGlyphs(run, {0, 0}, &out[0])
	}
	gfx.ligatures[key] = out
	return out
}

rune_cells :: proc(r: rune) -> int {
	if r < 0x300 do return 1
	switch r {
	case 0x300 ..= 0x36F, 0x200B ..= 0x200D, 0xFE00 ..= 0xFE0F, 0x20D0 ..= 0x20FF, 0xE0020 ..= 0xE007F:
		return 0
	case 0x1100 ..= 0x115F, 0x2E80 ..= 0xA4CF, 0xAC00 ..= 0xD7A3, 0xF900 ..= 0xFAFF, 0xFE30 ..= 0xFE6F, 0xFF00 ..= 0xFF60, 0x1F1E6 ..= 0x1FAFF, 0x20000 ..= 0x3FFFD,
	     0x231A, 0x231B, 0x23E9 ..= 0x23EC, 0x23F0, 0x23F3, 0x25FD, 0x25FE, 0x2614, 0x2615, 0x2648 ..= 0x2653, 0x267F, 0x2693, 0x26AA, 0x26AB, 0x26BD, 0x26BE, // emoji among the symbols
	     0x26C4, 0x26C5, 0x26CE, 0x26D4, 0x26EA, 0x26F2, 0x26F3, 0x26F5, 0x26FA, 0x26FD, 0x2705, 0x270A, 0x270B, 0x2728, 0x274C, 0x274E, 0x2753 ..= 0x2755, 0x2757,
	     0x2795 ..= 0x2797, 0x27B0, 0x27BF, 0x2B1B, 0x2B1C, 0x2B50, 0x2B55, 0x1F004, 0x1F0CF, 0x1F18E, 0x1F191 ..= 0x1F19A:
		return 2
	}
	return 1
}

TAB_CELLS :: 4

// Draws code on the cell grid, starting at column col. Returns the end column.
code_text :: proc(s: string, x: f32, col: int, y: f32, color: Color, font := FONT_CODE) -> int {
	base := baseline(FONT_CODE, y, gfx.line_h)
	ox, cell := x*gfx.scale, gfx.cell*gfx.scale
	col := col
	for i := 0; i < len(s); {
		c := s[i]
		if c < 128 && (i + 1 == len(s) || s[i + 1] < 128) {
			if c == '\t' {
				col += TAB_CELLS - col%TAB_CELLS
				i += 1
				continue
			}
			if font == FONT_CODE && is_ligature_char(c) {
				n := 1
				for i + n < len(s) && n < 8 && is_ligature_char(s[i + n]) do n += 1
				if n > 1 {
					glyphs := ligature_glyphs(s[i:i + n])
					for g in glyphs[:n] {
						slot := glyph_slot(FONT_CODE, g)
						put_slot(slot, ox + f32(col)*cell + slot.ox, base + slot.oy, color)
						col += 1
					}
					i += n
					continue
				}
			}
			if c > ' ' {
				slot := glyph_slot(font, gfx.base[font].glyphs[c])
				put_slot(slot, ox + f32(col)*cell + slot.ox, base + slot.oy, color)
			}
			col += 1
			i += 1
			continue
		}
		n, cells := next_char(s[i:])
		if c == '\t' do cells = TAB_CELLS - col%TAB_CELLS
		else do draw_char(font, s[i:i + n], ox + f32(col)*cell, base, color, f32(cells)*cell)
		col += cells
		i += n
	}
	return col
}

// SF Symbol, centered in r. name must be a literal: it is kept as the cache key.
icon :: proc(name: string, r: Rect, color: Color, size: f32 = 14) {
	key := Icon_Key{name, size}
	slot, ok := gfx.icons[key]
	if !ok {
		img := NS.Image.imageWithSystemSymbolName(NS.String.alloc()->initWithOdinString(name), nil)
		if img != nil {
			img = img->imageWithSymbolConfiguration(NS.ImageSymbolConfiguration.configurationWithPointSize_weight(CG.Float(size*gfx.scale), 0))
			sz := img->size()
			w := min(int(math.ceil(f32(sz.width))), 128)
			h := min(int(math.ceil(f32(sz.height))), 128)
			px := scratch_rgba()
			box := NS.Rect{{0, 0}, {CG.Float(w), CG.Float(h)}}
			cg := img->CGImageForProposedRect(&box, nil, nil)
			CG.ContextDrawImage(gfx.scratch_rgba, {{0, 0}, {CG.Float(w), CG.Float(h)}}, cg)
			alpha: [128*128]u8
			for y in 0 ..< h do for x in 0 ..< w {
				alpha[y*w + x] = px[((128 - h + y)*128 + x)*4 + 3]
			}
			slot, ok = atlas_put(&alpha[0], w, w, h)
			if !ok do return
		}
		gfx.icons[key] = slot
	}
	s := gfx.scale
	put_slot(slot, (r.x + r.w*0.5)*s - f32(slot.w)*0.5, (r.y + r.h*0.5)*s - f32(slot.h)*0.5, color)
}

// --- frame

gfx_begin :: proc() {
	gfx.quad_count = 0
	gfx.clip = {0, 0, gfx.size.x, gfx.size.y}
}

// dst and color are 0xAARRGGBB, a is 0..255
blend :: #force_inline proc "contextless" (dst, color, a: u32) -> u32 {
	a := a + a>>7 // 0..256
	rb, ag := dst & 0xff00ff, dst >> 8 & 0xff00ff
	rb += ((color & 0xff00ff) - rb)*a >> 8
	ag += ((color >> 8 & 0xff00ff) - ag)*a >> 8
	return rb & 0xff00ff | (ag & 0xff00ff) << 8
}

gfx_draw :: proc(px: [^]u32, stride, width, height: int) {
	for q in gfx.quads[:gfx.quad_count] {
		x0, y0 := max(int(q.rect.x), 0), max(int(q.rect.y), 0)
		x1, y1 := min(int(q.rect.x + q.rect.z), width), min(int(q.rect.y + q.rect.w), height)
		if x1 <= x0 || y1 <= y0 do continue
		c := q.color
		color := 0xff000000 | u32(c.r) << 16 | u32(c.g) << 8 | u32(c.b)
		alpha := u32(c.a)
		n := x1 - x0

		if q.uv.z != 0 && q.radius == 0 { // glyph
			for y in y0 ..< y1 {
				dst := px[y*stride + x0:][:n]
				src := gfx.atlas[(int(q.uv.y) + y - y0)*ATLAS_SIZE + int(q.uv.x):][:n]
				for i := 0; i < n; {
					if i + 8 <= n && intrinsics.unaligned_load((^u64)(&src[i])) == 0 { // most of a glyph's box is empty
						i += 8
						continue
					}
					if a := u32(src[i]); a != 0 {
						if alpha != 255 do a = a*alpha/255
						dst[i] = a == 255 ? color : blend(dst[i], color, a)
					}
					i += 1
				}
			}
			continue
		}

		if q.uv.z != 0 && q.radius > 0 { // a glyph in color, its pixels are multiplied with their alpha
			for y in y0 ..< y1 {
				dst := px[y*stride + x0:][:n]
				src := ([^]u32)(&gfx.atlas[(int(q.uv.y) + y - y0)*ATLAS_SIZE + int(q.uv.x)])
				for &p, i in dst {
					s := intrinsics.unaligned_load(&src[i])
					if s >> 24 != 0 do p = s + blend(p, 0, s >> 24)
				}
			}
			continue
		}

		if q.uv.x | q.uv.y != 0 && q.radius >= 0 { // an outline or a shadow. The middle is left alone, so its cost is that of the edge
			half := [2]f32{q.rect.z, q.rect.w}*0.5
			line, blur := f32(q.uv.x), f32(q.uv.y)
			edge := int(q.radius + max(line, blur)) + 1
			for y in y0 ..< y1 {
				row := px[y*stride + x0:][:n]
				from_y := min(y - int(q.rect.y), int(q.rect.y + q.rect.w) - 1 - y)
				dy := abs(f32(y) + 0.5 - q.rect.y - half.y) - half.y + q.radius
				for i := 0; i < n; i += 1 {
					if from_y >= edge && i >= edge - x0 + int(q.rect.x) do i = max(i, int(q.rect.x + q.rect.z) - edge - x0)
					if i >= n do break
					dx := abs(f32(x0 + i) + 0.5 - q.rect.x - half.x) - half.x + q.radius
					depth := q.radius - math.sqrt(max(dx, 0)*max(dx, 0) + max(dy, 0)*max(dy, 0)) - min(max(dx, dy), 0) // from the outside in
					cover: f32
					if blur > 0 {
						t := clamp(depth/blur, 0, 1)
						cover = t*t*(3 - 2*t)
					} else do cover = clamp(depth + 0.5, 0, 1) - clamp(depth + 0.5 - line, 0, 1)
					if cover > 0 do row[i] = blend(row[i], color, u32(cover*f32(alpha) + 0.5))
				}
			}
			continue
		}

		radius, at, half := abs(q.radius), [2]f32{q.rect.x, q.rect.y}, [2]f32{q.rect.z, q.rect.w}*0.5
		if q.radius < 0 { // the corners are those of the whole box
			at -= {f32(q.uv.x), f32(q.uv.y)}
			half += {f32(q.uv.x + q.uv.z), f32(q.uv.y + q.uv.w)}*0.5
		}
		for y in y0 ..< y1 {
			row := px[y*stride + x0:][:n]
			if radius > 0 {
				dy := abs(f32(y) + 0.5 - at.y - half.y) - half.y + radius
				if dy > 0 { // a row through the corners
					for &p, i in row {
						dx := abs(f32(x0 + i) + 0.5 - at.x - half.x) - half.x + radius
						cover := clamp(0.5 - (math.sqrt(max(dx, 0)*max(dx, 0) + dy*dy) - radius), 0, 1)
						p = blend(p, color, u32(cover*f32(alpha) + 0.5))
					}
					continue
				}
			}
			if alpha == 255 do for &p in row do p = color
			else do for &p in row do p = blend(p, color, alpha)
		}
	}
}

// The surface to draw next, or nil.
gfx_surface :: proc() -> rawptr {
	w, h := gfx.px.x, gfx.px.y
	if w <= 0 || h <= 0 do return nil
	if gfx.surface_size != {w, h} {
		gfx.surface_size = {w, h}
		for &s in gfx.surfaces {
			if s != nil do CF.Release(CF.TypeRef(s))
			s = nil
		}
	}
	if gfx.surfaces[gfx.back] == nil {
		d := NS.MutableDictionary.alloc()->init()
		defer d->release()
		set :: proc(d: ^NS.MutableDictionary, key: ^NS.String, value: int) {
			intrinsics.objc_send(nil, d, "setObject:forKey:", NS.id(NS.Number.numberWithInteger(NS.Integer(value))), NS.id(key))
		}
		set(d, NS.AT("IOSurfaceWidth"), w)
		set(d, NS.AT("IOSurfaceHeight"), h)
		set(d, NS.AT("IOSurfaceBytesPerElement"), 4)
		set(d, NS.AT("IOSurfacePixelFormat"), 0x42475241) // BGRA
		gfx.surfaces[gfx.back] = IOSurfaceCreate(d)
	}
	return gfx.surfaces[gfx.back]
}

gfx_draw_surface :: proc(surface: rawptr) {
	IOSurfaceLock(surface, 0, nil)
	gfx_draw(([^]u32)(IOSurfaceGetBaseAddress(surface)), IOSurfaceGetBytesPerRow(surface)/4, gfx.surface_size.x, gfx.surface_size.y)
	IOSurfaceUnlock(surface, 0, nil)
}

gfx_present :: proc(in_live_resize: bool) {
	surface := gfx_surface()
	if surface == nil do return
	// Still on screen until the display refreshes: this is what paces scrolling to the display.
	for i := 0; i < 100 && bool(IOSurfaceIsInUse(surface)); i += 1 do time.sleep(200*time.Microsecond)

	gfx_draw_surface(surface)
	intrinsics.objc_send(nil, CA_Transaction, "begin")
	intrinsics.objc_send(nil, CA_Transaction, "setDisableActions:", NS.BOOL(true))
	intrinsics.objc_send(nil, gfx.layer, "setContents:", NS.id(surface))
	intrinsics.objc_send(nil, CA_Transaction, "commit")
	if !in_live_resize do intrinsics.objc_send(nil, CA_Transaction, "flush") // a live resize commits together with the window
	gfx.back = 1 - gfx.back
}
