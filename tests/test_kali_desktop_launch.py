from pathlib import Path
import importlib.util
import os
import tempfile
import unittest
from unittest.mock import patch
import subprocess

spec = importlib.util.spec_from_file_location('kali_desktop_launch', Path(__file__).resolve().parents[1] / 'engine/assets/kali-desktop-launch.py')
launch = importlib.util.module_from_spec(spec)
spec.loader.exec_module(launch)
PATH = '/usr/share/kali-menu/applications/org.wireshark.Wireshark.desktop'

class LauncherTests(unittest.TestCase):
    def test_gui_argv(self):
        argv, tty = launch.parse_entry('[Desktop Entry]\nName=Wireshark\nExec=wireshark %f\nTerminal=false\n', PATH)
        self.assertEqual(argv, ['wireshark'])
        self.assertFalse(tty)
        self.assertEqual(launch.command(False, *argv), ['distrobox','enter','--no-tty','--name','workstation-kali','--','wireshark'])
    def test_quoted_arguments_and_fields(self):
        argv, tty = launch.parse_entry('[Desktop Entry]\nName=Example Tool\nIcon=example\nExec=example "one argument" %c %k %% %i %U\nTerminal=true\nPath=/opt/example\n', PATH)
        self.assertEqual(argv, ['env','-C','/opt/example','example','one argument','Example Tool',PATH,'%','--icon','example'])
        self.assertTrue(tty)
        self.assertNotIn('--no-tty', launch.command(True,*argv))
    def test_bad_metadata(self):
        for value in ('Exec=foo %z', 'Exec=', 'Exec=foo %', 'Exec=foo\nHidden=true'):
            with self.assertRaises(ValueError): launch.parse_entry('[Desktop Entry]\n'+value,PATH)
    def test_direct_launch_and_logging(self):
        with tempfile.TemporaryDirectory() as folder, patch.dict(os.environ, {'XDG_STATE_HOME':folder}), patch.object(launch.subprocess,'run') as run, patch.object(launch,'startup_notice'):
            run.side_effect = [subprocess.CompletedProcess([],0), subprocess.CompletedProcess([],0,stdout='[Desktop Entry]\nExec=wireshark %f\n'), subprocess.CompletedProcess([],0)]
            self.assertEqual(launch.main('desktop',PATH),0)
            self.assertEqual(run.call_args_list[2].args[0][-1], 'wireshark')
            self.assertIn('--no-tty',run.call_args_list[2].args[0])
            logs = list(Path(folder).rglob('*.log'))
            self.assertEqual(len(logs),1)
            self.assertIn('Exit code: 0',logs[0].read_text())
    def test_failed_launch(self):
        with tempfile.TemporaryDirectory() as folder, patch.dict(os.environ, {'XDG_STATE_HOME':folder}), patch.object(launch.subprocess,'run') as run, patch.object(launch,'notify') as notify, patch.object(launch,'startup_notice'):
            run.side_effect = [subprocess.CompletedProcess([],0), subprocess.CompletedProcess([],0,stdout='[Desktop Entry]\nExec=wireshark\n'), subprocess.CompletedProcess([],1)]
            self.assertEqual(launch.main('desktop',PATH),1)
            notify.assert_called_once()
            self.assertIn('Exit code: 1',next(Path(folder).rglob('*.log')).read_text())
    def test_wireshark_helper_override(self):
        argv, note = launch.launch_plan(PATH, ['/usr/share/kali-menu/helper-scripts/wireshark.sh'], False)
        self.assertEqual(argv, launch.container_application(False, 'wireshark'))
        self.assertIn('unprivileged', note)
        self.assertNotIn('pkexec', argv)
    def test_other_helpers_unchanged(self):
        original = ['/usr/share/kali-menu/helper-scripts/example.sh']
        self.assertEqual(launch.launch_plan('/usr/share/kali-menu/applications/example.desktop', original, False)[0], launch.container_application(False, *original))
    def test_public_browser_route(self):
        argv, note = launch.launch_plan('/usr/share/kali-menu/applications/exploit-database.desktop', ['firefox', 'https://www.exploit-db.com/'], False)
        self.assertEqual(argv, ['xdg-open', 'https://www.exploit-db.com/'])
        self.assertIn('host default browser', note)
    def test_no_container_creation(self):
        with tempfile.TemporaryDirectory() as folder, patch.dict(os.environ, {'XDG_STATE_HOME':folder}), patch.object(launch.subprocess,'run',side_effect=subprocess.CalledProcessError(1,['podman'])) as run, patch.object(launch,'notify'):
            self.assertEqual(launch.main('desktop',PATH),1)
            self.assertEqual(run.call_count,1)

    def test_privileged_command_preserved(self):
        args, note = launch.launch_plan('/usr/share/kali-menu/applications/guymager.desktop', ['pkexec', 'guymager'], False)
        self.assertEqual(args[-2:], ['pkexec', 'guymager'])
        self.assertNotIn('--root', args)
        self.assertIn('account shell', note)

    def test_shell_context_uses_registered_account_shell(self):
        # Exercise the real shell wrapper with disposable command fixtures.
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            shell = root / 'login-shell'
            shell.write_text('#!/bin/sh\n'); shell.chmod(0o755)
            (root / 'getent').write_text('#!/bin/sh\nprintf "user:x:1000:1000::/home/user:%s\\n" "$TEST_LOGIN_SHELL"\n')
            (root / 'getent').chmod(0o755)
            shells = root / 'shells'; shells.write_text(str(shell)+'\n')
            code = launch.SHELL_CONTEXT.replace('/etc/shells', str(shells))
            env = dict(os.environ, PATH=folder+':'+os.environ['PATH'], SHELL='/invalid/host-shell', TEST_LOGIN_SHELL=str(shell))
            args = ['/bin/sh','-c',code,'wrapper','/bin/sh','-c','printf "%s" "$SHELL"']
            result = subprocess.run(args, env=env, text=True, capture_output=True, check=True)
            self.assertEqual(result.stdout, str(shell))
            shells.write_text('/bin/bash\n')
            result = subprocess.run(args, env=env, text=True, capture_output=True, check=True)
            self.assertEqual(result.stdout, '/invalid/host-shell')
            self.assertIn('leaving policy unchanged', result.stderr)
