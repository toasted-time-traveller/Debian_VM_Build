#!/usr/bin/env python3
"""Static compatibility audit of installed Kali desktop entries (runs in the container).

It NEVER executes an application, helper script or security tool.  It parses
.desktop files and reads (never runs) wrapper scripts to find indirect
requirements.  Output is TSV: file, name, terminal, status, flags, detail.

Statuses (this script can only reach these; it cannot prove a tool works):
  invalid                 desktop entry unusable (parse error, no Exec/Name)
  missing-dependencies    executable/TryExec/authorization component absent
  authorization-required  needs Polkit; readiness depends on the auth repair
  hardware-dependent      likely needs hardware or capabilities a container may lack
  unsupported             uses an elevation mechanism this container does not provide
  structurally-valid      static checks pass; NOT live-tested
  unknown                 wrapper unreadable/binary; compatibility cannot be judged
The host-side report adds `confirmed-working` only from launcher logs that
recorded a real run with exit code 0.
"""
from __future__ import annotations

import configparser
import os
import re
import shlex
import shutil
import subprocess
import sys
from pathlib import Path

DEFAULT_DIRS = ('/usr/share/kali-menu/applications', '/usr/share/applications')
HARDWARE = (
    (r'\b(aircrack|airmon|airodump|aireplay|wifite|kismet|reaver|bully|fern-wifi|wifipumpkin|mdk[34]|hostapd|iwconfig)\b', 'wireless-adapter'),
    (r'\b(bluetooth|hci0|hcitool|btscanner|ubertooth|bluelog|spooftooph|redfang)\b', 'bluetooth-adapter'),
    (r'\b(rtl[_-]?sdr|hackrf|gqrx|gnuradio)\b', 'sdr-hardware'),
    (r'\b(guymager|dc3dd|ddrescue|fdisk|/dev/sd|/dev/nvme)\b', 'block-devices'),
    (r'\b(wireshark|tshark|tcpdump|ettercap|bettercap|dsniff|arpspoof|macchanger|yersinia|netdiscover|responder)\b', 'raw-network-capture'),
    (r'\b(proxmark|chameleon|libnfc|mfoc|mfcuk)\b', 'rfid-nfc-hardware'),
)
SERVICES = (
    (r'\b(msfdb|msfconsole|armitage|msfrpcd)\b', 'postgresql'),
    (r'\b(openvas|gvm|greenbone)\b', 'gvmd'),
    (r'\b(beef-xss)\b', 'beef-xss'),
)
UNSUPPORTED = re.compile(r'\b(gksu|gksudo|kdesu|beesu)\b')
BROWSER = re.compile(r'\b(firefox(?:-esr)?|chromium|google-chrome|xdg-open|sensible-browser|x-www-browser|www-browser)\b')
URL = re.compile(r'https?://[^\s"\'<>]+')
PKEXEC = re.compile(r'\bpkexec\b')
SUDO = re.compile(r'\bsudo\b')
NO_INTERNAL = re.compile(r'--disable-internal-agent')
NEEDS_TTY = re.compile(r'(\bread\s+-[a-z]*p\b|\bselect\s+\w+\s+in\b)')


def script_text(path):
    """Return (text, readable). Reads, never runs."""
    if not path:
        return '', False
    try:
        with open(path, 'rb') as f:
            data = f.read(65536)
    except OSError:
        return '', False
    if b'\0' in data[:1024]:
        return '', True  # compiled binary: readable but opaque (not a wrapper script)
    return data.decode(errors='replace'), True


def effective_command(argv):
    """Peel env/pkexec/sudo wrappers; return (argv, notes)."""
    notes = []
    i = 0
    while i < len(argv):
        a = Path(argv[i]).name
        if a == 'env':
            i += 1
            while i < len(argv) and (argv[i].startswith('-') or '=' in argv[i]):
                i += 1
            continue
        if a in ('pkexec', 'sudo'):
            notes.append(a)
            i += 1
            while i < len(argv) and argv[i].startswith('-'):
                if argv[i] == '--disable-internal-agent':
                    notes.append(argv[i])
                i += 1
            continue
        break
    return argv[i:], notes


def capabilities():
    caps = set()
    try:
        for line in Path('/proc/self/status').read_text().splitlines():
            if line.startswith('CapBnd:'):
                bits = int(line.split()[1], 16)
                for n, name in ((12, 'net_admin'), (13, 'net_raw'), (21, 'sys_admin')):
                    if bits >> n & 1:
                        caps.add(name)
    except (OSError, ValueError):
        pass
    return caps


def service_state(unit):
    exe = shutil.which('systemctl')
    if not exe:
        return 'unknown'
    r = subprocess.run([exe, 'is-active', unit], stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True, check=False)
    return r.stdout.strip() or 'unknown'


