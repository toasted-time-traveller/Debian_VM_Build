#!/usr/bin/env python3
"""Host-side audit report: merges the container's static audit (stdin, TSV)
with real launch evidence from the launcher logs.  Executes nothing.

Evidence rules
  confirmed-working     the latest launcher log for the entry recorded "Exit code: 0"
  authentication-failure the latest log shows a Polkit failure signature
  everything else       comes from static inspection and is labelled as such
"""
from __future__ import annotations

import argparse
import re
import sys
from collections import defaultdict
from pathlib import Path

AUTH_FAIL = ('No authentication agent found', 'Not authorized', 'AUTHENTICATION FAILED', 'Error getting authority')
ORDER = ['confirmed-working', 'structurally-valid', 'authorization-required', 'authentication-failure',
         'missing-dependencies', 'hardware-dependent', 'unsupported', 'invalid', 'unknown']
TITLES = {
    'confirmed-working': 'Confirmed working (a real launch ended with exit code 0)',
    'structurally-valid': 'Structurally valid, NOT live-tested',
    'authorization-required': 'Needs Polkit authorization, not yet confirmed',
    'authentication-failure': 'Authentication failures recorded by the launcher',
    'missing-dependencies': 'Missing dependencies',
    'hardware-dependent': 'Potentially hardware- or capability-dependent',
    'unsupported': 'Unsupported execution requirement',
    'invalid': 'Invalid desktop entries',
    'unknown': 'Unknown compatibility',
}


def latest_logs(logdir: Path) -> dict[str, tuple[int | None, bool]]:
    """Map desktop-file path -> (exit code, auth failure seen) from the newest log."""
    newest: dict[str, tuple[float, int | None, bool]] = {}
    for log in logdir.glob('*.log') if logdir.is_dir() else []:
        try:
            text = log.read_text(errors='replace')
            mtime = log.stat().st_mtime
        except OSError:
            continue
        t = re.search(r'^Target: (\S+)', text, re.M)
        if not t:
            continue
        code = re.findall(r'^Exit code: (-?\d+)', text, re.M)
        entry = (mtime, int(code[-1]) if code else None, any(s in text for s in AUTH_FAIL))
        if t[1] not in newest or mtime > newest[t[1]][0]:
            newest[t[1]] = entry
    return {k: (v[1], v[2]) for k, v in newest.items()}


def classify(row: list[str], logs: dict) -> tuple[str, str]:
    file, name, terminal, status, flags, detail = (row + ['-'] * 6)[:6]
    code, authfail = logs.get(file, (None, False))
    if authfail and code not in (0, None):
        return 'authentication-failure', f'{flags}; last launch: exit {code}'
    if code == 0 and status in ('structurally-valid', 'authorization-required', 'hardware-dependent', 'unknown'):
        return 'confirmed-working', f'{flags}; hardware/permissions may still limit features' if status == 'hardware-dependent' else flags
    return status if status in ORDER else 'unknown', flags if detail in ('-', '') else f'{flags}; {detail}'


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument('--logs', default=str(Path.home() / '.local/state/debian-workstation/launcher-logs'))
    ap.add_argument('--out')
    a = ap.parse_args()
    lines = [l.rstrip('\n') for l in sys.stdin if l.strip()]
    if not lines or not lines[0].startswith('desktop\t'):
        print('Audit input missing or malformed.', file=sys.stderr)
        return 1
    logs = latest_logs(Path(a.logs))
    groups: dict[str, list[tuple[str, str, str]]] = defaultdict(list)
    for line in lines[1:]:
        row = line.split('\t')
        cat, why = classify(row, logs)
        groups[cat].append((row[1] if len(row) > 1 else '-', Path(row[0]).name, why))
    out = [f'Kali application compatibility audit: {sum(len(v) for v in groups.values())} entries',
           'Static inspection only; no application was executed by this audit.', '']
    for cat in ORDER:
        items = groups.get(cat)
        if not items:
            continue
        out.append(f'== {TITLES[cat]}: {len(items)}')
        for name, fname, why in sorted(items):
            out.append(f'   {name}  [{fname}]' + ('' if why in ('-', '') else f'  ({why})'))
        out.append('')
    text = '\n'.join(out)
    print(text)
    if a.out:
        p = Path(a.out)
        p.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
        p.write_text(text + '\n')
        p.chmod(0o600)
    return 0


if __name__ == '__main__':
    sys.exit(main())
