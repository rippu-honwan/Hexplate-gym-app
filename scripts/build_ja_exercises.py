#!/usr/bin/env python3
"""Builds and validates the Japanese exercise-name pack.

    python3 scripts/build_ja_exercises.py           # write Resources/exercise-names-ja.json
    python3 scripts/build_ja_exercises.py --check   # validate the committed pack, write nothing
    python3 scripts/build_ja_exercises.py --sample PATH  # also write a review sample (TSV)

Names are composed from scripts/l10n/ja-exercise-glossary.json: Japanese gym names are mostly
katakana in English word order, words joined by a middle dot, so the glossary
maps phrases and words, and clauses such as "with ..." / "on ..." become a parenthesised
modifier. Anything the glossary cannot translate fails the build: no English word slips through.
"""
import json
import pathlib
import re
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
RES = ROOT / "app/HexplateCore/Sources/HexplateCore/Resources"
OUT = RES / "exercise-names-ja.json"
G = json.loads((ROOT / "scripts/l10n/ja-exercise-glossary.json").read_text(encoding="utf-8"))
PHRASES = {tuple(k.split()): v for k, v in G["phrases"].items()}
MAX_PHRASE = max(len(k) for k in PHRASES)
WORDS, CONNECT, PARENS = G["words"], G["connectors"], G["parens"]
EQUIP = set(G["with_equipment"])

DOT, AMP, LP, RP, COMMA, SLASH = "\u30fb", "\uff06", "\uff08", "\uff09", "\u3001", "\uff0f"
TO = DOT + "\u30c8\u30a5" + DOT  # "to", as in clean-to-press
KATAKANA = re.compile(r"[\u30a0-\u30ff]")
# Chinese-only forms (Traditional or Simplified) that must never reach the Japanese pack, kept
# in the glossary. Characters Japanese shares with Chinese are fine.
CHINESE_ONLY = set(G["chinese_only"])


class Untranslatable(Exception):
    pass


def tokens(text: str) -> list[str]:
    text = text.lower().replace("\u00b0", " degrees ").replace("_", " ")
    text = re.sub(r"(?<=[a-z])-(?=[a-z])", " ", text).replace("-", " ")
    return re.findall(r"[a-z0-9']+|[/,]", text)


def join(parts: list[str]) -> str:
    out = ""
    for p in filter(None, parts):
        # A middle dot only between two katakana words, so kanji and digits run on naturally.
        if out and KATAKANA.match(out[-1]) and KATAKANA.match(p[0]):
            out += DOT
        out += p
    return out


def words(toks: list[str]) -> str:
    """Phrase-first, longest match; digits and "/" pass through."""
    parts, i = [], 0
    while i < len(toks):
        for n in range(min(MAX_PHRASE, len(toks) - i), 0, -1):
            key = tuple(toks[i:i + n])
            if n > 1 and key in PHRASES:
                parts.append(PHRASES[key]); i += n
                break
        else:
            t = toks[i]
            if t.isdigit():
                parts.append(t)
            elif t == "/":
                parts.append(SLASH)
            elif t == ",":
                parts.append(COMMA)
            elif t in WORDS:
                parts.append(WORDS[t])
            else:
                raise Untranslatable(t)
            i += 1
    return join(parts)


def clause(toks: list[str]) -> str:
    """A run of words, with "and" as a full-width ampersand and "to" as a dotted katakana "to"."""
    out, cur = [], []
    for t in toks + [None]:
        if t in ("and", "to", None):
            if cur:
                out.append(words(cur))
            if t:
                out.append({"and": AMP, "to": TO}[t])
            cur = []
        else:
            cur.append(t)
    return "".join(out).strip(AMP + DOT)


def modifier(conn: str, toks: list[str]) -> str:
    key = " ".join([conn] + toks)
    if key in PARENS:
        return PARENS[key]
    body = clause([t for t in toks if t not in ("a", "the")])
    if conn == "with" and " ".join(t for t in toks if t not in ("a", "the")) in EQUIP:
        return CONNECT["using"].format(x=body)
    return CONNECT[conn].format(x=body)


def compose(text: str) -> str:
    toks = tokens(text)
    # Phrases that contain a connector word ("bent over", "behind the neck") are matched first,
    # so a connector only splits where no phrase claims it.
    main, mods, i = [], [], 0
    target = main
    while i < len(toks):
        hit = next((n for n in range(min(MAX_PHRASE, len(toks) - i), 1, -1) if tuple(toks[i:i + n]) in PHRASES), 0)
        if hit:
            target.extend(toks[i:i + hit]); i += hit; continue
        t = toks[i]
        if t in CONNECT and main and i < len(toks) - 1:
            target = []
            mods.append((t, target))
        else:
            target.append(t)
        i += 1
    head = clause([t for t in main if t not in ("a", "the")])
    return head + "".join(LP + modifier(c, m) + RP for c, m in mods if m)


