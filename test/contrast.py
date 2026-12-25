#!/usr/bin/env python3
"""Checks the contrast of every text color in src/ui.odin on the backgrounds it is drawn on (WCAG AA)."""
import os, re, sys
src = open(os.path.join(os.path.dirname(__file__), "../src/ui.odin")).read()

def lum(c):
    f = lambda v: v/12.92 if v <= 0.03928 else ((v + 0.055)/1.055)**2.4
    return sum(k*f(v/255) for k, v in zip((0.2126, 0.7152, 0.0722), c))

def ratio(a, b):
    a, b = sorted((lum(a), lum(b)), reverse=True)
    return (a + 0.05)/(b + 0.05)

bad = 0
more_token = [float(v) for v in re.search(r"MORE_DARK, MORE_LIGHT :: ([\d.]+), ([\d.]+)", src).groups()]
more, more_hue = (float(re.search(name + r" :: ([\d.]+)", src)[1]) for name in ("MORE", "MORE_HUE"))
for name, strong in (("DARK", 0), ("LIGHT", 0), ("DARK", 1), ("LIGHT", 1)):
    body = src[src.index(f"{name} := Theme{{"):]
    body = body[:body.index("\n}\n")]
    colors = lambda s: [tuple(int(v, 16) for v in m) for m in re.findall(r"\{0x(\w\w), 0x(\w\w), 0x(\w\w), 255\}", s)]
    one = {k: colors(v)[0] for k, v in re.findall(r"\b(\w+) = (\{0x[^}]*, 255\})", body)}
    many = {k: colors(v) for k, v in re.findall(r"\b(\w+) = \{(\{.*?\})\}", body)}
    hues = colors(body[body.index("hue = {"):body.index("brackets")])
    tokens = colors(body[body.index("tokens = {"):])
    if strong: # as theme_set() does it, for 7:1
        one["bright"] = (255,)*3 if name == "DARK" else (0,)*3
        mix = lambda c, much=more_hue: tuple(int(v + (b - v)*much) for v, b in zip(c, one["bright"]))
        for k in ("text", "dim", "faint", "outline", "accent"): one[k] = mix(one[k], more)
        for k in ("added", "modified", "deleted"): one[k] = mix(one[k], more_token[0] if name == "DARK" else more_hue)
        for k in ("primary", "primary_hot", "primary_down"): one[k] = tuple(int(v*0.75) for v in one[k])
        one["on_primary"] = (255,)*3
        hues, many["brackets"], tokens = [mix(c) for c in hues], [mix(c, more_token[name == "LIGHT"]) for c in many["brackets"]], [mix(c, more_token[name == "LIGHT"]) for c in tokens]
    rows = [one[k] for k in ("panel", "hover", "selected")]
    code = [one[k] for k in ("editor", "line", "selection", "match")] + many["diff"] + many["diff_strong"]
    checks = [(k, [one[k]], rows + [one["editor"], one["line"]], 4.5) for k in ("text", "dim", "added", "modified", "deleted")]
    checks += [(k, [one[k]], [one["raised"]], 4.5) for k in ("text", "dim", "faint", "accent", "deleted", "added", "modified")]
    checks += [
        ("bright", [one["bright"]], rows + [one[k] for k in ("editor", "field", "selection", "match", "button", "button_hot", "button_down", "raised")], 4.5),
        ("on_primary", [one["on_primary"]], [one[k] for k in ("primary", "primary_hot", "primary_down")], 4.5),
        ("deleted in a field", [one["deleted"]], [one["field"]], 4.5),
        ("faint", [one["faint"]], rows + [one["editor"], one["field"], one["line"]], 4.5),
        ("dim on a conflict marker", [one["dim"]], [one["button"]], 4.5),
        ("outline", [one["outline"]], [one["panel"], one["field"]], 3),
        ("accent", [one["accent"]], rows + [one["editor"]], 4.5),
        ("hue", hues, rows + [one["editor"], one["raised"]], 4.5),
        ("text", [one["text"]], [one["match"]], 4.5),
        ("token", tokens, [one["editor"], one["line"]], 4.5),
        ("token on mark", tokens, code, 4.5),
        ("removed in a diff", [one["deleted"], one["dim"]], [many["diff"][0], many["diff_strong"][0]] if strong else [many["diff"][0]], 4.5),
        ("added in a diff", [one["added"], one["dim"]], [many["diff"][1], many["diff_strong"][1]] if strong else [many["diff"][1]], 4.5),
        ("outline of a match", [one["modified"]], many["diff"] + many["diff_strong"], 3),
        ("bracket", many["brackets"], code, 4.5),
    ]
    for what, fg, bg, least in checks:
        if strong: least = {4.5: 7, 3: 4.5}[least]
        worst = min((ratio(f, b), f, b) for f in fg for b in bg)
        if worst[0] < least:
            bad += 1
            print("%s %s: %.2f, needs %.1f (#%02x%02x%02x on #%02x%02x%02x)" % (name, what, worst[0], least, *worst[1], *worst[2]))
sys.exit(bad > 0)
