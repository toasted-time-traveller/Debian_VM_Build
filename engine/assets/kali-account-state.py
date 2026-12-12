#!/usr/bin/env python3
"""Container account inspection and narrowly scoped repair (stdlib only).

Runs inside the Kali container as its root.  Never prints password hashes or
passwords.  All writes are in-place and locked because /etc/passwd may be a
bind mount (rename-based tools then fail with EBUSY).

  inspect   [--user U] [--root DIR]            JSON, structure only
  normalise [--user U] [--root DIR]            make passwd field 'x' while
                                               PRESERVING the shadow entry
  set-hash  [--user U] [--root DIR]            password on stdin -> SHA-512
                                               crypt stored in shadow
Why not pwconv: pwconv copies a non-'x' passwd-file field ('*' or empty)
over the existing shadow hash, which locks or blanks a working credential.
"""
from __future__ import annotations

import argparse
import fcntl
import json
import os
import re
import shutil
import subprocess
import sys
import time
from pathlib import Path

USER_RE = re.compile(r'^[a-z_][a-z0-9_-]{0,31}$')


def classify(field: str | None) -> str:
    if field is None:
        return 'missing'
    if field == '':
        return 'empty'
    if field == 'x':
        return 'x'
    if field.startswith('!!') or field == '!':
        return 'locked'
    if field.startswith('!'):
        return 'locked-hash'
    if field.startswith('*'):
        return 'star'
    m = re.match(r'^\$([0-9a-z]+)\$', field)
    if m:
        return 'hash:' + {'1': 'md5', '5': 'sha256', '6': 'sha512', 'y': 'yescrypt', '2b': 'bcrypt', '2y': 'bcrypt'}.get(m[1], m[1])
    return 'other'


def read_lines(path: Path) -> list[str]:
    with open(path, 'r', encoding='utf-8', errors='surrogateescape', newline='') as f:
        return f.read().split('\n')


def find(lines: list[str], user: str) -> int | None:
    for i, line in enumerate(lines):
        if line.split(':', 1)[0] == user:
            return i
    return None


def bind_mounted(root: Path, target: str) -> bool:
    if str(root) != '/':
        return False
    try:
        for line in Path('/proc/self/mountinfo').read_text().splitlines():
            parts = line.split()
            if len(parts) > 4 and parts[4] == target:
                return True
    except OSError:
        pass
    return False


def inspect(root: Path, user: str) -> dict:
    pw = read_lines(root / 'etc/passwd')
    sp_path = root / 'etc/shadow'
    sp = read_lines(sp_path) if sp_path.exists() else []
    pi, si = find(pw, user), find(sp, user)
    pfields = pw[pi].split(':') if pi is not None else []
    sfields = sp[si].split(':') if si is not None else []
    out = {
        'user': user,
        'passwd_present': pi is not None,
        'passwd_field': classify(pfields[1]) if len(pfields) > 1 else 'missing',
        'shadow_present': si is not None,
        'shadow_field': classify(sfields[1]) if len(sfields) > 1 else 'missing',
        'uid': pfields[2] if len(pfields) > 2 else None,
        'shell': pfields[6] if len(pfields) > 6 else None,
        'passwd_bind_mount': bind_mounted(root, '/etc/passwd'),
        'shadow_bind_mount': bind_mounted(root, '/etc/shadow'),
        'distrobox_marker': (root / 'etc/passwd.done').exists(),
    }
    # Effective state as PAM would see it: pam_unix only consults shadow when
    # the passwd field is exactly 'x' (or *NP*).
    if out['passwd_field'] == 'x':
        out['effective'] = out['shadow_field']
    else:
        out['effective'] = 'passwd-field-' + out['passwd_field']
    out['consistent'] = out['passwd_field'] == 'x' and out['shadow_present']
    out['usable_credential'] = out['effective'].startswith('hash:')
    return out


