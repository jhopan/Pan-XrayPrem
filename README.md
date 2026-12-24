# 👑 XrayLite PREMIUM by JhopanStore

**Lightweight VPN Server dengan Fitur "Super-Panel" berbasis CLI (Xray Fallback + VLESS)**

Ini adalah gudang **Private/Premium**. Script ini menyajikan fitur komersial setingkat Panel Web (Auto Ban Kuota, IP Limit, dll), namun tetap mempertahankan konsumsi RAM sekecil script polosan (~40 MB). Didesain khusus untuk Seller VPN.

---

## ✨ Fitur Premium (Eksklusif)

- 👑 **Xray Fallback Architecture** - Xray memegang Port 443 + SSL untuk mendeteksi *Real IP* klien secara akurat. Nginx mundur ke port 80 & 8080 sebagai tameng anti-DPI.
- 👑 **Limit Kuota (Byte-Level)** - Otomatis memutus koneksi (Banned) secara instan via API jika kuota user habis.
- 👑 **Limit Device / Multi-Login (Smart Penalty)** - Mendeteksi sharing akun via Access Log. Jika tembus limit, user kena IP Penalty (Mati 5 Menit).
- 👑 **Auto-Unban 5 Menit** - Sistem mengampuni user *IP Banned* secara otomatis tanpa campur tangan Admin.
- 👑 **Auto-Expired (Masa Aktif)** - Mematikan akun secara otomatis sesuai hari kalender (Unix Timestamp) yang ditentukan.
- 👑 **1-Klik Akun Trial** - Menu otomatis membuatkan akun `trial-xxxx` (1GB, 2 Device, Expired dalam 1 Jam).
- 👑 **Notifikasi Telegram Bot** - Mengirim pesan ke HP Admin secara *real-time* setiap kali ada user yang di-Banned, Expired, atau Unbanned. (Zero RAM usage via cURL).
- 👑 **Notifikasi Telegram Cloud (Multi-VPS)** - Pusat notif berbasis Cloudflare Worker: pairing sekali via kode (menu 14), semua event ban/unban/expired/IP baru masuk 1 chat dengan label server, plus **laporan harian otomatis 07:00 WIB** (pemakaian, rata-rata/hari, sisa hari, per server). Tanpa bot/token di VPS — token aman di Worker.
- 👑 **Live User Management (Tanpa Disconnect)** - Tambah/hapus/trial user lewat Xray HandlerService API: user baru langsung aktif tanpa restart, koneksi user lain **tidak terganggu**. Restart hanya fallback.
- 👑 **Backup & Restore Database** - Migrasi ratusan akun ke VPS baru (Re-inject UUID massal) hanya dengan 1 kali klik.
- 👑 **Auto Backup GitHub Cloud** - Backup otomatis tiap jam ke repo GitHub private. 1 file `backup-latest.tar.gz` per folder (overwrite). Skip otomatis kalau data tidak berubah — repo tidak bengkak, VPS tetap bersih.
- 👑 **Multi-VPS satu repo** - Satu repo GitHub untuk banyak VPS (folder terpisah per VPS). Restore bisa ambil backup dari VPS mana pun.
- 👑 **Restore simpel** - Restore via menu: pilih folder VPS → ambil backup terbaru → inject UUID → restart Xray. Migrasi VPS < 10 menit. Restore wajib setup backup dulu (tidak bisa jalan tanpa config).
- 👑 **Speed Cap VPS (Dua Arah)** - Batasi bandwidth total VPS (ingress + egress) via kernel `tc cake` + IFB. Melindungi dari suspend provider yang melarang bandwidth tinggi (misal ambang 30 MB/s). Mode COMBO (1 angka dua arah) atau SPLIT (download/upload terpisah), satuan mbps sama seperti speedtest. Otomatis restore setelah reboot. ConnLimit per-IP anti user rakus multi-koneksi.
- 👑 **ConnLimit (Anti-Hoarder)** - Batasi max koneksi TCP paralel per IP (default 8). User dengan download manager 30 koneksi langsung diputus sisanya; user normal (browser/gaming) tidak terasa.
- 👑 **Safe Reinstall** - Install ulang script di VPS yang sama TIDAK AKAN merusak/menimpa database user yang sudah ada.
- 👑 **Ban/Unban Tanpa Disconnect** - Monitor kuota & IP-penalty kini lewat Xray HandlerService API (live): user yang di-ban keluar sendirian, koneksi user lain tetap hidup. Restart penuh hanya fallback jika live API gagal.
- 👑 **Self-Healing & Anti-Corruption** - `xray-safe-restart`: validasi config (`xray run -test`) sebelum restart — config rusak tidak akan mematikan Xray (tetap jalan config lama). Semua penulis database (usage.json) pakai atomic write (tmp+rename) + `flock` — crash/disk penuh tidak merusak data, tidak ada tabrakan tulis antar proses.
- 👑 **TLS & Sertifikat Kokoh** - Fix izin Let's Encrypt otomatis (anti "permission denied" saat Xray start), plus renewal hook: sertifikat diperbarui → Xray langsung reload tanpa menunggu restart harian. `LimitNOFILE 512000` untuk koneksi banyak, time sync (timesyncd) dijamin aktif untuk akurasi expired/ban.

