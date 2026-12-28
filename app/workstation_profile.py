"""Validated install profiles shared by the GUI and command-line launcher."""
from __future__ import annotations

import argparse
import configparser
import json
import sys
from pathlib import Path

MODULES = (
    "base", "desktop", "power", "zsh",
    "applications", "security", "kali-default", "development", "backups",
    "vm-integration", "desktop-prefs", "artex",
)
# Modules that fetch from GitHub / container registries and so need "external sources".
NEEDS_EXTERNAL = ("kali-default", "artex")
MODULE_DESCRIPTIONS = {
    "vm-integration": "Guest agents and host<->VM shared folders (virtiofs/9p)",
    "desktop-prefs": "Dolphin Places (Documents, Downloads ...); optional dark mode",
    "artex": "Docker + self-hosted ARTEX with tools, browser, Ghidra, MCP and skills",
}
SECURITY_CATEGORIES = ("reconnaissance", "web", "passwords", "forensics", "reverse-engineering", "auditing")
PRESETS = {
    "Complete": MODULES,
    "Essential": ("base", "desktop", "power", "zsh", "applications", "backups", "desktop-prefs"),
    "Developer": ("base", "desktop", "power", "zsh", "applications", "development", "backups", "desktop-prefs"),
    "Security": ("base", "desktop", "power", "zsh", "security", "kali-default", "backups", "vm-integration",
                 "desktop-prefs", "artex"),
    "Custom": ("base", "desktop", "backups"),
}

PROFILE_DESCRIPTIONS = {
    "Complete": "Everything: desktop, apps, developer tools, Debian security tools, the Kali default toolset and the ARTEX platform (~35 GB or more).",
    "Essential": "An everyday XFCE workstation without the security or developer tool collections.",
    "Developer": "Everyday workstation plus compilers, programming languages and development utilities.",
    "Security": "Security workstation: Kali default toolset in a container plus a self-hosted ARTEX stack with tools, browser, Ghidra and MCP.",
    "Custom": "Begin with a small base and select exactly the components you want.",
}


def normalise(modules: list[str] | tuple[str, ...], external: bool, unlock: bool,
              security_categories: list[str] | tuple[str, ...] = SECURITY_CATEGORIES,
              dark_mode: bool = False) -> dict:
    selected = tuple(dict.fromkeys(modules))
    if not selected or any(m not in MODULES for m in selected):
        raise ValueError("Select at least one known module")
    categories = tuple(dict.fromkeys(security_categories))
    if any(category not in SECURITY_CATEGORIES for category in categories):
        raise ValueError("Unknown security category")
    if "security" in selected and not categories:
        raise ValueError("Select at least one security category")
    if "kali-default" in selected and not external:
        raise ValueError("The Kali default container needs external image and package sources; enable external sources or deselect Kali Default")
    if "artex" in selected and not external:
        raise ValueError("ARTEX needs GitHub and container registries; enable external sources or deselect ARTEX")
    if dark_mode and "desktop-prefs" not in selected:
        raise ValueError("Dark mode is part of the Desktop preferences module; select that module or turn dark mode off")
    return {"modules": selected, "external": bool(external),
            "unlock": bool(unlock), "security_categories": categories,
            "dark_mode": bool(dark_mode)}


def read_profile(path: Path) -> dict:
    parser = configparser.ConfigParser(interpolation=None)
    if not path.is_file() or not parser.read(path):
        raise ValueError("Profile does not exist or could not be read")
    if not parser.has_section("workstation"):
        raise ValueError("Missing [workstation] section")
    section = parser["workstation"]
    options = [x.strip() for x in section.get("modules", "").split(",") if x.strip()]
    return normalise(
        [module for module in options if module != "appearance"],
        section.getboolean("external", True),
        section.getboolean("disable_idle_lock", False),
        [x.strip() for x in section.get("security_categories", ",".join(SECURITY_CATEGORIES)).split(",") if x.strip()],
        section.getboolean("dark_mode", False),
    )


def save_profile(path: Path, config: dict) -> None:
    valid = normalise(**config)
    parser = configparser.ConfigParser(interpolation=None)
    parser["workstation"] = {
        "modules": ",".join(valid["modules"]),
        "external": str(valid["external"]).lower(),
        "disable_idle_lock": str(valid["unlock"]).lower(),
        "security_categories": ",".join(valid["security_categories"]),
        "dark_mode": str(valid["dark_mode"]).lower(),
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
    args = ["--only", ",".join(valid["modules"]),
            "--security-categories", ",".join(valid["security_categories"])]
    if not valid["external"]:
        args.append("--no-external")
    if valid["unlock"]:
        args.append("--disable-idle-lock")
    if valid["dark_mode"]:
        args.append("--dark-mode")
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
