"""vpn-menu-bot: kendali VPS via Telegram (long-polling, tombol menu + dialog).

Config: /root/.vpn-menu-bot
    BOT_TOKEN=123:ABC
    ADMIN_IDS=1491946180,987654

Allowlist: hanya chat_id dalam ADMIN_IDS dilayani. Chat lain diabaikan total.
Semua aksi lewat tombol (reply keyboard). Tidak perlu hafal perintah teks.
Aksi memanggil: vpn-user (list/add/del/trial/url), vpn-backup, systemctl, xray-safe-restart.
"""
import json
import os
import re as _re
import subprocess
import threading
import time
import urllib.request

CFG = "/root/.vpn-menu-bot"
API = "https://api.telegram.org/bot{token}/{method}"
STATE = {}          # chat_id -> {"step":..., ...}
UPTIME = time.time()

DEFAULT_ADMIN = 1491946180



ANSI = _re.compile(r"\x1b\[[0-9;]*m")

ANSI_STRIP = _re.compile(r"\x1b\[[0-9;]*m")


def read_db():
    try:
        with open("/etc/xray/usage.json") as f:
            return json.load(f)
    except Exception:
        return {}


def read_domain():
    try:
        return open("/root/.vpn-domain").read().strip()
    except Exception:
        return ""


_cur_chat = [None]   # chat aktif (diisi saat kirim kartu)


def gen_account(name, extra=""):
    """Kartu akun. URL mengikuti jalur akun (cloudflare/cloudfront)."""
    db = read_db()
    d = db.get(name)
    if not d or not d.get("uuid"):
        return ("(user tidak ditemukan)", None)
    host = read_domain() or "unknown"
    uuid = d["uuid"]
    exp = d.get("exp_date", 0)
    import datetime as _dt
    exps = _dt.datetime.fromtimestamp(exp).strftime("%d-%b-%Y %H:%M") if exp else "Lifetime"
    status = d.get("status", "active").upper()
    limit = d.get("limit_gb", 0)
    quota = "%d GB" % limit if limit else "Unlimited"
    ip = d.get("limit_ip", 0)
    ips = "%d IP" % ip if ip else "Unlimited"
    cfg = _read_cfg_ports()
    route = route_of(name)
    rlabel = {"cloudflare": "Cloudflare", "cloudfront": "CloudFront"}[route]

    box_top = "\u256d" + "\u2501" * 23 + "\u256e"
    box_bot = "\u2570" + "\u2501" * 23 + "\u256f"
    line_mid = "\u2501" * 19
    lines = [
        box_top,
        "      ᴠʟᴇꜱꜱ ᴀᴄᴄᴏᴜɴᴛ",
        box_bot,
        "",
        "┌〔 🔑 ᴀᴄᴄᴏᴜɴᴛ ɪɴꜰᴏ 〕",
        "├ 👤 ᴜꜱᴇʀɴᴀᴍᴇ : " + name,
        "├ 🛤 ᴊᴀʟᴜʀ     : " + rlabel,
        "├ 🔑 ᴜᴜɪᴅ      : " + uuid,
        "├ ⏳ ᴇxᴘɪʀᴇᴅ   : " + exps,
        "├ 📦 Qᴜᴏᴛᴀ     : " + quota,
        "├ 📱 ɪᴘ ʟɪᴍɪᴛ  : " + ips,
        "└ 📶 ꜱᴛᴀᴛᴜꜱ    : " + status,
        "",
        "┌〔 🖥 ꜱᴇʀᴠᴇʀ 〕",
        "├ 🌐 ᴅᴏᴍᴀɪɴ : " + host,
        "└ " + line_mid,
        "",
    ]
    text = "\n".join(lines)

    urls = build_urls(name)
    if not urls:
        text += "\n⚠️ Link belum tersedia — domain jalur %s belum diset." % rlabel

    inline = {"inline_keyboard": [
        [{"text": "📋 Copy " + lbl, "copy_text": {"text": u}}] for u, lbl in urls]}
    if urls:
        inline["inline_keyboard"].append(
            [{"text": "🔳 QR " + lbl, "callback_data": "qr:%d" % i}
             for i, (u, lbl) in enumerate(urls)])
    inline["inline_keyboard"].append(
        [{"text": "\U0001F4AC Pesan Siap Kirim", "callback_data": "tpl:%s" % name}])

    if urls:
        text += "\n".join("🔗 %s:\n<code>%s</code>" % (lbl, u) for u, lbl in urls)

    if extra:
        text += "\n\n" + extra
    try:
        _store = read_cfg_json().get("store") or "JhopanStore"
    except Exception:
        _store = "JhopanStore"
    text += "\n━━━━━━━━━━━━━━━━━━\n🛍 <b>Store: %s</b>" % _store
    try:
        LAST_URLS[_cur_chat[0]] = list(urls)
    except Exception:
        pass
    return text, inline



def send_qr(chat, url, label="QR"):
    """Render QR via qrencode lalu kirim sebagai foto (multipart, stdlib saja)."""
    import os as _os, subprocess as _sp, tempfile as _tf, uuid as _uu
    png = _os.path.join(_tf.gettempdir(), "qr_%s.png" % _uu.uuid4().hex[:8])
    try:
        try:
            r = _sp.run(["qrencode", "-o", png, "-s", "8", "-m", "2", url],
                        capture_output=True, timeout=15)
        except FileNotFoundError:
            send(chat, "⚠️ <b>qrencode belum terpasang</b> di server.\n"
                       "Pasang: <code>apt install -y qrencode</code>\n"
                       "Sementara pakai tombol Copy URL di atas.", markdown=True)
            return
        if r.returncode != 0 or not _os.path.exists(png):
            send(chat, "⚠️ Gagal membuat QR. Pakai tombol Copy URL.")
            return
        boundary = "----vpnqr" + _uu.uuid4().hex
        with open(png, "rb") as f:
            data = f.read()
        parts = []
        def field(name, value):
            parts.append(("--%s\r\nContent-Disposition: form-data; name=\"%s\"\r\n\r\n%s\r\n"
                          % (boundary, name, value)).encode())
        field("chat_id", str(chat))
        field("caption", "%s" % label)
        parts.append(("--%s\r\nContent-Disposition: form-data; name=\"photo\"; filename=\"qr.png\"\r\n"
                      "Content-Type: image/png\r\n\r\n" % boundary).encode())
        parts.append(data)
        parts.append(("\r\n--%s--\r\n" % boundary).encode())
        body = b"".join(parts)
        req = urllib.request.Request(
            API.format(token=TOKEN, method="sendPhoto"), data=body,
            headers={"Content-Type": "multipart/form-data; boundary=" + boundary})
        urllib.request.urlopen(req, timeout=30).read()
    except Exception as e:
        send(chat, "⚠️ Gagal kirim QR: %s" % e)
    finally:
        try:
            _os.remove(png)
        except Exception:
            pass


def read_cloudfront():
    try:
        return open("/usr/local/etc/xray/cloudfront.conf").read().strip()
    except Exception:
        return ""


def _read_cfg_ports():
    """Baca port TLS/HTTP + path dari config xray + nginx (fallback aman)."""
    out = {"tls": "443", "http": "80,8080", "path": "/vless",
           "pathq": "%2Fvless", "http_ports": []}
    try:
        c = json.load(open("/usr/local/etc/xray/config.json"))
        for ib in c["inbounds"]:
            if ib.get("protocol") == "vless":
                out["tls"] = str(ib.get("port", 443))
                ws = ib.get("streamSettings", {}).get("wsSettings", {})
                pth = ws.get("path", "/vless")
                out["path"] = pth
                out["pathq"] = pth.replace("/", "%2F")
        try:
            ng = open("/etc/nginx/sites-enabled/vpn").read()
            ports = sorted(set(re.findall(r"listen\s+([0-9]+)", ng)))
            hts = [x for x in ports if x != "443"]
            if hts:
                out["http"] = ",".join(hts)
                out["http_ports"] = [x for x in hts if x in ("8080", "2086", "8880")]
        except Exception:
            pass
    except Exception:
        pass
    return out

def users_fast():
    return sorted(read_db().keys())
def load_cfg():
    cfg = {}
    try:
        with open(CFG) as f:
            for line in f:
                line = line.strip()
                if "=" in line and not line.startswith("#"):
                    k, v = line.split("=", 1)
                    cfg[k.strip()] = v.strip().strip('"').strip("'")
    except Exception:
        pass
    return cfg


TOKEN = ""
ADMINS = set()
SERVERS_FILE = ""


def reload_cfg():
    global TOKEN, ADMINS, SERVERS_FILE
    c = load_cfg()
    TOKEN = c.get("BOT_TOKEN", "")
    raw = c.get("ADMIN_IDS", str(DEFAULT_ADMIN))
    ADMINS = set()
    for x in raw.replace(" ", "").split(","):
        if x.lstrip("-").isdigit():
            ADMINS.add(int(x))
    if not ADMINS:
        ADMINS = {DEFAULT_ADMIN}
    SERVERS_FILE = c.get("SERVERS_FILE") or "/root/.vpn-servers.json"


# ── multi-server registry: satu bot kendali banyak VPS via API key ────────
# SERVERS_FILE = JSON list [{"label","base","key"}]. base = endpoint vpn-api
# yang di-ekspos tiap VPS (Cloudflare Tunnel / reverse proxy ke 127.0.0.1:9096).
# Kosong -> semua operasi tetap LOKAL (perilaku lama, tanpa regresi).

def load_servers():
    try:
        with open(SERVERS_FILE, encoding="utf-8") as f:
            data = json.load(f)
        if isinstance(data, list):
            return [s for s in data
                    if isinstance(s, dict) and s.get("base") and s.get("key")]
    except Exception:
        pass
    return []


def save_servers(lst):
    tmp = SERVERS_FILE + ".tmp"
    with open(tmp, "w", encoding="utf-8") as f:
        json.dump(lst, f, indent=2)
    os.replace(tmp, SERVERS_FILE)
    try:
        os.chmod(SERVERS_FILE, 0o600)
    except Exception:
        pass


def api(server, method, path, body=None, timeout=30):
    """Panggil vpn-api di server remote. Return (http_code, json_or_dict)."""
    url = server["base"].rstrip("/") + path
    data = None
    headers = {"Authorization": "Bearer " + server.get("key", "")}
    if body is not None:
        data = json.dumps(body).encode()
        headers["Content-Type"] = "application/json"
    import urllib.request, urllib.error
    req = urllib.request.Request(url, data=data, headers=headers, method=method)
    try:
        with urllib.request.urlopen(req, timeout=timeout) as r:
            raw = r.read().decode("utf-8", "replace")
            return r.status, (json.loads(raw) if raw else None)
    except urllib.error.HTTPError as e:
        raw = e.read().decode("utf-8", "replace")
        return e.code, (json.loads(raw) if raw else {"error": "HTTP %d" % e.code})
    except Exception as e:
        return 0, {"error": str(e)[:200]}


# thread-local: chat aktif (untuk akses data per-server tanpa param)
import threading as _threading
_TL = _threading.local()


_SRV_CACHE = {}   # base -> (ts, online, api_version); valid 30 detik


def srv_info(srv):
    """(online, api_version atau None). None version = API lama v1."""
    key = srv.get("base", "")
    hit = _SRV_CACHE.get(key)
    ts = time.time()
    if hit and ts - hit[0] < 30:
        return hit[1], hit[2]
    code, _ = api(srv, "GET", "/health", timeout=10)
    ok = code in (200, 503)
    ver = None
    if ok:
        c2, b2 = api(srv, "GET", "/", timeout=10)
        if c2 == 200 and isinstance(b2, dict):
            ver = b2.get("api_version")
    _SRV_CACHE[key] = (ts, ok, ver)
    return ok, ver


def srv_tag(srv):
    ok, ver = srv_info(srv)
    t = "[%s]" % srv.get("label", "?")
    t += (" v%s" % ver) if ver else " v?"
    t += " (offline)" if not ok else ""
    return t


def v2_hint(code, out):
    """404 di server v1 -> pesan upgrade, bukan error mentah."""
    e = (out or {}).get("error", code) if isinstance(out, dict) else code
    if code == 404:
        e = "%s — API server lama (v1); jalankan installer terbaru di VPS itu" % e
    return e

