#!/usr/bin/env python3
"""vpn-notif local agent server (laptop-debian)
Port 127.0.0.1:9095 — di-expose via cloudflared tunnel vpn.jhopan.my.id
Endpoint:
  /            -> info + IP requester (JSON/HTML)
  /ip          -> IP requester (plain text)
  /json        -> full detail JSON
  /health      -> ok
"""
import json, time
import os, time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

PORT = 9095
STATE = "/root/xraylitepremiumbyjhopanstore/state/state.json"


def load_state():
    try:
        with open(STATE) as f:
            return json.load(f)
    except Exception:
        return {}


def save_state(state):
    with open(STATE, "w") as f:
        json.dump(state, f, indent=2)


class Handler(BaseHTTPRequestHandler):
    server_version = "vpn-notif/1.0"

    def _ip(self):
        # cloudflared set CF-Connecting-IP; fallback socket peer
        return self.headers.get("CF-Connecting-IP") or self.client_address[0]

    def _send(self, code, body, ctype="application/json; charset=utf-8"):
        data = body.encode() if isinstance(body, str) else body
        self.send_response(code)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def do_GET(self):
        path = self.path.split("?")[0].rstrip("/") or "/"
        ip = self._ip()
        state = load_state()
        ua = self.headers.get("User-Agent", "")

        if path == "/health":
            return self._send(200, "ok", "text/plain")

        if path == "/ip":
            return self._send(200, ip + "\n", "text/plain")

        if path == "/json":
            return self._send(200, json.dumps({
                "ip": ip,
                "ua": ua,
                "server": os.uname().nodename,
                "time": int(__import__("time").time()),
            }, indent=2))

        if path.startswith("/check/"):
            token = path.split("/check/", 1)[1].strip("/")
            links = state.get("links.json", {})
            info = next((v for v in links.values() if v.get("token") == token), None)
            if not info:
                return self._send(404, "Link tidak valid atau sudah kedaluwarsa.\n", "text/plain; charset=utf-8")
            info["last_ip"] = ip
            info["last_seen"] = time.strftime("%Y-%m-%d %H:%M:%S")
            info["uses"] = info.get("uses", 0) + 1
            state["links.json"] = links
            save_state(state)
            name = next((k for k, v in links.items() if v is info), token[:8])
            html = f"""<!doctype html><html><head><meta charset=utf-8><title>Cek IP — {name}</title>
<style>body{{font-family:system-ui;background:#0f172a;color:#e2e8f0;max-width:560px;margin:60px auto;padding:0 16px;text-align:center}}
code{{background:#1e293b;padding:4px 10px;border-radius:6px;font-size:1.2em}}</style></head><body>
<h2>📡 IP Kamu</h2><p><code>{ip}</code></p>
<p>Waktu: {info["last_seen"]} UTC</p>
<p style="color:#64748b">XrayLite Premium — {name}</p></body></html>"""
            return self._send(200, html, "text/html; charset=utf-8")

        # root: halaman info sederhana
        servers = state.get("servers", {})
        rows = "".join(
            f"<tr><td>{n}</td><td>{s.get('status', '-')}</td><td>{s.get('last_seen', '-')}</td></tr>"
            for n, s in servers.items()
        ) or "<tr><td colspan=3>belum ada server terdaftar</td></tr>"
        html = f"""<!doctype html><html><head><meta charset=utf-8>
<title>VPN Notif — jhopan</title>
<style>body{{font-family:system-ui;background:#0f172a;color:#e2e8f0;max-width:640px;margin:40px auto;padding:0 16px}}
a{{color:#7dd3fc}}table{{border-collapse:collapse;width:100%}}
td,th{{border:1px solid #334155;padding:6px 10px;text-align:left}}th{{background:#1e293b}}
code{{background:#1e293b;padding:2px 6px;border-radius:4px}}</style></head><body>
<h2>🛡 VPN Notif — jhopanstore</h2>
<p>IP kamu: <code>{ip}</code></p>
<p>Endpoint: <code>/ip</code> (plain) · <code>/json</code> (detail) · <code>/health</code></p>
<h3>Server terdaftar</h3>
<table><tr><th>Server</th><th>Status</th><th>Terakhir aktif</th></tr>{rows}</table>
<p style="color:#64748b">XrayLite Premium — {os.uname().nodename}</p>
</body></html>"""
        return self._send(200, html, "text/html; charset=utf-8")

    def log_message(self, *a):
        pass


if __name__ == "__main__":
    os.makedirs(os.path.dirname(STATE), exist_ok=True)
    if not os.path.exists(STATE):
        with open(STATE, "w") as f:
            json.dump({"servers": {}}, f)
    ThreadingHTTPServer(("127.0.0.1", PORT), Handler).serve_forever()
