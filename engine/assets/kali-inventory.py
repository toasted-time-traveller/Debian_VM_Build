#!/usr/bin/env python3
"""Read-only inventory of official Kali application metadata.

Run INSIDE the Kali container after kali-linux-default installation.
TSV rows: kind, executable-or-desktop-path, category, display-name, package.
Only official menu entries are published; dependencies are not automatically exposed.
"""
from __future__ import annotations

import configparser
import os
import re
import subprocess
import sys
import shlex
import shutil
from pathlib import Path

CATEGORIES = (
    "Reconnaissance", "Vulnerability", "Web", "Passwords", "Wireless",
    "Exploitation", "Sniffing", "Forensics", "Reverse", "Reporting", "Other",
)
RULES = (
    ("Reconnaissance", r"recon|info.?gather|scan|nmap|whois|dns|amass|masscan|theharvester|netdiscover|enum|osint"),
    ("Vulnerability", r"vulnerab|audit|nikto|nessus|openvas|lynis|nuclei|wpscan"),
    ("Web", r"web|burp|zap|sqlmap|gobuster|dirb|ffuf|wfuzz|http|ferox"),
    ("Passwords", r"password|credential|crack|hashcat|john|hydra|hashid|cewl|crunch"),
    ("Wireless", r"wireless|wifi|wlan|aircrack|reaver|wifite|bluetooth|kismet"),
    ("Exploitation", r"exploit|metasploit|msf|payload|searchsploit|setoolkit"),
    ("Sniffing", r"sniff|spoof|mitm|wireshark|tshark|tcpdump|ettercap|bettercap"),
    ("Forensics", r"forensic|sleuth|autopsy|volatility|binwalk|yara|foremost|exif|testdisk"),
    ("Reverse", r"reverse|radare|ghidra|gdb|disasm|debug|objdump|jadx"),
    ("Reporting", r"report|document|notes|maltego|cherrytree"),
)


def capture(*args: str) -> str:
    return subprocess.run(args, check=True, stdout=subprocess.PIPE,
                          stderr=subprocess.DEVNULL, text=True).stdout


def category(*values: str) -> str:
    combined = " ".join(values).lower()
    for name, pattern in RULES:
        if re.search(pattern, combined):
            return name
    return "Other"


def valid_name(name: str) -> bool:
    return bool(re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9_.+@-]*", name))


def package_closure() -> set[str]:
    # Include Recommends because APT installs them by default here; omit
    # Suggests, which APT ordinarily does not install automatically.
    text = capture("apt-cache", "depends", "--recurse",
                   "--no-suggests", "kali-linux-default")
    packages = {"kali-linux-default"}
    for line in text.splitlines():
        match = re.search(r"\b(?:PreDepends|Depends|Recommends):\s*([a-zA-Z0-9][a-zA-Z0-9+.-]*)", line)
        if match:
            packages.add(match.group(1))
    return packages


def installed() -> dict[str, str]:
    rows = capture("dpkg-query", "-W", "-f=${binary:Package}\t${Status}\t${Section}\n")
    result = {}
    for row in rows.splitlines():
        parts = row.split("\t")
        if len(parts) == 3 and parts[1] == "install ok installed":
            result[parts[0].split(":")[0]] = parts[2]
    return result


def desktop_entries(directories=None) -> list[tuple[str, str, str, str, str]]:
    result = []
    seen = set()
    for directory in directories if directories is not None else (Path("/usr/share/kali-menu/applications"), Path("/usr/share/applications")):
        if not directory.is_dir():
            continue
        for path in sorted(directory.glob("*.desktop")):
            parser = configparser.ConfigParser(interpolation=None, strict=False)
            parser.optionxform = str
            try:
                parser.read(path, encoding="utf-8")
                entry = parser["Desktop Entry"]
                if entry.get("Hidden", "false").lower() == "true" or entry.get("NoDisplay", "false").lower() == "true":
                    continue
                if entry.get("Type", "Application") != "Application":
                    continue
                args = shlex.split(entry.get("Exec", ""))
                if not args:
                    continue
                command = args[0]
                if not shutil.which(command):
                    continue
                title = entry.get("Name", path.stem)
                key = re.sub(r"[^a-z0-9]", "", title.lower())
                if not key or key in seen:
                    continue
                # Only Kali catalogue entries or matching Kali IDs from the public desktop directory.
                if directory.name == "applications" and directory.parent.name != "kali-menu" and not path.stem.startswith("kali-"):
                    continue
                seen.add(key)
                tags = entry.get("Categories", "")
            except (OSError, KeyError, ValueError, configparser.Error):
                continue
            if not valid_name(path.stem):
                continue
            kind = "desktop-terminal" if entry.get("Terminal", "false").lower() == "true" else "desktop"
            result.append((kind, str(path), category(path.stem, title, tags), title, "desktop"))
    return result


def executable_entries(packages: set[str], sections: dict[str, str]) -> list[tuple[str, str, str, str, str]]:
    entries = {}
    for package in sorted(packages & sections.keys()):
        try:
            paths = capture("dpkg-query", "-L", package).splitlines()
        except subprocess.CalledProcessError:
            continue
        for name in paths:
            path = Path(name)
            # Only public commands on typical PATH locations; libraries/scripts
            # under private package directories are not standalone tools.
            if path.parent.as_posix() not in ("/usr/bin", "/usr/sbin", "/bin", "/sbin", "/usr/local/bin") and not name.startswith('/opt/'):
                continue
            if not valid_name(path.name) or not path.is_file() or not os.access(path, os.X_OK):
                continue
            command = name if name.startswith('/opt/') else path.name
            entries.setdefault(command, ("cli", command, category(package, path.name, sections[package]), path.name, package))
    return [entries[key] for key in sorted(entries)]


def main() -> int:
    try:
        sections = installed()
        if "kali-linux-default" not in sections:
            print("kali-linux-default is not installed", file=sys.stderr)
            return 2
        # The recursive dependency closure includes base OS utilities and is not
        # a valid user-facing tool catalogue. Only publish official menu entries.
        rows = desktop_entries()
        if not rows:
            print("No executable inventory found", file=sys.stderr)
            return 2
        for kind, target, group, title, package in rows:
            safe_title = re.sub(r"[\r\n\t]", " ", title)[:120]
            print("\t".join((kind, target, group, safe_title, package)))
        return 0
    except (OSError, subprocess.CalledProcessError) as exc:
        print(f"Inventory failed: {exc}", file=sys.stderr)
        return 2


if __name__ == "__main__":
    raise SystemExit(main())
