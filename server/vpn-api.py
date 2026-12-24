#!/usr/bin/env python3
"""vpn-api — private HTTP API for XrayLite user/ban management.

Binds 127.0.0.1:9096 (expose via Cloudflare Tunnel, never port 10085).
Mutations use the same flock + atomic writes as vpn-user/vpn-monitor.
Runtime updates go through Xray HandlerService (adu/rmu); when that cannot
be verified, a validated full restart is the fallback.

Auth: Authorization: Bearer <token>  (token file default /etc/vpn-api/token)

Endpoints:
  GET    /health
  GET    /users            (?status=active|banned|expired&...)
  GET    /users?q=abc      filter by name substring
  GET    /users/<name>
  POST   /users                      {name,quota_gb?,limit_ip?,days?,trial?,route?}
  DELETE /users/<name>
  POST   /users/<name>/ban           {reason?}
  POST   /users/<name>/unban
  POST   /users/<name>/quota         {add_gb}
  POST   /users/<name>/extend        {days}
  POST   /users/<name>/ip           {limit_ip}   (set absolut)
  POST   /users/<name>/route        {route: cloudflare|cloudfront|direct}
  GET    /users/<name>/online       (koneksi terakhir dari access log, ?minutes=10)
  GET    /status                    (xray/nginx, ram, disk, user count)
  POST   /admin/restart             {target: xray|nginx|both}
  POST   /admin/backup              (jalankan vpn-backup)
  POST   /admin/revenue             {user, pkg, price, route, kind} (catat transaksi)
  GET    /admin/revenue/report?range=today|7d|30d|all
  GET    /admin/revenue/list?n=15
"""
import base64
import hmac
import io
import json
import os
import re
import subprocess
import sys
import tempfile
import time
import uuid
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, unquote

CONFIG = os.environ.get("VPN_API_CONFIG", "/usr/local/etc/xray/config.json")
USAGE = os.environ.get("VPN_API_USAGE", "/etc/xray/usage.json")
LOCK = os.environ.get("VPN_API_LOCK", "/var/lock/vpn-monitor.lock")
XRAY = os.environ.get("VPN_API_XRAY", "/usr/local/bin/xray")
SYSTEMCTL = os.environ.get("VPN_API_SYSTEMCTL", "/bin/systemctl")
NGINX = os.environ.get("VPN_API_NGINX", "/usr/sbin/nginx")
BACKUP = os.environ.get("VPN_API_BACKUP", "/usr/local/bin/vpn-backup")
SAFE_RESTART = os.environ.get("VPN_API_SAFE_RESTART", "/usr/local/bin/xray-safe-restart")
REVENUE = os.environ.get("VPN_API_REVENUE", "/usr/local/bin/vpn-revenue")
ACCESS_LOG = os.environ.get("VPN_API_ACCESS_LOG", "/var/log/xray/access.log")
API_ADDR = os.environ.get("VPN_API_XRAY_ADDR", "127.0.0.1:10085")
DOMAIN_FILE = os.environ.get("VPN_API_DOMAIN_FILE", "/root/.vpn-domain")
CF_FILE = os.environ.get("VPN_API_CF_FILE", "/usr/local/etc/xray/cloudfront.conf")
TOKEN_FILE = os.environ.get("VPN_API_TOKEN_FILE", "/etc/vpn-api/token")
TOKEN_ENV = os.environ.get("VPN_API_TOKEN", "")
LISTEN = os.environ.get("VPN_API_LISTEN", "127.0.0.1:9096")
WS_PATH = "/vless"
API_VERSION = 2
RATE_PER_MIN = int(os.environ.get("VPN_API_RATE_MIN", "120"))
GB = 1024 ** 3
NAME_RE = re.compile(r"^[A-Za-z0-9_-]{1,32}$")

try:
    import fcntl
except ImportError:  # Windows dev only; production is Linux
    fcntl = None

try:
    import qrcode as _qrcode
except ImportError:  # QR hanya muncul kalau lib terpasang (pip3 install qrcode pillow)
    _qrcode = None

class ApiError(Exception):
    def __init__(self, code, message, **extra):
        super().__init__(message)
        self.code = code
        self.payload = {"error": message}
        self.payload.update(extra)


def now():
    return int(time.time())


def load_json(path, default=None):
    try:
        with open(path, "r", encoding="utf-8") as f:
            return json.load(f)
    except FileNotFoundError:
        if default is not None:
            return default
        raise
    except Exception as exc:
        raise ApiError(500, "cannot read %s: %s" % (path, exc))


