"""Non-privileged read-only Debian workstation readiness assessment."""
from __future__ import annotations

import os
import platform
import shutil
import subprocess
from pathlib import Path


def _run(*args: str, timeout: int = 8) -> tuple[bool, str]:
    try:
        result = subprocess.run(args, capture_output=True, text=True, timeout=timeout, check=False)
        return result.returncode == 0, (result.stdout or result.stderr).strip()
    except (OSError, subprocess.TimeoutExpired) as exc:
        return False, str(exc)


def assess() -> list[tuple[str, str, bool]]:
    """Return (check, result, passes) without changing the machine."""
    items: list[tuple[str, str, bool]] = []
    os_data: dict[str, str] = {}
    try:
        for line in Path('/etc/os-release').read_text().splitlines():
            if '=' in line:
                key, value = line.split('=', 1)
                os_data[key] = value.strip('"')
    except OSError:
        pass
    release = f"{os_data.get('ID', 'unknown')} {os_data.get('VERSION_ID', '?')}"
    items.append(('Operating system', release, os_data.get('ID') == 'debian' and os_data.get('VERSION_ID') == '13'))
    architecture = platform.machine()
    items.append(('Architecture', architecture, architecture in ('x86_64', 'aarch64')))
    try:
        free = shutil.disk_usage('/').free
        items.append(('Free disk space', f'{free / 2**30:.1f} GiB', free >= 8 * 2**30))
    except OSError as exc:
        items.append(('Free disk space', str(exc), False))
    try:
        memory = next(line for line in Path('/proc/meminfo').read_text().splitlines() if line.startswith('MemTotal:'))
        mem_kib = int(memory.split()[1])
        items.append(('Installed RAM', f'{mem_kib / 2**20:.1f} GiB', mem_kib >= 2 * 2**20))
    except (OSError, StopIteration, ValueError, IndexError):
        items.append(('Installed RAM', 'Unavailable', False))
    display = os.environ.get('XDG_SESSION_TYPE', 'unknown')
    items.append(('Display session', display, display in ('x11', 'wayland')))
    desktop = os.environ.get('XDG_CURRENT_DESKTOP', os.environ.get('DESKTOP_SESSION', 'unknown'))
    detected = ('GNOME' if 'gnome' in desktop.lower() else
                'XFCE' if 'xfce' in desktop.lower() else 'unknown')
    items.append(('Desktop environment', detected, detected in ('GNOME', 'XFCE')))
    ok, repo = _run('apt-cache', 'policy', 'xfce4')
    candidate = next((line.split(':', 1)[1].strip() for line in repo.splitlines() if line.strip().startswith('Candidate:')), '(unknown)')
    items.append(('APT repositories', f'xfce4 candidate: {candidate}', ok and candidate not in ('(none)', '(unknown)')))
    ok, _ = _run('getent', 'ahostsv4', 'deb.debian.org', timeout=5)
    items.append(('Repository DNS', 'Resolved' if ok else 'Not resolved (network may be offline)', ok))
    ok, _ = _run('sudo', '-n', '-v', timeout=5)
    items.append(('Privilege readiness', 'sudo credentials available' if ok else 'sudo may request password in terminal', True))
    installed = sum(_run('dpkg-query', '-W', '-f=${Status}', package)[1] == 'install ok installed'
                    for package in ('xfce4', 'git', 'flatpak', 'zsh', 'timeshift'))
    items.append(('Existing core packages', f'{installed}/5 checked already installed', True))
    # APT simulation is read-only and only estimates a representative base set;
    # real totals depend on user selections and repository metadata.
    ok, estimate = _run('apt-get', '-s', 'install', 'xfce4', 'git', 'flatpak', 'zsh',
                        'timeshift', timeout=15)
    installing = sum(line.startswith('Inst ') for line in estimate.splitlines())
    items.append(('Representative APT estimate',
                  f'{installing} new/updated package actions (base sample only)' if ok
                  else 'Simulation unavailable; disk requirements not estimated', ok))
    return items