def translate(name: str) -> str:
    n = name.strip().lower()
    if n in G["overrides"]:
        return G["overrides"][n]
    variant = ""
    m = re.search(r"\s*\bv\.\s?(\d+)\s*$", n)
    if m:
        variant, n = f" v.{m.group(1)}", n[:m.start()]
    parens = re.findall(r"\(([^)]*)\)", n)
    n = re.sub(r"\s*\([^)]*\)\s*", " ", n).strip()
    # A clause inside a parenthesis is flattened with middle dots: no nested parentheses.
    flat = lambda t: t.replace(LP, DOT).replace(RP, "")
    tail = "".join(LP + (PARENS.get(p.strip()) or flat(compose(p))) + RP for p in parens)
    return compose(n) + tail + variant


def build() -> tuple[dict, list[str]]:
    catalogue = json.loads((RES / "exercises.json").read_text(encoding="utf-8"))["exercises"]
    out, errors = {}, []
    for e in catalogue:
        try:
            out[e["id"]] = translate(e["n"])
        except Untranslatable as x:
            errors.append(f"{e['id']} {e['n']!r}: no Japanese for {x}")
    return out, errors


def validate(pack: dict) -> list[str]:
    catalogue = json.loads((RES / "exercises.json").read_text(encoding="utf-8"))["exercises"]
    zh = json.loads((RES / "exercise-names-zh-TW.json").read_text(encoding="utf-8"))
    ids = {e["id"] for e in catalogue}
    errors = []
    if set(pack) != ids:
        errors.append(f"coverage: {len(ids & set(pack))}/{len(ids)} ids, {len(set(pack) - ids)} unknown")
    if set(pack) != set(zh):
        errors.append("ids differ from exercise-names-zh-TW.json")
    for k, v in pack.items():
        if not isinstance(v, str) or not v.strip():
            errors.append(f"{k}: empty")
        elif re.search(r"[a-z]{2,}", v):
            errors.append(f"{k}: untranslated English in {v!r}")
        elif CHINESE_ONLY & set(v):
            errors.append(f"{k}: Chinese-only characters {sorted(CHINESE_ONLY & set(v))} in {v!r}")
        elif not KATAKANA.search(v) and not re.search(r"[\u3040-\u309f\u4e00-\u9fff]", v):
            errors.append(f"{k}: no Japanese text in {v!r}")
    # Distinct English names may share a Japanese name only when they are spelling variants
    # (plural, hyphen, "v. 2" aside); anything else means the glossary collapsed a difference.
    def norm(s: str) -> str:
        return re.sub(r"s\b|[^a-z0-9]", "", s.lower())
    by_ja: dict[str, set] = {}
    for e in catalogue:
        by_ja.setdefault(pack.get(e["id"], ""), set()).add(norm(e["n"]))
    reviewed = [set(group) for group in G.get("same_meaning", [])]
    collapsed = {ja: en for ja, en in by_ja.items() if ja and len(en) > 1 and en not in reviewed}
    errors += [f"collapsed: {ja!r} <- {sorted(en)}" for ja, en in sorted(collapsed.items())]
    return errors


def sample(pack: dict, path: pathlib.Path) -> None:
    """The ~300 names a reviewer should read first: free weights and machines, no stretches,
    no variants, shortest (most basic) first."""
    catalogue = json.loads((RES / "exercises.json").read_text(encoding="utf-8"))["exercises"]
    core = {"barbell", "dumbbell", "cable", "leverage machine", "smith machine", "body weight", "kettlebell", "ez barbell"}
    rows = [e for e in catalogue if e["eq"] in core and "stretch" not in e["n"] and "(" not in e["n"] and "v." not in e["n"]]
    rows.sort(key=lambda e: (len(e["n"].split()), e["n"]))
    lines = ["id\tenglish\tjapanese\tok?"] + [f"{e['id']}\t{e['n']}\t{pack[e['id']]}\t" for e in rows[:300]]
    path.write_text("\n".join(lines) + "\n", encoding="utf-8")


def main() -> int:
    built, errors = build()
    if "--check" in sys.argv:
        committed = json.loads(OUT.read_text(encoding="utf-8"))
        if committed != built:
            errors.append(f"{OUT.name} is stale: run scripts/build_ja_exercises.py")
        errors += validate(committed)
    else:
        errors += validate(built)
        if not errors:
            OUT.write_text(json.dumps(built, ensure_ascii=False, sort_keys=True, separators=(",", ":")), encoding="utf-8")
    if "--sample" in sys.argv:
        sample(built, pathlib.Path(sys.argv[sys.argv.index("--sample") + 1]))
    if errors:
        print("\n".join(errors[:200]), file=sys.stderr)
        print(f"JA_EXERCISES_FAIL ({len(errors)})", file=sys.stderr)
        return 1
    print(f"JA_EXERCISES_OK {len(built)}/{len(built)}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
