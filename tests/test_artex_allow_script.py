"""MOCK test of engine/assets/artex/artex-allow-reference-domains.

A local HTTP server stands in for ARTEX's API and enforces the same rules the real
server applies (db.normalizeTaskTemplateInput: name, description AND goal must be
non-empty; server/task_intercept.go: action allow|block, kind domain_suffix ...).
It proves the script sends what ARTEX documents it accepts. It does NOT prove the
real ARTEX accepts it end to end, and nothing here tells whether a rule added to an
already RUNNING task is picked up (that is a live-test item).
"""
import json
import os
import re
import subprocess
import threading
import unittest
from http.server import BaseHTTPRequestHandler, HTTPServer
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
SCRIPT = ROOT / "engine" / "assets" / "artex" / "artex-allow-reference-domains"
TOKEN = "mock-token-123"
PASSWORD = 'tricky "pass\\word'  # quote + backslash: must survive JSON encoding


class _Api(BaseHTTPRequestHandler):
    received = []

    def log_message(self, *args):  # silence
        pass

    def _send(self, code, obj):
        data = json.dumps(obj).encode()
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def do_POST(self):
        body = self.rfile.read(int(self.headers.get("Content-Length", 0)) or 0)
        if self.path == "/api/auth/login":
            payload = json.loads(body)
            if payload.get("username") == "anon" and payload.get("password") == PASSWORD:
                return self._send(200, {"token": TOKEN})
            return self._send(401, {"error": "bad credentials"})
        if self.headers.get("Authorization") != f"Bearer {TOKEN}":
            return self._send(401, {"error": "unauthorized"})
        payload = json.loads(body)
        m = re.fullmatch(r"/api/tasks/(\d+)/intercept-rules", self.path)
        if m:
            if payload.get("action") not in ("allow", "block") or payload.get("kind") != "domain_suffix":
                return self._send(400, {"error": "invalid rule"})
            _Api.received.append(("rule", m.group(1), payload))
            return self._send(200, payload)
        if self.path == "/api/task-templates":
            for field in ("name", "description", "goal"):
                if not str(payload.get(field, "")).strip():
                    return self._send(400, {"error": f"invalid task template: {field} is required"})
            _Api.received.append(("template", None, payload))
            return self._send(200, {"id": 99, **payload})
        return self._send(404, {"error": "not found"})


class AllowScriptTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.srv = HTTPServer(("127.0.0.1", 0), _Api)
        cls.port = cls.srv.server_address[1]
        threading.Thread(target=cls.srv.serve_forever, daemon=True).start()

    @classmethod
    def tearDownClass(cls):
        cls.srv.shutdown()

    def setUp(self):
        _Api.received.clear()

    def run_script(self, *args, token=TOKEN, stdin=""):
        env = {"PATH": os.environ["PATH"], "ARTEX_BASE_URL": f"http://127.0.0.1:{self.port}"}
        if token:
            env["ARTEX_API_TOKEN"] = token
        return subprocess.run(["bash", str(SCRIPT), *args], input=stdin, capture_output=True,
                              text=True, env=env, timeout=60)

    def test_adds_all_domains_as_enabled_allow_domain_suffix_rules(self):
        r = self.run_script("7", "8")
        self.assertEqual(r.returncode, 0, r.stderr)
        got = [(tid, p["pattern"]) for kind, tid, p in _Api.received if kind == "rule"]
        domains = ["cve.mitre.org", "nvd.nist.gov", "exploit-db.com", "raw.githubusercontent.com"]
        self.assertEqual(got, [(t, d) for t in ("7", "8") for d in domains])
        for _, _, p in _Api.received:
            self.assertEqual((p["action"], p["kind"], p["enabled"]), ("allow", "domain_suffix", True))

    def test_login_flow_survives_quotes_and_backslashes_in_password(self):
        r = self.run_script("42", token="", stdin=f"anon\n{PASSWORD}\n")
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual(len(_Api.received), 4)
        self.assertNotIn(PASSWORD, r.stdout + r.stderr, "password was echoed")
        self.assertNotIn(TOKEN, r.stdout + r.stderr, "token was echoed")

    def test_wrong_password_fails_loudly(self):
        r = self.run_script("42", token="", stdin="anon\nnope\n")
        self.assertNotEqual(r.returncode, 0)
        self.assertIn("login failed", r.stderr)
        self.assertEqual(_Api.received, [])

    def test_bad_token_and_bad_task_id_fail_without_silent_success(self):
        r = self.run_script("7", token="wrong")
        self.assertNotEqual(r.returncode, 0)
        self.assertIn("HTTP 401", r.stderr)
        r = self.run_script("not-a-number")
        self.assertNotEqual(r.returncode, 0)
        self.assertEqual(_Api.received, [])

    def test_template_has_required_fields_and_rules(self):
        r = self.run_script("--template")  # defaults must satisfy ARTEX's non-empty goal rule
        self.assertEqual(r.returncode, 0, r.stderr)
        tpl = [p for k, _, p in _Api.received if k == "template"][0]
        self.assertTrue(tpl["name"].strip() and tpl["description"].strip() and tpl["goal"].strip())
        self.assertEqual(len(tpl["intercept_rules"]), 4)
        r = self.run_script("--template", "My preset", "Assess the lab target.")
        self.assertEqual(r.returncode, 0, r.stderr)
        tpl = [p for k, _, p in _Api.received if k == "template"][-1]
        self.assertEqual((tpl["name"], tpl["goal"]), ("My preset", "Assess the lab target."))

    def test_list_makes_no_requests(self):
        r = self.run_script("--list")
        self.assertEqual(r.returncode, 0)
        self.assertEqual(r.stdout.split(), ["cve.mitre.org", "nvd.nist.gov", "exploit-db.com", "raw.githubusercontent.com"])
        self.assertEqual(_Api.received, [])

    def test_no_arguments_prints_usage_and_fails(self):
        r = self.run_script(token="")
        self.assertNotEqual(r.returncode, 0)
        self.assertIn("USAGE", r.stdout + r.stderr)


if __name__ == "__main__":
    unittest.main()
