#!/usr/bin/env python3
"""Fetch ONE asset of an upstream GitHub release and verify its SHA-256.

Fails closed: if the release publishes no verifiable digest (neither the
asset's `digest` field nor a checksum file listing it) nothing is downloaded
into the install path.  Trust model, stated honestly: integrity is checked
against a digest published by the same upstream project over TLS to GitHub.
That detects corruption and tampering in transit or on a CDN; it does not
protect against a compromised upstream account.  Vendor-signed packages
remain preferable where they exist.

  resolve  --repo OWNER/NAME --asset-regex RE [--fixture FILE]   JSON on stdout
  fetch    --repo ... --asset-regex RE --dest DIR [--fixture FILE]
  extract  ARCHIVE DEST        safe extraction (no absolute paths, no '..', no links out)
"""
from __future__ import annotations

import argparse
import hashlib
import json
import re
import sys
import tarfile
import urllib.parse
import urllib.request
import zipfile
from pathlib import Path

API = 'https://api.github.com/repos/{repo}/releases/latest'
ALLOWED_HOSTS = ('api.github.com', 'github.com', 'objects.githubusercontent.com', 'release-assets.githubusercontent.com')
MAX_BYTES = 2 * 1024 ** 3
REPO_RE = re.compile(r'^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$')


class Refused(Exception):
    pass


def https_get(url: str, limit: int = MAX_BYTES) -> bytes:
    u = urllib.parse.urlsplit(url)
    if u.scheme != 'https' or u.hostname not in ALLOWED_HOSTS:
        raise Refused(f'refusing non-GitHub or non-HTTPS URL: {u.scheme}://{u.hostname}')
    req = urllib.request.Request(url, headers={'User-Agent': 'debian-workstation-manager', 'Accept': 'application/octet-stream, application/vnd.github+json'})
    with urllib.request.urlopen(req, timeout=60) as r:  # default context verifies certificates
        data = r.read(limit + 1)
    if len(data) > limit:
        raise Refused('download exceeds size limit')
    return data


def load_release(repo: str, fixture: str | None) -> dict:
    if fixture:
        return json.loads(Path(fixture).read_text())
    if not REPO_RE.fullmatch(repo):
        raise Refused('invalid repository name')
    return json.loads(https_get(API.format(repo=repo), 5 * 1024 * 1024))


def parse_checksum_file(text: str, name: str) -> str | None:
    for line in text.splitlines():
        m = re.match(r'^([0-9a-fA-F]{64})\s+\*?(.+?)\s*$', line)
        if m and Path(m[2]).name == name:
            return m[1].lower()
    return None


def resolve(repo: str, pattern: str, fixture: str | None = None, fetch_text=None) -> dict:
    rel = load_release(repo, fixture)
    rx = re.compile(pattern)
    matches = [a for a in rel.get('assets', []) if rx.search(a.get('name', ''))]
    if not matches:
        raise Refused(f"release {rel.get('tag_name')} publishes no asset matching {pattern!r}")
    if len(matches) > 1:
        raise Refused('asset pattern is ambiguous: ' + ', '.join(a['name'] for a in matches[:5]))
    a = matches[0]
    digest = a.get('digest') or ''
    sha = digest.split(':', 1)[1].lower() if digest.startswith('sha256:') else None
    source = 'github-asset-digest'
    if not sha:
        for c in rel.get('assets', []):
            if re.search(r'(?i)(sha256sums?|checksums?)(\.txt)?$', c['name']):
                getter = fetch_text or (lambda u: https_get(u, 5 * 1024 * 1024).decode(errors='replace'))
                sha = parse_checksum_file(getter(c['browser_download_url']), a['name'])
                source = 'checksum-file:' + c['name']
                break
    if not sha or not re.fullmatch(r'[0-9a-f]{64}', sha):
        raise Refused(f"release {rel.get('tag_name')} publishes no verifiable SHA-256 for {a['name']}")
    return {'tag': rel.get('tag_name'), 'name': a['name'], 'url': a['browser_download_url'], 'sha256': sha, 'digest_source': source, 'size': a.get('size')}


def fetch(info: dict, dest: Path) -> Path:
    dest.mkdir(parents=True, exist_ok=True)
    name = Path(info['name']).name
    if name != info['name'] or name.startswith('.'):
        raise Refused('unsafe asset name')
    data = https_get(info['url'])
    got = hashlib.sha256(data).hexdigest()
    if got != info['sha256']:
        raise Refused(f"SHA-256 mismatch for {name}: expected {info['sha256']}, got {got}")
    out = dest / name
    out.write_bytes(data)
    return out


def safe_extract(archive: Path, dest: Path) -> None:
    dest.mkdir(parents=True, exist_ok=True)
    root = dest.resolve()

    def check(member: str) -> None:
        p = (dest / member).resolve()
        if member.startswith('/') or '..' in Path(member).parts or not str(p).startswith(str(root)):
            raise Refused(f'unsafe path in archive: {member}')

    if zipfile.is_zipfile(archive):
        with zipfile.ZipFile(archive) as z:
            for n in z.namelist():
                check(n)
            z.extractall(dest)
        with zipfile.ZipFile(archive) as z:  # zipfile drops modes; restore them from the archive
            for i in z.infolist():
                mode = (i.external_attr >> 16) & 0o777
                if mode and not i.is_dir():
                    (dest / i.filename).chmod(mode & 0o755 | 0o600)
        return
    with tarfile.open(archive) as t:
        for m in t.getmembers():
            check(m.name)
            if m.issym() or m.islnk():
                target = (dest / Path(m.name).parent / m.linkname).resolve()
                if m.linkname.startswith('/') or not str(target).startswith(str(root)):
                    raise Refused(f'link escapes extraction root: {m.name}')
            if m.isdev():
                raise Refused(f'device node in archive: {m.name}')
        t.extractall(dest, filter='data') if sys.version_info >= (3, 12) else t.extractall(dest)


def main() -> int:
    ap = argparse.ArgumentParser()
    sub = ap.add_subparsers(dest='cmd', required=True)
    for n in ('resolve', 'fetch'):
        p = sub.add_parser(n)
        p.add_argument('--repo', required=True)
        p.add_argument('--asset-regex', required=True)
        p.add_argument('--fixture')
        if n == 'fetch':
            p.add_argument('--dest', required=True)
    e = sub.add_parser('extract')
    e.add_argument('archive')
    e.add_argument('dest')
    a = ap.parse_args()
    try:
        if a.cmd == 'extract':
            safe_extract(Path(a.archive), Path(a.dest))
            return 0
        info = resolve(a.repo, a.asset_regex, a.fixture)
        if a.cmd == 'fetch':
            info['path'] = str(fetch(info, Path(a.dest)))
        json.dump(info, sys.stdout)
        print()
        return 0
    except (Refused, OSError, ValueError, KeyError, tarfile.TarError, zipfile.BadZipFile) as exc:
        print(f'REFUSED: {exc}', file=sys.stderr)
        return 3


if __name__ == '__main__':
    sys.exit(main())
