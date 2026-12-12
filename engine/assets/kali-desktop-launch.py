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

def active_box() -> str:
    path = Path.home() / '.local/share/debian-workstation/active-kali-box'
    name = path.read_text().strip() if path.exists() else BOX
    if name not in ('workstation-kali', 'workstation-kali-v6'):
        raise ValueError('Invalid active Kali selection')
    return name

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
    return ['distrobox', 'enter', *([] if tty else ['--no-tty']), '--name', active_box(), '--', *args]


# Run inside the container, after Distrobox has established the environment.
# Use only the account's actual registered login shell, never a fabricated
# shell or an edited /etc/shells. Keep the original application's policy.
SHELL_CONTEXT = r"""
account_shell=$(getent passwd "$(id -u)" | cut -d: -f7)
if [ -n "$account_shell" ] && [ -x "$account_shell" ] && grep -Fxq -- "$account_shell" /etc/shells; then
    case "$account_shell" in */nologin|*/false) ;; *)
        if [ "${SHELL-}" != "$account_shell" ]; then
            printf 'Container SHELL: %s -> %s\n' "${SHELL-<unset>}" "$account_shell" >&2
            export SHELL="$account_shell"
        fi
        ;;
    esac
else
    printf 'Container login shell is not executable or registered: %s; leaving policy unchanged.\n' "$account_shell" >&2
fi
# V8: indirect browser invocations (helper scripts) go through one URL router.
router=/usr/local/libexec/workstation-kali/kali-browser.sh
[ -x "$router" ] && export BROWSER="$router"
# V8: run inside the container's logind session together with a graphical
# Polkit agent registered for it (see kali-session-launch.sh). Falls back to
# a plain exec where the repair has not been applied yet.
session=/usr/local/libexec/workstation-kali/kali-session-launch.sh
if [ -x "$session" ]; then exec "$session" -- "$@"; fi
exec "$@"
"""


def container_application(tty: bool, *args: str) -> list[str]:
    return command(tty, '/bin/sh', '-c', SHELL_CONTEXT, 'workstation-launch', *args)


def launch_plan(target: str, argv: list[str], tty: bool) -> tuple[list[str], str]:
    """Narrow compatibility overrides; never edit the container's desktop files."""
    name = Path(target).name.lower()
    if name in ('org.wireshark.wireshark.desktop', 'wireshark.desktop', 'kali-wireshark.desktop'):
        if argv == ['/usr/share/kali-menu/helper-scripts/wireshark.sh']:
            return container_application(tty, 'wireshark'), 'Direct unprivileged Wireshark; capture permissions are separate.'
    if name == 'exploit-database.desktop':
        # This is the public website launcher, not the offline command-line tool.
        # Only delegate the known URL, never arbitrary container arguments.
        return ['xdg-open', 'https://www.exploit-db.com/'], 'Public website via host default browser; no container profile changes.'
    # Only simple, explicit browser commands with a single public URL are delegated.
    if len(argv) == 2 and Path(argv[0]).name in ('firefox', 'firefox-esr', 'xdg-open', 'sensible-browser'):
        from urllib.parse import urlsplit
        import ipaddress
        url = urlsplit(argv[1])
        host = url.hostname or ''
        try:
            ipaddress.ip_address(host)
            public = False
        except ValueError:
            public = '.' in host and not host.endswith(('.local', '.localhost', '.internal', '.test', '.lan'))
        if url.scheme in ('https', 'http') and public and not url.username and not url.password:
            return ['xdg-open', argv[1]], 'Explicit website via host browser; verify destination.'
    if Path(argv[0]).name in ('firefox', 'firefox-esr') and not any(a.startswith('-') for a in argv[1:]):
        return container_application(tty, '/bin/sh', '-c', 'umask 077; p="$HOME/.local/share/workstation-firefox-profile"; mkdir -p "$p" || exit 1; browser=$1; shift; exec "$browser" --no-remote --profile "$p" "$@"', 'browser', *argv), 'Dedicated container Firefox profile.'
    return container_application(tty, *argv), 'Original desktop command with container account shell context; no additional privilege elevation.'


def startup_notice(name: str) -> None:
    if shutil.which('notify-send'):
        try:
            subprocess.Popen(['notify-send', 'Kali application starting', name],
                             stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                             stderr=subprocess.DEVNULL)
        except OSError:
            pass


def notify(message: str) -> None:
    if shutil.which('notify-send'):
        try:
            subprocess.run(['notify-send', 'Kali application failed', message], timeout=5, check=False)
        except (OSError, subprocess.TimeoutExpired):
            pass



def needs_authentication_retry(output: str) -> bool:
    return 'No authentication agent found' in output


