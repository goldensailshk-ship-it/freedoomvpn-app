"""Self-check of the mock API: python3 -m unittest -v (in tools/mock_api)."""

import base64
import json
import threading
import unittest
import urllib.error
import urllib.request

import server
from ed25519_sign import verify
from signing import MOCK_PUBLIC_KEY_HEX, MOCK_SEED, envelope
from ed25519_sign import public_key


def _open(env):
    raw = base64.urlsafe_b64decode(env["payload"] + "=" * (-len(env["payload"]) % 4))
    sig = base64.urlsafe_b64decode(env["sig"] + "=" * (-len(env["sig"]) % 4))
    assert env["v"] == 1 and env["kid"] == "mock"
    assert verify(bytes.fromhex(MOCK_PUBLIC_KEY_HEX), raw, sig), "bad signature"
    return json.loads(raw)


class MockApiTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        server.STATE = server.State()
        cls.httpd = server.make_server(port=0)
        cls.base = f"http://127.0.0.1:{cls.httpd.server_address[1]}"
        threading.Thread(target=cls.httpd.serve_forever, daemon=True).start()

    @classmethod
    def tearDownClass(cls):
        cls.httpd.shutdown()

    def call(self, method, path, body=None, token=None, prefix=server.PREFIX, anonymous=False, ticket=None):
        data = json.dumps(body).encode() if body is not None else None
        req = urllib.request.Request(self.base + prefix + path, data=data, method=method)
        req.add_header("Content-Type", "application/json")
        if not anonymous:
            req.add_header("X-HWID", "hwid-test")
        if token:
            req.add_header("Authorization", "Bearer " + token)
        if ticket:
            req.add_header("X-Report-Ticket", ticket)
        try:
            with urllib.request.urlopen(req) as resp:
                raw = resp.read()
                return resp.status, (json.loads(raw) if raw else None)
        except urllib.error.HTTPError as err:
            return err.code, json.loads(err.read())

    def test_key_matches_app(self):
        dart = open("../../lib/core/freedoom/signing_keys.dart", encoding="utf-8").read()
        self.assertEqual(public_key(MOCK_SEED).hex(), MOCK_PUBLIC_KEY_HEX)
        self.assertIn(MOCK_PUBLIC_KEY_HEX, dart)

    def test_config_has_signed_endpoints(self):
        status, body = self.call("GET", "/app/config")
        self.assertEqual(status, 200)
        self.assertFalse(body["payments_enabled"])
        endpoints = _open(body["api_endpoints"])
        self.assertTrue(all(u.startswith("https://") for u in endpoints["api"]))

    def test_trial_once_per_device_and_continues(self):
        status, first = self.call("POST", "/app/trial", {"hwid": "dev-1"})
        self.assertEqual(status, 200)
        payload = _open(first["config"])
        self.assertEqual((payload["hwid"], payload["scope"]), ("dev-1", "device"))
        status, again = self.call("POST", "/app/trial", {"hwid": "dev-1"})
        self.assertEqual(again["trial_expires_at"], first["trial_expires_at"])

    def test_telegram_login_transfer_texts(self):
        for result in ("extended", "used", "one_device"):
            _, start = self.call("POST", "/auth/telegram/start", {"hwid": "dev-2"})
            _, pending = self.call("GET", "/auth/telegram/status?login_id=" + start["login_id"])
            self.assertEqual(pending["status"], "pending")
            self.call("POST", "/mock/telegram/confirm", {"login_id": start["login_id"], "result": result, "days": 3}, prefix="")
            _, done = self.call("GET", "/auth/telegram/status?login_id=" + start["login_id"])
            self.assertEqual(done["status"], "confirmed")
            self.assertEqual(done["trial_transfer"]["result"], result)
            self.assertTrue(done["trial_transfer"]["text"])
            self.assertEqual(done["tokens"]["scope"], "account")

    def test_foreign_link_refused(self):
        status, body = self.call("POST", "/app/link", {"url": "vless://x@y:443", "hwid": "d"})
        self.assertEqual((status, body["error"]["code"]), (400, "link_foreign"))
        status, body = self.call("POST", "/app/link", {"url": server.SUB_PREFIX + "abcd1234", "hwid": "d"})
        self.assertEqual(status, 200)
        self.assertEqual(_open(body["config"])["scope"], "link")

    def test_email_and_access_code(self):
        status, body = self.call("POST", "/auth/email/request", {"email": "unbound@x.y"})
        self.assertEqual(body["error"]["code"], "email_not_linked")
        status, body = self.call("POST", "/auth/email/verify", {"email": "a@b.c", "code": "123456"})
        self.assertEqual((status, body["scope"]), (200, "account"))
        status, body = self.call("POST", "/auth/access-code", {"code": "family-0001"})
        self.assertEqual((status, body["scope"]), (200, "link"))

    def test_subscription_links_and_config(self):
        _, tokens = self.call("POST", "/auth/email/verify", {"email": "a@b.c", "code": "123456"})
        status, sub = self.call("GET", "/subscription", token=tokens["access_token"])
        self.assertEqual((status, len(sub["links"])), (200, 3))
        status, cfg = self.call("GET", "/app/subscription-config?link=2", token=tokens["access_token"])
        self.assertEqual(_open(cfg["config"])["link_n"], 2)

    def test_refresh_and_logout(self):
        _, tokens = self.call("POST", "/auth/email/verify", {"email": "a@b.c", "code": "123456"})
        status, fresh = self.call("POST", "/auth/refresh", {"refresh_token": tokens["refresh_token"]})
        self.assertEqual(status, 200)
        status, _ = self.call("POST", "/auth/refresh", {"refresh_token": "bad"})
        self.assertEqual(status, 401)
        status, _ = self.call("POST", "/auth/logout", {}, token=fresh["access_token"])
        self.assertEqual(status, 200)
        status, _ = self.call("GET", "/subscription", token=fresh["access_token"])
        self.assertEqual(status, 401)

    def test_config_has_signed_mode(self):
        _, body = self.call("GET", "/app/config")
        mode = _open(body["mode"])
        self.assertEqual(mode["country"], "RU")
        self.assertEqual(mode["country_stable_minutes"], 30)
        self.assertEqual(mode["ask_interval_hours"], 24)

    def test_nodes_are_marked_with_their_group(self):
        _, body = self.call("POST", "/app/trial", {"hwid": "dev-groups"})
        groups = [node["group"] for node in _open(body["config"])["xray"]]
        self.assertEqual(groups, ["foreign", "foreign", "foreign", "ru"])

    def test_pause_state(self):
        self.call("POST", "/mock/state", {"sub_status": "paused"}, prefix="")
        _, body = self.call("POST", "/app/trial", {"hwid": "dev-9"})
        self.assertEqual(_open(body["config"])["sub_status"], "paused")
        self.call("POST", "/mock/state", {"sub_status": "active"}, prefix="")

    def ticket(self):
        _, body = self.call("GET", "/app/config")
        return body["report_ticket"]

    def test_probe_report_is_anonymous(self):
        record = {"node": "Moscow", "group": "ru", "connection": "mobile", "at": "2026-12-16T12:10:00Z", "operator_code": "25001", "kbps": 9000, "cut_off": False}
        ticket = self.ticket()
        status, body = self.call("POST", "/app/probe-report", {"reports": [record]}, anonymous=True, ticket=ticket)
        self.assertEqual((status, body["accepted"]), (200, 1))
        status, _ = self.call("POST", "/app/probe-report", {"reports": [record]}, ticket=ticket)
        self.assertEqual(status, 400)
        status, _ = self.call("POST", "/app/probe-report", {"reports": [dict(record, hwid="x")]}, anonymous=True, ticket=ticket)
        self.assertEqual(status, 400)
        status, _ = self.call("POST", "/app/probe-report", {"reports": [record] * 101}, anonymous=True, ticket=ticket)
        self.assertEqual(status, 400)
        # No daily pass: rejected.
        status, _ = self.call("POST", "/app/probe-report", {"reports": [record]}, anonymous=True)
        self.assertEqual(status, 401)

    def test_config_has_ticket_and_net_map_thresholds(self):
        _, body = self.call("GET", "/app/config")
        self.assertTrue(body["report_ticket"].startswith("rt_"))
        self.assertEqual(_open(body["net_map"]), {"ok_minutes": 15, "fail_minutes": 30, "stale_minutes": 60, "min_devices": 1})

    def test_net_map_from_reports(self):
        ticket = self.ticket()
        base = {"group": "foreign", "connection": "mobile", "net": "mobile", "mcc_mnc": "25099", "zone": "4242", "at": "2026-12-27T10:00:00Z"}
        reports = [
            dict(base, node="UK_REALITY", protocol="vless/tcp/reality", status="ok", ttfb_ms=300, delay_ms=110, kbps=9000),
            dict(base, node="NL_XHTTP", protocol="vless/xhttp/reality", status="limited", ttfb_ms=900, delay_ms=120),
        ]
        status, _ = self.call("POST", "/app/probe-report", {"reports": reports}, anonymous=True, ticket=ticket)
        self.assertEqual(status, 200)
        status, body = self.call("GET", "/app/net-map?net=mobile&mcc_mnc=25099&zone=4242", anonymous=True, ticket=ticket)
        self.assertEqual(status, 200)
        payload = _open(body)
        self.assertEqual(payload["scope"], "mobile:25099:4242")
        self.assertEqual(payload["ttl_s"], 300)
        states = {n["remarks"]: n["state"] for n in payload["nodes"]}
        self.assertEqual(states, {"NL_XHTTP": "limited", "UK_REALITY": "ok"})
        self.assertEqual(payload["protocol_order"][0], "vless/tcp/reality")
        # Another zone knows nothing yet; no pass — rejected.
        _, body = self.call("GET", "/app/net-map?net=mobile&mcc_mnc=25099&zone=1", anonymous=True, ticket=ticket)
        self.assertEqual(_open(body)["nodes"], [])
        status, _ = self.call("GET", "/app/net-map?net=wifi", anonymous=True)
        self.assertEqual(status, 401)
        status, _ = self.call("GET", "/app/net-map?net=other", anonymous=True, ticket=ticket)
        self.assertEqual(status, 400)

    def test_speedtest(self):
        req = urllib.request.Request(self.base + "/speedtest/file?size=65536")
        with urllib.request.urlopen(req) as resp:
            self.assertEqual(len(resp.read()), 65536)
        with urllib.request.urlopen(self.base + "/speedtest/204") as resp:
            self.assertEqual(resp.status, 204)


if __name__ == "__main__":
    unittest.main()