def cur_server(chat=None):
    """Server aktif untuk chat ini; None = mode lokal."""
    chat = getattr(_TL, "chat", chat)
    reg = load_servers()
    if not reg:
        return None
    label = STATE.get(chat, {}).get("server")
    for s in reg:
        if s.get("label") == label:
            return s
    return reg[0]


_conn = [None, 0]  # [http.client.HTTPSConnection, created_at]

def _get_conn():
    import http.client
    now = time.time()
    c, created = _conn
    if c is None or now - created > 55:
        try:
            c.close()
        except Exception:
            pass
        c = http.client.HTTPSConnection("api.telegram.org", timeout=40)
        _conn[0] = c
        _conn[1] = now
    return c


def call(method, payload):
    if not TOKEN:
        return None
    body = json.dumps(payload)
    for attempt in (1, 2):
        try:
            c = _get_conn()
            c.request("POST", "/bot%s/%s" % (TOKEN, method), body=body,
                      headers={"Content-Type": "application/json"})
            resp = c.getresponse()
            data = resp.read()
            return json.loads(data.decode())
        except Exception:
            _conn[0] = None
            if attempt == 2:
                return None


def send(chat, text, kb=None, markdown=False, inline=None):
    p = {"chat_id": chat, "text": text, "disable_web_page_preview": True}
    if markdown:
        p["parse_mode"] = "HTML"
    if inline is not None:
        p["reply_markup"] = inline
    elif kb is not None:
        p["reply_markup"] = {"keyboard": kb, "resize_keyboard": True}
    return call("sendMessage", p)


def run(cmd, timeout=60):
    try:
        r = subprocess.run(cmd, shell=True, capture_output=True, text=True,
                           timeout=timeout)
        out = (r.stdout or "") + (r.stderr or "")
        return out.strip()[-3500:] or "(kosong)"
    except subprocess.TimeoutExpired:
        return "(timeout: proses >%ds)" % timeout
    except Exception as e:
        return "ERROR: %s" % e


# ── menu ──────────────────────────────────────────────────────────────────────

KB_MAIN = [
    ["📋 Daftar Akun", "➕ Buat Akun"],
    ["⏳ Hampir Habis", "♻️ Perpanjang"],
    ["🔍 Cari Akun", "🎁 Trial 1 Jam"],
    ["✏️ Edit Akun", "🗑 Hapus Akun"],
    ["📈 Laporan", "🔗 Lihat URL"],
    ["📊 Status Server", "🌐 Online"],
    ["⚙️ Pengaturan", "💾 Backup Sekarang"],
    ["🔄 Restart Xray", "🌐 Restart Nginx"],
    ["❌ Tutup Menu"],
]

KB_CANCEL = [["❌ Batal"]]

LB = "\u2063"  # invisible spacer untuk tombol back

# KB utama: baris manajemen server hanya kalau registry tidak kosong
KB_EXTRA = [
    ["🖥 Pilih Server", "➕ Tambah Server", "🗑 Hapus Server"],
]


def main_kb():
    return KB_MAIN + KB_EXTRA if load_servers() else KB_MAIN


# ── data layer: lokal vs remote (per-server via API key) ─────────────────

def remote_users():
    """List user_view dari server remote (None saat lokal)."""
    srv = cur_server()
    if not srv:
        return None
    code, body = api(srv, "GET", "/users", timeout=30)
    if code != 200:
        return []
    return (body or {}).get("users", [])


def remote_usernames():
    srv = cur_server()
    if not srv:
        return usernames()
    names = [u.get("name") for u in remote_users() if u.get("name")]
    return sorted(names) or usernames()


def remote_gen_account(name, extra=""):
    """Kartu akun dari API remote (termasuk URL/JSON/YAML/QR + jalur)."""
    srv = cur_server()
    if not srv:
        return gen_account(name, extra)
    code, body = api(srv, "GET", "/users/" + name, timeout=30)
    if code != 200 or not body:
        return ("(gagal ambil %s dari %s: %s)" % (name, srv["label"], (body or {}).get("error", code)), None)
    d = body
    import datetime as _dt
    uuid = d.get("uuid", "")
    exp = d.get("exp_date", 0)
    exps = _dt.datetime.fromtimestamp(exp).strftime("%d-%b-%Y %H:%M") if exp else "Lifetime"
    status = d.get("status", "active").upper()
    limit = d.get("limit_gb", 0)
    quota = "%d GB" % limit if limit else "Unlimited"
    ip = d.get("limit_ip", 0)
    ips = "%d IP" % ip if ip else "Unlimited"
    route = {"cloudfront": "CloudFront"}.get(d.get("route", "cloudflare"), "Cloudflare")
    lines = [
        "┌〔 🖥 <b>%s</b> 〕" % srv["label"],
        "├ 👤 ᴜꜱᴇʀɴᴀᴍᴇ : " + name,
        "├ 🛤 ᴊᴀʟᴜʀ     : " + route,
        "├ 🔑 ᴜᴜɪᴅ      : " + uuid,
        "├ ⏳ ᴇxᴘɪʀᴇᴅ   : " + exps,
        "├ 📦 Qᴜᴏᴛᴀ     : " + quota,
        "├ 📱 ɪᴘ ʟɪᴍɪᴛ  : " + ips,
        "└ 📶 ꜱᴛᴀᴛᴜꜱ    : " + status,
        "",
    ]
    text = "\n".join(lines)
    urls = d.get("urls", {}) or {}
    cfgs = d.get("configs", {}) or {}
    inline = {"inline_keyboard": []}
    for lbl, u in urls.items():
        inline["inline_keyboard"].append([{"text": "📋 Copy " + lbl, "copy_text": {"text": u}}])
    if urls:
        text += "\n".join("🔗 %s:\n<code>%s</code>" % (lbl, u) for lbl, u in urls.items())
    # JSON / YAML per jalur utama
    pk = "direct" if "direct" in cfgs else ("cloudfront" if "cloudfront" in cfgs else None)
    if pk and cfgs.get(pk):
        c = cfgs[pk]
        if c.get("json"):
            inline["inline_keyboard"].append([{"text": "📋 JSON", "copy_text": {"text": json.dumps(c["json"], indent=2)}}])
        if c.get("yaml"):
            inline["inline_keyboard"].append([{"text": "📋 YAML", "copy_text": {"text": c["yaml"]}}])
    if d.get("qr"):
        qr = d["qr"]
        if qr.startswith("iVBOR") or qr.startswith("iV0"):
            inline["inline_keyboard"].append([{"text": "▣ QR (base64)", "copy_text": {"text": qr}}])
        else:
            text += "\n%s" % qr
    if extra:
        text += "\n\n" + extra
    text += "\n━━━━━━━━━━━━━━━━━━\n🛍 <b>Store: JhopanStore</b>"
    return text, inline


def remote_status_text():
    srv = cur_server()
    if not srv:
        return status_text()
    code, body = api(srv, "GET", "/status", timeout=25)
    if code != 200 or not body:
        return "status %s gagal: %s" % (srv["label"], (body or {}).get("error", code))
    lines = ["xray: %s" % ("active" if body.get("xray_active") else "inactive"),
             "nginx: %s" % ("active" if body.get("nginx_active") else "inactive")]
    m = body.get("mem_mb") or {}
    if m:
        lines.append("RAM: %s/%s MB" % (m.get("total_mb", "?"), m.get("available_mb", "?")))
    dk = body.get("disk") or {}
    if dk:
        lines.append("Disk: %s/%s GB (free)" % (dk.get("free_gb", "?"), dk.get("total_gb", "?")))
    ub = body.get("users_by_status") or {}
    lines.append("Users: %d (total) — active %s · banned %s · expired %s"
                 % (body.get("users_total", 0), ub.get("active", 0), ub.get("banned", 0), ub.get("expired", 0)))
    lines.append("Server: %s" % srv["label"])
    up_min = int((time.time() - UPTIME) / 60)
    lines.append("Bot up: %d menit" % up_min)
    return "\n".join(lines)


def remote_near_limit(min_pct=80):
    srv = cur_server()
    if not srv:
        return near_limit(min_pct)
    out = []
    for d in remote_users():
        lim = d.get("limit_gb", 0) or 0
        if not lim:
            continue
        used = gb_of(d.get("used_bytes", 0))
        pct = used / float(lim) * 100.0
        if pct >= min_pct:
            out.append((pct, d.get("name"), used, lim, d))
    out.sort(reverse=True)
    return out


def remote_report_text():
    srv = cur_server()
    if not srv:
        return report_text()
    users = remote_users()
    total = len(users)
    active = banned = expired = 0
    used_gb = 0.0
    baru = 0
    today0 = time.time() - 86400
    top = []
    for d in users:
        st = d.get("status", "active")
        exp = d.get("exp_date", 0) or 0
        if st == "banned" or (exp and exp < time.time()):
            banned += 1
            expired += 1
        else:
            active += 1
        used = gb_of(d.get("used_bytes", 0))
        used_gb += used
        top.append((used, d.get("name")))
        if (d.get("created_at", 0) or 0) >= today0:
            baru += 1
    top.sort(reverse=True)
    near = len(remote_near_limit(80))
    lines = [
        "📈 <b>Laporan — 🖥 %s</b>" % srv["label"],
        "<pre>",
        "Total akun   : %d" % total,
        "Aktif        : %d" % active,
        "Banned       : %d" % banned,
        "Hampir habis : %d" % near,
        "Akun baru    : %d (24 jam)" % baru,
        "Pemakaian    : %.1f GB" % used_gb,
        "</pre>",
    ]
    if top:
        lines.append("<b>Top 5 pemakai</b>")
        lines.append("<pre>%s</pre>" % "\n".join("%-12s %6.1f GB" % (str(u)[:12], x) for x, u in top[:5]))
    # revenue (dari server tsb via API)
    code, body = api(srv, "GET", "/admin/revenue/report?range=today", timeout=30)
    rev = (body or {}).get("output") if body else None
    if rev:
        lines.append("<b>Pendapatan hari ini</b>")
        lines.append("<pre>%s</pre>" % rev[:800])
    return "\n".join(lines)


def remote_online(minutes=10):
    srv = cur_server()
    if not srv:
        return online_now(minutes)
    code, body = api(srv, "GET", "/users/online?minutes=%d" % minutes, timeout=25)
    if code != 200:
        return []
    out = []
    for u, d in sorted((body or {}).items()):
        if isinstance(d, dict):
            out.append((u, d.get("conns", 0), d.get("last_ip", "-")))
    return out


def remote_revenue_report(rng="today"):
    srv = cur_server()
    if not srv:
        return revenue_report(rng)
    code, body = api(srv, "GET", "/admin/revenue/report?range=%s" % rng, timeout=30)
    return ((body or {}).get("output") or "(tidak tersedia)") if body else "(gagal: %s)" % code


def remote_revenue_list(n=15):
    srv = cur_server()
    if not srv:
        return revenue_list(n)
    code, body = api(srv, "GET", "/admin/revenue/list?n=%d" % n, timeout=30)
    return ((body or {}).get("output") or "(belum ada)") if body else "(gagal: %s)" % code


def remote_apply_pkg(name, pk):
    srv = cur_server()
    if not srv:
        return apply_pkg(name, pk)
    code, body = api(srv, "POST", "/users", {
        "name": name, "quota_gb": int(pk.get("gb", 0)), "limit_ip": int(pk.get("ip", 0)),
        "days": int(pk.get("days", 0)), "route": pk.get("route", "cloudflare")}, timeout=90)
    if code in (200, 201) or (body and body.get("name") == name):
        remote_log_revenue(name, pk.get("name", ""), int(pk.get("price", 0)),
                           pk.get("route", "cloudflare"), "new")
    return rem_err(code, body)


def remote_extend_pkg(name, pk):
    srv = cur_server()
    if not srv:
        return extend_pkg(name, pk)
    body = {}
    if pk.get("gb"):
        code, body = api(srv, "POST", "/users/%s/quota" % name, {"add_gb": int(pk["gb"])}, timeout=60)
    if pk.get("days"):
        code2, body2 = api(srv, "POST", "/users/%s/extend" % name, {"days": int(pk["days"])}, timeout=60)
        body = body2
    remote_log_revenue(name, pk.get("name", ""), int(pk.get("price", 0)),
                       pk.get("route", "cloudflare"), "renew")
    return body.get("error") if isinstance(body, dict) and body.get("error") else None


