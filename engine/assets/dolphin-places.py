#!/usr/bin/python3 -I
"""Add missing standard folders to Dolphin's Places panel (user-places.xbel).

Strictly additive: existing bookmarks, their order, hidden flags and every
other byte of the file are preserved; new <bookmark> elements are inserted just
before </xbel>. A file that does not exist yet is NOT created: Dolphin builds
its own complete defaults (Trash, Network, ...) on first start, and a minimal
file written here would suppress them. Run again after Dolphin's first launch
(`workstation-dolphin-places`).
"""
from __future__ import annotations

import argparse
import os
import re
import sys
import tempfile
import time
import urllib.parse
import xml.etree.ElementTree as ET
from pathlib import Path
from xml.sax.saxutils import escape

STANDARD = (  # (xdg key, default dir name, title, icon)
    ("DESKTOP", "Desktop", "Desktop", "user-desktop"),
    ("DOCUMENTS", "Documents", "Documents", "folder-documents"),
    ("DOWNLOAD", "Downloads", "Downloads", "folder-downloads"),
    ("MUSIC", "Music", "Music", "folder-music"),
    ("PICTURES", "Pictures", "Pictures", "folder-pictures"),
    ("VIDEOS", "Videos", "Videos", "folder-videos"),
)


def xdg_dirs(home: Path) -> dict[str, Path]:
    found: dict[str, Path] = {}
    cfg = Path(os.environ.get("XDG_CONFIG_HOME", home / ".config")) / "user-dirs.dirs"
    if cfg.is_file():
        for line in cfg.read_text(errors="replace").splitlines():
            m = re.match(r'^XDG_([A-Z]+)_DIR="(.*)"\s*$', line.strip())
            if m:
                value = m.group(2).replace("$HOME", str(home))
                if value.startswith("/"):
                    found[m.group(1)] = Path(value)
    return found


def wanted(home: Path, extra: list[str]) -> list[tuple[str, str, str]]:
    dirs = xdg_dirs(home)
    items = [(str(home), "Home", "user-home")]
    for key, default, title, icon in STANDARD:
        items.append((str(dirs.get(key, home / default)), title, icon))
    for spec in extra:
        path, _, rest = spec.partition("|")
        title, _, icon = rest.partition("|")
        items.append((path, title or Path(path).name, icon or "folder"))
    return [(p, t, i) for p, t, i in items if p.startswith("/") and Path(p).is_dir()]


def existing_hrefs(text: str) -> set[str]:
    root = ET.fromstring(text)
    hrefs = set()
    for node in root.iter("bookmark"):
        href = node.get("href", "")
        if href.startswith("file://"):
            href = urllib.parse.unquote(href[7:])
        hrefs.add(href.rstrip("/") or "/")
    return hrefs


def block(path: str, title: str, icon: str, ident: str) -> str:
    href = "file://" + urllib.parse.quote(path)
    return (
        f' <bookmark href="{escape(href)}">\n'
        f'  <title>{escape(title)}</title>\n'
        '  <info>\n'
        '   <metadata owner="http://freedesktop.org">\n'
        f'    <bookmark:icon name="{escape(icon)}"/>\n'
        '   </metadata>\n'
        '   <metadata owner="http://www.kde.org">\n'
        f'    <ID>{ident}</ID>\n'
        '    <isSystemItem>true</isSystemItem>\n'
        '   </metadata>\n'
        '  </info>\n'
        ' </bookmark>\n'
    )


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--file", type=Path, required=True)
    ap.add_argument("--home", type=Path, required=True)
    ap.add_argument("--extra", action="append", default=[], help="PATH|Title|icon")
    ap.add_argument("--dry-run", action="store_true")
    ns = ap.parse_args()

    if not ns.file.is_file():
        print(f"absent: {ns.file} (Dolphin has not run yet; it will build its own defaults)")
        return 0
    text = ns.file.read_text(encoding="utf-8")
    try:
        have = existing_hrefs(text)
    except ET.ParseError as exc:
        print(f"refusing to edit malformed {ns.file}: {exc}", file=sys.stderr)
        return 3
    if "</xbel>" not in text:
        print("refusing to edit: no closing </xbel>", file=sys.stderr)
        return 3
    stamp = int(time.time())
    additions, present = [], 0
    for index, (path, title, icon) in enumerate(wanted(ns.home, ns.extra)):
        if path.rstrip("/") in have:
            present += 1
            continue
        additions.append((path, title, icon, f"{stamp}/{index}"))
    for path, title, _icon, _ident in additions:
        print(f"add: {title} -> {path}")
    print(f"already present: {present}, to add: {len(additions)}")
    if ns.dry_run or not additions:
        return 0
    new_text = text.replace("</xbel>", "".join(block(*a) for a in additions) + "</xbel>", 1) \
        if text.count("</xbel>") == 1 else None
    if new_text is None:
        print("refusing to edit: unexpected structure", file=sys.stderr)
        return 3
    ET.fromstring(new_text)  # must still be well-formed before it replaces the original
    fd, tmp = tempfile.mkstemp(dir=ns.file.parent, prefix=".places-")
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as stream:
            stream.write(new_text)
        os.chmod(tmp, ns.file.stat().st_mode & 0o777)
        os.replace(tmp, ns.file)
    finally:
        if os.path.exists(tmp):
            os.unlink(tmp)
    return 0


if __name__ == "__main__":
    sys.exit(main())