*Fitur Core XrayLite tetap ada: VLESS, DNS Cache, Zero Routing Overhead, Auto SSL Let's Encrypt, Official Speedtest (Ookla), dll.*

---

## 🚀 Quick Install

Gunakan link private/enkripsi Anda untuk mendistribusikan script ini.
Untuk setup di VPS percobaan:

```bash
sudo bash install.sh
```

**Setelah install selesai, ketik:**
```bash
menu
```

---

## 📊 Resource Usage

Fitur dewa, RAM merakyat.

| Component | Memory | Disk | Notes |
|-----------|--------|------|-------|
| Xray (Fallback Port 443)| **~30 MB** | 15 MB | Handle VPN & IP Detection |
| Nginx (Port 80/8080) | 8 MB | 10 MB | HTTP Redirect & Web Tameng |
| vpn-monitor (Cronjob) | **0 MB** | 1 MB | Jalan 1 dtk tiap 5 menit |
| **TOTAL** | **~40 MB** | **~31 MB** | Super lancar di VPS 512MB |

---

## 📝 Installation & Setup

### Interactive Setup
Installer akan meminta beberapa data tambahan:
```text
Domain: vpn.domain.com
Email SSL: admin@domain.com
Username Pertama: boss
Telegram Bot Token (Opsional): 123456789:ABCdefGHI...
Telegram Chat ID: 987654321
Pilih Timezone: 1 (WIB)
Pasang speed limit? [y/N]
  → Y: pilih mode (COMBO/SPLIT) + angka cap (mbps)
  → N: full speed (bisa dipasang nanti via menu 12)
```

### Speed Cap (Opsional, direkomendasikan)
Melindungi VPS dari suspend provider yang melarang bandwidth tinggi.

```text
/etc/vpn-ratelimit.conf
  MODE=combo          # combo | split | off
  TOTAL_MBPS=208      # dipakai MODE=combo (dua arah)
  INGRESS_MBPS=208    # dipakai MODE=split (download)
  EGRESS_MBPS=208     # dipakai MODE=split (upload)
  CONNLIMIT=8         # max koneksi per IP, 0 = mati
```

Contoh: provider ambang 30 MB/s = 240 mbps → set `TOTAL_MBPS=208`
(26 MB/s) biar selamanya di bawah ambang. Atur via **menu 12** —
nyalakan/matikan/ganti angka live tanpa restart.

Cara kerja: `tc cake` (egress) + `tc ingress → IFB` (ingress),
fairness per-flow bawaan cake melindungi ping gamer dari user
download rakus. Persisten otomatis setelah reboot (`@reboot`).

### Notifikasi Telegram Cloud (Opsional)
Notif multi-VPS terpusat via Cloudflare Worker + laporan harian.

```text
1. Telegram: /start ke bot notif → dapat KODE PAIRING
2. VPS: menu → 14. Notifikasi Telegram (Cloud) → opsi 1
   → masukkan kode + nama server (misal: toko-budi)
3. Selesai — otomatis selamanya:
   🔴 ban kuota   🟡 IP penalty   🟢 unban   🟣 expired
   📊 Laporan harian 07:00 WIB (pakai, rata-rata/hari,
      device, sisa hari — per server)
```

Kontrol dari bot: `/status` (daftar server ter-pair).
Matikan: menu 14 → opsi 3. Multi-VPS: ulangi pairing
di tiap VPS (1 kode per VPS) — semua masuk 1 chat.

### Live User Management
Tambah/hapus/trial user **tanpa restart Xray** — koneksi
user lain tetap hidup. Via Xray HandlerService API
(`xray api adu/rmu`). Restart hanya fallback kalau API gagal.