def remote_log_revenue(user, pkg, price, route, kind="new"):
    srv = cur_server()
    if not srv:
        return log_revenue(user, pkg, price, route, kind)
    api(srv, "POST", "/admin/revenue",
        {"user": user, "pkg": pkg, "price": price, "route": route, "kind": kind}, timeout=30)


def rem_err(code, out, ok=(200, 201)):
    """None kalau sukses; kalau gagal, pesan 404 diberi hint upgrade (v1 server)."""
    if code in ok:
        return None
    return v2_hint(code, out)


def remote_read_db():
    """view per user sebagai dict name->view (padanan read_db saat remote)."""
    srv = cur_server()
    if not srv:
        return read_db()
    users = remote_users()
    return {u.get("name"): u for u in users if u.get("name")}


def remote_add(name, quota, ip, days, route, trial=False):
    srv = cur_server()
    if not srv:
        run("/usr/local/bin/vpn-user add %s %s %s %s %s %s 2>&1"
            % (name, quota, ip, days, "true" if trial else "false", route), timeout=90)
        return None
    body = {"name": name, "quota_gb": int(quota), "limit_ip": int(ip), "days": int(days),
            "route": route}
    if trial:
        body["trial"] = True
    code, resp = api(srv, "POST", "/users", body, timeout=90)
    return rem_err(code, resp)


def remote_edit(name, add_gb, add_days, set_ip=""):
    srv = cur_server()
    if not srv:
        args = "%s %s %s" % (name, add_gb, add_days)
        if set_ip:
            args += " %s" % set_ip
        run("/usr/local/bin/vpn-user edit %s 2>&1" % args, timeout=60)
        return None
    out, code = None, 200
    if int(add_gb or 0):
        code, out = api(srv, "POST", "/users/%s/quota" % name, {"add_gb": int(add_gb)}, timeout=60)
        err = rem_err(code, out, ok=(200,))
        if err:
            return err
    if int(add_days or 0):
        code, out = api(srv, "POST", "/users/%s/extend" % name, {"days": int(add_days)}, timeout=60)
        err = rem_err(code, out, ok=(200,))
        if err:
            return err
    if set_ip:
        code, out = api(srv, "POST", "/users/%s/ip" % name, {"limit_ip": int(set_ip)}, timeout=60)
        err = rem_err(code, out, ok=(200,))
        if err:
            return err
    return None


def remote_delete(name):
    srv = cur_server()
    if not srv:
        run("/usr/local/bin/vpn-user delete %s 2>&1" % name, timeout=60)
        return None
    code, out = api(srv, "DELETE", "/users/" + name, timeout=60)
    return rem_err(code, out, ok=(200,))


def remote_unban(name):
    srv = cur_server()
    if not srv:
        run("/usr/local/bin/vpn-user edit %s 0 0 2>&1" % name, timeout=60)
        return None
    code, out = api(srv, "POST", "/users/%s/unban" % name, timeout=60)
    return rem_err(code, out, ok=(200,))


def remote_trial():
    srv = cur_server()
    if not srv:
        run("/usr/local/bin/vpn-user trial 2>&1 || /usr/local/bin/vpn-user add trial-%s 1 2 0.04 2>&1"
            % int(time.time() % 10000), timeout=90)
        return None
    tname = "trial-%s" % int(time.time() % 10000)
    code, out = api(srv, "POST", "/users", {"name": tname, "trial": True}, timeout=90)
    return rem_err(code, out)


def remote_set_route(name, route):
    srv = cur_server()
    if not srv:
        try:
            db = read_db()
            db.setdefault(name, {})["route"] = route
            import os as _os
            tmp = "/etc/xray/usage.json.tmp"
            with open(tmp, "w") as f:
                json.dump(db, f, indent=2)
            _os.replace(tmp, "/etc/xray/usage.json")
        except Exception as e:
            return "gagal: %s" % e
        return None
    code, out = api(srv, "POST", "/users/%s/route" % name, {"route": route}, timeout=60)
    return rem_err(code, out, ok=(200,))

def users_list():
    out = run("/usr/local/bin/vpn-user list 2>/dev/null", timeout=30)
    if "tidak ada" in out or not out:
        out = run("python3 - <<'PY'\n"
                  "import json\n"
                  "try:\n"
                  "    db=json.load(open('/etc/xray/usage.json'))\n"
                  "    for u,d in sorted(db.items()):\n"
                  "        print(u, d.get('status'), d.get('limit_gb'))\n"
                  "except Exception as e:\n"
                  "    print('(db kosong)')\nPY", timeout=30)
    return out


def usernames():
    return users_fast()


def status_text():
    lines = []
    for svc in ("xray", "nginx"):
        lines.append("%s: %s" % (svc, run("systemctl is-active %s" % svc, timeout=15)))
    lines.append(run("uptime -p 2>/dev/null", timeout=15))
    lines.append(run("free -m | awk 'NR==2{print \"RAM: \"$3\"/\"$2\" MB\"}'", timeout=15))
    lines.append(run("df -h / | awk 'NR==2{print \"Disk: \"$3\"/\"$2\" (\"$5\")\"}'", timeout=15))
    lines.append("Users: %d" % len(usernames()))
    up_min = int((time.time() - UPTIME) / 60)
    lines.append("Bot up: %d menit" % up_min)
    return "\n".join(lines)


def gb_of(n):
    """byte -> GB (float)."""
    try:
        return float(n or 0) / 1073741824.0
    except Exception:
        return 0.0


def quota_cells(d):
    """Return (pakai, kuota, sisa) sebagai string siap tabel."""
    lim = d.get("limit_gb", 0) or 0
    used = gb_of(d.get("used_bytes", 0))
    if not lim:
        return ("%.1f GB" % used, "\u221e", "\u221e")
    left = lim - used
    if left <= 0:
        return ("%.1f GB" % used, "%d GB" % lim, "HABIS")
    return ("%.1f GB" % used, "%d GB" % lim, "%.1f GB" % left)


def exp_cell(d):
    import datetime as _dt
    exp = d.get("exp_date", 0) or 0
    if not exp:
        return "\u221e"
    left = int((exp - time.time()) / 86400)
    tag = _dt.datetime.fromtimestamp(exp).strftime("%d-%b")
    if left < 0:
        return "HABIS"
    return "%s (%dd)" % (tag, left)


def near_limit(min_pct=80):
    """Daftar user yang pemakaiannya >= min_pct% dari kuota."""
    db = read_db()
    out = []
    for u, d in db.items():
        lim = d.get("limit_gb", 0) or 0
        if not lim:
            continue
        used = gb_of(d.get("used_bytes", 0))
        pct = used / float(lim) * 100.0
        if pct >= min_pct:
            out.append((pct, u, used, lim, d))
    out.sort(reverse=True)
    return out


def read_cfproxy():
    try:
        return open("/etc/xray/cfproxy.conf").read().strip()
    except Exception:
        return ""


def route_of(name):
    """Jalur akun. 'direct' dianggap cloudflare (nama lama)."""
    d = read_db().get(name) or {}
    r = (d.get("route") or "cloudflare").lower()
    if r in ("direct", "cf", "cloudflare"):
        return "cloudflare"
    if r in ("cloudfront", "cfront"):
        return "cloudfront"
    return "cloudflare"


def build_urls(name):
    """URL sesuai jalur akun: cloudflare / cloudfront."""
    db = read_db()
    d = db.get(name) or {}
    uuid = d.get("uuid")
    if not uuid:
        return []
    host = read_domain() or "unknown"
    cfg = _read_cfg_ports()
    route = route_of(name)
    out = []

    def mk(h, port, sec, label, pathq=None):
        pq = pathq or cfg["pathq"]
        if sec == "tls":
            q = ("encryption=none&security=tls&sni=%s&type=ws&host=%s&path=%s"
                 % (h, host, pq))
        else:
            q = "path=%s&security=none&host=%s&type=ws" % (pq, host)
        return ("vless://%s@%s:%s?%s#%s" % (uuid, h, port, q, name), label)

    if route == "cloudfront":
        cf = read_cloudfront()
        if cf:
            out.append(mk(cf, "443", "tls", "CloudFront"))
        return out

    # cloudflare (jalur utama / direct domain)
    out.append(mk(host, cfg["tls"] or "443", "tls", "TLS %s" % (cfg["tls"] or "443")))
    for prt in (cfg["http"] or "80").split(","):
        prt = prt.strip()
        if prt:
            out.append(mk(host, prt, "http", "HTTP %s" % prt))
    cfw = read_cfproxy()
    if cfw and cfw != host:
        out.append(mk(cfw, "443", "tls", "Cloudflare Proxy"))
    return out


def build_template(name):
    """Teks siap kirim/forward ke pelanggan (semua URL: TLS + HTTP)."""
    db = read_db()
    d = db.get(name)
    if not d:
        return "(akun tidak ditemukan)"
    cfg = _read_cfg_ports()
    host = read_domain() or "unknown"
    lim = d.get("limit_gb", 0) or 0
    ip = d.get("limit_ip", 0) or 0
    exp = d.get("exp_date", 0) or 0
    import datetime as _dt
    exps = _dt.datetime.fromtimestamp(exp).strftime("%d-%b-%Y") if exp else "tanpa batas"
    q = ("%d GB" % lim) if lim else "Unlimited"
    p = ("%d perangkat" % ip) if ip else "tanpa batas"

    route = route_of(name)
    rlabel = {"cloudflare": "Cloudflare", "cloudfront": "CloudFront"}[route]
    urls = build_urls(name)
    if urls:
        blocks = []
        for u, lbl in urls:
            blocks.append("%s:\n%s" % (lbl, u))
        link_txt = "\n\n".join(blocks)
    else:
        link_txt = "(link belum tersedia — hubungi admin)"

    return (
        "Halo kak \U0001F44B\n"
        "Akun VPN sudah aktif ya.\n"
        "\n"
        "\U0001F464 Username  : %s\n"
        "\U0001F6E4 Jalur     : %s\n"
        "\U0001F4E6 Kuota     : %s\n"
        "\U0001F4F1 Perangkat : %s\n"
        "\u23F3 Aktif s/d : %s\n"
        "\n"
        "\U0001F517 Link akun (pilih salah satu):\n"
        "\n"
        "%s\n"
        "\n"
        "Kalau ada kendala, chat saya ya \U0001F64F"
    ) % (name, rlabel, q, p, exps, link_txt)


PKG_FILE = "/etc/xray/botpackages.json"
DEFAULT_PKGS = [
    {"name": "Unli 30H", "days": 30, "gb": 0, "ip": 3, "price": 5000, "route": "cloudflare"},
    {"name": "Unli 7H", "days": 7, "gb": 0, "ip": 3, "price": 3000, "route": "cloudflare"},
    {"name": "CF 22GB", "days": 7, "gb": 22, "ip": 3, "price": 3000, "route": "cloudfront"},
]


def rupiah(n):
    try:
        n = int(n)
    except Exception:
        return "Rp0"
    return "Rp" + "{:,}".format(n).replace(",", ".")


def read_cfg_json():
    """Pengaturan bot (nama toko + paket)."""
    try:
        with open(PKG_FILE) as f:
            d = json.load(f)
    except Exception:
        d = {}
    if "packages" not in d or not d["packages"]:
        d["packages"] = [dict(x) for x in DEFAULT_PKGS]
    d.setdefault("store", "JhopanStore")
    return d


def save_cfg_json(d):
    try:
        os.makedirs(os.path.dirname(PKG_FILE) or "/etc/xray", exist_ok=True)
        tmp = PKG_FILE + ".tmp"
        with open(tmp, "w") as f:
            json.dump(d, f, indent=2)
        os.replace(tmp, PKG_FILE)
        return True
    except Exception:
        return False


