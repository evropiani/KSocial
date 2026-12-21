#!/usr/bin/env python3
"""
Writes KSocial/Data/ReleaseLog.generated.swift: every released version's notes
from .github/release-notes, newest first, for the What's new page (which shows
the versions between the one last seen and this one). CI runs it before
building, so a new release's notes are always in.
"""
import os
import re

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
NOTES = os.path.join(ROOT, ".github", "release-notes")
OUT = os.path.join(ROOT, "KSocial", "Data", "ReleaseLog.generated.swift")


def key(version):
    return tuple(int(part) for part in version.split("."))


def main():
    entries = []
    for name in os.listdir(NOTES):
        match = re.fullmatch(r"v(\d+\.\d+\.\d+)\.md", name)
        if not match:
            continue
        with open(os.path.join(NOTES, name), encoding="utf-8") as f:
            text = f.read().strip()
        if '"""####' in text:
            raise SystemExit(f"{name} contains the string delimiter")
        entries.append((match.group(1), text))
    entries.sort(key=lambda e: key(e[0]), reverse=True)

    lines = [
        "// Made by .github/scripts/release-log.py from .github/release-notes; don't edit by hand.",
        "",
        "/** Every released version's notes (Markdown), newest first. */",
        "let RELEASE_LOG: [(version: String, notes: String)] = [",
    ]
    for version, text in entries:
        lines.append(f'    ("{version}", ####"""')
        lines.append(text)
        lines.append('"""####),')
    lines.append("]")
    with open(OUT, "w", encoding="utf-8") as f:
        f.write("\n".join(lines) + "\n")


if __name__ == "__main__":
    main()