---

## ⚡ Ultra Minimal Configuration

XrayLite menggunakan **Ultra Minimal config** yang dioptimasi untuk:
- 🎮 **Gaming:** Ping overhead minimal (0-5ms), stabil untuk Mobile Legends, PUBG, Free Fire
- 📺 **Streaming:** DNS cache untuk YouTube/Netflix (repeat query instant)
- 💾 **Memory:** 30 MB RAM (25% lebih ringan dari default Xray)

### Key Optimizations

1. **DNS Cache with Cloudflare + Google**
   - Cloudflare 1.1.1.1 (fastest DNS globally)
   - Google 8.8.8.8 (backup)
   - First query: 10-30ms, Repeat: **0ms (instant)**

2. **Zero Routing Overhead**
   - No GeoIP database loading (-5 MB)
   - No routing rules (-1 MB, -5ms per request)
   - AsIs strategy (skip DNS at routing, -10-30ms)

3. **Minimal Sniffing**
   - HTTP + TLS only (no QUIC overhead)
   - Optimal for DNS cache benefit

### Performance Results

| Metric | Before | After | Improvement |
|--------|--------|-------|-------------|
| Memory | 40 MB | **30 MB** | **-25%** |
| Ping overhead | 15-35ms | **0-5ms** | **85% faster** |
| Game ping | 50-80ms | **30-60ms** | **-20ms** |
| YouTube repeat | 2-3s | **1-2s** | **2x faster** |

---

## 🎮 Interactive Menu

Ketik `menu` untuk akses menu interaktif super lengkap:

```text
╔════════════════════════════════════════════════════════════════╗
║                    Menu Options                                ║
╚════════════════════════════════════════════════════════════════╝

  1. Tambah akun baru
  2. Buat Akun Trial (1 Jam)
  3. Hapus akun
  4. Edit Akun (Tambah Kuota / Perpanjang)
  5. Lihat VLESS URL
  6. Backup & Restore (Cloud GitHub)
  7. Setting Telegram Bot
  8. Restart Services (Xray & Nginx)
  9. Cek Logs
  10. Update System
  11. Test Speed (Speedtest)
  12. Speed Cap VPS
  0. Keluar
```

**Live Tabel Active Users:**
Di atas menu selalu tampil tabel Live yang berisi data user Anda:
`No | Username (IP) | Status | Usage (GB) | Limit (GB) | Expired Date`

---

## 📚 Advanced User Management (CLI)

Anda bisa mengelola user tanpa harus masuk ke menu, langsung dari terminal:

```bash
# Bikin User Premium (Misal: Limit 50GB, Limit 2 Device, Masa Aktif 30 Hari)
sudo vpn-user add <username> 50 2 30

# Bikin User Unlimited (Tanpa Kuota/IP/Expired)
sudo vpn-user add <username> 0 0 0

# Tambah Kuota 10GB & Perpanjang 15 Hari
sudo vpn-user edit <username> 10 15

# Delete user
sudo vpn-user delete <username>

# Show VLESS URLs for user (Direct + CloudFront)
sudo vpn-user url <username>
```

**Examples:**

```bash
sudo vpn-user list
# Output:
# Active Users:
#   1 | john            | active   | 0.00 GB      | 50 GB      | 15-Sep-2026
#   2 | trial-a1b2      | active   | 0.00 GB      | 1 GB       | 13-Aug-2026

sudo vpn-user delete john
# Output:
# ✓ User 'john' deleted successfully!

sudo vpn-user url trial-a1b2
# Output:
# ═══════════════════════════════════════════════════════════════
# VLESS URLs for 'trial-a1b2'
# UUID: 987fcdeb-51a2-43d7-9012-345678901234
# ═══════════════════════════════════════════════════════════════
# 
# 【 1. Direct (via Cloudflare) 】
# vless://987fcdeb...@neva.jhopanstore.my.id:443?...#VPN-trial-a1b2
# 
# 【 2. CloudFront (AWS CDN) 】
# vless://987fcdeb...@d20lw4l1domvh8.cloudfront.net:443?...#VPN-CloudFront-trial-a1b2
```

---

### Service Management

```bash
# Check Xray status
sudo systemctl status xray

# Restart Xray
sudo systemctl restart xray

# Check Nginx status
sudo systemctl status nginx

# Restart Nginx
sudo systemctl restart nginx

# Check logs
sudo tail -f /var/log/xray/error.log
sudo tail -f /var/log/nginx/error.log
```

