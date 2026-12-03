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
        self.assertEqual(argv, launch.command(False, 'wireshark'))
        self.assertIn('unprivileged', note)
        self.assertNotIn('pkexec', argv)
    def test_other_helpers_unchanged(self):
        original = ['/usr/share/kali-menu/helper-scripts/example.sh']
        self.assertEqual(launch.launch_plan('/usr/share/kali-menu/applications/example.desktop', original, False)[0], launch.command(False, *original))
    def test_public_browser_route(self):
        argv, note = launch.launch_plan('/usr/share/kali-menu/applications/exploit-database.desktop', ['firefox', 'https://www.exploit-db.com/'], False)
        self.assertEqual(argv, ['xdg-open', 'https://www.exploit-db.com/'])
        self.assertIn('host default browser', note)
    def test_no_container_creation(self):
        with tempfile.TemporaryDirectory() as folder, patch.dict(os.environ, {'XDG_STATE_HOME':folder}), patch.object(launch.subprocess,'run',side_effect=subprocess.CalledProcessError(1,['podman'])) as run, patch.object(launch,'notify'):
            self.assertEqual(launch.main('desktop',PATH),1)
            self.assertEqual(run.call_count,1)
