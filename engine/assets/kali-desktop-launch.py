#!/usr/bin/env python3
"""Run an installed container desktop entry through Distrobox, without gio activation."""
from __future__ import annotations

import configparser
import os
import re
import shlex
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

BOX = 'workstation-kali'
TARGET = re.compile(r'/usr/share/(?:applications|kali-menu/applications)/[A-Za-z0-9_.+\-]+\.desktop\Z')


def unescape(value: str) -> str:
    # Desktop entry string escaping precedes Exec argument quoting.
    return re.sub(r'\\([sntr\\])', lambda m: {'s': ' ', 'n': '\n', 't': '\t', 'r': '\r', '\\': '\\'}[m[1]], value)


def parse_entry(text: str, path: str) -> tuple[list[str], bool]:
    parser = configparser.ConfigParser(interpolation=None, strict=False)
    parser.optionxform = str
    parser.read_string(text)
    entry = parser['Desktop Entry']
    if entry.get('Type', 'Application') != 'Application' or entry.get('Hidden', 'false').lower() == 'true':
        raise ValueError('Not an active application desktop entry')
    tokens = shlex.split(unescape(entry['Exec']), posix=True)
    argv = []
    for token in tokens:
        if token == '%i':
            if entry.get('Icon'):
                argv.extend(('--icon', unescape(entry['Icon'])))
            continue
        if token in ('%f', '%F', '%u', '%U', '%d', '%D', '%n', '%N', '%v', '%m'):
            continue
        def field(match: re.Match) -> str:
            code = match[1]
            if code == '%':
                return '%'
            if code == 'c':
                return unescape(entry.get('Name', Path(path).stem))
            if code == 'k':
                return path
            raise ValueError(f'Unsupported embedded Exec field code: %{code}')
        if token.endswith('%') and not token.endswith('%%'):
            raise ValueError('Incomplete Exec field code')
        argv.append(re.sub(r'%(.)', field, token))
    if not argv or not argv[0] or argv[0].startswith('-'):
        raise ValueError('Desktop entry has no executable')
    cwd = unescape(entry.get('Path', ''))
    if cwd:
        if not cwd.startswith('/'):
            raise ValueError('Desktop entry working directory must be absolute')
        argv = ['env', '-C', cwd, *argv]
    return argv, entry.get('Terminal', 'false').lower() == 'true'


def command(tty: bool, *args: str) -> list[str]:
    return ['distrobox', 'enter', *([] if tty else ['--no-tty']), '--name', BOX, '--', *args]


def notify(message: str) -> None:
    if shutil.which('notify-send'):
        try:
            subprocess.run(['notify-send', 'Kali application failed', message], timeout=5, check=False)
        except (OSError, subprocess.TimeoutExpired):
            pass


def main(kind: str, target: str) -> int:
    if kind not in ('desktop', 'desktop-terminal') or not TARGET.fullmatch(target):
        print('Invalid Kali desktop launcher target', file=sys.stderr)
        return 2
    tty = kind == 'desktop-terminal' and sys.stdin.isatty()
    state = Path(os.environ.get('XDG_STATE_HOME') or Path.home() / '.local/state') / 'debian-workstation' / 'launcher-logs'
    state.mkdir(mode=0o700, parents=True, exist_ok=True)
    with tempfile.NamedTemporaryFile(mode='w', encoding='utf-8', prefix=Path(target).stem + '-', suffix='.log', dir=state, delete=False) as log:
        try:
            print(f'Target: {target}\nContainer: {BOX}\nTerminal requested: {kind == "desktop-terminal"}', file=log, flush=True)
            # Never allow Distrobox to prompt to create an unrelated default image.
            subprocess.run(['podman', 'container', 'exists', BOX], check=True, stdout=log, stderr=log)
            metadata = subprocess.run(command(False, 'cat', target), stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=log, text=True, check=True, timeout=90).stdout
            argv, terminal = parse_entry(metadata, target)
            if terminal and not tty:
                raise RuntimeError('This application needs a terminal. Refresh the Kali menu to update its launcher.')
            print('Exec: ' + shlex.join(argv), file=log, flush=True)
            # Launch the actual Exec command, not a D-Bus desktop activation.
            # In particular, do not run the application with sudo or --root.
            result = subprocess.run(command(tty, *argv), stdin=None if tty else subprocess.DEVNULL,
                                    stdout=None if tty else log, stderr=None if tty else log)
            print(f'Exit code: {result.returncode}', file=log, flush=True)
            if result.returncode:
                raise RuntimeError(f'Application returned exit code {result.returncode}')
            return 0
        except (OSError, ValueError, KeyError, configparser.Error, RuntimeError, subprocess.SubprocessError) as exc:
            message = f'{exc}\nLog: {log.name}'
            print(message, file=log, flush=True)
            print(message, file=sys.stderr)
            if not tty:
                notify(message)
            return 1


if __name__ == '__main__':
    if len(sys.argv) != 3:
        raise SystemExit('Usage: kali-desktop-launch.py KIND DESKTOP_FILE')
    raise SystemExit(main(*sys.argv[1:]))
