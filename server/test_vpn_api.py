#!/usr/bin/env python3
"""Tests for vpn-api. Run: python server/test_vpn_api.py"""
import http.client
import importlib.util
import json
import os
import sys
import tempfile
import threading
import unittest

_here = os.path.dirname(os.path.abspath(__file__))
_spec = importlib.util.spec_from_file_location("vpn_api", os.path.join(_here, "vpn-api.py"))
vpn_api = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(vpn_api)


class ApiTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        root = self.tmp.name
        self.config = os.path.join(root, "config.json")
        self.usage = os.path.join(root, "usage.json")
        self.lock = os.path.join(root, "monitor.lock")
        self.domain = os.path.join(root, "domain")
        self.cf = os.path.join(root, "cf")
        with open(self.config, "w") as f:
            json.dump({"inbounds": [
                {"protocol": "dokodemo-door", "tag": "api", "port": 10085, "settings": {}},
                {"protocol": "vless", "tag": "vless-in", "settings": {"clients": []}},
            ]}, f)
        with open(self.domain, "w") as f:
            f.write("neva.test\n")
        with open(self.cf, "w") as f:
            f.write("d20.test\n")

        vpn_api.CONFIG = self.config
        vpn_api.USAGE = self.usage
        vpn_api.LOCK = self.lock
        vpn_api.DOMAIN_FILE = self.domain
        vpn_api.CF_FILE = self.cf
        vpn_api.TOKEN_ENV = "test-token"

        self.runtime = {}

        def add(tag, inbound, email, user_uuid):
            self.runtime[email] = user_uuid
            return True

        def delete(tag, email):
            self.runtime.pop(email, None)
            return True

        vpn_api.runtime_users = lambda tag: dict(self.runtime)
        vpn_api.runtime_has = lambda tag, email, user_uuid: self.runtime.get(email) == user_uuid
        vpn_api.wait_runtime = lambda tag, email, user_uuid, seconds=5: \
            self.runtime.get(email) == user_uuid
        vpn_api.runtime_add = add
        vpn_api.runtime_del = delete
        vpn_api.safe_restart = lambda: True

        self.server = vpn_api.make_server("127.0.0.1", 0)
        self.port = self.server.server_address[1]
        threading.Thread(target=self.server.serve_forever, daemon=True).start()

    def tearDown(self):
        self.server.shutdown()
        self.server.server_close()
        self.tmp.cleanup()

    def call(self, method, path, body=None, token="test-token"):
        conn = http.client.HTTPConnection("127.0.0.1", self.port, timeout=10)
        headers = {"Content-Type": "application/json"}
        if token:
            headers["Authorization"] = "Bearer " + token
        data = json.dumps(body) if body is not None else None
        conn.request(method, path, body=data, headers=headers)
        res = conn.getresponse()
        payload = json.loads(res.read() or b"{}")
        conn.close()
        return res.status, payload

    def user(self, name):
        with open(self.usage) as f:
            return json.load(f).get(name)

    def clients(self):
        with open(self.config) as f:
            return json.load(f)["inbounds"][1]["settings"]["clients"]

    def test_create_and_urls(self):
        code, body = self.call("POST", "/users", {
            "name": "jheremi", "quota_gb": 5, "limit_ip": 2, "days": 30,
        })
        self.assertEqual(code, 201, body)
        self.assertTrue(body["runtime_synced"])
        self.assertIn("direct", body["urls"])
        self.assertIn("cloudfront", body["urls"])
        self.assertEqual(self.user("jheremi")["status"], "active")
        self.assertEqual(self.clients()[0]["email"], "jheremi")
        self.assertEqual(self.runtime["jheremi"], body["uuid"])

    def test_duplicate_and_invalid_name(self):
        self.call("POST", "/users", {"name": "budi"})
        code, body = self.call("POST", "/users", {"name": "budi"})
        self.assertEqual(code, 409, body)
        code, body = self.call("POST", "/users", {"name": "a'b"})
        self.assertEqual(code, 400, body)

    def test_auth_required(self):
        code, body = self.call("GET", "/users", token="")
        self.assertEqual(code, 401, body)
        code, body = self.call("GET", "/users", token="wrong")
        self.assertEqual(code, 401, body)

    def test_ban_and_unban(self):
        self.call("POST", "/users", {"name": "budi"})
        code, body = self.call("POST", "/users/budi/ban", {"reason": "abuse"})
        self.assertEqual(code, 200, body)
        self.assertEqual(self.user("budi")["status"], "banned")
        self.assertNotIn("budi", self.runtime)
        self.assertEqual(self.clients(), [])

        code, body = self.call("POST", "/users/budi/unban")
        self.assertEqual(code, 200, body)
        self.assertEqual(self.user("budi")["status"], "active")
        self.assertIn("budi", self.runtime)
        self.assertEqual(self.clients()[0]["email"], "budi")

    def test_manual_ban_survives_quota(self):
        self.call("POST", "/users", {"name": "budi", "quota_gb": 1})
        self.call("POST", "/users/budi/ban", {"reason": "manual"})
        code, body = self.call("POST", "/users/budi/quota", {"add_gb": 10})
        self.assertEqual(code, 200, body)
        self.assertEqual(self.user("budi")["status"], "banned")

    def test_quota_unban(self):
        self.call("POST", "/users", {"name": "budi", "quota_gb": 1})
        self.call("POST", "/users/budi/ban", {"reason": "quota"})
        code, body = self.call("POST", "/users/budi/quota", {"add_gb": 10})
        self.assertEqual(code, 200, body)
        self.assertEqual(self.user("budi")["status"], "active")
        self.assertIn("budi", self.runtime)

    def test_extend_expired(self):
        _, created = self.call("POST", "/users", {"name": "budi", "days": 1})
        with open(self.usage) as f:
            db = json.load(f)
        db["budi"]["exp_date"] = 1
        db["budi"]["status"] = "expired"
        with open(self.usage, "w") as f:
            json.dump(db, f)
        self.runtime.pop("budi", None)
        self.assertNotIn("budi", self.runtime)
        code, body = self.call("POST", "/users/budi/extend", {"days": 7})
        self.assertEqual(code, 200, body)
        self.assertEqual(self.user("budi")["status"], "active")
        self.assertGreater(self.user("budi")["exp_date"], 0)
        self.assertIn("budi", self.runtime)

    def test_delete(self):
        self.call("POST", "/users", {"name": "budi"})
        code, body = self.call("DELETE", "/users/budi")
        self.assertEqual(code, 200, body)
        self.assertIsNone(self.user("budi"))
        self.assertEqual(self.clients(), [])
        self.assertNotIn("budi", self.runtime)

    def test_health_public(self):
        code, body = self.call("GET", "/health", token="")
        self.assertIn(code, (200, 503))
        self.assertIn("xray_active", body)

    def test_config_and_qr_fields(self):
        code, body = self.call("POST", "/users", {"name": "budi"})
        self.assertEqual(code, 201, body)
        self.assertIn("configs", body)
        self.assertIn("direct", body["configs"])
        d = body["configs"]["direct"]
        self.assertTrue(d["uri"].startswith("vless://"))
        self.assertEqual(d["json"][0]["type"], "vless")
        self.assertEqual(d["json"][0]["settings"]["vNext"][0]["id"], body["uuid"])
        self.assertIn("protocol: vless", d["yaml"])
        # QR: kalau lib qrcode ada, harus PNG base64; kalau tidak, teks peringatan
        self.assertIn("qr", body)
        if vpn_api._qrcode is not None and body["qr"]:
            import base64
            self.assertEqual(base64.b64decode(body["qr"])[:4], b"\x89PNG")

    def test_set_ip(self):
        self.call("POST", "/users", {"name": "budi"})
        code, body = self.call("POST", "/users/budi/ip", {"limit_ip": 3})
        self.assertEqual(code, 200, body)
        self.assertEqual(self.user("budi")["limit_ip"], 3)
        code, body = self.call("POST", "/users/budi/ip", {"limit_ip": -1})
        self.assertEqual(code, 400, body)

    def test_status(self):
        code, body = self.call("GET", "/status")
        self.assertEqual(code, 200, body)
        self.assertIn("users_total", body)
        self.assertIn("users_by_status", body)

    def test_admin_restart(self):
        code, body = self.call("POST", "/admin/restart", {"target": "xray"})
        # mesin test (Windows): safe-restart + systemctl gak ada -> 200 atau 500, bukan 4xx
        self.assertIn(code, (200, 500), body)

    def test_admin_restart_invalid(self):
        code, body = self.call("POST", "/admin/restart", {"target": "rmrf"})
        self.assertEqual(code, 400, body)

    def test_admin_backup_missing(self):
        code, body = self.call("POST", "/admin/backup")
        self.assertIn(code, (501, 500), body)  # vpn-backup gak ada di mesin test

    def test_set_route(self):
        self.call("POST", "/users", {"name": "budi"})
        code, body = self.call("POST", "/users/budi/route", {"route": "cloudfront"})
        self.assertEqual(code, 200, body)
        self.assertEqual(self.user("budi")["route"], "cloudfront")
        code, body = self.call("POST", "/users/budi/route", {"route": "bogus"})
        self.assertEqual(code, 400, body)

    def test_online(self):
        self.call("POST", "/users", {"name": "budi"})
        code, body = self.call("GET", "/users/budi/online")
        self.assertEqual(code, 200, body)
        self.assertIn("conns", body)

    def test_admin_revenue_missing(self):
        code, body = self.call("POST", "/admin/revenue", {"user": "budi", "pkg": "X", "price": 1000})
        self.assertIn(code, (200, 501, 500), body)  # vpn-revenue tak ada di mesin test -> 501

    def test_root_version(self):
        code, body = self.call("GET", "/")
        self.assertEqual(code, 200, body)
        self.assertEqual(body["api_version"], vpn_api.API_VERSION)
        self.assertIn("endpoints", body)

    def test_rate_limit(self):
        # turunkan limit ke 3; request ke-4 harus 429
        old = vpn_api.RATE_PER_MIN
        vpn_api.RATE_PER_MIN = 3
        vpn_api.Handler._rate.clear()
        codes = [self.call("GET", "/users")[0] for _ in range(5)]
        vpn_api.RATE_PER_MIN = old
        vpn_api.Handler._rate.clear()
        self.assertEqual(codes[:3], [200, 200, 200], codes)
        self.assertEqual(codes[3:], [429, 429], codes)
    def test_revenue_report_and_list(self):
        # vpn-revenue tak ada di mesin test -> 200 dengan body "not installed"
        code, body = self.call("GET", "/admin/revenue/report?range=today")
        self.assertEqual(code, 200, body)
        self.assertIn("output", body)
        code, body = self.call("GET", "/admin/revenue/list?n=5")
        self.assertEqual(code, 200, body)
        self.assertIn("output", body)
        code, body = self.call("GET", "/admin/revenue/report?range=bogus")
        self.assertEqual(code, 400, body)

    def test_list_filters(self):
        self.call("POST", "/users", {"name": "budi"})
        self.call("POST", "/users", {"name": "siti"})
        self.call("POST", "/users/budi/ban", {"reason": "manual"})
        code, body = self.call("GET", "/users?q=bu")
        self.assertEqual(code, 200, body)
        self.assertEqual([u["name"] for u in body["users"]], ["budi"])
        self.assertEqual(body["total"], 1)
        code, body = self.call("GET", "/users?status=active")
        names = [u["name"] for u in body["users"]]
        self.assertIn("siti", names)
        self.assertNotIn("budi", names)


if __name__ == "__main__":
    unittest.main(verbosity=2)
