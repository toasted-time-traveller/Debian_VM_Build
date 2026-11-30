"""Validated install profiles shared by the GUI and command-line launcher."""
from __future__ import annotations

import argparse
import configparser
import json
import sys
from pathlib import Path

MODULES = (
    "base", "desktop", "power", "appearance", "zsh",
    "applications", "security", "kali-default", "development", "backups",
)
THEMES = ("cinematic", "terminal", "minimal")
SECURITY_CATEGORIES = ("reconnaissance", "web", "passwords", "forensics", "reverse-engineering", "auditing")
PRESETS = {
    "Complete": MODULES,
    "Essential": ("base", "desktop", "power", "appearance", "zsh", "applications", "backups"),
    "Developer": ("base", "desktop", "power", "appearance", "zsh", "applications", "development", "backups"),
    "Security": ("base", "desktop", "power", "appearance", "zsh", "security", "kali-default", "backups"),
    "Custom": ("base", "desktop", "appearance", "backups"),
}

PROFILE_DESCRIPTIONS = {
    "Complete": "Everything: desktop, apps, developer tools, Debian security tools and the complete Kali default toolset (~13 GB or more).",
    "Essential": "An everyday XFCE workstation without the security or developer tool collections.",
    "Developer": "Everyday workstation plus compilers, programming languages and development utilities.",
    "Security": "Security workstation with the full official Kali default metapackage inside a Kali container.",
    "Custom": "Begin with a small base and select exactly the components you want.",
}


def normalise(modules: list[str] | tuple[str, ...], theme: str, external: bool, unlock: bool,
              security_categories: list[str] | tuple[str, ...] = SECURITY_CATEGORIES) -> dict:
    selected = tuple(dict.fromkeys(modules))
    if not selected or any(m not in MODULES for m in selected):
        raise ValueError("Select at least one known module")
    if theme not in THEMES:
        raise ValueError(f"Unknown theme: {theme}")
    categories = tuple(dict.fromkeys(security_categories))
    if any(category not in SECURITY_CATEGORIES for category in categories):
        raise ValueError("Unknown security category")
    if "security" in selected and not categories:
        raise ValueError("Select at least one security category")
    if "kali-default" in selected and not external:
        raise ValueError("The Kali default container needs external image and package sources; enable external sources or deselect Kali Default")
    return {"modules": selected, "theme": theme, "external": bool(external),
            "unlock": bool(unlock), "security_categories": categories}


def read_profile(path: Path) -> dict:
    parser = configparser.ConfigParser(interpolation=None)
    if not path.is_file() or not parser.read(path):
        raise ValueError("Profile does not exist or could not be read")
    if not parser.has_section("workstation"):
        raise ValueError("Missing [workstation] section")
    section = parser["workstation"]
    options = [x.strip() for x in section.get("modules", "").split(",") if x.strip()]
    return normalise(
        options,
        section.get("theme", "cinematic"),
        section.getboolean("external", True),
        section.getboolean("disable_idle_lock", False),
        [x.strip() for x in section.get("security_categories", ",".join(SECURITY_CATEGORIES)).split(",") if x.strip()],
    )


def save_profile(path: Path, config: dict) -> None:
    valid = normalise(**config)
    parser = configparser.ConfigParser(interpolation=None)
    parser["workstation"] = {
        "modules": ",".join(valid["modules"]),
        "theme": valid["theme"],
        "external": str(valid["external"]).lower(),
        "disable_idle_lock": str(valid["unlock"]).lower(),
        "security_categories": ",".join(valid["security_categories"]),
    }
    path.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
    # The profile is user-owned; write with owner-only permissions.
    import os
    import tempfile

    fd, temp_name = tempfile.mkstemp(dir=path.parent, prefix=".profile-", text=True)
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as stream:
            parser.write(stream)
        os.chmod(temp_name, 0o600)
        os.replace(temp_name, path)
    finally:
        if os.path.exists(temp_name):
            os.unlink(temp_name)


def engine_arguments(config: dict) -> list[str]:
    valid = normalise(**config)
    args = ["--only", ",".join(valid["modules"]), "--theme", valid["theme"],
            "--security-categories", ",".join(valid["security_categories"])]
    if not valid["external"]:
        args.append("--no-external")
    if valid["unlock"]:
        args.append("--disable-idle-lock")
    return args


def main() -> int:
    parser = argparse.ArgumentParser()
    group = parser.add_mutually_exclusive_group(required=True)
    group.add_argument("--validate", type=Path)
    group.add_argument("--args", type=Path)
    ns = parser.parse_args()
    try:
        config = read_profile(ns.validate or ns.args)
    except (ValueError, configparser.Error) as exc:
        print(f"Invalid workstation profile: {exc}", file=sys.stderr)
        return 2
    if ns.args:
        sys.stdout.buffer.write(b"".join(arg.encode() + b"\0" for arg in engine_arguments(config)))
    else:
        print(json.dumps({**config, "modules": list(config["modules"]),
                          "security_categories": list(config["security_categories"])}, indent=2))
    return 0


if __name__ == "__main__":
    sys.exit(main())
