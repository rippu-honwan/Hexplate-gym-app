#!/usr/bin/env python3
"""Localization gate for the four Apple targets.

For each target's `*.lproj/*.strings`:
  1. plutil parses it (same check as `plutil -lint`);
  2. no key is defined twice in one file (plutil keeps the last silently);
  3. every translation has exactly the keys of zh-Hant, the reference translation
     (English keys are the source strings themselves; en.lproj is an empty marker);
  4. every target has each language in REQUIRED for Localizable.strings;
  5. each value has the key's format placeholders (`%@`, `%lld`, `%%`, `{0}`; positions may move).

Exit 1 on any failure. Run from anywhere: `python3 scripts/check_l10n.py`.

`--code DERIVED_DATA` also checks that every key the code looks up has a zh-Hant entry in its
target. Build first with `SWIFT_EMIT_LOC_STRINGS=YES` so Xcode writes `*.stringsdata` files.
"""
import json
import pathlib
import re
import subprocess
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
TARGETS = ["app/Hexplate", "app/Watch", "app/Widgets", "app/WatchWidgets"]
REFERENCE = "zh-Hant"
# en.lproj is an empty marker (the keys are English already); it only lets the bundle pick English.
MARKERS = {"en"}
REQUIRED = {"zh-Hant", "ja", "en"}
# Format placeholders; `%1$@` and `%@` count as the same kind (translations may reorder them).
PLACEHOLDER = re.compile(r"%(?:\d+\$)?(?:lld|ld|d|@|f|%)|\{\d+\}")


def placeholders(s: str) -> list[str]:
    return sorted(re.sub(r"%\d+\$", "%", m) for m in PLACEHOLDER.findall(s))
# A key at the start of an entry: `"key" = ` (escaped quotes allowed inside the key).
KEY = re.compile(r'^\s*"((?:[^"\\]|\\.)*)"\s*=', re.M)


def strip_comments(text: str) -> str:
    # ponytail: no `/*` or `//` inside quoted keys or values in our files; a real tokenizer if one appears.
    return re.sub(r"/\*.*?\*/|^\s*//[^\n]*", "", text, flags=re.S | re.M)


def keys_of(path: pathlib.Path) -> tuple[dict, list[str]]:
    """The parsed table (via plutil) and the keys that appear more than once."""
    out = subprocess.run(["plutil", "-convert", "json", "-o", "-", str(path)], capture_output=True, text=True)
    if out.returncode != 0:
        raise ValueError(out.stderr.strip() or out.stdout.strip())
    table = json.loads(out.stdout)
    seen, dupes = set(), []
    for k in KEY.findall(strip_comments(path.read_text(encoding="utf-8"))):
        (dupes.append(k) if k in seen else seen.add(k))
    return table, dupes


def main() -> int:
    errors = []
    for target in TARGETS:
        tables = {}
        for f in sorted((ROOT / target).glob("*.lproj/*.strings")):
            lang, rel = f.parent.stem, f.relative_to(ROOT)
            try:
                table, dupes = keys_of(f)
            except ValueError as e:
                errors.append(f"{rel}: does not parse: {e}")
                continue
            errors += [f"{rel}: duplicate key {k!r}" for k in dupes]
            errors += [f"{rel}: placeholders differ in {k!r}" for k, v in table.items()
                       if f.name == "Localizable.strings" and placeholders(k) != placeholders(v)]
            tables.setdefault(f.name, {})[lang] = set(table)
        errors += [f"{target}/{lang}.lproj/Localizable.strings: missing file"
                   for lang in sorted(REQUIRED - set(tables.get("Localizable.strings", {})))]
        for name, by_lang in tables.items():
            ref = by_lang.get(REFERENCE)
            if ref is None:
                continue
            for lang, keys in by_lang.items():
                if lang == REFERENCE or lang in MARKERS:
                    continue
                rel = f"{target}/{lang}.lproj/{name}"
                errors += [f"{rel}: missing {k!r}" for k in sorted(ref - keys)]
                errors += [f"{rel}: extra {k!r}" for k in sorted(keys - ref)]
        counts = ", ".join(f"{n}:{'/'.join(f'{l}={len(k)}' for l, k in sorted(v.items()))}" for n, v in tables.items())
        print(f"{target}: {counts or 'no .strings'}")
    if errors:
        print("\n".join(errors), file=sys.stderr)
        print(f"L10N_FAIL ({len(errors)})", file=sys.stderr)
        return 1
    print("L10N_OK")
    return 0