def save_json(path, obj):
    tmp = "%s.tmp.%d" % (path, os.getpid())
    with open(tmp, "w", encoding="utf-8") as f:
        json.dump(obj, f, indent=2)
        f.flush()
        os.fsync(f.fileno())
    os.replace(tmp, path)


def vless_inbound(config):
    for ib in config.get("inbounds", []):
        if ib.get("protocol") == "vless":
            return ib
    raise ApiError(500, "vless inbound not found", code="no_vless_inbound")


def inbound_tag(ib):
    return ib.get("tag") or "vless-in"


def clients_of(ib):
    return ib.setdefault("settings", {}).setdefault("clients", [])


def runtime_users(tag):
    """email -> uuid, or None when the Xray API cannot be read."""
    try:
        out = subprocess.run(
            [XRAY, "api", "inbounduser", "--server=" + API_ADDR, "-tag=" + tag],
            capture_output=True, text=True, timeout=10,
        )
    except Exception:
        return None
    if out.returncode != 0:
        return None
    try:
        data = json.loads(out.stdout)
        return {u.get("email"): (u.get("account") or {}).get("id") for u in data.get("users", [])}
    except Exception:
        return None


def runtime_has(tag, email, user_uuid):
    users = runtime_users(tag)
    if users is None:
        return None
    return users.get(email) == user_uuid


def wait_runtime(tag, email, user_uuid, seconds=5.0):
    deadline = time.time() + seconds
    while True:
        state = runtime_has(tag, email, user_uuid)
        if state is not None:
            return state
        if time.time() >= deadline:
            return False
        time.sleep(0.25)


def runtime_add(tag, inbound, email, user_uuid):
    inj = json.loads(json.dumps(inbound))
    inj["settings"] = dict(inj.get("settings", {}), clients=[
        {"id": user_uuid, "email": email, "level": 0}
    ])
    fd, path = tempfile.mkstemp(prefix=".adu-", suffix=".json")
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as f:
            json.dump({"inbounds": [inj]}, f)
        subprocess.run(
            [XRAY, "api", "adu", "--server=" + API_ADDR, path],
            capture_output=True, text=True, timeout=10,
        )
    finally:
        try:
            os.remove(path)
        except OSError:
            pass
    return wait_runtime(tag, email, user_uuid)


def runtime_del(tag, email):
    try:
        subprocess.run(
            [XRAY, "api", "rmu", "--server=" + API_ADDR, "-tag=" + tag, email],
            capture_output=True, text=True, timeout=10,
        )
    except Exception:
        return False
    deadline = time.time() + 3
    while True:
        users = runtime_users(tag)
        if users is not None:
            return email not in users
        if time.time() >= deadline:
            return False
        time.sleep(0.25)


def safe_restart():
    try:
        test = subprocess.run(
            [XRAY, "run", "-test", "-config", CONFIG],
            capture_output=True, text=True, timeout=20,
        )
        if test.returncode != 0:
            return False
        subprocess.run([SYSTEMCTL, "restart", "xray"], capture_output=True, text=True, timeout=30)
    except Exception:
        return False
    return True


def ensure_runtime(tag, inbound, email, user_uuid):
    """Make the user live; verify first, add, then validated restart."""
    state = runtime_has(tag, email, user_uuid)
    if state:
        return True
    runtime_add(tag, inbound, email, user_uuid)
    if wait_runtime(tag, email, user_uuid):
        return True
    if not safe_restart():
        return False
    return wait_runtime(tag, email, user_uuid, 15)


def ensure_absent(tag, email):
    if runtime_del(tag, email):
        return True
    if not safe_restart():
        return False
    deadline = time.time() + 15
    while True:
        users = runtime_users(tag)
        if users is not None and email not in users:
            return True
        if time.time() >= deadline:
            return False
        time.sleep(0.25)


class Store:
    """Serialized read/modify/write of config.json + usage.json."""

    def __enter__(self):
        self._fh = None
        if fcntl is not None:
            os.makedirs(os.path.dirname(LOCK) or ".", exist_ok=True)
            self._fh = open(LOCK, "a+")
            fcntl.flock(self._fh, fcntl.LOCK_EX)
        self.config = load_json(CONFIG)
        self.db = load_json(USAGE, default={})
        self.inbound = vless_inbound(self.config)
        self.tag = inbound_tag(self.inbound)
        return self

    def save(self):
        save_json(USAGE, self.db)
        save_json(CONFIG, self.config)

    def __exit__(self, *exc):
        if self._fh is not None:
            try:
                fcntl.flock(self._fh, fcntl.LOCK_UN)
            finally:
                self._fh.close()
        return False