class Locked:
    """Hold the shadow-utils lock file while editing account databases."""
    def __init__(self, root: Path):
        self.path = root / 'etc/.pwd.lock'
        self.fd = None

    def __enter__(self):
        self.fd = os.open(self.path, os.O_CREAT | os.O_RDWR, 0o600)
        deadline = time.time() + 15
        while True:
            try:
                fcntl.lockf(self.fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
                return self
            except OSError:
                if time.time() > deadline:
                    raise SystemExit('Could not lock account databases.')
                time.sleep(0.2)

    def __exit__(self, *exc):
        fcntl.lockf(self.fd, fcntl.LOCK_UN)
        os.close(self.fd)


def write_inplace(path: Path, lines: list[str]) -> None:
    """Preserve inode, mode and owner (bind-mount safe)."""
    data = '\n'.join(lines).encode('utf-8', 'surrogateescape')
    st = path.stat()
    with open(path, 'r+b') as f:
        f.seek(0)
        f.write(data)
        f.truncate()
        f.flush()
        os.fsync(f.fileno())
    os.chmod(path, st.st_mode & 0o7777)


def need_user(root: Path, user: str) -> None:
    if not USER_RE.fullmatch(user):
        raise SystemExit('Invalid user name.')
    pw = read_lines(root / 'etc/passwd')
    i = find(pw, user)
    if i is None:
        raise SystemExit('User is not present in the container.')
    uid = pw[i].split(':')[2]
    if not uid.isdigit() or int(uid) < 1000:
        raise SystemExit('Refusing to modify a system account.')


def days() -> int:
    return int(time.time() // 86400)


def normalise(root: Path, user: str) -> dict:
    need_user(root, user)
    before = inspect(root, user)
    if before['passwd_field'] == 'x' and before['shadow_present']:
        return {'changed': False, 'before': before, 'after': before}
    with Locked(root):
        pw = read_lines(root / 'etc/passwd')
        pi = find(pw, user)
        f = pw[pi].split(':')
        f[1] = 'x'
        pw[pi] = ':'.join(f)
        sp_path = root / 'etc/shadow'
        sp = read_lines(sp_path) if sp_path.exists() else ['']
        si = find(sp, user)
        if si is None:
            # No prior credential to preserve: create a LOCKED entry; a real
            # credential is provisioned explicitly afterwards.
            new = f'{user}:!:{days()}::::::'
            if sp and sp[-1] == '':
                sp.insert(len(sp) - 1, new)
            else:
                sp.append(new)
            if not sp_path.exists():
                sp_path.write_text('\n'.join(sp))
                os.chmod(sp_path, 0o640)
        write_inplace(root / 'etc/passwd', pw)
        if sp_path.exists():
            write_inplace(sp_path, sp)
    after = inspect(root, user)
    return {'changed': True, 'before': before, 'after': after}


def make_hash(secret: bytes) -> str:
    exe = shutil.which('openssl')
    if exe:
        r = subprocess.run([exe, 'passwd', '-6', '-stdin'], input=secret + b'\n',
                           stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, check=False)
        h = r.stdout.decode().strip()
        if r.returncode == 0 and re.fullmatch(r'\$6\$[./0-9A-Za-z]{1,16}\$[./0-9A-Za-z]{86}', h):
            return h
    exe = shutil.which('mkpasswd')
    if exe:
        r = subprocess.run([exe, '-m', 'sha-512', '--stdin'], input=secret + b'\n',
                           stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, check=False)
        h = r.stdout.decode().strip()
        if r.returncode == 0 and h.startswith('$6$'):
            return h
    raise SystemExit('No usable password hashing tool (openssl or mkpasswd).')


def set_hash(root: Path, user: str, secret: bytes) -> dict:
    need_user(root, user)
    if not secret or b'\n' in secret or b'\0' in secret:
        raise SystemExit('Password empty or contains unsupported characters.')
    pre = inspect(root, user)
    if pre['passwd_field'] != 'x':
        raise SystemExit('Run normalise first; passwd field is not shadow-linked.')
    h = make_hash(secret)
    with Locked(root):
        sp_path = root / 'etc/shadow'
        sp = read_lines(sp_path)
        si = find(sp, user)
        if si is None:
            raise SystemExit('No shadow entry; run normalise first.')
        f = sp[si].split(':')
        f += [''] * (9 - len(f))
        f[1], f[2] = h, str(days())
        sp[si] = ':'.join(f)
        write_inplace(sp_path, sp)
    return {'changed': True, 'after': inspect(root, user)}


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument('cmd', choices=('inspect', 'normalise', 'set-hash'))
    ap.add_argument('--user', default=os.environ.get('WS_AUTH_USER', ''))
    ap.add_argument('--root', default='/')
    a = ap.parse_args()
    root = Path(a.root)
    if not a.user:
        raise SystemExit('--user required')
    if a.cmd == 'inspect':
        if not USER_RE.fullmatch(a.user):
            raise SystemExit('Invalid user name.')
        res = inspect(root, a.user)
    elif a.cmd == 'normalise':
        res = normalise(root, a.user)
    else:
        res = set_hash(root, a.user, sys.stdin.buffer.readline().rstrip(b'\r\n'))
    json.dump(res, sys.stdout, sort_keys=True)
    print()
    return 0


if __name__ == '__main__':
    raise SystemExit(main())
