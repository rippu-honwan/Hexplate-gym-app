#!/usr/bin/env python3
"""WCAG contrast gate for the iPhone colour tokens in app/Hexplate/Theme.swift.

Text pairs need >= 4.5:1, the inactive chart bar (non-text) >= 3:1, and the default accent must
equal AccentColor.colorset. The Watch accent and the widgets' fallback colours must equal the default
accent and card, and the Watch accent must read on black ink and on the Watch panels.
`--table` prints the accent table. Exit 1 on any failure.
"""
import json
import pathlib
import re
import sys

APP = pathlib.Path(__file__).resolve().parent.parent / "app/Hexplate"
MODES = ("light", "dark")
SURFACES = ("canvas", "card", "inset")
WHITE, BLACK = 0xFFFFFF, 0x000000


def channels(rgb):
    return [rgb >> shift & 255 for shift in (16, 8, 0)]


def luminance(rgb):
    linear = [c / 3294.6 if c <= 10 else ((c / 255 + 0.055) / 1.055) ** 2.4 for c in channels(rgb)]
    return 0.2126 * linear[0] + 0.7152 * linear[1] + 0.0722 * linear[2]


def contrast(a, b):
    high, low = sorted((luminance(a), luminance(b)), reverse=True)
    return (high + 0.05) / (low + 0.05)


def blend(top, bottom, alpha):
    mixed = [round(t * alpha + b * (1 - alpha)) for t, b in zip(channels(top), channels(bottom))]
    return mixed[0] << 16 | mixed[1] << 8 | mixed[2]


def main():
    source = (APP / "Theme.swift").read_text()
    tokens = {
        name: (int(light, 16), int(dark, 16))
        for name, light, dark in re.findall(
            r"static let (\w+) = (?:Theme\.)?adaptive\(light: 0x(\w{6}), dark: 0x(\w{6})\)", source
        )
    }
    accents = {
        row[0]: [int(v, 16) for v in row[1:]]
        for row in re.findall(
            r'AccentSwatch\(id: "(\w+)".*?lightRGB: 0x(\w{6}), darkRGB: 0x(\w{6})\)',
            source,
        )
    }
    default = re.search(r'defaultAccentId = "(\w+)"', source).group(1)
    failures, rows = [], []

    def need(label, foreground, background, minimum=4.5):
        ratio = contrast(foreground, background)
        if ratio < minimum:
            failures.append(f"{label}: {ratio:.2f} < {minimum}")
        return ratio

    if len(accents) != 8:
        failures.append(f"expected 8 accent swatches, parsed {len(accents)}")

    for i, mode in enumerate(MODES):
        surfaces = {name: tokens[name][i] for name in SURFACES}
        on_fill = (WHITE, BLACK)[i]  # Theme.ink
        for name in ("primary", "secondary", "tertiary", "destructive", "record", "superset"):
            for surface, value in surfaces.items():
                need(f"{name} on {surface} ({mode})", tokens[name][i], value)
        need(f"ink on destructive ({mode})", on_fill, tokens["destructive"][i])
        for surface, value in surfaces.items():
            need(f"chartTrack on {surface} ({mode})", tokens["chartTrack"][i], value, 3)
        for accent, values in accents.items():
            colour = values[i]
            row = [need(f"{accent} on {s} ({mode})", colour, v) for s, v in surfaces.items()]
            # StatusPill: accent text on a 10% tint of itself.
            row.append(min(need(f"{accent} pill on {s} ({mode})", colour, blend(colour, surfaces[s], 0.10))
                           for s in ("card", "inset")))
            row.append(need(f"ink on {accent} ({mode})", on_fill, colour))
            rows.append((accent, mode, colour, row))

    colorset = json.loads((APP / "Assets.xcassets/AccentColor.colorset/Contents.json").read_text())
    for i, entry in enumerate(colorset["colors"]):
        parts = entry["color"]["components"]
        value = int("".join(parts[k][2:] for k in ("red", "green", "blue")), 16)
        if value != accents[default][i]:
            failures.append(f"AccentColor.colorset ({MODES[i]}) {value:06X} != {default} {accents[default][i]:06X}")

    def watch_colour(name):
        parts = re.search(
            rf"static let {name} = Color\(red: 0x(\w\w) / 255, green: 0x(\w\w) / 255, blue: 0x(\w\w) / 255\)", watch
        ).groups()
        return int("".join(parts), 16)

    watch = (APP.parent / "Watch/HexplateWatchApp.swift").read_text()
    watch_accent = watch_colour("accent")
    if watch_accent != accents[default][1]:
        failures.append(f"Watch accent {watch_accent:06X} != {default} dark {accents[default][1]:06X}")
    need("ink on Watch accent", BLACK, watch_accent)
    for name in ("surfaceInactive", "surfaceActive"):
        need(f"Watch accent on {name}", watch_accent, watch_colour(name))

    widgets = (APP.parent / "Widgets/WidgetViews.swift").read_text()
    for i, name in enumerate(("defaultLightAccent", "defaultDarkAccent")):
        parts = re.search(
            rf"static let {name} = Color\(red: 0x(\w\w) / 255, green: 0x(\w\w) / 255, blue: 0x(\w\w) / 255\)", widgets
        ).groups()
        if int("".join(parts), 16) != accents[default][i]:
            failures.append(f"widget {name} != {default} {MODES[i]}")
    card = re.search(r"static let card = adaptive\(light: 0x(\w{6}), dark: 0x(\w{6})\)", widgets).groups()
    if tuple(int(v, 16) for v in card) != tokens["card"]:
        failures.append("widget card != Theme.Surface.card")

    if "--table" in sys.argv:
        print("| Accent | Mode | Colour | canvas | card | inset | pill (min) | ink on fill |")
        print("|---|---|---|---|---|---|---|---|")
        for accent, mode, colour, row in rows:
            print(f"| {accent} | {mode} | `#{colour:06X}` | " + " | ".join(f"{r:.2f}" for r in row) + " |")

    for failure in failures:
        print(f"FAIL {failure}", file=sys.stderr)
    print(f"contrast: {len(failures)} failure(s)", file=sys.stderr)
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main())