---

### Bandwidth Monitoring (vnstat)

```bash
# Show bandwidth summary
vnstat

# Live monitoring (real-time)
vnstat -l

# Daily stats
vnstat -d

# Monthly stats
vnstat -m

# Yearly stats
vnstat -y

# Reset stats
sudo vnstat --cleartop
```

**Example Output:**

```
                      rx      /      tx      /     total    /   estimated
 Interface: eth0
     today:    125.4 MiB  /   89.2 MiB  /   214.6 MiB  /     280 MiB
   current:    125.4 MiB  /   89.2 MiB  /   214.6 MiB
      last:      1.2 GiB  /   890 MiB   /     2.1 GiB  /    2.5 GiB
     month:      3.5 GiB  /   2.4 GiB   /     5.9 GiB  /    8.0 GiB
```

---

### Speed Test (Official Ookla)

```bash
# Test internet speed
speedtest

# Test dengan persetujuan otomatis
speedtest --accept-license --accept-gdpr
```

**Via Menu:**
- Buka menu: `menu`
- Pilih opsi: `11` (Test speed)

---

### Monitoring & Maintenance

```bash
# Check memory usage
free -h

# Check disk usage
df -h /

# Check SSL certificate
sudo certbot certificates

# Check cron jobs
sudo crontab -l

# Check Xray config
sudo cat /usr/local/etc/xray/config.json | jq

# Test Nginx config
sudo nginx -t

# Reload Nginx (after config changes)
sudo systemctl reload nginx
```

---

### Stabilitas & Self-Healing

| Komponen | Perilaku |
|----------|----------|
| `xray-safe-restart` | Validasi config (`xray run -test`) sebelum restart. Config korup → restart DIBATALKAN, Xray tetap hidup dengan config lama. |
| `usage.json` (atomic) | Semua update DB tulis ke `.tmp` lalu `os.replace()`. Crash/disk penuh = file asli utuh. |
| `flock` | `vpn-monitor`, `vpn-user`, `vpn-backup` satu lock `/var/lock/vpn-monitor.lock` — tidak ada tabrakan tulis. |
| Ban/Unban live | Via `xray api rmu/adu` (HandlerService). User lain tidak terputus. Restart hanya fallback. |
| Cert renew hook | `/etc/letsencrypt/renewal-hooks/deploy/restart-xray.sh` — cert baru langsung terpakai. |
| Let's Encrypt perms | Installer set 755 pada `live/` + `archive/` — anti `permission denied` saat Xray start. |
| `LimitNOFILE` | 512000 via systemd override (`/etc/systemd/system/xray.service.d/limits.conf`). |
| Time sync | `systemd-timesyncd` dijamin aktif — expired & ban-window akurat. |

Semua fitur di atas terpasang otomatis oleh installer (v1.2+). Untuk VPS lama: jalankan ulang installer (Safe Reinstall) atau pasang manual sesuai tabel.

## 🔧 Configuration Files

| File | Purpose |
|------|---------|
| `/usr/local/etc/xray/config.json` | Xray configuration |
| `/etc/xray/usage.json` | Database User (IP, Kuota, Status) |
| `/etc/nginx/sites-available/vpn` | Nginx configuration |
| `/etc/letsencrypt/live/<domain>/` | SSL certificates |
| `/usr/local/bin/vpn-user` | User management script |
| `/usr/local/bin/vpn-monitor` | Auto-Ban & Penalty Cronjob script |
| `/usr/local/bin/menu` | Interactive menu script |
| `/etc/logrotate.d/xray` | Log rotation config |
| `/var/log/xray-backup/` | Arsip Access Log (Audit IP) |
| `/root/.vpn-domain` | Domain name (used by vpn-user) |
| `/root/.vpn-telegram` | Telegram Bot API Config |

---

## 📈 Performance

### Expected Performance

```
Speed: 50-80 Mbps (tergantung network)
Latency: 60-100ms (tergantung lokasi)
Stability: 99.9% uptime
Concurrent Users: 1-5 (personal use)
Max Users: ~50 (theoretical)
```

### Optimization Features

- ✅ VLESS protocol (lightweight)
- ✅ WebSocket transport (good compatibility)
- ✅ TLS encryption (secure)
- ✅ Nginx reverse proxy (efficient)
- ✅ Warning-only logging (minimal overhead)
- ✅ Daily restart (prevent memory leak)