def audit(path, ctx):
    parser = configparser.ConfigParser(interpolation=None, strict=False)
    parser.optionxform = str
    try:
        parser.read(path, encoding='utf-8')
        e = parser['Desktop Entry']
    except (configparser.Error, KeyError, UnicodeDecodeError, OSError) as exc:
        return str(path), '-', '-', 'invalid', 'parse-error', str(exc)[:80]
    if e.get('Hidden', '').lower() == 'true' or e.get('NoDisplay', '').lower() == 'true':
        return None
    name, terminal = e.get('Name', ''), e.get('Terminal', 'false').lower()
    if e.get('Type', 'Application') != 'Application' or not name or not e.get('Exec'):
        return str(path), name or '-', terminal, 'invalid', 'bad-entry', 'missing Type/Name/Exec'
    try:
        argv = shlex.split(e['Exec'])
    except ValueError as exc:
        return str(path), name, terminal, 'invalid', 'unparsable-exec', str(exc)
    argv = [a for a in argv if not re.fullmatch(r'%[fFuUdDnNickvm]', a)]
    if not argv:
        return str(path), name, terminal, 'invalid', 'empty-exec', ''
    flags, detail = set(), []
    real, notes = effective_command(argv)
    exe_path = shutil.which(real[0]) if real else None
    if 'pkexec' in notes:
        flags.add('polkit-direct')
    if '--disable-internal-agent' in notes:
        flags.add('needs-session-agent')
    if not exe_path:
        flags.add('missing-executable')
        detail.append('not found: ' + (real[0] if real else argv[0]))
    if e.get('TryExec') and not shutil.which(e['TryExec']):
        flags.add('missing-tryexec')
    text, readable = script_text(exe_path)
    if exe_path and not readable:
        flags.add('wrapper-unreadable')
    blob = ' '.join(argv) + '\n' + text
    if len(real) >= 3 and Path(real[0]).name in ('sh', 'bash', 'dash') and real[1] == '-c':
        blob += '\n' + ' '.join(real[2:])
    if PKEXEC.search(text) and 'polkit-direct' not in flags:
        flags.add('polkit-indirect')
    if NO_INTERNAL.search(blob):
        flags.add('needs-session-agent')
    if SUDO.search(blob):
        flags.add('sudo-review')
    if UNSUPPORTED.search(blob):
        flags.add('unsupported-elevation')
    polkit = flags & {'polkit-direct', 'polkit-indirect'}
    if polkit:
        if not shutil.which('pkexec'):
            flags.add('missing-auth-component:pkexec')
        if ctx['polkitd'] != 'active':
            flags.add('missing-auth-component:polkitd-inactive')
        if 'needs-session-agent' in flags and ctx['conf'].get('AGENT') != 'gui':
            flags.add('missing-auth-component:session-agent')
        if ctx['conf'].get('HELPER_MODE') not in ('setuid', 'socket'):
            flags.add('auth-unverified')
    if BROWSER.search(blob):
        urls = URL.findall(blob)
        if urls:
            local = any(re.match(r'https?://(localhost|127\.|10\.|192\.168\.|\[::1\])', u) for u in urls)
            flags.add('browser:local-url' if local else 'browser:public-url')
        elif BROWSER.search(' '.join(real)):
            flags.add('browser:direct')
        else:
            flags.add('browser:indirect')
    for pattern, unit in SERVICES:
        if re.search(pattern, blob):
            state = ctx['service'](unit + '.service')
            flags.add(f'service:{unit}={state}')
            if state not in ('active', 'activating'):
                detail.append(f'{unit} not running (start on demand)')
    for pattern, tag in HARDWARE:
        if re.search(pattern, blob, re.I):
            flags.add('hardware:' + tag)
            if tag == 'raw-network-capture' and 'net_raw' not in ctx['caps']:
                flags.add('container-limit:no-net_raw')
            if tag == 'block-devices':
                flags.add('container-limit:device-access-not-granted')
    if terminal == 'false' and NEEDS_TTY.search(text):
        flags.add('terminal-mismatch:needs-terminal')
    if terminal == 'true' and polkit and re.search(r'\s-G\b', blob):
        flags.add('terminal-mismatch:graphical-but-Terminal=true')
    if any(f.startswith('missing-') for f in flags):
        status = 'missing-dependencies'
    elif 'unsupported-elevation' in flags:
        status = 'unsupported'
    elif polkit:
        status = 'authorization-required'
    elif any(f.startswith(('hardware:', 'container-limit:')) for f in flags):
        status = 'hardware-dependent'
    elif 'wrapper-unreadable' in flags:
        status = 'unknown'
    else:
        status = 'structurally-valid'
    return str(path), name, terminal, status, ','.join(sorted(flags)) or '-', '; '.join(detail) or '-'


def read_conf():
    conf = {}
    try:
        for line in Path(os.environ.get('WSM_AUTH_CONF', '/etc/workstation-kali-auth.conf')).read_text().splitlines():
            if '=' in line and not line.startswith('#'):
                k, v = line.split('=', 1)
                conf[k] = v
    except OSError:
        pass
    return conf


def main(dirs):
    cache = {}

    def service(unit):
        if unit not in cache:
            cache[unit] = service_state(unit)
        return cache[unit]

    ctx = {'conf': read_conf(), 'caps': capabilities(), 'polkitd': service_state('polkit.service'), 'service': service}
    seen = {}
    print('desktop\tname\tterminal\tstatus\tflags\tdetail')
    for folder in dirs:
        for path in sorted(Path(folder).glob('*.desktop')):
            try:
                row = audit(path, ctx)
            except Exception as exc:  # noqa: BLE001 - one bad entry must not abort the audit
                row = (str(path), '-', '-', 'invalid', 'audit-error', str(exc)[:80])
            if not row:
                continue
            file, name, terminal, status, flags, detail = row
            key = re.sub(r'[^a-z0-9]', '', name.lower())
            if key and key in seen:
                flags = ('' if flags == '-' else flags + ',') + 'duplicate-name'
                detail = (detail if detail != '-' else '') + f' duplicates {seen[key]}'
            else:
                seen[key] = file
            print('\t'.join(str(v).replace('\t', ' ').replace('\n', ' ') for v in (file, name, terminal, status, flags or '-', detail or '-')))
    return 0


if __name__ == '__main__':
    sys.exit(main(tuple(sys.argv[1:]) or DEFAULT_DIRS))
