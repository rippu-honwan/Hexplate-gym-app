#!/usr/bin/env python3
"""Zero-CJK gate: code, scripts, tests and docs are English; CJK text lives only in UI
localization resources.

Allowed: `*.lproj/*.strings`, the exercise-name packs, the supplement catalogue, the server's
`i18n.py`, and the Japanese exercise glossary the pack is built from. Tracked and new (not ignored)
files only, so build output, data and symlinked trees are never read. Exit 1 on any hit.
"""
import pathlib
import re
import subprocess
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
CJK = re.compile(r"[\u3040-\u30ff\u3400-\u4dbf\u4e00-\u9fff\uf900-\ufaff\uff66-\uff9f]")
ROOTS = ["app", "server/hexserver", "server/tests", "dashboard/src", "scripts", "shared"]
ALLOWED = {
    "server/hexserver/i18n.py",
    "app/HexplateCore/Sources/HexplateCore/Resources/exercise-names-zh-TW.json",
    "app/HexplateCore/Sources/HexplateCore/Resources/exercise-names-ja.json",
    "app/HexplateCore/Sources/HexplateCore/Resources/supplements-catalog.json",
    "scripts/l10n/ja-exercise-glossary.json",
}


def main() -> int:
    files = subprocess.run(["git", "ls-files", "-z", "--cached", "--others", "--exclude-standard", "--", *ROOTS], cwd=ROOT, capture_output=True, text=True, check=True).stdout
    bad = []
    for rel in filter(None, files.split("\0")):
        path = ROOT / rel
        if rel in ALLOWED or rel.endswith(".strings") or path.is_symlink() or not path.is_file():
            continue
        try:
            text = path.read_text(encoding="utf-8")
        except UnicodeDecodeError:
            continue
        for i, line in enumerate(text.splitlines(), 1):
            if CJK.search(line):
                bad.append(f"{rel}:{i}: {line.strip()[:120]}")
    if bad:
        print("\n".join(bad), file=sys.stderr)
        print(f"ZERO_CJK_FAIL ({len(bad)})", file=sys.stderr)
        return 1
    print("ZERO_CJK_OK")
    return 0


if __name__ == "__main__":
    sys.exit(main())