def quota_limit(user):
    if user.get("limit_bytes", 0) > 0:
        return user["limit_bytes"]
    return user.get("limit_gb", 0) * GB


def quota_ok(user):
    limit = quota_limit(user)
    return limit == 0 or user.get("used_bytes", 0) < limit


def exp_ok(user):
    exp = user.get("exp_date", 0)
    return exp == 0 or exp > now()


def url_set(name, user_uuid):
    out = {}
    try:
        with open(DOMAIN_FILE, encoding="utf-8") as f:
            domain = f.read().strip()
    except Exception:
        domain = ""
    if domain:
        out["direct"] = (
            "vless://%s@%s:443?encryption=none&security=tls&sni=%s&type=ws"
            "&host=%s&path=%%2Fvless#VPN-%s" % (user_uuid, domain, domain, domain, name)
        )
    try:
        with open(CF_FILE, encoding="utf-8") as f:
            cf = f.read().strip().splitlines()[0].strip()
    except Exception:
        cf = ""
    if cf:
        out["cloudfront"] = (
            "vless://%s@%s:443?encryption=none&security=tls&sni=%s&type=ws"
            "&host=%s&path=%%2Fvless#VPN-CloudFront-%s" % (user_uuid, cf, cf, cf, name)
        )
    return out


def _vless_uri(user_uuid, host, port, security, name):
    if security == "tls":
        return ("vless://%s@%s:%s?encryption=none&security=tls&sni=%s&type=ws"
                "&host=%s&path=%%2Fvless#%s" % (user_uuid, host, port, host, host, name))
    return ("vless://%s@%s:%s?encryption=none&security=none&type=ws"
            "&host=%s&path=%%2Fvless#%s" % (user_uuid, host, port, host, name))


def _qr_base64(text):
    """PNG-nya di-embed base64; tanpa lib qrcode, berisi teks peringatan (bukan stub)."""
    if _qrcode is None:
        note = "QR requires qrcode+pillow on server (pip3 install qrcode pillow)"
    else:
        buf = io.BytesIO()
        img = _qrcode.make(text)
        img.save(buf, format="PNG")
        note = base64.b64encode(buf.getvalue()).decode()
    return note


def _vless_json_cfg(name, user_uuid, host, port, security, remark):
    ss = {"vNext": [{"id": user_uuid, "level": 0, "flow": ""}], "decryption": "none"}
    if security == "tls":
        stream = {"network": "ws", "security": "tls", "tlsSettings": {"serverName": host, "fingerprint": ""},
                  "wsSettings": {"path": "/vless", "headers": {"Host": host}}, "sockopt": {"mark": "vpn"}}
    else:
        stream = {"network": "ws", "security": "none", "wsSettings": {"path": "/vless", "headers": {"Host": host}},
                  "sockopt": {"mark": "vpn"}}
    return [{
        "tag": "general-out", "type": "vless", "server": host, "port": port,
        "settings": ss, "streamSettings": stream, "sniffing": {"enabled": True, "destOverride": ["http", "tls"]},
        "comment": remark,
    }]


def _vless_yaml(name, user_uuid, host, port, security, remark):
    L = ["# %s" % remark, "inbounds:", "  - type: dokodemo-door", '    tag: "reverse"', '    listen: "127.0.0.1"',
         "    port: 10808", "routing:", "  rules:", "  - type: field", "    inbounds: [reverse]",
         "    outbound: direct", "  - type: final", "    outbound: freedom", "outbounds:",
         '  - type: "freedom"', '    tag: "direct"', '  - protocol: vless', '    type: "vless"', '    tag: "general-out"',
         '    server: %r' % host, "    port: %d" % port, "    uuid: %r" % user_uuid,
         "    cipher: none", "    flow: ''"]
    if security == "tls":
        L += ["    tls:", '      serverName: %r' % host, "      alpn: [http/1.1]", "    ws:",
              "      headers:", '        Host: %r' % host, "      path: /vless"]
    else:
        L += ["    ws:", "      headers:", '        Host: %r' % host, "      path: /vless"]
    L += ["    skipCertVerification: %s" % ("false" if security == "tls" else "true"),
          "  - type: freedom", '    tag: "direct"', "dns:", "  servers: [8.8.8.8, 1.1.1.1]"]
    return "\n".join(L) + "\n"