def pkg_kb(prefix, route=None):
    """Keyboard pilihan paket (bisa difilter per jalur)."""
    d = read_cfg_json()
    rows, row = [], []
    for pk in d["packages"]:
        pr = (pk.get("route") or "cloudflare").lower()
        if route and pr != route:
            continue
        row.append("%s %s" % (prefix, pk["name"]))
        if len(row) == 2:
            rows.append(row); row = []
    if row:
        rows.append(row)
    rows.append(["\u270f\ufe0f Custom", "\u274c Batal"])
    return rows


def pkgs_of(route):
    d = read_cfg_json()
    return [p for p in d["packages"] if (p.get("route") or "cloudflare").lower() == route]


def find_pkg(label, route=None):
    d = read_cfg_json()
    for p in d["packages"]:
        if p["name"] in label:
            if route and (p.get("route") or "cloudflare").lower() != route:
                continue
            return p
    return None


def apply_pkg(name, pk):
    """Buat akun pakai paket (ikut jalur paket)."""
    route = (pk.get("route") or "cloudflare").lower()
    out = run("/usr/local/bin/vpn-user add %s %s %s %s false %s 2>&1"
              % (name, pk.get("gb", 0), pk.get("ip", 0), pk.get("days", 0), route), timeout=90)
    return out


def extend_pkg(name, pk):
    out = run("/usr/local/bin/vpn-user edit %s %s %s %s 2>&1"
              % (name, pk.get("gb", 0), pk.get("days", 0), pk.get("ip", 0) or ""), timeout=90)
    return out


def report_text():
    """Laporan ringkas hari ini + kondisi server."""
    import datetime as _dt
    db = read_db()
    now = time.time()
    today0 = _dt.datetime.now().replace(hour=0, minute=0, second=0, microsecond=0).timestamp()
    total = len(db)
    active = banned = expired = 0
    used_gb = 0.0
    baru = 0
    top = []
    for u, d in db.items():
        st = d.get("status", "active")
        exp = d.get("exp_date", 0) or 0
        if st == "banned":
            banned += 1
        elif exp and exp < now:
            expired += 1
        else:
            active += 1
        used = gb_of(d.get("used_bytes", 0))
        used_gb += used
        top.append((used, u))
        ca = d.get("created_at", 0) or 0
        if ca >= today0:
            baru += 1
    top.sort(reverse=True)
    near = len(near_limit(80))
    lines = [
        "\U0001F4C8 <b>Laporan</b>",
        "<pre>",
        "Total akun   : %d" % total,
        "Aktif        : %d" % active,
        "Banned       : %d" % banned,
        "Expired      : %d" % expired,
        "Hampir habis : %d" % near,
        "Akun baru    : %d (hari ini)" % baru,
        "Pemakaian    : %.1f GB" % used_gb,
        "</pre>",
    ]
    if top:
        lines.append("<b>Top 5 pemakai</b>")
        rows = []
        for used, u in top[:5]:
            rows.append("%-12s %6.1f GB" % (u[:12], used))
        lines.append("<pre>%s</pre>" % "\n".join(rows))
    return "\n".join(lines)


def online_now(minutes=10):
    """Akun yang punya koneksi aktif dari access log."""
    import collections
    import datetime as _dt
    cut = _dt.datetime.now() - _dt.timedelta(minutes=minutes)
    seen = collections.Counter()
    last = {}
    try:
        with open("/var/log/xray/access.log", errors="replace") as f:
            lines = f.readlines()[-8000:]
    except Exception:
        return []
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
            tok = pp[pp.index("accepted") - 1]
            if tok.startswith(("tcp:", "udp:")):
                tok = tok.split(":", 1)[1]
            ip = tok.split(":")[0]
            seen[email] += 1
            last[email] = ip
        except Exception:
            pass
    return [(u, c, last.get(u, "-")) for u, c in seen.most_common(25)]


def log_revenue(user, pkg, price, route, kind="new"):
    """Catat transaksi ke laporan pendapatan."""
    try:
        run("/usr/local/bin/vpn-revenue add %s '%s' %s %s %s 2>&1"
            % (user, pkg.replace("'", ""), int(price), route, kind), timeout=20)
    except Exception:
        pass


def revenue_report(rng="today"):
    try:
        return run("/usr/local/bin/vpn-revenue report %s 2>&1" % rng, timeout=25)
    except Exception:
        return "(laporan tidak tersedia)"


def revenue_list(n=10):
    try:
        return run("/usr/local/bin/vpn-revenue list %d 2>&1" % n, timeout=25)
    except Exception:
        return "(belum ada transaksi)"


