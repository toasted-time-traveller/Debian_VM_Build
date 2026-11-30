"""Pure mock tests: never inspect or modify the host workstation."""
import sys
import unittest
from pathlib import Path
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'app'))
import assessment  # noqa: E402
from workstation_profile import SECURITY_CATEGORIES, normalise, engine_arguments  # noqa: E402


class AssessmentTests(unittest.TestCase):
    def test_security_groups_are_validated(self):
        configuration = normalise(['security'], 'terminal', False, False, ['web', 'auditing'])
        self.assertEqual(configuration['security_categories'], ('web', 'auditing'))
        self.assertIn('web,auditing', engine_arguments(configuration))
        with self.assertRaises(ValueError):
            normalise(['security'], 'terminal', False, False, ['untrusted'])
        with self.assertRaises(ValueError):
            normalise(['security'], 'terminal', False, False, [])

    def test_legacy_profile_defaults_to_all_categories(self):
        self.assertEqual(normalise(['security'], 'minimal', True, False)['security_categories'], SECURITY_CATEGORIES)

    @patch('assessment.subprocess.run')
    def test_command_failures_are_read_only_and_reported(self, run):
        run.side_effect = FileNotFoundError('not installed')
        ok, detail = assessment._run('nonexistent')
        self.assertFalse(ok)
        self.assertIn('not installed', detail)

    @patch('assessment.subprocess.run')
    def test_timeout_is_handled(self, run):
        import subprocess
        run.side_effect = subprocess.TimeoutExpired('getent', 1)
        self.assertFalse(assessment._run('getent', 'hosts', 'invalid')[0])


if __name__ == '__main__':
    unittest.main()
