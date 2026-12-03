#!/usr/bin/env python3
"""Static desktop-entry audit: never execute application or helper commands."""
import configparser
import re
import shlex
import shutil
from pathlib import Path


def audit(path):
    parser = configparser.ConfigParser(interpolation=None, strict=False)
    parser.optionxform = str
    parser.read(path, encoding='utf-8')
    e = parser['Desktop Entry']
    if e.get('Hidden', '').lower() == 'true' or e.get('NoDisplay', '').lower() == 'true':
        return None
    argv = shlex.split(e['Exec'])
    if not argv:
        raise ValueError('empty Exec')
    flags = []
    executable = shutil.which(argv[0])
    if not executable:
        flags.append('missing-executable')
    if e.get('TryExec') and not shutil.which(e['TryExec']):
        flags.append('missing-TryExec')
    content = ' '.join(argv)
    if executable and ('helper-scripts/' in executable or 'pkexec' in executable):
        try:
            with open(executable, 'rb') as f:
                data = f.read(65536)
            if data.startswith(b'#!'):
                content += ' ' + data.decode(errors='replace')
        except OSError:
            flags.append('helper-unreadable')
    if re.search(r'\b(pkexec|sudo)\b', content):
        flags.append('authorization-review')
    if re.search(r'\b(firefox(?:-esr)?|xdg-open|sensible-browser)\b', content):
        flags.append('browser-review')
    if re.search(r'\b(systemctl|service|dbus)\b', content):
        flags.append('service-review')
    return e.get('Name', path.stem), e.get('Terminal', 'false'), ','.join(flags) or 'no-static-warning'

if __name__ == '__main__':
    seen = set()
    print('desktop\tname\tterminal\tflags')
    for folder in ('/usr/share/kali-menu/applications', '/usr/share/applications'):
        for path in sorted(Path(folder).glob('*.desktop')):
            try:
                row = audit(path)
                if row:
                    name, terminal, flags = row
                    key = re.sub(r'[^a-z0-9]', '', name.lower())
                    if key in seen: flags += ',duplicate-name'
                    seen.add(key)
                    print('\t'.join(str(v).replace('\t',' ').replace('\n',' ') for v in (path, name, terminal, flags)))
            except (OSError, ValueError, KeyError, configparser.Error) as exc:
                print(f'{path}\t-\t-\tparse-error: {exc}')