def handle_remote(chat, text):
    """Seluruh dialog saat ada server remote aktif (registry tidak kosong)."""
    st = STATE.get(chat, {})
    step = st.get("step")
    t = text.strip()
    srv = cur_server()
    label = srv.get("label") if srv else "?"
    tag = ("🖥 [%s] " % label)

    def rkb():
        return main_kb()

    # ── batal / menu ──
    if "Batal" in t or "Tutup Menu" in t or t == "Menu" or t in ("/start", "/menu"):
        STATE.pop(chat, None)
        send(chat, "Menu utama.\n%sServer aktif: <b>%s</b>" % (tag, label), rkb(), markdown=True)
        return

    # ── manajemen server ──
    if step == "srv_pick":
        STATE.pop(chat, None)
        reg = load_servers()
        m = _re.match(r"^\[([^\]]+)\]", t)
        want = m.group(1) if m else t
        hit = next((s for s in reg if s.get("label") == want), None)
        if not hit:
            send(chat, "Server tidak dikenal: %s" % want, rkb())
            return
        STATE[chat] = {"server": hit["label"]}
        ok, ver = srv_info(hit)
        status = "offline - retry nanti" if not ok else ("API v1 lama, sebagian fitur 404" if ver is None else ("API v%s" % ver))
        send(chat, "✅ Server aktif: <b>%s</b> (%s)\nSemua aksi berikutnya ke server ini."
             % (srv_tag(hit), status), rkb(), markdown=True)
        return

    if step == "srv_add_label":
        if not t or len(t) > 16 or " " in t:
            send(chat, "Label tidak valid (maks 16, tanpa spasi). Contoh: neva2", KB_CANCEL)
            return
        STATE[chat] = dict(STATE.get(chat, {}), srv_label=t, step="srv_add_base")
        send(chat, "Label: %s\n\nBase URL API (https://neva.domain.com atau http://IP:9096):" % t, KB_CANCEL)
        return

    if step == "srv_add_base":
        b = t
        if not b.startswith(("http://", "https://")):
            send(chat, "Base harus http:// atau https://", KB_CANCEL)
            return
        STATE[chat] = dict(STATE.get(chat, {}), srv_base=b, step="srv_add_key")
        send(chat, "API key (isi /etc/vpn-api/token di VPS tsb):", KB_CANCEL)
        return

    if step == "srv_add_key":
        cand = {"label": STATE.get(chat, {}).get("srv_label", "?"),
                "base": STATE.get(chat, {}).get("srv_base", "?"), "key": t}
        STATE.pop(chat, None)
        code, body = api(cand, "GET", "/health", timeout=15)
        if code not in (200, 503):
            send(chat, "❌ Gagal validasi server (%s: %s). Tidak disimpan."
                 % (code, (body or {}).get("error", "?")), rkb())
            return
        reg = [s for s in load_servers() if s.get("label") != cand["label"]]
        reg.append(cand)
        save_servers(reg)
        send(chat, "✅ Server <b>%s</b> ditambahkan (health: %s). Total %d."
                    % (cand["label"], "ok" if code == 200 else "degraded", len(reg)), rkb(), markdown=True)
        return

    if step == "srv_del_pick":
        STATE.pop(chat, None)
        reg = load_servers()
        reg2 = [s for s in reg if s.get("label") != t]
        if len(reg2) == len(reg):
            send(chat, "Server tidak ditemukan: %s" % t, rkb())
            return
        save_servers(reg2)
        send(chat, "🗑 Server <b>%s</b> dihapus. Sisa %d." % (t, len(reg2)), rkb(), markdown=True)
        return

    if "Pilih Server" in t:
        reg = load_servers()
        if not reg:
            send(chat, "Belum ada server di registry. Tekan <b>➕ Tambah Server</b>.", rkb(), markdown=True)
            return
        STATE[chat] = {"step": "srv_pick"}
        send(chat, "🖥 Pilih server (%d):" % len(reg),
             [[srv_tag(s)] for s in reg] + [["❌ Batal"]], markdown=True)
        return

    if "Tambah Server" in t:
        STATE[chat] = {"step": "srv_add_label"}
        send(chat, "➕ <b>Tambah Server</b>\nKetik label (contoh: neva2):", KB_CANCEL, markdown=True)
        return

    if "Hapus Server" in t:
        reg = load_servers()
        if not reg:
            send(chat, "Belum ada server di registry.", rkb())
            return
        STATE[chat] = {"step": "srv_del_pick"}
        send(chat, "🗑 Hapus server mana?", [[s["label"]] for s in reg] + [["❌ Batal"]], markdown=True)
        return

    # ── server offline: tolak operasi, minta retry (R2-5) ──
    if srv and srv_info(srv)[0] is False:
        send(chat, "⚠️ <b>%s</b> sedang offline. Semua operasi ditolak\n\n"
             "Coba lagi setelah VPS-nya hidup (tombol di bawah)." % srv_tag(srv), rkb(), markdown=True)
        return

    # ── operasi akun (remote via API) ──
    if step == "add_name":
        if not t or len(t) > 32 or " " in t:
            send(chat, "Username tidak valid (tanpa spasi, maks 32).", KB_CANCEL)
            return
        if t in [u.get("name") for u in (remote_users() or [])]:
            send(chat, "Username sudah ada di %s. Pilih nama lain." % label, KB_CANCEL)
            return
        STATE[chat] = {"step": "add_route", "name": t}
        kb = [["\U0001F310 Cloudflare (unlimited)"], ["\u2601\ufe0f CloudFront (kuota GB)"], ["\u274c Batal"]]
        send(chat, "➕ <b>Buat Akun: %s</b>\n\nPilih jalur akun:" % t, kb, markdown=True)
        return

    if step == "add_route":
        if "CloudFront" in t:
            route = "cloudfront"
        elif "Cloudflare" in t:
            route = "cloudflare"
        else:
            send(chat, "Pilih dari tombol.", KB_CANCEL)
            return
        STATE[chat] = {"step": "add_manual", "name": st.get("name"), "route": route}
        send(chat, "Kuota GB (0 = unlimited):", KB_CANCEL)
        return

    if step == "add_manual":
        if not t.isdigit():
            send(chat, "Masukkan angka (contoh 10).", KB_CANCEL)
            return
        STATE[chat] = dict(STATE.get(chat, {}), quota=t, step="add_manual_ip")
        send(chat, "Batas IP/device (0 = bebas):", KB_CANCEL)
        return

    if step == "add_manual_ip":
        if not t.isdigit():
            send(chat, "Masukkan angka (contoh 1).", KB_CANCEL)
            return
        STATE[chat] = dict(STATE.get(chat, {}), ip=t, step="add_manual_days")
        send(chat, "Masa aktif (hari, 0 = bebas):", KB_CANCEL)
        return

    if step == "add_manual_days":
        if not t.isdigit():
            send(chat, "Masukkan jumlah hari (0 = bebas).", KB_CANCEL)
            return
        name = st.get("name")
        quota, ip, days = st["quota"], st["ip"], t
        route = st.get("route", "cloudflare")
        STATE.pop(chat, None)
        err = remote_add(name, quota, ip, days, route)
        if err:
            send(chat, "❌ Gagal buat %s di %s: %s" % (name, label, err), rkb())
            return
        text2, inline = remote_gen_account(name, extra="🎉 Akun berhasil dibuat — terima kasih!")
        send(chat, text2, rkb(), markdown=True, inline=inline)
        return

    if step == "edit_pick":
        STATE.pop(chat, None)
        if t not in remote_usernames():
            send(chat, "User tidak ditemukan di %s." % label, rkb())
            return
        STATE[chat] = {"step": "edit_field", "name": t}
        kb = [["Kuota (GB)", "Hari (perpanjang)"], ["Total IP", "Jalur"], ["❌ Batal"]]
        send(chat, "✏️ Edit %s — pilih field:" % t, kb, markdown=True)
        return

    if step == "edit_field":
        if t == "Jalur":
            STATE[chat] = {"step": "edit_route", "name": st["name"]}
            send(chat, "Jalur baru untuk %s:" % st["name"],
                 [["🌐 Cloudflare"], ["☁️ CloudFront"], ["❌ Batal"]], markdown=True)
            return
        if t in ("Kuota (GB)", "Hari (perpanjang)", "Total IP"):
            STATE[chat] = {"step": "edit_value", "name": st["name"], "field": t}
            send(chat, "Nilai baru untuk %s (%s):" % (st["name"], t), KB_CANCEL)
            return
        send(chat, "Pilih dari tombol.", KB_CANCEL)
        return

    if step == "edit_route":
        if "CloudFront" in t:
            nr = "cloudfront"
        elif "Cloudflare" in t:
            nr = "cloudflare"
        else:
            send(chat, "Pilih dari tombol.", KB_CANCEL)
            return
        name = st["name"]
        STATE.pop(chat, None)
        err = remote_set_route(name, nr)
        if err:
            send(chat, "❌ Gagal ubah jalur %s: %s" % (name, err), rkb())
            return
        text2, inline = remote_gen_account(name, extra="🛤 Jalur diubah ke %s" % nr.upper())
        send(chat, text2, rkb(), markdown=True, inline=inline)
        return

    if step == "edit_value":
        if not t.isdigit():
            send(chat, "Masukkan angka.", KB_CANCEL)
            return
        name, field = st["name"], st["field"]
        STATE.pop(chat, None)
        if field == "Kuota (GB)":
            err = remote_edit(name, t, 0)
        elif field == "Hari (perpanjang)":
            err = remote_edit(name, 0, t)
        else:
            err = remote_edit(name, 0, 0, t)
        mark = "✅" if not err else ("❌ " + str(err))
        send(chat, "%s <b>%s</b> — %s di-set <b>%s</b> di %s" % (mark, name, field, t, label),
             rkb(), markdown=True)
        return

    if step == "unban_pick":
        STATE.pop(chat, None)
        if t not in remote_usernames():
            send(chat, "User tidak ditemukan di %s." % label, rkb())
            return
        err = remote_unban(t)
        mark = "✅" if not err else ("❌ " + str(err))
        send(chat, "%s <b>%s</b> di-unban di %s" % (mark, t, label), rkb(), markdown=True)
        return

    if step == "del_pick":
        STATE.pop(chat, None)
        if t not in remote_usernames():
            send(chat, "Akun tidak ditemukan di %s." % label, rkb())
            return
        STATE[chat] = {"step": "del_confirm", "name": t}
        send(chat, "⚠️ <b>Hapus akun %s di %s?</b>\n\nKetik nama akun untuk konfirmasi:"
             % (t, label), KB_CANCEL, markdown=True)
        return

    if step == "del_confirm":
        if t == st.get("name"):
            err = remote_delete(t)
            STATE.pop(chat, None)
            mark = "✅" if not err else ("❌ " + str(err))
            send(chat, "%s <b>%s</b> dihapus dari %s" % (mark, t, label), rkb(), markdown=True)
        else:
            send(chat, "❌ Nama tidak cocok — penghapusan dibatalkan.", rkb())
        return

    if step == "url_pick":
        STATE.pop(chat, None)
        text2, inline = remote_gen_account(t, extra="")
        send(chat, text2, rkb(), markdown=True, inline=inline)
        return

    if step == "ext_pick":
        STATE.pop(chat, None)
        if t not in remote_usernames():
            send(chat, "Akun tidak ditemukan di %s." % label, rkb())
            return
        STATE[chat] = {"step": "ext_custom_gb", "name": t}
        send(chat, "Tambah kuota berapa GB? (0 = tidak tambah)", KB_CANCEL)
        return

    if step == "ext_custom_gb":
        if not t.isdigit():
            send(chat, "Masukkan angka.", KB_CANCEL)
            return
        STATE[chat] = dict(STATE.get(chat, {}), gb=t, step="ext_custom_days")
        send(chat, "Tambah berapa hari?", KB_CANCEL)
        return

    if step == "ext_custom_days":
        if not t.isdigit():
            send(chat, "Masukkan angka.", KB_CANCEL)
            return
        name = st["name"]
        gb, days = st["gb"], t
        STATE.pop(chat, None)
        err = remote_edit(name, gb, days)
        mark = "✅" if not err else ("❌ " + str(err))
        send(chat, "%s <b>%s</b> diperpanjang: +%s GB, +%s hari di %s" % (mark, name, gb, days, label),
             rkb(), markdown=True)
        return

    if step == "near_pick":
        STATE.pop(chat, None)
        text2, inline = remote_gen_account(t, extra="")
        send(chat, text2, rkb(), markdown=True, inline=inline)
        return

    if step == "search_name":
        STATE.pop(chat, None)
        q = t.lower()
        hit = [n for n in remote_usernames() if q in n.lower()]
        if not hit:
            send(chat, "Tidak ada akun \"%s\" di %s." % (t, label), rkb())
            return
        if len(hit) == 1:
            text2, inline = remote_gen_account(hit[0], extra="")
            send(chat, text2, rkb(), markdown=True, inline=inline)
            return
        kb = [[u] for u in hit[:12]]
        kb.append(["❌ Batal"])
        STATE[chat] = {"step": "near_pick"}
        send(chat, "Ditemukan %d akun. Pilih satu:" % len(hit), kb)
        return

    # ── menu utama (remote) ──
    if "Daftar Akun" in t or "Daftar User" in t:
        users = remote_users() or []
        if not users:
            send(chat, "Belum ada akun di %s." % label, rkb(), markdown=True)
            return
        rows = ["%-12s %-11s %8s %7s %-8s %s" % ("AKUN", "JALUR", "PAKAI", "KUOTA", "SISA", "MASA"),
                "─" * 56]
        for d in sorted(users, key=lambda x: (x.get("name") or "")):
            u, lim, left = quota_cells(d)
            stt = d.get("status", "active")
            rt = (d.get("route") or "cloudflare").lower()
            rshort = "cloudfront" if rt == "cloudfront" else "cloudflare"
            mark = "!" if left == "HABIS" or stt in ("banned", "expired") else ""
            rows.append("%-12s %-11s %8s %7s %-8s %s%s"
                        % ((d.get("name") or "?")[:12], rshort, u, lim, left,
                           exp_cell(d), (" " + mark) if mark else ""))
        foot = "\n\nTotal %d akun di %s" % (len(users), label)
        near = len(remote_near_limit(80))
        if near:
            foot += " · ⚠️ %d hampir habis" % near
        send(chat, "<b>Daftar Akun (%d)</b>\n<pre>%s</pre>%s"
             % (len(users), ANSI_STRIP.sub("", "\n".join(rows)), foot), rkb(), markdown=True)
        return

    if "Hampir Habis" in t:
        near = remote_near_limit(80)
        if not near:
            send(chat, "✅ Tidak ada akun hampir habis di %s." % label, rkb())
            return
        rows = ["%-12s %8s %7s %6s" % ("AKUN", "PAKAI", "KUOTA", "%"), "─" * 38]
        for pct, u, used, lim, d in near[:20]:
            rows.append("%-12s %7.1fG %6dG %5.0f%%" % ((u or "")[:12], used, lim, pct))
        kb = [[u] for pct, u, used, lim, d in near[:8]]
        kb.append(["❌ Batal"])
        STATE[chat] = {"step": "near_pick"}
        send(chat, "<b>⏳ Hampir Habis (%d) — %s</b>\n<pre>%s</pre>\nPilih untuk detail:"
             % (len(near), label, ANSI_STRIP.sub("", "\n".join(rows))), kb, markdown=True)
        return

    if "Cari Akun" in t:
        STATE[chat] = {"step": "search_name"}
        send(chat, "🔍 Ketik nama akun di %s:" % label, KB_CANCEL)
        return

    if "Laporan" in t:
        kb = [["💰 Pendapatan"], ["❌ Tutup Menu"]]
        send(chat, remote_report_text(), kb, markdown=True)
        return

    if "Pendapatan" in t:
        kb = [["Hari ini", "7 hari"], ["30 hari", "Semua"]]
        STATE[chat] = {"step": "rev_range_r"}
        send(chat, "💰 <b>Pendapatan — %s</b>\nPilih rentang:" % label, kb, markdown=True)
        return

    if step == "rev_range_r":
        STATE.pop(chat, None)
        m = {"Hari ini": "today", "7 hari": "7d", "30 hari": "30d", "Semua": "all"}
        rng = m.get(t, "today")
        send(chat, "<pre>%s</pre>" % ANSI_STRIP.sub("", remote_revenue_report(rng)), rkb(), markdown=True)
        return

    if "Online" in t:
        rows = remote_online(10)
        if not rows:
            send(chat, "Tidak ada koneksi aktif di %s." % label, rkb())
            return
        body = ["%-12s %8s  %s" % ("AKUN", "KONEKSI", "IP TERAKHIR"), "─" * 42]
        for u, c, ip in rows:
            body.append("%-12s %8d  %s" % ((u or "")[:12], c, ip))
        body.append("Total: %d akun online di %s" % (len(rows), label))
        send(chat, "<b>🌐 Sedang Online — %s</b>\n<pre>%s</pre>"
             % (label, ANSI_STRIP.sub("", "\n".join(body))), rkb(), markdown=True)
        return

    if "Buat Akun" in t:
        STATE[chat] = {"step": "add_name"}
        send(chat, tag + "➕ <b>Buat Akun di %s</b>\nKetik username baru:" % label, KB_CANCEL, markdown=True)
        return

    if "Trial" in t:
        send(chat, "⏳ Membuat trial di %s ..." % label)
        err = remote_trial()
        if err:
            send(chat, "❌ Gagal buat trial: %s" % err, rkb())
            return
        db2 = remote_read_db()
        cand = [u for u in db2 if u.startswith("trial-")]
        cand.sort(key=lambda u: db2.get(u, {}).get("exp_date", 0), reverse=True)
        if cand:
            text2, inline = remote_gen_account(cand[0], extra="🎉 Trial aktif 1 jam.")
            send(chat, text2, rkb(), markdown=True, inline=inline)
        else:
            send(chat, "Trial dibuat. Cek Daftar Akun.", rkb())
        return

    if "Edit Akun" in t:
        us = remote_usernames()
        if not us:
            send(chat, "Tidak ada user di %s." % label, rkb())
            return
        rows, row = [], []
        for u in us[:30]:
            row.append(u)
            if len(row) == 3:
                rows.append(row); row = []
        if row:
            rows.append(row)
        rows.append(["❌ Batal"])
        STATE[chat] = {"step": "edit_pick"}
        send(chat, tag + "✏️ <b>Edit Akun di %s</b>\nPilih user:" % label, rows, markdown=True)
        return

    if "Perpanjang" in t:
        us = remote_usernames()
        if not us:
            send(chat, "Belum ada akun di %s." % label, rkb())
            return
        rows, row = [], []
        for u in us[:30]:
            row.append(u)
            if len(row) == 3:
                rows.append(row); row = []
        if row:
            rows.append(row)
        rows.append(["❌ Batal"])
        STATE[chat] = {"step": "ext_pick"}
        send(chat, "♻️ <b>Perpanjang akun di %s</b>\nPilih akun:" % label, rows, markdown=True)
        return

    if "Unban User" in t:
        us = remote_usernames()
        if not us:
            send(chat, "Tidak ada user di %s." % label, rkb())
            return
        rows, row = [], []
        for u in us[:30]:
            row.append(u)
            if len(row) == 3:
                rows.append(row); row = []
        if row:
            rows.append(row)
        rows.append(["❌ Batal"])
        STATE[chat] = {"step": "unban_pick"}
        send(chat, "♻️ <b>Unban di %s</b>\nPilih user:" % label, rows, markdown=True)
        return

    if "Hapus Akun" in t:
        us = remote_usernames()
        if not us:
            send(chat, "Tidak ada user di %s." % label, rkb())
            return
        rows, row = [], []
        for u in us[:30]:
            row.append(u)
            if len(row) == 3:
                rows.append(row); row = []
        if row:
            rows.append(row)
        rows.append(["❌ Batal"])
        STATE[chat] = {"step": "del_pick"}
        send(chat, "🗑 <b>Hapus akun di %s</b>\nPilih user:" % label, rows, markdown=True)
        return

    if "Lihat URL" in t:
        us = remote_usernames()
        if not us:
            send(chat, "Tidak ada user di %s." % label, rkb())
            return
        rows, row = [], []
        for u in us[:30]:
            row.append(u)
            if len(row) == 3:
                rows.append(row); row = []
        if row:
            rows.append(row)
        rows.append(["❌ Batal"])
        STATE[chat] = {"step": "url_pick"}
        send(chat, "🔗 <b>Lihat URL di %s</b>\nPilih user:" % label, rows, markdown=True)
        return

    if "Status Server" in t:
        send(chat, "<b>Status — %s</b>\n<pre>%s</pre>"
             % (label, ANSI_STRIP.sub("", remote_status_text())), rkb(), markdown=True)
        return

    if "Restart Xray" in t:
        code, body = api(srv, "POST", "/admin/restart", {"target": "xray"}, timeout=60)
        res = (body or {}).get("result") or ((body or {}).get("error", code))
        send(chat, "🔄 Xray restart di <b>%s</b>\n%s" % (label, res), rkb(), markdown=True)
        return

    if "Restart Nginx" in t:
        code, body = api(srv, "POST", "/admin/restart", {"target": "nginx"}, timeout=60)
        res = (body or {}).get("result") or ((body or {}).get("error", code))
        send(chat, "🌐 Nginx restart di <b>%s</b>\n%s" % (label, res), rkb(), markdown=True)
        return

    if "Backup" in t:
        send(chat, "💾 Backup di %s ..." % label)
        code, body = api(srv, "POST", "/admin/backup", timeout=200)
        out = ((body or {}).get("output") or (body or {}).get("error") or str(code))[-800:]
        send(chat, "💾 <b>Backup selesai</b> (🖥 %s)\n<pre>%s</pre>" % (label, out), rkb(), markdown=True)
        return

    send(chat, "Pakai tombol menu di bawah.", rkb())