# Build product -> source target. HexplateCore keys reach the screen through the app's own lookups.
BUILD_TARGETS = {"Hexplate.build": "app/Hexplate", "HexplateWidgets.build": "app/Widgets",
                 "HexplateWatch.build": "app/Watch", "HexplateWatchWidgets.build": "app/WatchWidgets"}
# Keys that need no translation: pure format/punctuation, the brand, and SwiftUI #Preview samples.
NO_WORDS = re.compile(r"^[^A-Za-z]*$|^(?:%(?:\d+\$)?(?:lld|ld|d|@|f)[^A-Za-z]*)+$")
SKIP_KEYS = {"Hexplate"}
SKIP_SOURCES = {"DesignSystem.swift", "AIClient.swift"}  # #Preview samples; DEBUG-only fake replies


def code_keys(derived: pathlib.Path) -> dict[str, dict[str, str]]:
    """target -> {key: first source file} from every `.stringsdata` in a derived-data folder."""
    found: dict[str, dict[str, str]] = {}
    for f in derived.glob("Build/Intermediates.noindex/**/*.stringsdata"):
        target = next((t for part in reversed(f.parts) if (t := BUILD_TARGETS.get(part))), None)  # innermost: the project folder is Hexplate.build too
        data = json.loads(f.read_text(encoding="utf-8"))
        src = pathlib.Path(data.get("source", "")).name
        if target is None or src in SKIP_SOURCES:
            continue
        for entries in data.get("tables", {}).values():
            for e in entries:
                k = e["key"]
                if k not in SKIP_KEYS and not NO_WORDS.match(k):
                    found.setdefault(target, {}).setdefault(k, src)
    return found


def check_code(derived: pathlib.Path) -> list[str]:
    found = code_keys(derived)
    if not found:
        return [f"{derived}: no .stringsdata found; build with SWIFT_EMIT_LOC_STRINGS=YES"]
    errors = []
    for target, keys in sorted(found.items()):
        ref, _ = keys_of(ROOT / target / f"{REFERENCE}.lproj/Localizable.strings")
        missing = sorted(k for k in keys if k not in ref)
        errors += [f"{target}: code key {k!r} ({keys[k]}) has no {REFERENCE} entry" for k in missing]
        print(f"{target}: {len(keys)} code keys, {len(missing)} missing")
    return errors


def _self_check() -> None:
    import tempfile
    with tempfile.TemporaryDirectory() as d:
        p = pathlib.Path(d) / "x.strings"
        p.write_text('/* "c" = "x"; */\n"a" = "1";\n"b\\"q" = "2";\n"a" = "3";\n', encoding="utf-8")
        table, dupes = keys_of(p)
        assert set(table) == {"a", 'b"q'} and dupes == ["a"], (table, dupes)
        p.write_text('"a" = "1"\n', encoding="utf-8")
        try:
            keys_of(p)
            raise AssertionError("missing semicolon must fail")
        except ValueError:
            pass
    assert placeholders("%@ of %lld") == placeholders("%2$lld \u306e %1$@")
    assert placeholders("{0} sets") != placeholders("sets")
    assert placeholders("100%%") == ["%%"]
    assert NO_WORDS.match("%lld/%lld") and NO_WORDS.match("%@ %@") and NO_WORDS.match("\u2013")
    assert not NO_WORDS.match("%lld sets") and not NO_WORDS.match("Week %lld")


if __name__ == "__main__":
    if "--self-check" in sys.argv:
        _self_check()
        print("SELF_CHECK_OK")
        sys.exit(0)
    if "--code" in sys.argv:
        errs = check_code(pathlib.Path(sys.argv[sys.argv.index("--code") + 1]))
        if errs:
            print("\n".join(errs), file=sys.stderr)
            print(f"L10N_CODE_FAIL ({len(errs)})", file=sys.stderr)
            sys.exit(1)
        print("L10N_CODE_OK")
        sys.exit(0)
    sys.exit(main())