def authentication_hint(output: str) -> str:
    if 'No authentication agent found' in output:
        return ' (no Polkit agent for this session: run setup.sh --repair-kali-auth)'
    if 'Not authorized' in output or 'AUTHENTICATION FAILED' in output:
        return ' (container authorization rejected: run setup.sh --verify-kali-auth, then --repair-kali-auth)'
    return ''


def terminal_retry(target: str) -> bool:
    """Ask before retrying; preserve original command and Polkit policy."""
    desktop = os.environ.get('XDG_CURRENT_DESKTOP', '').lower()
    choices = [('gnome-terminal', '--'), ('xfce4-terminal', '--execute')] if 'gnome' in desktop else [('xfce4-terminal', '--execute'), ('gnome-terminal', '--')]
    choices += [('x-terminal-emulator', '-e')]
    for name, flag in choices:
        terminal = shutil.which(name)
        if terminal:
            break
    else:
        return False
    try:
        subprocess.Popen([terminal, flag, sys.executable, str(Path(__file__).resolve()),
                          'auth-terminal', target], stdin=subprocess.DEVNULL,
                         stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        return True
    except OSError:
        return False


def main(kind: str, target: str) -> int:
    if kind not in ('desktop', 'desktop-terminal', 'auth-terminal') or not TARGET.fullmatch(target):
        print('Invalid Kali desktop launcher target', file=sys.stderr)
        return 2
    tty = kind in ('desktop-terminal', 'auth-terminal') and sys.stdin.isatty()
    if kind == 'auth-terminal':
        if not tty:
            return 2
        print('Kali application requires container authorization. No host root privileges are granted.')
        if input('Retry the original application with terminal authentication? [y/N] ').strip().lower() != 'y':
            return 0
    state = Path(os.environ.get('XDG_STATE_HOME') or Path.home() / '.local/state') / 'debian-workstation' / 'launcher-logs'
    state.mkdir(mode=0o700, parents=True, exist_ok=True)
    with tempfile.NamedTemporaryFile(mode='w', encoding='utf-8', prefix=Path(target).stem + '-', suffix='.log', dir=state, delete=False) as log:
        try:
            print(f'Target: {target}\nContainer: {active_box()}\nTerminal requested: {kind == "desktop-terminal"}', file=log, flush=True)
            # Never allow Distrobox to prompt to create an unrelated default image.
            subprocess.run(['podman', 'container', 'exists', active_box()], check=True, stdout=log, stderr=log)
            metadata = subprocess.run(command(False, 'cat', target), stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=log, text=True, check=True, timeout=90).stdout
            argv, terminal = parse_entry(metadata, target)
            if terminal and not tty:
                raise RuntimeError('This application needs a terminal. Refresh the Kali menu to update its launcher.')
            print('Exec: ' + shlex.join(argv), file=log, flush=True)
            # Launch the actual Exec command, not a D-Bus desktop activation.
            # In particular, do not run the application with sudo or --root.
            actual, explanation = launch_plan(target, argv, tty)
            print('Launch policy: ' + explanation, file=log, flush=True)
            print('Effective command: ' + shlex.join(actual), file=log, flush=True)
            if not tty:
                startup_notice(Path(target).stem)
            result = subprocess.run(actual, stdin=None if tty else subprocess.DEVNULL,
                                    stdout=None if tty else log, stderr=None if tty else log)
            print(f'Exit code: {result.returncode}', file=log, flush=True)
            if result.returncode:
                if not tty and needs_authentication_retry(Path(log.name).read_text(errors='replace')):
                    if terminal_retry(target):
                        print('Requested interactive authentication retry in terminal.', file=log, flush=True)
                        return 0
                detail = authentication_hint(Path(log.name).read_text(errors='replace'))
                if not detail and any('pkexec' in Path(arg).name for arg in argv):
                    detail = ' (original Polkit authorization required; check --check-kali-services, authentication agent and device access; no automatic elevation)'
                if Path(target).name.lower() in ('org.wireshark.wireshark.desktop', 'wireshark.desktop', 'kali-wireshark.desktop'):
                    detail = ' (check graphical output and capture permissions separately; do not run GUI as root)'
                raise RuntimeError(f'Application returned exit code {result.returncode}{detail}')
            return 0
        except (OSError, ValueError, KeyError, configparser.Error, RuntimeError, subprocess.SubprocessError) as exc:
            message = f'{exc}\nLog: {log.name}'
            print(message, file=log, flush=True)
            print(message, file=sys.stderr)
            if not tty:
                notify(message)
            elif kind == 'auth-terminal':
                print("If authentication fails, run setup.sh --repair-kali-auth from the project directory.")
                input("Press Enter to close.")
            return 1


if __name__ == '__main__':
    if len(sys.argv) != 3:
        raise SystemExit('Usage: kali-desktop-launch.py KIND DESKTOP_FILE')
    raise SystemExit(main(*sys.argv[1:]))