def handle(chat, text):
    st = STATE.get(chat, {})
    step = st.get("step")
    t = text.strip()

    # mode remote: seluruh dialog (termasuk manajemen server) di handle_remote
    if cur_server() is not None:
        handle_remote(chat, text)
        return

    # ── batal di semua dialog ──
    if "Batal" in t or "Tutup Menu" in t:
        STATE.pop(chat, None)
        send(chat, "Menu utama.", main_kb())
        return

    # ── dialog steps ──
    if step == "add_name":
        if not t or len(t) > 32 or " " in t:
            send(chat, "Username tidak valid (tanpa spasi, maks 32).", KB_CANCEL)
            return
        if t in usernames():
            send(chat, "Username sudah ada. Pilih nama lain.", KB_CANCEL)
            return
        st.update({"name": t, "step": "add_route"})
        STATE[chat] = st
        kb = [["\U0001F310 Cloudflare (unlimited)"],
              ["\u2601\ufe0f CloudFront (kuota GB)"],
              ["\u274c Batal"]]
        send(chat, "\u2795 <b>Buat Akun: %s</b>\n\nPilih jalur akun:" % t, kb, markdown=True)
        return

    if step == "add_route":
        if "CloudFront" in t:
            route = "cloudfront"
        elif "Cloudflare" in t:
            route = "cloudflare"
        else:
            send(chat, "Pilih dari tombol.", [["\U0001F310 Cloudflare (unlimited)"],
                                              ["\u2601\ufe0f CloudFront (kuota GB)"],
                                              ["\u274c Batal"]])
            return
        st.update({"route": route, "step": "add_pkg"})
        STATE[chat] = st
        pkgs = pkgs_of(route)
        if not pkgs:
            # belum ada paket untuk jalur ini -> isi manual
            STATE[chat] = {"step": "add_quota", "name": st["name"], "route": route}
            send(chat, "Belum ada paket untuk jalur ini.\n\nKuota GB (0 = unlimited):", KB_CANCEL)
            return
        rows = []
        for pk in pkgs:
            rows.append("\u2022 %s \u2014 %d hari \u00b7 %d GB \u00b7 %d IP \u00b7 %s"
                        % (pk["name"], pk["days"], pk["gb"], pk["ip"], rupiah(pk["price"])))
        rlabel = {"cloudflare": "Cloudflare", "cloudfront": "CloudFront"}[route]
        send(chat, "\u2795 <b>%s \u2014 %s</b>\n\nPilih paket:\n%s\n\nAtau Custom untuk isi manual."
             % (st["name"], rlabel, "\n".join(rows)), pkg_kb("\U0001F4E6", route), markdown=True)
        return

    if step == "add_pkg":
        if "Custom" in t:
            STATE[chat] = {"step": "add_quota", "name": st["name"], "route": st.get("route", "cloudflare")}
            send(chat, "Kuota GB (ketik 0 = unlimited):", KB_CANCEL)
            return
        pk = find_pkg(t, st.get("route"))
        if not pk:
            send(chat, "Pilih paket dari tombol.", pkg_kb("\U0001F4E6"))
            return
        name = st["name"]
        STATE.pop(chat, None)
        send(chat, "\u23f3 Membuat akun %s (%s) ..." % (name, pk["name"]))
        apply_pkg(name, pk)
        log_revenue(name, pk["name"], pk.get("price", 0), pk.get("route", "cloudflare"), "new")
        _cur_chat[0] = chat
        text, inline = gen_account(name, extra="\U0001F389 Paket %s \u00b7 %s \u2014 akun aktif!" % (pk["name"], rupiah(pk["price"])))
        send(chat, text, KB_MAIN, markdown=True, inline=inline)
        return

    if step == "add_quota":
        if not t.isdigit():
            send(chat, "Masukkan angka (contoh 10).", KB_CANCEL)
            return
        st.update({"quota": t, "step": "add_ip"})
        STATE[chat] = st
        send(chat, "Batas IP/device (contoh 1, 0 = bebas):", KB_CANCEL)
        return

    if step == "add_ip":
        if not t.isdigit():
            send(chat, "Masukkan angka (contoh 1).", KB_CANCEL)
            return
        st.update({"ip": t, "step": "add_days"})
        STATE[chat] = st
        send(chat, "Masa aktif (hari, contoh 30, 0 = bebas):", KB_CANCEL)
        return

    if step == "add_days":
        if not t.isdigit() or int(t) < 0:
            send(chat, "Masukkan jumlah hari (contoh 30, atau 0 = bebas).", KB_CANCEL)
            return
        name, quota, ip = st["name"], st["quota"], st["ip"]
        route = st.get("route", "cloudflare")
        STATE.pop(chat, None)
        send(chat, "⏳ Membuat akun %s (%s) ..." % (name, route))
        run("/usr/local/bin/vpn-user add %s %s %s %s false %s 2>&1"
            % (name, quota, ip, t, route), timeout=90)
        _cur_chat[0] = chat
        text, inline = gen_account(name, extra="🎉 Akun berhasil dibuat — terima kasih!")
        send(chat, text, KB_MAIN, markdown=True, inline=inline)
        return

    if step == "edit_pick":
        STATE.pop(chat, None)
        if t not in usernames():
            send(chat, "User tidak ditemukan.", KB_MAIN)
            return
        STATE[chat] = {"step": "edit_field", "name": t}
        kb = [["Kuota (GB)", "Hari (perpanjang)"], ["Total IP", "Jalur"], ["❌ Batal"]]
        send(chat, "✏️ Edit %s — pilih field:" % t, kb)
        return

    if step == "edit_field":
        if t == "Jalur":
            STATE[chat] = {"step": "edit_route", "name": st["name"]}
            kb = [["🌐 Cloudflare"], ["☁️ CloudFront"], ["❌ Batal"]]
            send(chat, "Jalur baru untuk %s:" % st["name"], kb)
            return
        if t in ("Kuota (GB)", "Hari (perpanjang)", "Total IP"):
            STATE[chat] = {"step": "edit_value", "name": st["name"], "field": t}
            send(chat, "Nilai baru untuk %s (%s):" % (st["name"], t), KB_CANCEL)
            return
        send(chat, "Pilih dari tombol.", [["Kuota (GB)", "Hari (perpanjang)"], ["Total IP", "Jalur"], ["❌ Batal"]])
        return

    if step == "edit_route":
        if "CloudFront" in t:
            nr = "cloudfront"
        elif "Cloudflare" in t:
            nr = "cloudflare"
        else:
            send(chat, "Pilih dari tombol.", [["🌐 Cloudflare"], ["☁️ CloudFront"], ["❌ Batal"]])
            return
        name = st["name"]
        STATE.pop(chat, None)
        try:
            db = read_db()
            db.setdefault(name, {})["route"] = nr
            import os as _os
            tmp = "/etc/xray/usage.json.tmp"
            with open(tmp, "w") as f:
                json.dump(db, f, indent=2)
            _os.replace(tmp, "/etc/xray/usage.json")
        except Exception as e:
            send(chat, "Gagal menyimpan: %s" % e, KB_MAIN)
            return
        _cur_chat[0] = chat
        text, inline = gen_account(name, extra="🛤 Jalur diubah ke %s" % nr.upper())
        send(chat, text, KB_MAIN, markdown=True, inline=inline)
        return

    if step == "edit_value":
        if not t.isdigit():
            send(chat, "Masukkan angka.", KB_CANCEL)
            return
        name, field = st["name"], st["field"]
        STATE.pop(chat, None)
        if field == "Kuota (GB)":
            out = run("/usr/local/bin/vpn-user edit %s %s 0 2>&1" % (name, t), timeout=60)
        elif field == "Hari (perpanjang)":
            out = run("/usr/local/bin/vpn-user edit %s 0 %s 2>&1" % (name, t), timeout=60)
        else:  # Total IP (set absolut via arg ke-5: set_ip)
            out = run("/usr/local/bin/vpn-user edit %s 0 0 %s 2>&1" % (name, t), timeout=60)
        send(chat, "✏️ <b>%s</b> — %s diubah jadi <b>%s</b>\n✅ Data user berhasil diupdate!" % (name, field, t), KB_MAIN, markdown=True)
        return

    if step == "unban_pick":
        STATE.pop(chat, None)
        if t not in usernames():
            send(chat, "User tidak ditemukan.", KB_MAIN)
            return
        out = run("/usr/local/bin/vpn-user edit %s 0 0 2>&1" % t, timeout=60)
        send(chat, "♻️ <b>%s</b> di-unban\n✅ Kuota reset — user aktif kembali!" % t, KB_MAIN, markdown=True)
        return

    if step == "rev_range":
        STATE.pop(chat, None)
        m = {"Hari ini": "today", "7 hari": "7d", "30 hari": "30d", "Semua": "all"}
        rng = m.get(t, "today")
        send(chat, "<pre>%s</pre>" % ANSI_STRIP.sub("", revenue_report(rng)), KB_MAIN, markdown=True)
        return

    if step == "store_name":
        STATE.pop(chat, None)
        if not t or len(t) > 40:
            send(chat, "Nama toko tidak valid (maks 40).", KB_MAIN)
            return
        d = read_cfg_json()
        d["store"] = t
        save_cfg_json(d)
        send(chat, "\u2705 Nama toko disimpan: <b>%s</b>" % t, KB_MAIN, markdown=True)
        return

    if step == "pkg_new_route":
        if "CloudFront" in t:
            nr = "cloudfront"
        elif "Cloudflare" in t:
            nr = "cloudflare"
        else:
            send(chat, "Pilih dari tombol.", [["\U0001F310 Cloudflare"], ["\u2601\ufe0f CloudFront"], ["\u274c Batal"]])
            return
        STATE[chat] = {"step": "pkg_new_name", "route": nr}
        send(chat, "Nama paket (contoh: CF 22GB):", KB_CANCEL)
        return

    if step == "pkg_new_name":
        if not t or len(t) > 16:
            send(chat, "Nama paket tidak valid (maks 16).", KB_CANCEL)
            return
        st.update({"pname": t, "step": "pkg_new_days"})
        STATE[chat] = st
        send(chat, "Masa aktif (hari):", KB_CANCEL)
        return

    if step == "pkg_new_days":
        if not t.isdigit():
            send(chat, "Masukkan angka.", KB_CANCEL)
            return
        st.update({"days": int(t), "step": "pkg_new_gb"})
        STATE[chat] = st
        if st.get("route") == "cloudfront":
            send(chat, "Kuota (GB):", KB_CANCEL)
        else:
            st.update({"gb": 0, "step": "pkg_new_ip"})
            STATE[chat] = st
            send(chat, "Batas perangkat (IP):", KB_CANCEL)
        return

    if step == "pkg_new_gb":
        if not t.isdigit():
            send(chat, "Masukkan angka.", KB_CANCEL)
            return
        st.update({"gb": int(t), "step": "pkg_new_ip"})
        STATE[chat] = st
        send(chat, "Batas perangkat (IP):", KB_CANCEL)
        return

    if step == "pkg_new_ip":
        if not t.isdigit():
            send(chat, "Masukkan angka.", KB_CANCEL)
            return
        st.update({"ip": int(t), "step": "pkg_new_price"})
        STATE[chat] = st
        send(chat, "Harga (angka saja, contoh 3000):", KB_CANCEL)
        return

    if step == "pkg_new_price":
        if not t.isdigit():
            send(chat, "Masukkan angka.", KB_CANCEL)
            return
        d = read_cfg_json()
        d["packages"].append({
            "name": st["pname"], "days": st["days"], "gb": st.get("gb", 0),
            "ip": st["ip"], "price": int(t), "route": st["route"],
        })
        save_cfg_json(d)
        STATE.pop(chat, None)
        send(chat, "\u2705 Paket <b>%s</b> ditambahkan: %d hari \u00b7 %d GB \u00b7 %d IP \u00b7 %s"
             % (st["pname"], st["days"], st.get("gb", 0), st["ip"], rupiah(int(t))), KB_MAIN, markdown=True)
        return

    if step == "pkg_del":
        STATE.pop(chat, None)
        d = read_cfg_json()
        if not t.isdigit() or not (1 <= int(t) <= len(d["packages"])):
            send(chat, "Nomor tidak valid.", KB_MAIN)
            return
        pk = d["packages"].pop(int(t) - 1)
        save_cfg_json(d)
        send(chat, "\U0001F5D1 Paket <b>%s</b> dihapus." % pk["name"], KB_MAIN, markdown=True)
        return

    if step == "pkg_pick":
        STATE.pop(chat, None)
        d = read_cfg_json()
        if not t.isdigit() or not (1 <= int(t) <= len(d["packages"])):
            send(chat, "Nomor tidak valid.", KB_MAIN)
            return
        idx = int(t) - 1
        STATE[chat] = {"step": "pkg_field", "idx": idx}
        pk = d["packages"][idx]
        kb = [["Nama", "Hari"], ["GB", "IP"], ["Harga"], ["\u274c Batal"]]
        send(chat, "<b>%s</b> \u2014 %d hari \u00b7 %d GB \u00b7 %d IP \u00b7 %s\n\nPilih field yang diubah:"
             % (pk["name"], pk["days"], pk["gb"], pk["ip"], rupiah(pk["price"])), kb, markdown=True)
        return

    if step == "pkg_field":
        if t in ("Nama", "Hari", "GB", "IP", "Harga"):
            STATE[chat] = {"step": "pkg_value", "idx": st["idx"], "field": t}
            send(chat, "Nilai baru untuk %s:" % t, KB_CANCEL)
            return
        send(chat, "Pilih dari tombol.", [["Nama", "Hari"], ["GB", "IP"], ["Harga"], ["\u274c Batal"]])
        return

    if step == "pkg_value":
        idx, field = st["idx"], st["field"]
        d = read_cfg_json()
        pk = d["packages"][idx]
        STATE.pop(chat, None)
        if field == "Nama":
            if not t or len(t) > 20:
                send(chat, "Nama paket tidak valid.", KB_MAIN)
                return
            pk["name"] = t
        else:
            if not t.isdigit():
                send(chat, "Masukkan angka.", KB_MAIN)
                return
            key = {"Hari": "days", "GB": "gb", "IP": "ip", "Harga": "price"}[field]
            pk[key] = int(t)
        save_cfg_json(d)
        send(chat, "\u2705 Paket <b>%s</b> disimpan: %d hari \u00b7 %d GB \u00b7 %d IP \u00b7 %s"
             % (pk["name"], pk["days"], pk["gb"], pk["ip"], rupiah(pk["price"])), KB_MAIN, markdown=True)
        return

    if step == "ext_pick":
        STATE.pop(chat, None)
        if t not in usernames():
            send(chat, "Akun tidak ditemukan.", KB_MAIN)
            return
        STATE[chat] = {"step": "ext_pkg", "name": t}
        send(chat, "\u267b\ufe0f <b>%s</b> \u2014 pilih paket perpanjangan:" % t, pkg_kb("\u2795"), markdown=True)
        return

    if step == "ext_pkg":
        if "Custom" in t:
            STATE[chat] = {"step": "ext_custom_gb", "name": st["name"]}
            send(chat, "Tambah kuota berapa GB? (0 = tidak tambah)", KB_CANCEL)
            return
        d = read_cfg_json()
        pk = None
        for p in d["packages"]:
            if p["name"] in t:
                pk = p
                break
        if not pk:
            send(chat, "Paket tidak dikenal.", KB_MAIN)
            return
        name = st["name"]
        STATE.pop(chat, None)
        send(chat, "\u23f3 Memperpanjang %s ..." % name)
        extend_pkg(name, pk)
        log_revenue(name, pk["name"], pk.get("price", 0), pk.get("route", "cloudflare"), "renew")
        _cur_chat[0] = chat
        text, inline = gen_account(name, extra="\u267b\ufe0f Diperpanjang: +%d hari, +%d GB (%s)" % (pk["days"], pk["gb"], rupiah(pk["price"])))
        send(chat, text, KB_MAIN, markdown=True, inline=inline)
        return

    if step == "ext_custom_gb":
        if not t.isdigit():
            send(chat, "Masukkan angka.", KB_CANCEL)
            return
        st.update({"gb": t, "step": "ext_custom_days"})
        STATE[chat] = st
        send(chat, "Tambah berapa hari?", KB_CANCEL)
        return

    if step == "ext_custom_days":
        if not t.isdigit():
            send(chat, "Masukkan angka.", KB_CANCEL)
            return
        name = st["name"]
        STATE.pop(chat, None)
        run("/usr/local/bin/vpn-user edit %s %s %s 2>&1" % (name, st["gb"], t), timeout=90)
        _cur_chat[0] = chat
        text, inline = gen_account(name, extra="\u267b\ufe0f Diperpanjang: +%s hari, +%s GB" % (t, st["gb"]))
        send(chat, text, KB_MAIN, markdown=True, inline=inline)
        return

    if step == "near_pick":
        STATE.pop(chat, None)
        if t not in usernames():
            send(chat, "Akun tidak ditemukan.", KB_MAIN)
            return
        _cur_chat[0] = chat
        text, inline = gen_account(t, extra="")
        send(chat, text, KB_MAIN, markdown=True, inline=inline)
        return

    if step == "search_name":
        STATE.pop(chat, None)
        q = t.lower()
        db = read_db()
        hit = [u for u in db if q in u.lower()]
        if not hit:
            send(chat, "Tidak ada akun dengan nama \"%s\"." % t, KB_MAIN)
            return
        if len(hit) == 1:
            _cur_chat[0] = chat
            text, inline = gen_account(hit[0], extra="")
            send(chat, text, KB_MAIN, markdown=True, inline=inline)
            return
        kb = [[u] for u in hit[:12]]
        kb.append(["\u274c Batal"])
        STATE[chat] = {"step": "near_pick"}
        send(chat, "Ditemukan %d akun. Pilih satu:" % len(hit), kb)
        return

    if step == "del_confirm":
        STATE.pop(chat, None)
        if t == st.get("name"):
            run("/usr/local/bin/vpn-user delete %s 2>&1" % t, timeout=60)
            send(chat, "\U0001F5D1 <b>%s</b> dihapus.\n\u2705 Akun + sesi koneksi dibersihkan." % t, KB_MAIN, markdown=True)
        else:
            send(chat, "\u274c Nama tidak cocok \u2014 penghapusan dibatalkan.", KB_MAIN)
        return

    if step == "del_pick":
        STATE.pop(chat, None)
        if t not in usernames():
            send(chat, "Akun tidak ditemukan.", KB_MAIN)
            return
        # konfirmasi ketik nama (cegah salah pencet)
        STATE[chat] = {"step": "del_confirm", "name": t}
        send(chat, "\u26a0\ufe0f <b>Hapus akun %s?</b>\n\nAkun dan sesi koneksinya akan dihapus permanen.\n\nKetik nama akun untuk konfirmasi:" % t, KB_CANCEL, markdown=True)
        return

    if step == "url_pick":
        STATE.pop(chat, None)
        _cur_chat[0] = chat
        text, inline = gen_account(t, extra="")
        send(chat, text, KB_MAIN, markdown=True, inline=inline)
        return

    # ── menu utama ──
    if t in ("/start", "/menu") or "Menu" in t:
        send(chat, "🛰 <b>XrayLite Control Panel</b>\nPilih menu:", KB_MAIN, markdown=True)
        return

    if "Daftar Akun" in t or "Daftar User" in t:
        db = read_db()
        if not db:
            send(chat, "Belum ada akun. Tekan <b>➕ Buat Akun</b>.", KB_MAIN, markdown=True)
            return
        rows = []
        rows.append("%-12s %-11s %8s %7s %-8s %s" % ("AKUN", "JALUR", "PAKAI", "KUOTA", "SISA", "MASA"))
        rows.append("\u2500" * 56)
        for u in sorted(db):
            d = db[u]
            used, lim, left = quota_cells(d)
            st = d.get("status", "active")
            rt = (d.get("route") or "cloudflare")
            rshort = {"cloudflare": "cloudflare", "cloudfront": "cloudfront"}.get((rt or "cloudflare").lower(), "cloudflare")
            mark = ""
            if left == "HABIS" or st in ("banned", "expired"):
                mark = "!"
            rows.append("%-12s %-11s %8s %7s %-8s %s%s" % (u[:12], rshort, used, lim, left, exp_cell(d), (" " + mark) if mark else ""))
        total = len(db)
        near = len(near_limit(80))
        foot = "\n\nTotal %d akun" % total
        if near:
            foot += " \u00b7 \u26a0\ufe0f %d hampir habis" % near
        send(chat, "<b>Daftar Akun (%d)</b>\n<pre>%s</pre>%s" % (total, ANSI_STRIP.sub("", "\n".join(rows)), foot), KB_MAIN, markdown=True)
        return

    if "Hampir Habis" in t:
        near = near_limit(80)
        if not near:
            send(chat, "\u2705 Tidak ada akun yang hampir habis. Semua aman.", KB_MAIN)
            return
        rows = []
        rows.append("%-12s %8s %7s %6s" % ("AKUN", "PAKAI", "KUOTA", "%"))
        rows.append("\u2500" * 38)
        for pct, u, used, lim, d in near[:20]:
            rows.append("%-12s %7.1fG %6dG %5.0f%%" % (u[:12], used, lim, pct))
        kb = [[u] for pct, u, used, lim, d in near[:8]]
        kb.append(["\u274c Tutup Menu"])
        send(chat, "<b>\u23f3 Hampir Habis (%d)</b>\n<pre>%s</pre>\nPilih akun untuk lihat detail / tambah kuota:" % (len(near), ANSI_STRIP.sub("", "\n".join(rows))), kb, markdown=True)
        STATE[chat] = {"step": "near_pick"}
        return

    if "Cari Akun" in t:
        STATE[chat] = {"step": "search_name"}
        send(chat, "\U0001F50D Ketik nama akun (atau sebagian namanya):", KB_CANCEL)
        return

    if "Laporan" in t:
        kb = [["\U0001F4B0 Pendapatan"], ["\U0001F4CB Riwayat Transaksi"], ["\u274c Tutup Menu"]]
        send(chat, report_text(), kb, markdown=True)
        return

    if "Pendapatan" in t:
        kb = [["Hari ini", "7 hari"], ["30 hari", "Semua"]]
        STATE[chat] = {"step": "rev_range"}
        send(chat, "\U0001F4B0 <b>Pendapatan</b>\n\nPilih rentang:", kb, markdown=True)
        return

    if "Riwayat Transaksi" in t:
        send(chat, "<pre>%s</pre>" % ANSI_STRIP.sub("", revenue_list(15)), KB_MAIN, markdown=True)
        return

    if "Online" in t:
        rows = online_now(10)
        if not rows:
            send(chat, "Tidak ada koneksi aktif dalam 10 menit terakhir.", KB_MAIN)
            return
        body = ["%-12s %8s  %s" % ("AKUN", "KONEKSI", "IP TERAKHIR"), "\u2500" * 42]
        for u, c, ip in rows:
            body.append("%-12s %8d  %s" % (u[:12], c, ip))
        body.append("")
        body.append("Total: %d akun online" % len(rows))
        send(chat, "<b>\U0001F310 Sedang Online</b>\n<pre>%s</pre>" % ANSI_STRIP.sub("", "\n".join(body)), KB_MAIN, markdown=True)
        return

    if "Pengaturan" in t:
        d = read_cfg_json()
        rows = ["\U0001F3EA Toko    : %s" % d.get("store", "-"), ""]
        rows.append("<b>Paket</b>")
        for pk in d["packages"]:
            rt = (pk.get("route") or "cloudflare")
            rshort = {"cloudflare": "cloudflare", "cloudfront": "CloudFront"}.get((rt or "cloudflare").lower(), "cloudflare")
            rows.append("\u2022 %-10s %-10s %d hari \u00b7 %d GB \u00b7 %d IP \u00b7 %s"
                        % (pk["name"], "[" + rshort + "]", pk["days"], pk["gb"], pk["ip"], rupiah(pk["price"])))
        rows.append("")
        rows.append("File: <code>%s</code>" % PKG_FILE)
        kb = [["\u270f\ufe0f Edit Paket", "\u2795 Tambah Paket"],
              ["\U0001F5D1 Hapus Paket", "\U0001F3EA Ubah Nama Toko"],
              ["\u274c Tutup Menu"]]
        send(chat, "\u2699\ufe0f <b>Pengaturan</b>\n\n" + "\n".join(rows), kb, markdown=True)
        return

    if "Ubah Nama Toko" in t:
        STATE[chat] = {"step": "store_name"}
        send(chat, "Nama toko baru (muncul di kartu akun):", KB_CANCEL)
        return

    if "Tambah Paket" in t:
        STATE[chat] = {"step": "pkg_new_route"}
        kb = [["\U0001F310 Cloudflare"], ["\u2601\ufe0f CloudFront"], ["\u274c Batal"]]
        send(chat, "\u2795 <b>Tambah Paket</b>\n\nPaket untuk jalur mana?", kb, markdown=True)
        return

    if "Hapus Paket" in t:
        d = read_cfg_json()
        rows, kb = [], []
        for i, pk in enumerate(d["packages"], 1):
            rows.append("%d. %-10s %s" % (i, pk["name"], rupiah(pk["price"])))
            kb.append([str(i)])
        kb.append(["\u274c Batal"])
        STATE[chat] = {"step": "pkg_del"}
        send(chat, "\U0001F5D1 <b>Hapus Paket</b>\n<pre>%s</pre>\nPilih nomor:" % "\n".join(rows), kb, markdown=True)
        return

    if "Edit Paket" in t:
        d = read_cfg_json()
        rows = []
        for i, pk in enumerate(d["packages"], 1):
            rt = (pk.get("route") or "cloudflare")
            rshort = {"cloudflare": "cloudflare", "cloudfront": "cfront"}.get((rt or "cloudflare").lower(), "cloudflare")
            rows.append("%d. %-10s %-9s %3d h  %4d GB  %2d IP  %s"
                        % (i, pk["name"], rshort, pk["days"], pk["gb"], pk["ip"], rupiah(pk["price"])))
        STATE[chat] = {"step": "pkg_pick"}
        kb = [[str(i)] for i in range(1, len(d["packages"]) + 1)]
        kb.append(["\u274c Batal"])
        send(chat, "\u270f\ufe0f <b>Edit Paket</b>\n<pre>%s</pre>\nPilih nomor paket:" % "\n".join(rows), kb, markdown=True)
        return

    if "Perpanjang" in t:
        us = usernames()
        if not us:
            send(chat, "Belum ada akun.", KB_MAIN)
            return
        rows, row = [], []
        for u in us[:30]:
            row.append(u)
            if len(row) == 3:
                rows.append(row); row = []
        if row:
            rows.append(row)
        rows.append(["\u274c Batal"])
        STATE[chat] = {"step": "ext_pick"}
        send(chat, "\u267b\ufe0f <b>Perpanjang Akun</b>\nPilih akun:", rows, markdown=True)
        return

    if "Status Server" in t:
        send(chat, "<b>Status</b>\n<pre>%s</pre>" % status_text(), KB_MAIN, markdown=True)
        return

    if "Buat Akun" in t:
        STATE[chat] = {"step": "add_name"}
        send(chat, "➕ <b>Buat Akun</b>\n\nKetik username baru:", KB_CANCEL, markdown=True)
        return

    if "Trial" in t:
        send(chat, "⏳ Membuat trial ...")
        run("/usr/local/bin/vpn-user trial 2>&1 || /usr/local/bin/vpn-user add trial-%s 1 2 0.04 2>&1" % int(time.time() % 10000), timeout=90)
        # cari user trial terbaru
        import time as _t
        db2 = read_db()
        cand = [u for u in db2 if u.startswith("trial-")]
        cand.sort(key=lambda u: db2[u].get("exp_date", 0), reverse=True)
        if cand:
            _cur_chat[0] = chat
            text, inline = gen_account(cand[0], extra="🎉 Trial aktif 1 jam (atau sesuai paket trial).")
            send(chat, text, KB_MAIN, markdown=True, inline=inline)
        else:
            send(chat, "Gagal buat trial. Coba lagi.", KB_MAIN)
        return

    if "Edit Akun" in t:
        us = usernames()
        if not us:
            send(chat, "Tidak ada user.", KB_MAIN)
            return
        rows, row = [], []
        for u in us[:30]:
            row.append(u)
            if len(row) == 3:
                rows.append(row); row = []
        if row:
            rows.append(row)
        rows.append(["❌ Batal"])
        STATE[chat] = {"step": "edit_pick"}
        send(chat, "✏️ <b>Edit Akun</b>\nPilih user:", rows, markdown=True)
        return

    if "Unban User" in t:
        us = usernames()
        if not us:
            send(chat, "Tidak ada user.", KB_MAIN)
            return
        rows, row = [], []
        for u in us[:30]:
            row.append(u)
            if len(row) == 3:
                rows.append(row); row = []
        if row:
            rows.append(row)
        rows.append(["❌ Batal"])
        STATE[chat] = {"step": "unban_pick"}
        send(chat, "♻️ <b>Unban User</b>\nPilih user (kuota/hari 0 = tetap):", rows, markdown=True)
        return

    if "Hapus Akun" in t:
        us = usernames()
        if not us:
            send(chat, "Tidak ada user.", KB_MAIN)
            return
        rows, row = [], []
        for u in us[:30]:
            row.append(u)
            if len(row) == 3:
                rows.append(row); row = []
        if row:
            rows.append(row)
        rows.append(["❌ Batal"])
        STATE[chat] = {"step": "del_pick"}
        send(chat, "🗑 <b>Hapus Akun</b>\nPilih user dari tombol:", rows, markdown=True)
        return

    if "Lihat URL" in t:
        us = usernames()
        if not us:
            send(chat, "Tidak ada user.", KB_MAIN)
            return
        rows, row = [], []
        for u in us[:30]:
            row.append(u)
            if len(row) == 3:
                rows.append(row); row = []
        if row:
            rows.append(row)
        rows.append(["❌ Batal"])
        STATE[chat] = {"step": "url_pick"}
        send(chat, "🔗 <b>Lihat URL</b>\nPilih user:", rows, markdown=True)
        return

    if "Restart Xray" in t:
        send(chat, "🔄 <b>Xray direstart (safe)</b>\nStatus: <b>%s</b>" % run("/usr/local/bin/xray-safe-restart 2>&1; systemctl is-active xray", timeout=60), KB_MAIN, markdown=True)
        return

    if "Restart Nginx" in t:
        send(chat, "🌐 <b>Nginx direstart</b>\nStatus: <b>%s</b>" % run("nginx -t 2>&1 && systemctl restart nginx && systemctl is-active nginx", timeout=60), KB_MAIN, markdown=True)
        return

    if "Backup" in t:
        send(chat, "💾 jalan ...")
        send(chat, "💾 <b>Backup selesai</b>\n<pre>%s</pre>" % run("/usr/local/bin/vpn-backup 2>&1 | tail -4", timeout=120), KB_MAIN, markdown=True)
        return

    send(chat, "Pakai tombol menu di bawah.", KB_MAIN)