---

## 🛡️ Security

### Security

- ✅ Xray Fallback (Port 443 HTTPS)
- ✅ VLESS + TLS encryption
- ✅ Auto Penalty / Banned System (via Cronjob Log Scrapping)
- ✅ UUID authentication (per user)
- ✅ Nginx port 80 & 8080 (sebagai tameng Web)
- ✅ SSL/TLS (Let's Encrypt auto-renewal)

### Commercial Ready

Setup ini dirancang untuk Seller VPN kelas menengah-atas yang membutuhkan sistem otomatis tanpa mau memberatkan RAM VPS dengan Docker/Panel Web. Sangat ringan, sangat kuat.

---

## 🔄 Automated Maintenance

### Daily Restart (Cron Job)

```
Schedule: 00:00 (timezone yang kamu pilih)
Command: systemctl restart xray
Purpose: Clear memory, prevent memory leak
Downtime: 1-3 seconds
```

### Log Rotation

```
Schedule: Daily
Retention: 7 days
Compression: Enabled
Purpose: Prevent disk full
```

### SSL Auto-Renewal

```
Schedule: Every 12 hours (certbot timer)
Renewal: 30 days before expiry
Purpose: Prevent SSL expiry
```

---

## 🐛 Troubleshooting

### Issue: VPN tidak bisa connect

```bash
# 1. Check Xray status
sudo systemctl status xray

# 2. Check Nginx status
sudo systemctl status nginx

# 3. Check error logs
sudo tail -50 /var/log/xray/error.log
sudo tail -50 /var/log/nginx/error.log

# 4. Test VLESS endpoint
curl -I https://yourdomain.com/vless
# Expected: HTTP 400 (normal, karena bukan VLESS client)

# 5. Restart services
sudo systemctl restart xray
sudo systemctl restart nginx
```

---

### Issue: SSL certificate error

```bash
# Check certificate
sudo certbot certificates

# Manual renewal
sudo certbot renew

# Force renewal
sudo certbot renew --force-renewal

# Check Nginx config
sudo nginx -t
```

---

### Issue: High memory usage

```bash
# Check memory
free -h

# Check Xray memory
sudo systemctl status xray | grep Memory

# Manual restart
sudo systemctl restart xray

# Check cron job
sudo crontab -l
# Should have: 0 17 * * * systemctl restart xray
```

---

### Issue: Disk full

```bash
# Check disk usage
df -h /

# Check log size
sudo du -sh /var/log/xray/

# Clear logs manually
sudo truncate -s 0 /var/log/xray/error.log

# Restart Xray
sudo systemctl restart xray

# Check logrotate
sudo logrotate -d /etc/logrotate.d/xray
```

---

### Issue: Menu tidak terinstall

```bash
# Download menu.sh dari GitHub
wget https://raw.githubusercontent.com/jhopan/Pan-XrayPrem/main/menu.sh

# Install menu
sudo mv menu.sh /usr/local/bin/menu
sudo chmod +x /usr/local/bin/menu

# Test menu
menu
```

---

### Issue: speedtest-cli tidak terinstall

```bash
# Install speedtest-cli
pip3 install speedtest-cli

# Test speed
speedtest --simple
```

---

## 📦 Uninstall

```bash
# Stop services
sudo systemctl stop xray
sudo systemctl stop nginx

# Remove packages
sudo apt-get purge -y nginx certbot python3-certbot-nginx vnstat speedtest-cli
sudo apt-get autoremove -y

# Remove Xray
sudo bash -c "$(curl -L https://github.com/XTLS/Xray-install/raw/main/install-release.sh)" @ remove

# Remove config files
sudo rm -rf /usr/local/etc/xray/
sudo rm -rf /etc/nginx/sites-available/vpn
sudo rm -rf /etc/nginx/sites-enabled/vpn
sudo rm -f /usr/local/bin/vpn-user
sudo rm -f /usr/local/bin/menu
sudo rm -f /etc/logrotate.d/xray
sudo rm -f /root/.vpn-domain

# Remove cron jobs
sudo crontab -e
# Delete: 0 17 * * * systemctl restart xray

# Remove SSL certificates
sudo rm -rf /etc/letsencrypt/live/yourdomain.com/
sudo rm -rf /etc/letsencrypt/archive/yourdomain.com/
sudo rm -rf /etc/letsencrypt/renewal/yourdomain.com.conf

# Optional: Remove vnstat data
sudo rm -rf /var/lib/vnstat/
```

---

## 🆕 Update

```bash
# Update Xray
sudo bash -c "$(curl -L https://github.com/XTLS/Xray-install/raw/main/install-release.sh)" @ install

# Update menu script
wget https://raw.githubusercontent.com/jhopan/Pan-XrayPrem/main/menu.sh
sudo mv menu.sh /usr/local/bin/menu
sudo chmod +x /usr/local/bin/menu

# Update system packages
sudo apt-get update
sudo apt-get upgrade -y

# Restart services
sudo systemctl restart xray
sudo systemctl restart nginx
```

**Note:** Installer script ini tidak auto-update. Update manual sesuai kebutuhan untuk avoid breaking changes.

---

## 📚 FAQ

### Q: Berapa maksimal users yang bisa ditampung?

**A:** Theoretical max ~50 users dengan VPS specs:
- RAM: 1 GB
- CPU: 1 core
- Network: 1 Gbps

Untuk personal use (1-5 users), setup ini sangat stabil dan efisien.

---

### Q: Game lag/disconnect setelah 5 menit (ping timeout)?

**A:** Ini disebabkan oleh **WebSocket idle timeout**. Game seperti Mobile Legends kirim packet jarang saat idle, sehingga Xray/Nginx menganggap connection idle dan menutupnya.

**Gejala:**
- ✅ Connect VPN: OK
- ✅ Game awal: Lancar
- ✅ YouTube/browsing: Tetap jalan
- ❌ Setelah <5 menit: Game stuck (ping timeout)

**Root Cause:**
1. Xray `connIdle` default = 300 detik (5 menit)
2. Nginx `keepalive_timeout` default = 75 detik
3. TCP keepalive terlalu lama (7200 detik)

**Solusi (Apply jika mengalami masalah):**

**1. Fix Xray Policy (Critical):**
```bash
sudo nano /usr/local/etc/xray/config.json

# Tambahkan setelah "routing": { ... }, sebelum closing bracket:
"policy": {
  "levels": {
    "0": {
      "handshake": 4,
      "connIdle": 0,
      "uplinkOnly": 0,
      "downlinkOnly": 0
    }
  }
}

# Save & restart
sudo systemctl restart xray
```

**2. Fix Nginx Keepalive:**
```bash
sudo nano /etc/nginx/sites-available/vpn

# Tambahkan di dalam location /vless (setelah proxy_send_timeout):
keepalive_timeout 3600s;

# Save & restart
sudo nginx -t && sudo systemctl restart nginx
```

**3. Fix TCP Keepalive (Optional):**
```bash
# Temporary
sudo sysctl -w net.ipv4.tcp_keepalive_time=300
sudo sysctl -w net.ipv4.tcp_keepalive_intvl=30
sudo sysctl -w net.ipv4.tcp_keepalive_probes=5

# Permanent
echo "net.ipv4.tcp_keepalive_time=300" | sudo tee -a /etc/sysctl.conf
echo "net.ipv4.tcp_keepalive_intvl=30" | sudo tee -a /etc/sysctl.conf
echo "net.ipv4.tcp_keepalive_probes=5" | sudo tee -a /etc/sysctl.conf
```

**Result:**
- ✅ Game stabil >30 menit
- ✅ No disconnect
- ✅ Ping tetap mungil

---

### Q: Apakah bisa tambah protocol lain (VMess, Trojan)?

**A:** Bisa, tapi tidak recommended untuk setup ini. XRAY-VLESS-LITE dirancang untuk VLESS only agar lightweight dan simple.

Jika butuh multi-protocol, consider menggunakan Marzban atau XRAY-MANTAP.

---

### Q: Apakah bisa dipakai bersamaan dengan Cloudflare Tunnel?

**A:** YA, BISA!

- XrayLite (VLESS) pakai **TCP port 443**
- Cloudflare Tunnel (QUIC) pakai **UDP port 443**
- **Tidak ada konflik** karena protokol berbeda

**Best practice:**
- ✅ XrayLite untuk VPN (direct connection)
- ✅ Cloudflare Tunnel untuk expose web app/API
- ❌ Jangan route VLESS traffic lewat CF Tunnel (tidak optimal)

---

### Q: Kenapa menu.sh tidak terinstall otomatis?

**A:** Installer sekarang sudah auto-download menu.sh dari GitHub!

Jika masih tidak terinstall, install manual:
```bash
wget https://raw.githubusercontent.com/jhopan/Pan-XrayPrem/main/menu.sh
sudo mv menu.sh /usr/local/bin/menu
sudo chmod +x /usr/local/bin/menu
```

---

### Q: Bagaimana cara test speed server?

**A:** Ada 2 cara:

**Via Menu:**
```bash
menu
# Pilih opsi: 10 (Test speed)
```

**Via Command Line:**
```bash
speedtest --simple
```

---

### Q: Apa itu CloudFront dan bagaimana cara setup?

**A:** CloudFront adalah **AWS CDN** yang bisa dipakai sebagai layer tambahan untuk bypass DPI dan potensi zero-rated.

**Keuntungan:**
- ✅ **Zero-rated potential** - Kuota Ilmupedia/Edukasi Telkomsel mungkin gratis
- ✅ **Bypass DPI/throttle** - ISP lihat traffic ke CloudFront (trusted CDN)
- ✅ **Multiple edge locations** - Jakarta, Singapore, dll (auto-routing)
- ✅ **High availability** - 99.9% SLA CloudFront

**Setup CloudFront:**
1. Buat distribution di AWS CloudFront Console
2. Origin: Domain VPS kamu (contoh: neva.jhopanstore.my.id)
   - Protocol: **HTTPS only** ✅
   - Port: **443**
   - Minimum Origin SSL: **TLSv1.2**
3. Behavior Settings:
   - Allowed HTTP Methods: **GET, HEAD, OPTIONS, PUT, POST, PATCH, DELETE** ✅
   - Cache Policy: **CachingDisabled** ✅
   - Origin Request Policy: **AllViewer** ✅
4. General Settings:
   - Supported HTTP Versions: **HTTP/2 and HTTP/3** ✅ (HTTP/3 WAJIB untuk WebSocket!)
5. Catat CloudFront domain (contoh: d20lw4l1domvh8.cloudfront.net)
6. Tunggu deployment selesai (5-15 menit, status: "Deployed")
7. **Saat install XrayLite**, input CloudFront domain ketika ditanya
8. Setiap user yang dibuat akan otomatis dapat 2 URLs: Direct + CloudFront

**Testing:**
- Test dengan kuota reguler dulu
- Kalau jalan, test dengan kuota Ilmupedia
- Cek kuota: `*123#` (Telkomsel) setelah browsing 10 menit
- Kalau kuota tidak berkurang = Zero-rated! 🎉

**Latency:**
- Direct VPS: ~50-80ms
- Via CloudFront: ~80-100ms (+20ms overhead CloudFront edge)

**Trade-off:** +20ms latency vs zero-rated potential & bypass DPI

---

## 📞 Support

Untuk pertanyaan atau issue, silakan:
1. Check troubleshooting section di atas
2. Review logs: `sudo journalctl -u xray -n 50`
3. Test config: `sudo nginx -t`

---

## 📄 License

This project is for personal and educational use.

---

## 👤 Author

**JhopanStore**

- GitHub: [@jhopan](https://github.com/jhopan)
- Repository: [XrayLiteByJhopanStore](https://github.com/jhopan/Pan-XrayPrem)

---

## 🙏 Credits

- [Xray-core](https://github.com/XTLS/Xray-core) - Xray proxy
- [Nginx](https://nginx.org/) - Web server
- [Let's Encrypt](https://letsencrypt.org/) - Free SSL certificates
- [Certbot](https://certbot.eff.org/) - SSL automation
- [vnstat](https://humdi.net/vnstat/) - Network monitor
- [speedtest-cli](https://github.com/sivel/speedtest-cli) - Speed test

---

**Made with ❤️ by JhopanStore**

---

## ⚠️ ATURAN DEPLOY

**JANGAN pernah push/deploy/SSH ke server mana pun (termasuk `vps-jhopanneva`,
`laptop-debian`) tanpa perintah eksplisit dari pemilik.**

- Uji semua perubahan di WSL / lokal dulu.
- `vps-jhopanneva` = VPS produksi milik user → **jangan disentuh**.
- Menjalankan `corecheck` tanpa argumen di instalasi lama bisa memicu
  kill-switch (BEAT_URL kosong dianggap offline >72 jam → xray distop).
  Versi 1.6.3 ke atas sudah aman (guard + auto-hapus lock).