def config_set(name, user_uuid, host, port, security):
    """URI + JSON + YAML per jalur. JSON/YAML siap di-import (Xray outbounds / sing-box)."""
    uri = _vless_uri(user_uuid, host, port, security, name)
    return {
        "uri": uri,
        "json": _vless_json_cfg(name, user_uuid, host, port, security, "VLESS-%s" % name),
        "yaml": _vless_yaml(name, user_uuid, host, port, security, "VLESS-%s" % name),
    }


def user_view(name, user, runtime):
    uuid = user.get("uuid", "")
    view = {
        "name": name,
        "uuid": uuid,
        "status": user.get("status", "active"),
        "limit_gb": user.get("limit_gb", 0),
        "limit_ip": user.get("limit_ip", 0),
        "used_bytes": user.get("used_bytes", 0),
        "exp_date": user.get("exp_date", 0),
        "route": user.get("route", "cloudflare"),
        "runtime_synced": None,
        "urls": url_set(name, uuid),
    }
    # configs: YAML+JSON siap-import per jalur; qr: base64 PNG dari URI jalur utama
    if uuid:
        try:
            with open(DOMAIN_FILE, encoding="utf-8") as f:
                domain = f.read().strip()
        except Exception:
            domain = ""
        cf = ""
        try:
            with open(CF_FILE, encoding="utf-8") as f:
                cf = f.read().strip().splitlines()[0].strip()
        except Exception:
            cf = ""
        configs = {}
        primary = ""
        if domain:
            configs["direct"] = config_set(name, uuid, domain, 443, "tls")
            primary = configs["direct"]["uri"]
        if cf:
            configs["cloudfront"] = config_set(name, uuid, cf, 443, "tls")
            primary = primary or configs["cloudfront"]["uri"]
        view["configs"] = configs
        view["qr"] = _qr_base64(primary) if primary else ""
    if runtime is not None:
        view["runtime_synced"] = runtime.get(name) == user.get("uuid")
    if user.get("ban_reason"):
        view["ban_reason"] = user["ban_reason"]
    return view


def add_client(ib, name, user_uuid):
    clients = [c for c in clients_of(ib) if c.get("email") != name]
    clients.append({"id": user_uuid, "email": name})
    ib["settings"]["clients"] = clients


def drop_client(ib, name):
    ib["settings"]["clients"] = [c for c in clients_of(ib) if c.get("email") != name]


def read_token():
    if TOKEN_ENV:
        return TOKEN_ENV
    try:
        with open(TOKEN_FILE, encoding="utf-8") as f:
            return f.read().strip()
    except Exception:
        return ""


