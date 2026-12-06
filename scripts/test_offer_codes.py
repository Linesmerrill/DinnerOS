"""Tests for scripts/offer-codes.sh against a stand-in API.

    python3 scripts/test_offer_codes.py
"""
import http.server
import json
import os
import subprocess
import threading
import unittest

SCRIPT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "offer-codes.sh")
TOKEN = "0123456789abcdef0123456789abcdef"


class StandIn(http.server.BaseHTTPRequestHandler):
    # (status, body) answered to the next refill.
    refill = (200, {"ran": True, "created": 2000, "imported": 0})
    seen = []

    def log_message(self, *args):
        pass

    def answer(self, status, body):
        raw = json.dumps(body).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(raw)))
        self.end_headers()
        self.wfile.write(raw)

    def do_POST(self):
        StandIn.seen.append((self.command, self.path, self.headers.get("X-DinnerOS-Admin-Token"), self.headers.get("Authorization")))
        if self.path == "/api/v1/admin/plus/offer-codes/refill":
            self.answer(*StandIn.refill)
        else:
            self.answer(404, {"error": {"code": "not_found"}})

    def do_GET(self):
        StandIn.seen.append((self.command, self.path, self.headers.get("X-DinnerOS-Admin-Token"), self.headers.get("Authorization")))
        if self.path.startswith("/api/v1/admin/plus/free-months/report?since=2026-11-30"):
            self.answer(200, {"months": 3, "gotNothing": 1})
        else:
            self.answer(404, {"error": {"code": "not_found"}})


class OfferCodesScriptTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.server = http.server.HTTPServer(("127.0.0.1", 0), StandIn)
        threading.Thread(target=cls.server.serve_forever, daemon=True).start()
        cls.base = "http://127.0.0.1:%d" % cls.server.server_address[1]

    @classmethod
    def tearDownClass(cls):
        cls.server.shutdown()

    def run_script(self, *args, token=TOKEN, operator=None):
        env = {"PATH": os.environ["PATH"], "API_BASE": self.base}
        if token:
            env["OFFER_CODES_ADMIN_TOKEN"] = token
        if operator:
            env["OPERATOR_TOKEN"] = operator
        StandIn.seen = []
        return subprocess.run(["bash", SCRIPT, *args], env=env, capture_output=True, text=True, timeout=30)

    def test_refill_sends_the_admin_token_and_prints_counts(self):
        StandIn.refill = (200, {"ran": True, "created": 2000, "imported": 0})
        res = self.run_script("refill")
        self.assertEqual(res.returncode, 0, res.stderr)
        self.assertIn('"created": 2000', res.stdout)
        self.assertEqual(StandIn.seen, [("POST", "/api/v1/admin/plus/offer-codes/refill", TOKEN, None)])

    def test_refill_off_is_not_a_failure(self):
        StandIn.refill = (409, {"error": {"code": "refill_off", "message": "The automatic refill is off."}})
        res = self.run_script("refill")
        self.assertEqual(res.returncode, 0, res.stderr)
        self.assertIn("automatic refill is off", res.stdout)

    def test_refill_failure_fails(self):
        StandIn.refill = (502, {"error": "refill: make a batch in App Store Connect: 403 FORBIDDEN"})
        res = self.run_script("refill")
        self.assertEqual(res.returncode, 1)
        self.assertIn("HTTP 502", res.stderr)

    def test_other_conflict_fails(self):
        StandIn.refill = (409, {"error": {"code": "something_else"}})
        self.assertEqual(self.run_script("refill").returncode, 1)

    def test_operator_token_when_no_admin_token(self):
        StandIn.refill = (200, {"ran": False})
        res = self.run_script("refill", token=None, operator="abc")
        self.assertEqual(res.returncode, 0, res.stderr)
        self.assertEqual(StandIn.seen[0][2:], (None, "Bearer abc"))

    def test_no_token_stops_before_calling(self):
        res = self.run_script("refill", token=None)
        self.assertEqual(res.returncode, 2)
        self.assertEqual(StandIn.seen, [])

    def test_report(self):
        res = self.run_script("report", "2026-11-30")
        self.assertEqual(res.returncode, 0, res.stderr)
        self.assertIn('"gotNothing": 1', res.stdout)

    def test_unknown_command_shows_usage(self):
        res = self.run_script("nope")
        self.assertEqual(res.returncode, 2)
        self.assertIn("scripts/offer-codes.sh refill", res.stdout)


if __name__ == "__main__":
    unittest.main()