LAST_URLS = {}      # chat -> [(url, label), ...] dari kartu akun terakhir


def _safe_qr(chat, data):
    try:
        idx = int(data.split(":", 1)[1])
        urls = LAST_URLS.get(chat) or []
        if idx < 0 or idx >= len(urls):
            send(chat, "URL tidak tersedia lagi — buka ulang kartu akun.")
            return
        u, lbl = urls[idx]
        send_qr(chat, u, "QR %s" % lbl)
    except Exception as e:
        send(chat, "ERROR QR: %s" % e)


def _safe_handle(chat, text):
    _TL.chat = chat
    try:
        handle(chat, text)
    except Exception as e:
        send(chat, "ERROR: %s" % e, main_kb())
def main():
    reload_cfg()
    if not TOKEN:
        print("BOT_TOKEN kosong di %s — bot tidak jalan" % CFG)
        return
    print("vpn-menu-bot start; admins=%s" % sorted(ADMINS), flush=True)
    offset = 0
    last_reload = time.time()
    while True:
        if time.time() - last_reload > 300:
            reload_cfg()
            last_reload = time.time()
        res = call("getUpdates", {"offset": offset + 1, "timeout": 30,
                                  "allowed_updates": ["message", "callback_query"]})
        if not res or not res.get("ok"):
            time.sleep(3)
            continue
        for u in res.get("result", []):
            offset = u["update_id"]

            # --- tombol QR (inline callback) ---
            cb = u.get("callback_query")
            if cb:
                cchat = (cb.get("message") or {}).get("chat", {}).get("id")
                cdata = cb.get("data") or ""
                cid = cb.get("id")
                if cchat in ADMINS and cdata.startswith("qr:"):
                    try:
                        call("answerCallbackQuery", {"callback_query_id": cid, "text": "Membuat QR..."})
                    except Exception:
                        pass
                    threading.Thread(target=_safe_qr, args=(cchat, cdata), daemon=True).start()
                    continue
                if cchat in ADMINS and cdata.startswith("tpl:"):
                    try:
                        call("answerCallbackQuery", {"callback_query_id": cid, "text": "Menyiapkan pesan..."})
                    except Exception:
                        pass
                    nm = cdata.split(":", 1)[1]
                    body = build_template(nm)
                    # kirim sebagai pesan yang bisa di-forward (tanpa parse mode)
                    send(cchat, body, KB_MAIN)
                    # tombol salin per URL
                    us = build_urls(nm)
                    if us:
                        ik = {"inline_keyboard": [
                            [{"text": "\U0001F4CB Salin " + lbl, "copy_text": {"text": u}}]
                            for u, lbl in us]}
                        send(cchat, "\u2191 Pesan di atas siap di-forward ke pelanggan.\n\nAtau salin link satu per satu:", KB_MAIN, inline=ik)
                    else:
                        send(cchat, "\u2191 Pesan di atas siap di-forward ke pelanggan.")
                    continue

            msg = u.get("message") or {}
            chat = (msg.get("chat") or {}).get("id")
            text = msg.get("text") or ""
            if chat is None or not text:
                continue
            if chat not in ADMINS:
                continue        # allowlist: selain admin diabaikan
            threading.Thread(target=_safe_handle, args=(chat, text), daemon=True).start()


if __name__ == "__main__":
    main()