class Handler(BaseHTTPRequestHandler):
    server_version = "vpn-api/1.0"
    protocol_version = "HTTP/1.1"

    def log_message(self, fmt, *args):
        sys.stderr.write("%s %s\n" % (self.address_string(), fmt % args))

    def _send(self, code, payload):
        data = json.dumps(payload, indent=2).encode()
        self.send_response(code)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(data)))
        self.send_header("Connection", "close")
        self.end_headers()
        self.wfile.write(data)
        self.close_connection = True

    def _body(self):
        try:
            length = int(self.headers.get("Content-Length") or 0)
        except ValueError:
            raise ApiError(400, "invalid content-length")
        if length > 65536:
            raise ApiError(413, "body too large")
        if not length:
            return {}
        try:
            data = json.loads(self.rfile.read(length))
        except Exception:
            raise ApiError(400, "invalid json")
        if not isinstance(data, dict):
            raise ApiError(400, "json object expected")
        return data

    def _auth(self):
        token = read_token()
        if not token:
            raise ApiError(503, "api token not configured")
        header = self.headers.get("Authorization", "")
        given = header[7:] if header.startswith("Bearer ") else ""
        if not hmac.compare_digest(given, token):
            raise ApiError(401, "unauthorized")
        self._rate_check(given)

    # rate-limit per token, in-memory (reset saat service API restart)
    _rate = {}

    @classmethod
    def _rate_check(cls, token):
        import threading
        if RATE_PER_MIN <= 0:
            return
        if not hasattr(cls, "_rate_lock"):
            cls._rate_lock = threading.Lock()
        with cls._rate_lock:
            t = time.time()
            q = cls._rate.get(token)
            if q is None or t - q[0] > 60:
                cls._rate[token] = [t, 1]
                return
            q[1] += 1
            if q[1] > RATE_PER_MIN:
                raise ApiError(429, "rate limit exceeded (%d req/min)" % RATE_PER_MIN)

    def _parts(self):
        path = self.path.split("?", 1)[0].rstrip("/") or "/"
        return [unquote(p) for p in path.split("/") if p]

    def _name(self, parts):
        name = parts[1] if len(parts) > 1 else ""
        if not NAME_RE.match(name):
            raise ApiError(400, "invalid username")
        return name

    def do_GET(self):
        try:
            parts = self._parts()
            if parts == ["health"]:
                return self._health()
            self._auth()
            if not parts:
                return self._version()
            if parts == ["users"]:
                return self._list()
            if len(parts) == 2 and parts[0] == "users":
                return self._get(self._name(parts))
            if parts == ["status"]:
                return self._status()
            if len(parts) == 3 and parts[0] == "users" and parts[2] == "online":
                qs = parse_qs(self.path.split("?", 1)[1] if "?" in self.path else {})
                return self._online(self._name(parts), int((qs.get("minutes") or ["10"])[0]))
            if len(parts) == 3 and parts[0] == "admin" and parts[1] == "revenue":
                qs = parse_qs(self.path.split("?", 1)[1] if "?" in self.path else {})
                if parts[2] == "report":
                    return self._admin_revenue_report(str((qs.get("range") or ["today"])[0]))
                if parts[2] == "list":
                    return self._admin_revenue_list(int((qs.get("n") or ["15"])[0]))
            raise ApiError(404, "not found")
        except ApiError as exc:
            self._send(exc.code, exc.payload)
        except Exception as exc:
            self._send(500, {"error": "internal", "detail": str(exc)})

    def do_POST(self):
        try:
            self._auth()
            parts = self._parts()
            if parts == ["users"]:
                return self._create()
            if len(parts) == 3 and parts[0] == "users":
                name = self._name(parts)
                action = parts[2]
                body = self._body()
                if action == "ban":
                    return self._ban(name, body)
                if action == "unban":
                    return self._unban(name)
                if action == "quota":
                    return self._quota(name, body)
                if action == "extend":
                    return self._extend(name, body)
                if action == "ip":
                    return self._ip(name, body)
                if action == "route":
                    return self._route(name, body)
            if len(parts) == 2 and parts[0] == "admin":
                action = parts[1]
                body = self._body()
                if action == "restart":
                    return self._admin_restart(body)
                if action == "backup":
                    return self._admin_backup()
                if action == "revenue":
                    return self._admin_revenue(body)
            raise ApiError(404, "not found")
        except ApiError as exc:
            self._send(exc.code, exc.payload)
        except Exception as exc:
            self._send(500, {"error": "internal", "detail": str(exc)})

    def do_DELETE(self):
        try:
            self._auth()
            parts = self._parts()
            if len(parts) == 2 and parts[0] == "users":
                return self._delete(self._name(parts))
            raise ApiError(404, "not found")
        except ApiError as exc:
            self._send(exc.code, exc.payload)
        except Exception as exc:
            self._send(500, {"error": "internal", "detail": str(exc)})

    def _version(self):
        self._send(200, {"api_version": API_VERSION, "endpoints": [
            "GET /users", "GET /users/<n>", "GET /users/<n>/online",
            "POST /users", "DELETE /users/<n>",
            "POST /users/<n>/{ban,unban,quota,extend,ip,route}",
            "GET /status", "GET /admin/revenue/{report,list}",
            "POST /admin/{restart,backup,revenue}", "GET /health"]})
    def _health(self):
        try:
            active = subprocess.run([SYSTEMCTL, "is-active", "--quiet", "xray"], timeout=3).returncode == 0
        except Exception:
            active = False
        try:
            valid = subprocess.run(
                [XRAY, "run", "-test", "-config", CONFIG], capture_output=True, timeout=10
            ).returncode == 0
        except Exception:
            valid = False
        self._send(200 if active and valid else 503, {
            "ok": active and valid,
            "xray_active": active,
            "config_valid": valid,
            "time": now(),
        })

    def _list(self):
        qs = parse_qs(self.path.split("?", 1)[1] if "?" in self.path else {})
        q = (qs.get("q") or [""])[0].lower()
        status = (qs.get("status") or [None])[0]
        with Store() as store:
            users = runtime_users(store.tag)
            items = sorted(store.db.items())
            if q:
                items = [(n, u) for n, u in items if q in n.lower()]
            if status:
                items = [(n, u) for n, u in items if u.get("status", "active") == status]
            views = [user_view(n, u, users) for n, u in items]
            self._send(200, {"total": len(views), "users": views})

    def _get(self, name):
        with Store() as store:
            if name not in store.db:
                raise ApiError(404, "user not found", name=name)
            users = runtime_users(store.tag)
            self._send(200, user_view(name, store.db[name], users))

    def _create(self):
        body = self._body()
        name = str(body.get("name") or "")
        if not NAME_RE.match(name):
            raise ApiError(400, "invalid username")
        try:
            quota_gb = int(body.get("quota_gb", 0))
            limit_ip = int(body.get("limit_ip", 0))
            days = int(body.get("days", 0))
        except (TypeError, ValueError):
            raise ApiError(400, "quota_gb/limit_ip/days must be integers")
        if min(quota_gb, limit_ip, days) < 0:
            raise ApiError(400, "negative values are not allowed")
        trial = bool(body.get("trial"))
        route = str(body.get("route") or "cloudflare")
        with Store() as store:
            if name in store.db:
                raise ApiError(409, "user already exists", name=name)
            user_uuid = str(uuid.uuid4())
            add_client(store.inbound, name, user_uuid)
            exp_date = now() + 3600 if trial else (now() + days * 86400 if days else 0)
            store.db[name] = {
                "uuid": user_uuid,
                "limit_gb": quota_gb,
                "limit_ip": limit_ip,
                "used_bytes": 0,
                "exp_date": exp_date,
                "status": "active",
                "created_at": now(),
                "route": route,
            }
            store.save()
            synced = ensure_runtime(store.tag, store.inbound, name, user_uuid)
            view = user_view(name, store.db[name], runtime_users(store.tag))
            if not synced:
                view["runtime_synced"] = False
                self._send(503, dict(view, error="runtime_not_synced"))
                return
            self._send(201, view)

    def _delete(self, name):
        with Store() as store:
            if name not in store.db:
                raise ApiError(404, "user not found", name=name)
            drop_client(store.inbound, name)
            store.db.pop(name)
            store.save()
            synced = ensure_absent(store.tag, name)
            self._send(200, {"deleted": name, "runtime_synced": synced})

    def _ban(self, name, body):
        reason = str(body.get("reason") or "manual")[:120]
        with Store() as store:
            if name not in store.db:
                raise ApiError(404, "user not found", name=name)
            drop_client(store.inbound, name)
            user = store.db[name]
            user["status"] = "banned"
            user["ban_reason"] = reason
            user["banned_at"] = now()
            store.save()
            synced = ensure_absent(store.tag, name)
            self._send(200, {"name": name, "status": "banned", "ban_reason": reason,
                             "runtime_synced": synced})

    def _unban(self, name):
        with Store() as store:
            if name not in store.db:
                raise ApiError(404, "user not found", name=name)
            user = store.db[name]
            if user.get("status") == "active":
                self._send(200, user_view(name, user, runtime_users(store.tag)))
                return
            if not exp_ok(user):
                raise ApiError(409, "account expired; extend first", name=name)
            if not quota_ok(user):
                raise ApiError(409, "quota exhausted; add quota first", name=name)
            user["status"] = "active"
            user.pop("ban_reason", None)
            user.pop("banned_at", None)
            add_client(store.inbound, name, user["uuid"])
            store.save()
            synced = ensure_runtime(store.tag, store.inbound, name, user["uuid"])
            self._send(200, dict(user_view(name, user, runtime_users(store.tag)),
                                 runtime_synced=synced))

    def _quota(self, name, body):
        try:
            add_gb = int(body.get("add_gb", 0))
        except (TypeError, ValueError):
            raise ApiError(400, "add_gb must be an integer")
        if add_gb <= 0:
            raise ApiError(400, "add_gb must be > 0")
        with Store() as store:
            if name not in store.db:
                raise ApiError(404, "user not found", name=name)
            user = store.db[name]
            user["limit_gb"] = user.get("limit_gb", 0) + add_gb
            user.pop("warned_80", None)
            synced = None
            if (user.get("status") == "banned" and user.get("ban_reason") != "manual"
                    and quota_ok(user) and exp_ok(user)):
                user["status"] = "active"
                user.pop("ban_reason", None)
                user.pop("banned_at", None)
                add_client(store.inbound, name, user["uuid"])
                store.save()
                synced = ensure_runtime(store.tag, store.inbound, name, user["uuid"])
            else:
                store.save()
            view = user_view(name, user, runtime_users(store.tag))
            if synced is not None:
                view["runtime_synced"] = synced
            self._send(200, view)

    def _extend(self, name, body):
        try:
            days = int(body.get("days", 0))
        except (TypeError, ValueError):
            raise ApiError(400, "days must be an integer")
        if days <= 0:
            raise ApiError(400, "days must be > 0")
        with Store() as store:
            if name not in store.db:
                raise ApiError(404, "user not found", name=name)
            user = store.db[name]
            exp_date = user.get("exp_date", 0)
            if exp_date == 0:
                pass  # lifetime stays lifetime
            elif exp_date < now():
                user["exp_date"] = now() + days * 86400
            else:
                user["exp_date"] = exp_date + days * 86400
            synced = None
            if user.get("status") == "expired" and exp_ok(user) and quota_ok(user):
                user["status"] = "active"
                add_client(store.inbound, name, user["uuid"])
                store.save()
                synced = ensure_runtime(store.tag, store.inbound, name, user["uuid"])
            else:
                store.save()
            view = user_view(name, user, runtime_users(store.tag))
            if synced is not None:
                view["runtime_synced"] = synced
            self._send(200, view)

    def _ip(self, name, body):
        try:
            limit_ip = int(body.get("limit_ip"))
        except (TypeError, ValueError):
            raise ApiError(400, "limit_ip must be an integer")
        if limit_ip < 0:
            raise ApiError(400, "limit_ip must be >= 0")
        with Store() as store:
            if name not in store.db:
                raise ApiError(404, "user not found", name=name)
            user = store.db[name]
            user["limit_ip"] = limit_ip
            store.save()
            self._send(200, user_view(name, user, runtime_users(store.tag)))

    def _route(self, name, body):
        route = str(body.get("route") or "")
        if route not in ("cloudflare", "cloudfront", "direct"):
            raise ApiError(400, "route must be cloudflare|cloudfront|direct")
        with Store() as store:
            if name not in store.db:
                raise ApiError(404, "user not found", name=name)
            user = store.db[name]
            user["route"] = route
            store.save()
            self._send(200, user_view(name, user, runtime_users(store.tag)))

    def _online(self, name, minutes):
        import collections
        import datetime as _dt
        cut = _dt.datetime.now() - _dt.timedelta(minutes=max(1, minutes))
        seen = collections.Counter()
        last = {}
        try:
            with open(ACCESS_LOG, errors="replace") as f:
                lines = f.readlines()[-8000:]
        except Exception:
            self._send(200, {"name": name, "conns": 0, "last_ip": None})
            return
        for ln in lines:
            if "accepted" not in ln or "email:" not in ln:
                continue
            pp = ln.split()
            try:
                ts = pp[1].split(".")[0]
                dt = _dt.datetime.strptime(pp[0] + " " + ts, "%Y/%m/%d %H:%M:%S")
                if dt < cut:
                    continue
                email = pp[pp.index("email:") + 1]
                if name and email != name:
                    continue
                tok = pp[pp.index("accepted") - 1]
                if tok.startswith(("tcp:", "udp:")):
                    tok = tok.split(":", 1)[1]
                ip = tok.split(":")[0]
                seen[email] += 1
                last[email] = ip
            except Exception:
                pass
        if name:
            self._send(200, {"name": name, "conns": seen.get(name, 0),
                             "last_ip": last.get(name)})
        else:
            self._send(200, {u: {"conns": c, "last_ip": last.get(u, "-")}
                             for u, c in seen.most_common(25)})

    def _admin_revenue(self, body):
        import subprocess as _sp
        user = str(body.get("user") or "")
        pkg = str(body.get("pkg") or "")
        price = int(body.get("price", 0))
        route = str(body.get("route") or "cloudflare")
        kind = str(body.get("kind") or "new")
        if not user or not NAME_RE.match(user):
            raise ApiError(400, "invalid user")
        if kind not in ("new", "renew"):
            raise ApiError(400, "kind must be new|renew")
        cmd = [REVENUE, "add", user, pkg, str(price), route, kind]
        if not os.path.exists(REVENUE):
            raise ApiError(501, "vpn-revenue not installed")
        r = _sp.run(cmd, capture_output=True, text=True, timeout=30)
        self._send(200, {"rc": r.returncode, "output": ((r.stdout or "") + (r.stderr or ""))[-500:]})

    @staticmethod
    def _revenue_cmd(*args):
        import subprocess as _sp
        cmd = [REVENUE] + list(args)
        if not os.path.exists(REVENUE):
            return {"rc": 1, "output": "vpn-revenue not installed"}
        r = _sp.run(cmd, capture_output=True, text=True, timeout=30)
        return {"rc": r.returncode,
                "output": ((r.stdout or "") + (r.stderr or ""))[-1500:]}

    def _admin_revenue_report(self, rng):
        if rng not in ("today", "7d", "30d", "all"):
            raise ApiError(400, "range must be today|7d|30d|all")
        self._send(200, self._revenue_cmd("report", rng))

    def _admin_revenue_list(self, n):
        n = max(1, min(int(n), 50))
        self._send(200, self._revenue_cmd("list", str(n)))

    @staticmethod
    def _proc_mem():
        try:
            with open("/proc/meminfo", encoding="utf-8") as f:
                kb = {}
                for line in f:
                    p = line.split()
                    kb[p[0]] = int(p[1])
            total = kb.get("MemTotal", 0) // 1024
            avail = kb.get("MemAvailable", kb.get("MemFree", 0)) // 1024
            return {"total_mb": total, "available_mb": avail}
        except Exception:
            return {}

    @staticmethod
    def _proc_disk():
        try:
            st = os.statvfs("/")
            total = st.f_blocks * st.f_frsize
            free = st.f_bfree * st.f_frsize
            return {"total_gb": total // 1073741824, "free_gb": free // 1073741824}
        except Exception:
            return {}

    def _status(self):
        def svc(name):
            try:
                return subprocess.run([SYSTEMCTL, "is-active", "--quiet", name],
                                      timeout=3).returncode == 0
            except Exception:
                return False
        with Store() as store:
            self._send(200, {
                "xray_active": svc("xray"),
                "nginx_active": svc("nginx"),
                "users_total": len(store.db),
                "users_by_status": {s: sum(1 for u in store.db.values()
                                           if u.get("status", "active") == s)
                                    for s in ("active", "banned", "expired", "ip_banned")},
                "mem_mb": self._proc_mem(),
                "disk": self._proc_disk(),
                "time": now(),
            })

    def _admin_restart(self, body):
        target = str(body.get("target") or "xray")
        if target not in ("xray", "nginx", "both"):
            raise ApiError(400, "target must be xray|nginx|both")
        out = []
        if target in ("xray", "both"):
            r = subprocess.run([SAFE_RESTART] if os.path.exists(SAFE_RESTART)
                               else [SYSTEMCTL, "restart", "xray"],
                               capture_output=True, text=True, timeout=30)
            out.append("xray=%s" % (r.stdout.strip()[:80] or r.returncode))
        if target in ("nginx", "both"):
            r = subprocess.run([NGINX, "-t"], capture_output=True, text=True, timeout=10)
            ok = r.returncode == 0
            if ok:
                subprocess.run([SYSTEMCTL, "restart", "nginx"], timeout=15)
            out.append("nginx=%s" % ("ok" if ok else "config-invalid"))
        self._send(200, {"restarted": target, "result": out})

    def _admin_backup(self):
        if not os.path.exists(BACKUP):
            raise ApiError(501, "vpn-backup not installed")
        r = subprocess.run([BACKUP], capture_output=True, text=True, timeout=180)
        self._send(200, {"rc": r.returncode, "output": ((r.stdout or "") + (r.stderr or ""))[-1500:]})


def make_server(host, port):
    return ThreadingHTTPServer((host, port), Handler)


def main():
    host, _, port = LISTEN.rpartition(":")
    if not host:
        host = "127.0.0.1"
    if not read_token():
        print("vpn-api: token missing (%s); refusing to start" % TOKEN_FILE, file=sys.stderr)
        return 2
    server = make_server(host, int(port or 9096))
    print("vpn-api listening on %s:%s (config=%s)" % (host, port, CONFIG), file=sys.stderr)
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass
    finally:
        server.server_close()
    return 0


if __name__ == "__main__":
    sys.exit(main())
