#!/bin/bash

# ============================================================================
# XRAY-VLESS-LITE Interactive Menu
# Version: 2.7.1 - Premium (notif cloud dihapus, bot on/off)
# ============================================================================

# Colors
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
PURPLE='\033[0;35m'
CYAN='\033[0;36m'
GRAY="\033[0;90m"
NC='\033[0m' # No Color

# Check root
if [ "$EUID" -ne 0 ]; then
    echo -e "${RED}Error: Script harus dijalankan sebagai root!${NC}"
    echo -e "Gunakan: ${YELLOW}sudo menu${NC}"
    exit 1
fi

# Functions
get_system_info() {
    # OS
    if [ -f /etc/os-release ]; then
        . /etc/os-release
        OS_INFO="$NAME $VERSION_ID"
    else
        OS_INFO="Unknown"
    fi
    
    # RAM
    RAM_TOTAL=$(free -m | awk 'NR==2{printf "%s", $2}')
    RAM_USED=$(free -m | awk 'NR==2{printf "%s", $3}')
    RAM_FREE=$(free -m | awk 'NR==2{printf "%s", $4}')
    RAM_PERCENT=$(free | awk 'NR==2{printf "%.1f", $3*100/$2}')
    
    # CPU
    CPU_USAGE=$(top -bn1 | grep "Cpu(s)" | awk '{print $2}' | cut -d'%' -f1)
    CPU_CORES=$(nproc)
    
    # Disk
    DISK_TOTAL=$(df -h / | awk 'NR==2{print $2}')
    DISK_USED=$(df -h / | awk 'NR==2{print $3}')
    DISK_FREE=$(df -h / | awk 'NR==2{print $4}')
    DISK_PERCENT=$(df -h / | awk 'NR==2{print $5}')
    
    # Uptime
    UPTIME=$(uptime -p | cut -d' ' -f2-)
    
    # Load average
    LOAD_AVG=$(cat /proc/loadavg | awk '{print $1, $2, $3}')
}

get_vpn_info() {
    # Domain
    if [ -f /root/.vpn-domain ]; then
        DOMAIN=$(cat /root/.vpn-domain)
    else
        DOMAIN="Not configured"
    fi
    
    # IP
    IP=$(curl -s ifconfig.me 2>/dev/null || echo "Unknown")
    
    # Xray version
    XRAY_VERSION=$(xray version 2>/dev/null | head -1 | cut -d' ' -f2 || echo "Not installed")
    
    # Nginx version
    NGINX_VERSION=$(nginx -v 2>&1 | cut -d'/' -f2 || echo "Not installed")
    
    # Xray status
    if systemctl is-active --quiet xray; then
        XRAY_STATUS="Running"
        XRAY_COLOR="$GREEN"
    else
        XRAY_STATUS="Stopped"
        XRAY_COLOR="$RED"
    fi
    
    # Nginx status
    if systemctl is-active --quiet nginx; then
        NGINX_STATUS="Running"
        NGINX_COLOR="$GREEN"
    else
        NGINX_STATUS="Stopped"
        NGINX_COLOR="$RED"
    fi
    
    # Users count
    CONFIG_FILE='/usr/local/etc/xray/config.json'
    if [ -f "$CONFIG_FILE" ]; then
        USER_COUNT=$(python3 -c "
import json
try:
    config=json.load(open('$CONFIG_FILE'))
    try:
        print(len(config['inbounds'][1]['settings']['clients']))
    except IndexError:
        print(len(config['inbounds'][0]['settings']['clients']))
except:
    print('0')
" 2>/dev/null || echo "0")
    else
        USER_COUNT="0"
    fi
}

get_bandwidth_info() {
    # Check if vnstat is installed
    if command -v vnstat &> /dev/null; then
        # Today's bandwidth
        BW_TODAY_RX=$(vnstat --oneline 2>/dev/null | cut -d';' -f4 || echo "N/A")
        BW_TODAY_TX=$(vnstat --oneline 2>/dev/null | cut -d';' -f5 || echo "N/A")
        BW_TODAY_TOTAL=$(vnstat --oneline 2>/dev/null | cut -d';' -f6 || echo "N/A")
        
        # Monthly bandwidth
        BW_MONTH_RX=$(vnstat --oneline 2>/dev/null | cut -d';' -f10 || echo "N/A")
        BW_MONTH_TX=$(vnstat --oneline 2>/dev/null | cut -d';' -f11 || echo "N/A")
        BW_MONTH_TOTAL=$(vnstat --oneline 2>/dev/null | cut -d';' -f12 || echo "N/A")
        
        VNSTAT_INSTALLED=true
    else
        VNSTAT_INSTALLED=false
    fi
}

# Pilih user via nomor (urutan sama persis dengan list_users table)
# Output global: PICKED_USERNAME (kosong = batal)
pick_user() {
    list_users
    read -p "Pilih No user (ENTER=batal): " PICK_NO
    PICKED_USERNAME=""
    [ -z "$PICK_NO" ] && return

    PICKED_USERNAME=$(python3 << EOF_PY
import json

pick = "$PICK_NO"

CONFIG_FILE = '/usr/local/etc/xray/config.json'
USAGE_DB = '/etc/xray/usage.json'

try:
    with open(CONFIG_FILE) as f:
        config = json.load(f)
except Exception:
    print("")
    exit(0)

try:
    with open(USAGE_DB) as f:
        db = json.load(f)
except Exception:
    db = {}

try:
    clients = config['inbounds'][1]['settings']['clients']
except IndexError:
    clients = config['inbounds'][0]['settings']['clients']

all_users = set()
for c in clients:
    all_users.add(c.get('email', 'unnamed'))
for u in db.keys():
    all_users.add(u)

users = sorted(all_users)
idx = int(pick) - 1 if pick.isdigit() else -1
if 0 <= idx < len(users):
    print(users[idx])
EOF_PY
)
    if [ -z "$PICKED_USERNAME" ]; then
        echo -e "${RED}No tidak valid!${NC}"
    fi
}

list_users() {
    echo ""
    echo -e "${CYAN}─── Daftar Akun ───${NC}"
    echo ""

    CONFIG_FILE='/usr/local/etc/xray/config.json'
    USAGE_DB='/etc/xray/usage.json'

    if [ -f "$CONFIG_FILE" ]; then
        python3 << EOF_PY
import json
import os

try:
    with open('$CONFIG_FILE', 'r') as f:
        config = json.load(f)
except:
    print('  (config file error)')
    exit(0)

try:
    with open('$USAGE_DB', 'r') as f:
        db = json.load(f)
except:
    db = {}

try:
    clients = config['inbounds'][1]['settings']['clients']
except IndexError:
    clients = config['inbounds'][0]['settings']['clients']

if not clients and not db:
    print("  Belum ada akun. Pilih 1 untuk menambah.")
else:
    # Print header
    print(f"  {'No':<3} {'Akun':<16} {'Jalur':<11} {'Status':<9} {'Terpakai':<10} {'Kuota':<9} {'Sisa':<8} {'Masa aktif'}")
    print("  " + "─"*90)

    # Gabungkan dari DB (agar yang banned juga tampil)
    all_users = set()
    for c in clients:
        all_users.add(c.get('email', 'unnamed'))
    for u in db.keys():
        all_users.add(u)

    import datetime

    for i, username in enumerate(sorted(all_users), 1):
        if username in db:
            used_gb = db[username].get('used_bytes', 0) / 1073741824
            limit_gb = db[username].get('limit_gb', 0)
            limit_ip = db[username].get('limit_ip', 0)
            status = db[username].get('status', 'active')
            exp_date = db[username].get('exp_date', 0)

            limit_str = f"{limit_gb} GB" if limit_gb > 0 else "Unlimited"
            ip_str = f"({limit_ip} IP)" if limit_ip > 0 else ""
            used_str = f"{used_gb:.2f} GB"
            if limit_gb > 0:
                sisa = max(0.0, limit_gb - used_gb)
                sisa_str = f"{sisa:.1f} GB"
                if sisa <= 0:
                    sisa_str = "HABIS"
                elif sisa / limit_gb <= 0.2:
                    sisa_str = f"\033[0;33m{sisa:.1f} GB\033[0m"
            else:
                sisa_str = "∞"

            if exp_date == 0:
                exp_str = "Lifetime"
            else:
                exp_dt = datetime.datetime.fromtimestamp(exp_date)
                days_left = (exp_dt - datetime.datetime.now()).days
                dleft = f" ({days_left}d)" if days_left >= 0 else " (habis)"
                exp_str = exp_dt.strftime('%d-%b-%Y') + dleft
        else:
            status = "active"
            used_str = "0.00 GB"
            limit_str = "Unlimited"
            ip_str = ""
            exp_str = "Lifetime"

        if status == 'banned':
            status_color = '\033[0;31m'
        elif status == 'ip_banned':
            status_color = '\033[0;33m' # Kuning untuk penalty IP
        elif status == 'expired':
            status_color = '\033[0;35m' # Ungu untuk expired
        else:
            status_color = '\033[0;32m' # Hijau

        nc = '\033[0m'
        route = db[username].get('route', 'direct') if username in db else 'direct'
        rshort = {'cloudflare': 'cloudflare', 'cloudfront': 'cloudfront'}.get((route or 'cloudflare').lower(), 'cloudflare')
        user_display = f"{username} {ip_str}"
        print(f"  {i:<3} {user_display:<16} {rshort:<11} {status_color}{status:<9}{nc} {used_str:<10} {limit_str:<9} {sisa_str:<8} {exp_str}")
EOF_PY
    else
        echo "  (config file not found)"
    fi
    echo ""
}

# ═════════════ SUB-MENU ═════════════
user_menu() {
    while true; do
        clear
        echo -e "${CYAN}─── Akun ───${NC}"
        list_users
        echo -e "  ${GREEN}1.${NC} Tambah akun        ${GREEN}2.${NC} Trial 1 jam (gratis)"
        echo -e "  ${GREEN}3.${NC} Hapus akun         ${GREEN}4.${NC} Ubah kuota / masa aktif"
        echo -e "  ${GREEN}5.${NC} Lihat URL akun     ${RED}0.${NC} Kembali"
        echo ""
        read -p "  Pilih [0-5]: " C
        case $C in
            1) add_user ;;
            2) add_trial ;;
            3) delete_user ;;
            4) edit_user ;;
            5) show_url ;;
            0) break ;;
            *) bad_choice ;;
        esac
    done
}

kuota_menu() {
    while true; do
        clear
        echo -e "${CYAN}─── Kuota & Masa Aktif ───${NC}"
        list_users
        echo ""
        echo -e "  ${GREEN}1.${NC} Tambah kuota user"
        echo -e "  ${GREEN}2.${NC} Reset pemakaian (kuota kembali penuh)"
        echo -e "  ${GREEN}3.${NC} Perpanjang masa aktif"
        echo -e "  ${GREEN}4.${NC} Lihat yang hampir habis"
        echo -e "  ${RED}0.${NC} Kembali"
        echo ""
        read -p "  Pilih [0-4]: " Q
        case $Q in
            1)
                pick_user
                [ -z "$PICKED_USERNAME" ] && { pause; continue; }
                read -p "  Tambah kuota (GB): " ADDG
                if [[ "$ADDG" =~ ^[0-9]+$ ]] && [ "$ADDG" -gt 0 ]; then
                    vpn-user edit "$PICKED_USERNAME" "$ADDG" 0 "" 2>/dev/null || true
                    echo -e "  ${GREEN}✓${NC} $PICKED_USERNAME +${ADDG}GB"
                else
                    echo -e "  ${RED}Angka tidak valid.${NC}"
                fi
                pause
                ;;
            2)
                pick_user
                [ -z "$PICKED_USERNAME" ] && { pause; continue; }
                echo ""
                echo -e "  ${YELLOW}Reset pemakaian $PICKED_USERNAME ke 0?${NC}"
                read -p "  Lanjut? [y/N]: " YN
                if [[ "$YN" =~ ^[Yy]$ ]]; then
                    python3 - "$PICKED_USERNAME" << 'RSTPY'
import json, sys, os
u = sys.argv[1]
p = '/etc/xray/usage.json'
db = json.load(open(p))
if u in db:
    db[u]['used_bytes'] = 0
    db[u].pop('warned_80', None)
    if db[u].get('status') == 'banned':
        db[u]['status'] = 'active'
    tmp = p + '.tmp'
    json.dump(db, open(tmp, 'w'), indent=2)
    os.replace(tmp, p)
    print("  ✓ kuota %s direset" % u)
else:
    print("  ! user tidak ada")
RSTPY
                    /usr/local/bin/vpn-user-live add "$PICKED_USERNAME" >/dev/null 2>&1 || true
                fi
                pause
                ;;
            3)
                pick_user
                [ -z "$PICKED_USERNAME" ] && { pause; continue; }
                read -p "  Perpanjang (hari): " ADDD
                if [[ "$ADDD" =~ ^[0-9]+$ ]] && [ "$ADDD" -gt 0 ]; then
                    vpn-user edit "$PICKED_USERNAME" 0 "$ADDD" "" 2>/dev/null || true
                    echo -e "  ${GREEN}✓${NC} $PICKED_USERNAME +${ADDD} hari"
                else
                    echo -e "  ${RED}Angka tidak valid.${NC}"
                fi
                pause
                ;;
            4)
                echo ""
                python3 - << 'NEARPY'
import json, time
try:
    db = json.load(open('/etc/xray/usage.json'))
except Exception:
    print("  (belum ada data)")
    raise SystemExit
now = int(time.time())
rows = []
for u, d in db.items():
    lim = d.get('limit_gb', 0)
    used = d.get('used_bytes', 0)
    exp = d.get('exp_date', 0)
    pct = int(used * 100 / (lim * 1073741824)) if lim else 0
    sisa_hari = max(0, (exp - now) // 86400) if exp else None
    if (lim and pct >= 80) or (sisa_hari is not None and sisa_hari <= 3):
        rows.append((u, pct, sisa_hari, d.get('status', '?')))
if not rows:
    print("  ✓ Tidak ada user yang mendekati batas")
else:
    print("  %-16s %8s %10s %10s" % ("USER", "KUOTA", "SISA HARI", "STATUS"))
    print("  " + "-" * 48)
    for u, pct, sh, st in sorted(rows, key=lambda x: -x[1]):
        print("  %-16s %7d%% %10s %10s" % (u, pct, "-" if sh is None else sh, st))
NEARPY
                pause
                ;;
            0) break ;;
            *) bad_choice ;;
        esac
    done
}

speed_menu() {
    while true; do
        clear
        echo -e "${CYAN}─── Kecepatan & Perangkat ───${NC}"
        echo ""
        echo -e "  ${GREEN}1.${NC} Batas kecepatan (Mbps)"
        echo -e "  ${GREEN}2.${NC} Batas perangkat per akun (anti-hoarder)"
        echo -e "  ${GREEN}3.${NC} Tes kecepatan server"
        echo -e "  ${RED}0.${NC} Kembali"
        echo ""
        read -p "  Pilih [0-3]: " C
        case $C in
            1) speed_cap_menu ;;
            2) connlimit_menu ;;
            3) test_speed; pause ;;
            0) break ;;
            *) bad_choice ;;
        esac
    done
}

# connlimit_menu: batas jumlah koneksi per IP (anti-hoarder)
connlimit_menu() {
    while true; do
        clear
        echo -e "${CYAN}─── Batas Perangkat (ConnLimit) ───${NC}"
        echo ""
        CUR=$(grep -E "^CONNLIMIT=" /etc/vpn-ratelimit.conf 2>/dev/null | cut -d= -f2)
        [ -z "$CUR" ] && CUR=0
        if [ "$CUR" = "0" ]; then
            echo -e "  Status : ${YELLOW}nonaktif${NC}"
        else
            echo -e "  Status : ${GREEN}aktif${NC} — maksimal ${CUR} koneksi per IP"
        fi
        echo ""
        echo -e "  ${BLUE}1.${NC} Set batas koneksi per IP"
        echo -e "  ${BLUE}2.${NC} Matikan (tanpa batas)"
        echo -e "  ${RED}0.${NC} Kembali"
        echo ""
        read -p "  Pilih [0-2]: " CC
        case $CC in
            1)
                read -p "  Maks koneksi per IP (contoh 8): " NC
                if [[ "$NC" =~ ^[0-9]+$ ]] && [ "$NC" -gt 0 ]; then
                    if grep -q "^CONNLIMIT=" /etc/vpn-ratelimit.conf 2>/dev/null; then
                        sed -i "s/^CONNLIMIT=.*/CONNLIMIT=$NC/" /etc/vpn-ratelimit.conf
                    else
                        echo "CONNLIMIT=$NC" >> /etc/vpn-ratelimit.conf
                    fi
                    /usr/local/bin/vpn-ratelimit >/dev/null 2>&1 || true
                    echo -e "  ${GREEN}✓${NC} Batas: $NC koneksi per IP"
                else
                    echo -e "  ${RED}Angka tidak valid.${NC}"
                fi
                pause
                ;;
            2)
                sed -i "s/^CONNLIMIT=.*/CONNLIMIT=0/" /etc/vpn-ratelimit.conf 2>/dev/null
                /usr/local/bin/vpn-ratelimit >/dev/null 2>&1 || true
                echo -e "  ${GREEN}✓${NC} ConnLimit dimatikan"
                pause
                ;;
            0) break ;;
            *) bad_choice ;;
        esac
    done
}

xraylite_update() {
    clear
    echo -e "${CYAN}=== Update XrayLite ===${NC}"
    echo ""
    CUR=$(cat /etc/xray/installer.version 2>/dev/null || echo "1.0.0")
    TOKEN=$(cat /etc/xray/install.token 2>/dev/null)
    if [ -z "$TOKEN" ]; then
        # fallback: ambil dari cron license-watch
        TOKEN=$(crontab -l 2>/dev/null | grep -o "api/beat/[a-f0-9]\{64\}" | head -1 | cut -d/ -f3)
    fi
    if [ -z "$TOKEN" ]; then
        echo -e "${RED}Token install tidak ditemukan — pakai lisensi untuk install ulang.${NC}"
        return 1
    fi
    BASE=$(crontab -l 2>/dev/null | grep -o "https://[^\x27 ]*/api/beat" | head -1 | sed "s|/api/beat||")
    if [ -z "$BASE" ]; then
        echo -e "${RED}Base URL server tidak ditemukan.${NC}"
        return 1
    fi
    echo -n "  Cek versi terbaru... "
    LATEST=$(curl -s --max-time 15 "$BASE/api/version" 2>/dev/null | python3 -c 'import json,sys;print(json.load(sys.stdin).get("version",""))' 2>/dev/null)
    if [ -z "$LATEST" ]; then
        echo -e "${RED}gagal (server tak terjangkau)${NC}"
        return 1
    fi
    echo "$LATEST"
    if [ "$LATEST" = "$CUR" ]; then
        echo -e "${GREEN}✓ Sudah versi terbaru ($CUR).${NC}"
        return 0
    fi
    echo ""
    echo -e "  Versi saat ini : $CUR"
    echo -e "  Versi terbaru  : ${GREEN}$LATEST${NC}"
    echo ""
    read -p "  Update sekarang? [y/N]: " YN
    if [[ "$YN" =~ ^[Yy]$ ]]; then
        echo -e "${YELLOW}  Unduh + install ulang (safe — data user aman)...${NC}"
        curl -s "$BASE/install/$TOKEN" -o /tmp/xraylite-update.sh \
            && bash -n /tmp/xraylite-update.sh \
            && bash /tmp/xraylite-update.sh
    fi
}





control_bot_setup() {
    clear
    echo -e "${CYAN}─── Setup Cepat Bot Kendali ───${NC}"
    echo ""
    echo -e "  ${GRAY}Bot ini dipakai kamu sendiri untuk mengatur akun"
    echo -e "  dari HP. Tidak perlu buka SSH lagi setelah selesai.${NC}"
    echo ""
    echo -e "  ${BLUE}Langkah 1${NC} — buka @BotFather di Telegram"
    echo -e "             ketik /newbot → ikuti 2 pertanyaan"
    echo ""
    echo -e "  ${BLUE}Langkah 2${NC} — salin token (bentuknya 123456:ABC...)"
    echo ""
    read -p "  Tempel token (ENTER = batal): " TOK
    TOK=$(echo "$TOK" | xargs)
    [ -z "$TOK" ] && { echo -e "  ${YELLOW}Dibatalkan.${NC}"; pause; return; }

    if ! echo "$TOK" | grep -qE '^[0-9]{5,}:[A-Za-z0-9_-]{25,}$'; then
        echo -e "  ${RED}Format token tidak cocok.${NC}"
        echo -e "  ${GRAY}Contoh benar: 8123456789:AAHxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx${NC}"
        pause; return
    fi

    echo ""
    echo -e "  ${GRAY}Memeriksa token ke Telegram...${NC}"
    ME=$(curl -s --max-time 20 "https://api.telegram.org/bot$TOK/getMe")
    OK=$(printf '%s' "$ME" | python3 -c 'import json,sys
try:
    print(json.load(sys.stdin).get("ok", False))
except Exception:
    print(False)' 2>/dev/null)
    if [ "$OK" != "True" ]; then
        echo -e "  ${RED}Token ditolak Telegram.${NC}"
        echo -e "  ${GRAY}Pastikan tidak ada spasi/karakter hilang saat menyalin.${NC}"
        pause; return
    fi
    BUSER=$(printf '%s' "$ME" | python3 -c 'import json,sys
try:
    print(json.load(sys.stdin)["result"]["username"])
except Exception:
    print("")' 2>/dev/null)
    echo -e "  ${GREEN}✓ Bot terdeteksi:${NC} @$BUSER"

    # hentikan service agar tidak rebutan ambil pesan
    systemctl stop vpn-menu-bot 2>/dev/null || true
    sleep 1

    # buang antrean pesan lama
    OFF=$(curl -s --max-time 15 "https://api.telegram.org/bot$TOK/getUpdates?offset=-1" | python3 -c 'import json,sys
try:
    r = json.load(sys.stdin).get("result") or []
    print(r[-1]["update_id"] + 1 if r else 0)
except Exception:
    print(0)' 2>/dev/null)
    [ -z "$OFF" ] && OFF=0

    echo ""
    echo -e "  ${BLUE}Langkah 3${NC} — buka bot kamu di HP:"
    echo -e "             ${GREEN}https://t.me/$BUSER${NC}"
    echo -e "             tekan ${GREEN}START${NC}, lalu kirim pesan apa saja"
    echo ""
    echo -e "  ${GRAY}Menunggu... (maks 60 detik)${NC}"

    CID=""
    I=0
    while [ "$I" -lt 20 ]; do
        R=$(curl -s --max-time 12 "https://api.telegram.org/bot$TOK/getUpdates?offset=$OFF&timeout=4")
        CID=$(printf '%s' "$R" | python3 -c 'import json,sys
try:
    for u in json.load(sys.stdin).get("result") or []:
        c = (u.get("message") or {}).get("chat") or {}
        if c.get("id"):
            print(c["id"]); break
except Exception:
    pass' 2>/dev/null)
        [ -n "$CID" ] && break
        printf "."
        I=$((I + 1))
        sleep 3
    done
    echo ""

    if [ -z "$CID" ]; then
        echo -e "  ${RED}chat_id belum terdeteksi.${NC}"
        echo -e "  ${GRAY}Pastikan sudah tekan START di https://t.me/$BUSER${NC}"
        echo -e "  ${GRAY}lalu ulangi setup ini.${NC}"
        pause; return
    fi
    echo -e "  ${GREEN}✓ chat_id kamu:${NC} $CID"

    # simpan konfigurasi
    CFG=/root/.vpn-menu-bot
    mkdir -p /root
    if [ -f "$CFG" ]; then
        if grep -q '^BOT_TOKEN=' "$CFG" 2>/dev/null; then
            sed -i "s|^BOT_TOKEN=.*|BOT_TOKEN=\"$TOK\"|" "$CFG"
        else
            echo "BOT_TOKEN=\"$TOK\"" >> "$CFG"
        fi
        if grep -q '^ADMIN_IDS=' "$CFG" 2>/dev/null; then
            sed -i "s|^ADMIN_IDS=.*|ADMIN_IDS=\"$CID\"|" "$CFG"
        else
            echo "ADMIN_IDS=\"$CID\"" >> "$CFG"
        fi
    else
        printf 'BOT_TOKEN="%s"\nADMIN_IDS="%s"\n' "$TOK" "$CID" > "$CFG"
    fi
    chmod 600 "$CFG"

    echo ""
    echo -e "  ${GRAY}Menjalankan bot...${NC}"
    systemctl daemon-reload 2>/dev/null || true
    systemctl enable vpn-menu-bot >/dev/null 2>&1 || true
    systemctl restart vpn-menu-bot 2>/dev/null || true
    sleep 2
    BST=$(systemctl is-active vpn-menu-bot 2>/dev/null || echo inactive)

    # pesan uji ke HP
    curl -s --max-time 15 -X POST "https://api.telegram.org/bot$TOK/sendMessage" \
        -d chat_id="$CID" \
        --data-urlencode "text=✅ Bot kendali aktif.

Buka /menu untuk mulai mengatur akun:
• Buat akun
• Perpanjang
• Lihat kuota
• Hapus akun
• Status server

Semua dari HP, tanpa buka VPS lagi." > /dev/null 2>&1 || true

    echo ""
    if [ "$BST" = "active" ]; then
        echo -e "  ${GREEN}════════════════════════════════════${NC}"
        echo -e "  ${GREEN}  ✓ BOT KENDALI SIAP DIPAKAI${NC}"
        echo -e "  ${GREEN}════════════════════════════════════${NC}"
        echo ""
        echo -e "  Bot     : @$BUSER"
        echo -e "  Buka    : ${GREEN}https://t.me/$BUSER${NC}"
        echo -e "  Status  : ${GREEN}active${NC}"
        echo ""
        echo -e "  ${GRAY}Cek HP kamu — sudah ada pesan masuk."
        echo -e "  Tekan /menu untuk mulai.${NC}"
    else
        echo -e "  ${YELLOW}Bot terpasang tapi service belum aktif.${NC}"
        echo -e "  ${GRAY}Coba: opsi 4 (Restart Bot), lalu lihat log di opsi 5.${NC}"
    fi
    pause
}

control_bot_menu() {
    DIS_FLAG=/root/.vpn-bot-disabled
    while true; do
        clear
        echo -e "${CYAN}─── Bot Kendali Telegram ───${NC}"
        echo ""
        CFG=/root/.vpn-menu-bot
        TOK_SHOW=""
        ADS=""
        if [ -f "$CFG" ]; then
            TOK_SHOW=$(grep '^BOT_TOKEN=' "$CFG" 2>/dev/null | cut -d= -f2- | tr -d '"')
            ADS=$(grep '^ADMIN_IDS=' "$CFG" 2>/dev/null | cut -d= -f2- | tr -d '"')
        fi

        BST=$(systemctl is-active vpn-menu-bot 2>/dev/null || echo inactive)
        EN=$(systemctl is-enabled vpn-menu-bot 2>/dev/null || echo disabled)

        if [ -z "$TOK_SHOW" ]; then
            echo -e "  Status    : ${YELLOW}belum disetup${NC}"
        elif [ "$BST" = "active" ]; then
            echo -e "  Status    : ${GREEN}AKTIF${NC}"
        elif [ -f "$DIS_FLAG" ]; then
            echo -e "  Status    : ${YELLOW}MATI (dimatikan sendiri)${NC}"
        else
            echo -e "  Status    : ${RED}MATI (crash / gagal start)${NC}"
            echo -e "  ${GRAY}          cek log di opsi 5${NC}"
        fi

        if [ -n "$TOK_SHOW" ]; then
            echo -e "  Admin ID  : ${ADS:-belum diset}"
        fi
        if [ "$EN" = "enabled" ]; then
            echo -e "  Auto-boot : ${GREEN}ya${NC}"
        else
            echo -e "  Auto-boot : ${GRAY}tidak${NC}"
        fi
        if [ "$BST" != "active" ] && [ -n "$TOK_SHOW" ]; then
            echo -e "  ${GRAY}Hemat RAM: 17 MB${NC}"
        fi
        echo ""
        echo -e "  ${GREEN}1.${NC} Setup Cepat ${GRAY}(tempel token → otomatis)${NC}"
        echo -e "  ${GREEN}2.${NC} Ganti token manual"
        echo -e "  ${GREEN}3.${NC} Set admin manual ${GRAY}(chat_id)${NC}"
        if [ -z "$TOK_SHOW" ]; then
            echo -e "  ${GRAY}4. Hidupkan bot ${NC}${GRAY}(perlu setup dulu)${NC}"
        elif [ "$BST" = "active" ]; then
            echo -e "  ${RED}4.${NC} Matikan bot ${GRAY}(tetap tersimpan)${NC}"
        else
            echo -e "  ${GREEN}4.${NC} Hidupkan bot"
        fi
        echo -e "  ${GREEN}5.${NC} Restart bot"
        echo -e "  ${GREEN}6.${NC} Lihat log bot ${GRAY}(kalau bot diam)${NC}"
        echo -e "  ${GREEN}7.${NC} Auto-start saat boot ${GRAY}(on/off)${NC}"
        echo -e "  ${RED}0.${NC} Kembali"
        echo ""
        read -p "  Pilih [0-7]: " C
        case $C in
            1) control_bot_setup ;;
            2)
                read -p "  Bot Token (dari @BotFather): " NTOK
                NTOK=$(echo "$NTOK" | xargs)
                if [ -n "$NTOK" ]; then
                    mkdir -p /root; touch "$CFG"
                    if grep -q '^BOT_TOKEN=' "$CFG" 2>/dev/null; then
                        sed -i "s|^BOT_TOKEN=.*|BOT_TOKEN=\"$NTOK\"|" "$CFG"
                    else
                        echo "BOT_TOKEN=\"$NTOK\"" >> "$CFG"
                    fi
                    chmod 600 "$CFG"
                    rm -f "$DIS_FLAG"
                    systemctl restart vpn-menu-bot 2>/dev/null
                    sleep 1
                    echo -e "  ${GREEN}✓ Token disimpan. Status: $(systemctl is-active vpn-menu-bot 2>/dev/null)${NC}"
                else
                    echo -e "  ${YELLOW}Token kosong — batal.${NC}"
                fi
                pause
                ;;
            3)
                echo -e "  ${GRAY}Cara dapat chat_id: kirim pesan ke bot, lalu buka${NC}"
                echo -e "  ${GRAY}https://api.telegram.org/bot<TOKEN>/getUpdates${NC}"
                read -p "  Chat ID admin (pisah koma): " NADS
                if [ -n "$NADS" ]; then
                    mkdir -p /root; touch "$CFG"
                    if grep -q '^ADMIN_IDS=' "$CFG" 2>/dev/null; then
                        sed -i "s|^ADMIN_IDS=.*|ADMIN_IDS=\"$NADS\"|" "$CFG"
                    else
                        echo "ADMIN_IDS=\"$NADS\"" >> "$CFG"
                    fi
                    systemctl restart vpn-menu-bot 2>/dev/null
                    echo -e "  ${GREEN}✓ Allowlist disimpan.${NC}"
                fi
                pause
                ;;
            4)
                if [ -z "$TOK_SHOW" ]; then
                    echo -e "  ${YELLOW}Bot belum disetup. Pakai opsi 1 dulu.${NC}"
                    pause
                    continue
                fi
                if [ "$BST" = "active" ]; then
                    systemctl stop vpn-menu-bot 2>/dev/null
                    touch "$DIS_FLAG"
                    echo ""
                    echo -e "  ${YELLOW}Bot dimatikan.${NC}"
                    echo -e "  ${GRAY}Token & pengaturan tetap tersimpan.${NC}"
                    echo -e "  ${GRAY}Hemat RAM: 17 MB.${NC}"
                    echo -e "  ${GRAY}Notifikasi Telegram berhenti sampai dihidupkan lagi.${NC}"
                else
                    rm -f "$DIS_FLAG"
                    systemctl start vpn-menu-bot 2>/dev/null
                    sleep 2
                    ST=$(systemctl is-active vpn-menu-bot 2>/dev/null)
                    if [ "$ST" = "active" ]; then
                        echo -e "  ${GREEN}✓ Bot hidup: $ST${NC}"
                    else
                        echo -e "  ${RED}Gagal start ($ST). Cek log di opsi 6.${NC}"
                    fi
                fi
                pause
                ;;
            5)
                rm -f "$DIS_FLAG"
                systemctl restart vpn-menu-bot 2>/dev/null
                sleep 1
                echo -e "  Status: $(systemctl is-active vpn-menu-bot 2>/dev/null || echo inactive)"
                pause
                ;;
            6)
                echo ""
                echo -e "${CYAN}─── Log Bot (20 baris terakhir) ───${NC}"
                journalctl -u vpn-menu-bot --no-pager -n 20 2>/dev/null | tail -20
                pause
                ;;
            7)
                if [ "$EN" = "enabled" ]; then
                    systemctl disable vpn-menu-bot >/dev/null 2>&1
                    echo -e "  ${YELLOW}Auto-start dimatikan.${NC}"
                    echo -e "  ${GRAY}Bot tidak akan jalan otomatis saat VPS reboot.${NC}"
                else
                    systemctl enable vpn-menu-bot >/dev/null 2>&1
                    echo -e "  ${GREEN}✓ Auto-start dinyalakan.${NC}"
                    echo -e "  ${GRAY}Bot akan jalan otomatis saat VPS reboot.${NC}"
                fi
                pause
                ;;
            0) break ;;
            *) bad_choice ;;
        esac
    done
}
# collect_system_info: kumpulkan data ringkas utk menu utama
collect_system_info() {
    get_system_info
    get_vpn_info
    get_bandwidth_info
    [ -z "$DOMAIN" ] && DOMAIN="(belum diset)"
}

# get_license_line: tanggal habis lisensi user pertama (server kamu sendiri) — ambil dari usage.json
get_license_line() {
    [ -f /etc/xray/usage.json ] || return 0
    python3 << "PYEOF"
import json, datetime
try:
    db = json.load(open("/etc/xray/usage.json"))
except Exception:
    raise SystemExit
# lisensi server = user dengan exp terjauh (owner biasanya Unlimited → tampilkan user terdekat exp)
items = [(u, d.get("exp_date", 0)) for u, d in db.items() if d.get("exp_date", 0) > 0]
if not items:
    raise SystemExit
items.sort(key=lambda x: x[1])
u, exp = items[0]
dt = datetime.datetime.fromtimestamp(exp)
left = (dt - datetime.datetime.now()).days
sign = f"{left} hari lagi" if left >= 0 else "EXPIRED"
print(f"{dt.strftime('%d-%b-%Y')} ({sign}) — user terdekat: {u}")
PYEOF
}

health_check() {
    clear
    echo -e "${CYAN}─── Health Check ───${NC}"
    echo ""

    ok() { echo -e "  ${GREEN}✓${NC} $1"; }
    bad() { echo -e "  ${RED}✗${NC} $1"; }
    warn() { echo -e "  ${YELLOW}!${NC} $1"; }

    # 1. Services
    for svc in xray nginx; do
        if systemctl is-active --quiet "$svc"; then ok "$svc aktif"; else bad "$svc MATI"; fi
    done

    # 2. Config valid?
    if /usr/local/bin/xray run -test -config /usr/local/etc/xray/config.json >/dev/null 2>&1; then
        ok "config Xray valid"
    else
        bad "config Xray RUSAK"
    fi
    if nginx -t >/dev/null 2>&1; then ok "config Nginx valid"; else bad "config Nginx RUSAK"; fi

    # 3. Sertifikat SSL
    CERT="/etc/letsencrypt/live/$DOMAIN/fullchain.pem"
    if [ -f "$CERT" ]; then
        EXP=$(date -d "$(openssl x509 -enddate -noout -in "$CERT" | cut -d= -f2)" +%s 2>/dev/null || echo 0)
        NOW=$(date +%s)
        if [ "$EXP" -gt 0 ]; then
            DAYS=$(( (EXP - NOW) / 86400 ))
            if [ "$DAYS" -gt 14 ]; then ok "SSL berlaku $DAYS hari lagi"
            elif [ "$DAYS" -gt 0 ]; then warn "SSL tinggal $DAYS hari (renew otomatis)"
            else bad "SSL KEDALUWARSA"; fi
        else
            warn "SSL tidak bisa dibaca"
        fi
    else
        bad "Sertifikat SSL tidak ada"
    fi

    # 4. Disk & RAM
    DISK_USED=$(df / | awk 'NR==2{print $5}' | tr -d '%')
    if [ "$DISK_USED" -lt 80 ]; then ok "Disk ${DISK_USED}% terpakai"
    elif [ "$DISK_USED" -lt 90 ]; then warn "Disk ${DISK_USED}% (mendekati penuh)"
    else bad "Disk ${DISK_USED}% PENUH"; fi

    MEM_FREE=$(awk '/MemAvailable/{printf "%d", $2/1024}' /proc/meminfo)
    if [ "$MEM_FREE" -gt 100 ]; then ok "RAM tersedia ${MEM_FREE}MB"
    else warn "RAM tersedia hanya ${MEM_FREE}MB"; fi

    # 5. Cron penting
    CRON=$(crontab -l 2>/dev/null)
    for c in "vpn-monitor" "vpn-backup" "xray-safe-restart" "vpn-health-probe"; do
        echo "$CRON" | grep -q "$c" && ok "cron $c" || bad "cron $c HILANG"
    done

    # 5b. Uptime 24 jam (dari probe tiap 5 menit)
    HLOG="/var/log/vpn-health.log"
    if [ -f "$HLOG" ] && [ -s "$HLOG" ]; then
        read -r TOT XUP NUP HUP <<< $(awk 'BEGIN{t=0;a=0;b=0;c=0}
            {t++; if($2==1)a++; if($3==1)b++; if($4==1)c++}
            END{printf "%d %d %d %d", t, a, b, c}' "$HLOG")
        if [ "${TOT:-0}" -gt 0 ]; then
            PX=$(( XUP * 100 / TOT ))
            PN=$(( NUP * 100 / TOT ))
            PH=$(( HUP * 100 / TOT ))
            echo ""
            echo -e "  ${BLUE}Uptime (${TOT} sampel):${NC}"
            [ "$PX" -ge 99 ] && echo -e "    ${GREEN}✓${NC} Xray  ${PX}%" || echo -e "    ${RED}✗${NC} Xray  ${PX}%"
            [ "$PN" -ge 99 ] && echo -e "    ${GREEN}✓${NC} Nginx ${PN}%" || echo -e "    ${RED}✗${NC} Nginx ${PN}%"
            [ "$PH" -ge 99 ] && echo -e "    ${GREEN}✓${NC} HTTP  ${PH}%" || echo -e "    ${RED}✗${NC} HTTP  ${PH}%"
            # downtime terakhir
            LASTDOWN=$(awk '$2==0 || $3==0 {print $1}' "$HLOG" | tail -1)
            if [ -n "$LASTDOWN" ]; then
                echo -e "    ${YELLOW}!${NC} downtime terakhir: $(date -d @"$LASTDOWN" '+%d/%m %H:%M')"
            else
                echo -e "    ${GREEN}✓${NC} tidak ada downtime tercatat"
            fi
            echo ""
        fi
    else
        warn "data uptime belum ada (probe baru dipasang, tunggu 5-10 menit)"
    fi

    # 6. Backup terakhir
    if [ -f /etc/vpn-backup/config ]; then
        LAST=$(find /root /etc/vpn-backup -name "*.tar.gz" -mmin -1500 2>/dev/null | head -1)
        [ -n "$LAST" ] && ok "backup < 25 jam" || warn "backup belum ada / lama"
    else
        warn "backup GitHub belum disetup"
    fi

    # 7. API Xray (HandlerService)
    if ss -tlnp 2>/dev/null | grep -q 10085; then ok "API Xray 10085 hidup"
    else bad "API Xray 10085 MATI (add/del user akan lambat)"; fi

    # 8. Versi installer
    if [ -f /etc/xray/installer.version ]; then
        ok "installer $(cat /etc/xray/installer.version)"
    fi

    # 9. Time sync
    if timedatectl 2>/dev/null | grep -q "synchronized: yes"; then ok "jam tersinkron"
    else warn "jam TIDAK tersinkron (expired bisa kacau)"; fi

    echo ""
    read -p "Tekan ENTER untuk kembali..."
}

services_menu() {
    while true; do
        clear
        echo -e "${CYAN}─── Layanan ───${NC}"
        echo -e "  ${GREEN}1.${NC} Restart Xray + Nginx ${GRAY}(cek config dulu)${NC}"
        echo -e "  ${GREEN}2.${NC} Lihat log"
        echo -e "  ${GREEN}3.${NC} Backup & restore ${GRAY}(GitHub)${NC}"
        echo -e "  ${GREEN}4.${NC} Update XrayLite ${GRAY}(versi baru)${NC}"
        CFN=$(head -n1 /usr/local/etc/xray/cloudfront.conf 2>/dev/null | tr -d '[:space:]')
        if [ -n "$CFN" ]; then
            echo -e "  ${GREEN}5.${NC} Domain CDN ${GRAY}(CF: ${CFN})${NC}"
        else
            echo -e "  ${GREEN}5.${NC} Domain CDN ${GRAY}(CloudFront/Cloudflare)${NC}"
        fi
        echo -e "  ${RED}0.${NC} Kembali"
        echo ""
        read -p "  Pilih [0-5]: " C
        case $C in
            1) restart_system ;;
            2) check_logs ;;
            3) backup_restore ;;
            4) xraylite_update; pause ;;
            5) cloudfront_setting ;;
            0) break ;;
            *) bad_choice ;;
        esac
    done
}

restart_system() {
    echo ""
    echo -e "${CYAN}=== Restart System (Xray + Nginx) ===${NC}"
    echo ""

    # 1) Validasi config dulu — jangan restart kalau config rusak
    if ! /usr/local/bin/xray run -test -config /usr/local/etc/xray/config.json >/dev/null 2>&1; then
        echo -e "${RED}✗ Config Xray RUSAK — restart dibatalkan.${NC}"
        echo -e "  Cek: xray -test -config /usr/local/etc/xray/config.json"
        read -p "Tekan ENTER..." _
        return
    fi
    echo -e "${GREEN}✓${NC} Config Xray valid"

    if ! nginx -t >/dev/null 2>&1; then
        echo -e "${RED}✗ Config Nginx RUSAK — restart dibatalkan.${NC}"
        read -p "Tekan ENTER..." _
        return
    fi
    echo -e "${GREEN}✓${NC} Config Nginx valid"
    echo ""

    # 2) Restart Xray (pakai helper safe-restart kalau ada)
    echo -e "${BLUE}→ Restart Xray...${NC}"
    if [ -x /usr/local/bin/xray-safe-restart ]; then
        /usr/local/bin/xray-safe-restart
    else
        systemctl restart xray
    fi

    # 3) Restart Nginx
    echo -e "${BLUE}→ Restart Nginx...${NC}"
    systemctl restart nginx

    sleep 2
    echo ""
    XS=$(systemctl is-active xray 2>/dev/null)
    NS=$(systemctl is-active nginx 2>/dev/null)
    [ "$XS" = "active" ] && echo -e "  ${GREEN}✓${NC} Xray  : $XS" || echo -e "  ${RED}✗${NC} Xray  : $XS"
    [ "$NS" = "active" ] && echo -e "  ${GREEN}✓${NC} Nginx : $NS" || echo -e "  ${RED}✗${NC} Nginx : $NS"

    # jumlah akun yang dimuat + port
    if [ "$XS" = "active" ]; then
        N=$(python3 -c "import json;d=json.load(open('/usr/local/etc/xray/config.json'));print(len([c for ib in d.get('inbounds',[]) if ib.get('protocol')=='vless' for c in ib.get('settings',{}).get('clients',[])]))" 2>/dev/null || echo "?")
        echo -e "  ${GREEN}✓${NC} Akun dimuat : $N"
        if ss -tlnp 2>/dev/null | grep -q ":443"; then
            echo -e "  ${GREEN}✓${NC} Port 443   : listening"
        else
            echo -e "  ${YELLOW}!${NC} Port 443   : belum listening (tunggu 5 detik)"
        fi
        # cek API internal (penyebab add-user lambat)
        if ss -tlnp 2>/dev/null | grep -q "10085"; then
            echo -e "  ${GREEN}✓${NC} API internal: hidup"
        else
            echo -e "  ${YELLOW}!${NC} API internal: mati — tambah user akan lambat"
        fi
    fi
    echo ""
    pause
}

notif_menu_new() {
    while true; do
        clear
        echo -e "${CYAN}─── Notifikasi ───${NC}"
        echo ""
        BCFG=/root/.vpn-menu-bot
        if [ -f "$BCFG" ] && grep -q '^BOT_TOKEN=' "$BCFG" 2>/dev/null; then
            BST=$(systemctl is-active vpn-menu-bot 2>/dev/null || echo inactive)
            if [ "$BST" = "active" ]; then
                echo -e "  Bot Kendali : ${GREEN}AKTIF${NC}"
            else
                echo -e "  Bot Kendali : ${RED}$BST${NC}"
            fi
        else
            echo -e "  Bot Kendali : ${YELLOW}belum disetup${NC}"
        fi
        echo ""
        echo -e "  ${GRAY}Semua notifikasi masuk ke bot kendali kamu:${NC}"
        echo -e "  ${GRAY}banned · expired · kuota 80% · down/up ·${NC}"
        echo -e "  ${GRAY}backup gagal · update · laporan 07:00${NC}"
        echo ""
        echo -e "  ${GREEN}1.${NC} Bot Kendali ${GRAY}(atur akun dari HP)${NC}"
        echo -e "  ${GREEN}2.${NC} Tes kirim notifikasi"
        echo -e "  ${RED}0.${NC} Kembali"
        echo ""
        read -p "  Pilih [0-2]: " C
        case $C in
            1) control_bot_menu ;;
            2)
                if [ -x /usr/local/bin/vpn-notify ] && [ -f "$BCFG" ]; then
                    /usr/local/bin/vpn-notify "🔔 Tes notifikasi dari $(cat /root/.vpn-domain 2>/dev/null || echo server)"
                    echo -e "  ${GREEN}✓ Terkirim ke bot kendali. Cek Telegram.${NC}"
                else
                    echo -e "  ${YELLOW}Setup bot kendali dulu (opsi 1).${NC}"
                fi
                pause
                ;;
            0) break ;;
            *) bad_choice ;;
        esac
    done
}

show_menu() {
    clear

    # ── Data sistem (ringkas) ──
    collect_system_info

    echo -e "${CYAN}╔════════════════════════════════════════════════════════════════╗${NC}"
    echo -e "${CYAN}║              XRAY-VLESS-LITE — XrayLite by JhopanStore         ║${NC}"
    echo -e "${CYAN}╚════════════════════════════════════════════════════════════════╝${NC}"
    echo ""
    echo -e "  ${BLUE}Domain${NC}    : $DOMAIN"
    echo -e "  ${BLUE}Xray${NC}      : ${XRAY_COLOR}${XRAY_STATUS}${NC}"
    echo -e "  ${BLUE}Nginx${NC}     : ${NGINX_COLOR}${NGINX_STATUS}${NC}"
    echo -e "  ${BLUE}Users${NC}     : $USER_COUNT"
    echo -e "  ${BLUE}RAM${NC}       : ${RAM_USED}/${RAM_TOTAL}MB (${RAM_PERCENT}%)"
    echo -e "  ${BLUE}Disk${NC}      : ${DISK_PERCENT}"
    if [ "$VNSTAT_INSTALLED" = true ]; then
        echo -e "  ${BLUE}Hari ini${NC}  : ↓ ${BW_TODAY_RX}  ↑ ${BW_TODAY_TX}"
    fi

    # ── Lisensi server (tanggal habis) ──
    LIC_LINE=$(get_license_line)
    if [ -n "$LIC_LINE" ]; then
        echo -e "  ${BLUE}Lisensi${NC}   : $LIC_LINE"
    fi
    echo ""
    # ── ringkasan penting (hanya muncul kalau ada yang perlu dicek) ──
    status_line
    echo ""
    echo -e "  ${CYAN}────────────────────────────────────────────────────────────────${NC}"
    echo ""
    echo -e "  ${GREEN}1.${NC} Akun        ${GRAY}tambah · hapus · ubah${NC}"
    echo -e "  ${GREEN}2.${NC} Kuota       ${GRAY}pemakaian & masa aktif${NC}"
    echo -e "  ${GREEN}3.${NC} Kecepatan   ${GRAY}batas Mbps & perangkat${NC}"
    echo -e "  ${GREEN}4.${NC} Layanan     ${GRAY}restart · log · backup · update${NC}"
    echo -e "  ${GREEN}5.${NC} Bot & Notif ${GRAY}bot kendali Telegram${NC}"
    echo -e "  ${GREEN}6.${NC} Diagnosa    ${GRAY}health check & uptime${NC}"
    echo -e "  ${GREEN}7.${NC} Online      ${GRAY}siapa sedang terhubung${NC}"
    echo -e "  ${GREEN}8.${NC} Info Server ${GRAY}domain · port · path${NC}"
    echo -e "  ${GREEN}9.${NC} Panduan     ${GRAY}cara pakai singkat${NC}"
    echo -e "  ${GREEN}10.${NC} Paket & Harga ${GRAY}atur harga jual${NC}"
    echo -e "  ${GREEN}11.${NC} Pendapatan  ${GRAY}laporan penjualan${NC}"
    echo -e "  ${RED}0.${NC} Keluar"
    echo ""
    echo -e "${CYAN}────────────────────────────────────────────────────────────────${NC}"
}
add_user() {
    clear
    echo -e "${CYAN}─── Tambah Akun ───${NC}"
    echo ""
    read -p "  Nama akun (tanpa spasi): " USERNAME

    if [ -z "$USERNAME" ]; then
        echo -e "  ${RED}Nama tidak boleh kosong.${NC}"
        pause; return
    fi

    # ── pilih jalur ──
    echo ""
    echo -e "  ${CYAN}Pilih jalur akun:${NC}"
    echo ""
    echo -e "  ${GREEN}1.${NC} Cloudflare   ${GRAY}(domain utama — unlimited)${NC}"
    echo -e "  ${GREEN}2.${NC} CloudFront   ${GRAY}(jalur CDN — dibatasi GB)${NC}"
    echo ""
    read -p "  Pilih [1-2]: " RCH
    case $RCH in
        2) ROUTE="cloudfront"; RLBL="CloudFront" ;;
        *) ROUTE="cloudflare"; RLBL="Cloudflare" ;;
    esac

    echo ""
    echo -e "  ${BLUE}Kuota data${NC} — batas pemakaian"
    if [ "$ROUTE" = "cloudfront" ]; then
        read -p "  Kuota (GB, contoh 22): " LIMIT_GB
        LIMIT_GB=${LIMIT_GB:-22}
    else
        read -p "  Kuota (GB, 0 = tanpa batas): " LIMIT_GB
        LIMIT_GB=${LIMIT_GB:-0}
    fi

    echo ""
    echo -e "  ${BLUE}Perangkat${NC} — jumlah HP/laptop bersamaan"
    read -p "  Maks perangkat (0 = tanpa batas): " LIMIT_IP
    LIMIT_IP=${LIMIT_IP:-0}

    echo ""
    echo -e "  ${BLUE}Masa aktif${NC} — berapa hari akun berlaku"
    read -p "  Masa aktif (hari, 0 = tanpa batas): " DURATION_DAYS
    DURATION_DAYS=${DURATION_DAYS:-0}

    echo ""
    echo -e "  ${CYAN}Ringkasan:${NC} $USERNAME · $RLBL · ${LIMIT_GB}GB · ${LIMIT_IP} perangkat · ${DURATION_DAYS} hari"
    read -p "  Buat sekarang? [Y/n]: " YN
    [[ "$YN" =~ ^[Nn]$ ]] && { echo -e "  ${YELLOW}Dibatalkan.${NC}"; pause; return; }

    echo ""
    vpn-user add "$USERNAME" "$LIMIT_GB" "$LIMIT_IP" "$DURATION_DAYS" "false" "$ROUTE"

    # langsung tampilkan URL — ini yang paling dibutuhkan
    echo ""
    echo -e "${CYAN}─── URL Akun ───${NC}"
    vpn-user url "$USERNAME" 2>/dev/null || echo "  (jalankan: vpn-user url $USERNAME)"

    pause
}

add_trial() {
    echo ""
    echo -e "${CYAN}=== Buat Akun Trial ===${NC}"
    echo ""

    # Generate random 4 chars
    RAND_STR=$(tr -dc 'a-z0-9' </dev/urandom | head -c 4)
    USERNAME="trial-${RAND_STR}"

    echo -e "${BLUE}Creating Trial: $USERNAME (1GB, 2 IP, 1 Jam)...${NC}"
    echo ""

    vpn-user add "$USERNAME" "1" "2" "0" "true"

    echo ""
    pause
}

delete_user() {
    echo ""
    echo -e "${CYAN}=== Hapus Akun ===${NC}"
    echo ""

    # pick_user sudah menampilkan tabel users
    pick_user
    USERNAME="$PICKED_USERNAME"

    if [ -z "$USERNAME" ]; then
        echo -e "  ${RED}Nama akun tidak boleh kosong.${NC}"
        return
    fi

    echo ""
    echo -e "  ${YELLOW}⚠️  Akun '$USERNAME' akan dihapus permanen.${NC}"
    echo -e "  Ketik nama akun untuk konfirmasi (atau ENTER untuk batal):"
    read -p "  > " CONFIRM

    if [ "$CONFIRM" = "$USERNAME" ]; then
        echo ""
        echo -e "${BLUE}Deleting user: $USERNAME${NC}"
        echo ""

        # Call vpn-user delete
        vpn-user delete "$USERNAME"
    else
        echo -e "${YELLOW}Cancelled${NC}"
    fi

    echo ""
    pause
}

edit_user() {
    echo ""
    echo -e "${CYAN}=== Tambah Kuota / Unban / Perpanjang ===${NC}"
    echo ""

    # pick_user sudah menampilkan tabel users
    pick_user
    USERNAME="$PICKED_USERNAME"
    if [ -z "$USERNAME" ]; then
        echo -e "  ${RED}Nama akun tidak boleh kosong.${NC}"
        return
    fi

    echo -e "  ${GRAY}Kosongkan (tekan ENTER) kalau tidak ingin mengubah.${NC}"
    echo ""
    echo -e "  ${BLUE}1) Kuota data${NC} — tambahan GB"
    read -p "     Tambah kuota (GB): " ADD_GB
    ADD_GB=${ADD_GB:-0}

    echo ""
    echo -e "  ${BLUE}2) Masa aktif${NC} — tambahan hari"
    read -p "     Perpanjang (hari): " ADD_DAYS
    ADD_DAYS=${ADD_DAYS:-0}

    echo ""
    echo -e "  ${BLUE}3) Perangkat${NC} — jumlah HP/laptop bersamaan"
    read -p "     Total perangkat (kosong = tetap): " SET_IP

    if ! [[ "$ADD_GB" =~ ^[0-9]+$ ]] || ! [[ "$ADD_DAYS" =~ ^[0-9]+$ ]]; then
        echo -e "  ${RED}Harus berupa angka. Dibatalkan.${NC}"
        pause
        return
    fi

    if [ "$ADD_GB" = "0" ] && [ "$ADD_DAYS" = "0" ] && [ -z "$SET_IP" ]; then
        echo -e "  ${YELLOW}Tidak ada perubahan.${NC}"
        pause
        return
    fi

    echo ""
    vpn-user edit "$USERNAME" "$ADD_GB" "$ADD_DAYS" "$SET_IP"

    # tampilkan hasil supaya jelas perubahannya berhasil
    echo ""
    python3 - "$USERNAME" << 'SHOWPY' 2>/dev/null
import json, sys, datetime
u = sys.argv[1]
try:
    d = json.load(open('/etc/xray/usage.json')).get(u, {})
except Exception:
    raise SystemExit
lim = d.get('limit_gb', 0)
used = d.get('used_bytes', 0) / 1073741824
exp = d.get('exp_date', 0)
print("  %-16s kuota %s · terpakai %.2f GB · masa %s" % (
    u,
    ("%d GB" % lim) if lim else "unlimited",
    used,
    datetime.datetime.fromtimestamp(exp).strftime('%d-%b-%Y') if exp else "lifetime"))
SHOWPY

    pause
}

show_url() {
    echo ""
    echo -e "${CYAN}─── Lihat URL Akun ───${NC}"
    echo ""

    pick_user
    USERNAME="$PICKED_USERNAME"

    if [ -z "$USERNAME" ]; then
        echo -e "  ${YELLOW}Dibatalkan.${NC}"
        pause
        return
    fi
    
    echo ""
    
    # tampilkan URL sesuai jalur
    vpn-user url "$USERNAME"

    echo ""
    echo -e "  ${GRAY}Tips: kirim URL ini ke user lewat Telegram/WA.${NC}"
    echo -e "  ${GRAY}Untuk QR, pakai bot kendali (menu → 5).${NC}"
    
    echo ""
    pause
}

check_logs() {
    while true; do
    clear
    echo -e "${CYAN}─── Log Sistem ───${NC}"
    echo ""
    echo -e "  ${GREEN}1.${NC} Log error Xray ${GRAY}(masalah koneksi)${NC}"
    echo -e "  ${GREEN}2.${NC} Log error Nginx ${GRAY}(masalah web/SSL)${NC}"
    echo -e "  ${GREEN}3.${NC} Log akses Nginx ${GRAY}(siapa mengakses)${NC}"
    echo -e "  ${GREEN}4.${NC} Log service Xray ${GRAY}(start/stop/crash)${NC}"
    echo -e "  ${RED}0.${NC} Kembali"
    echo ""
    read -p "  Pilih [0-4]: " LOG_CHOICE
    
    case $LOG_CHOICE in
        1)
            echo ""
            echo -e "${BLUE}Xray Error Log:${NC}"
            sudo tail -20 /var/log/xray/error.log
            ;;
        2)
            echo ""
            echo -e "${BLUE}Nginx Error Log:${NC}"
            sudo tail -20 /var/log/nginx/error.log
            ;;
        3)
            echo ""
            echo -e "${BLUE}Nginx Access Log:${NC}"
            sudo tail -20 /var/log/nginx/access.log
            ;;
        4)
            echo ""
            echo -e "${BLUE}Log service Xray:${NC}"
            journalctl -u xray --no-pager -n 20
            ;;
        0) break ;;
        *) bad_choice; continue ;;
    esac
    pause
    done
}

backup_restore() {
    while true; do
    clear
    echo -e "${CYAN}─── Backup & Restore ───${NC}"
    echo ""
    # status konfigurasi
    if [ -f /etc/vpn-backup/config ]; then
        F=$(grep '^FOLDER_NAME=' /etc/vpn-backup/config 2>/dev/null | cut -d= -f2)
        echo -e "  Status : ${GREEN}siap${NC} (folder: ${F:-?})"
    else
        echo -e "  Status : ${YELLOW}belum disetup${NC}"
    fi
    # backup terakhir
    LAST=$(ls -t /root/.vpn-backup-fallback/*.tar.gz 2>/dev/null | head -1)
    [ -n "$LAST" ] && echo -e "  Lokal  : $(date -r "$LAST" '+%d/%m %H:%M')"
    echo ""
    echo -e "  ${GREEN}1.${NC} Setup backup (repo + token GitHub)"
    echo -e "  ${GREEN}2.${NC} Backup sekarang"
    echo -e "  ${GREEN}3.${NC} Restore dari GitHub"
    echo -e "  ${RED}0.${NC} Kembali"
    echo ""
    read -p "  Pilih [0-3]: " BR_CHOICE

    case $BR_CHOICE in
        1)
            backup_github_setup
            ;;
        2)
            if [ ! -f "/etc/vpn-backup/config" ]; then
                echo ""
                echo -e "${RED}Setup backup belum dikonfigurasi. Jalankan opsi 1 dulu.${NC}"
            else
                echo ""
                echo -e "${BLUE}Menjalankan backup sekarang...${NC}"
                /usr/local/bin/vpn-backup 2>&1
                echo ""
                echo -e "${GREEN}Backup selesai. Cek repo GitHub.${NC}"
            fi
            ;;
        3)
            restore_github
            ;;
        0) break ;;
        *) bad_choice ;;
    esac
    done
}

backup_github_setup() {
    echo ""
    echo -e "${CYAN}=== Setup Backup GitHub Cloud ===${NC}"
    echo ""
    echo -e "Konfigurasi ini akan menyimpan backup tiap jam ke repo GitHub private."
    echo -e "1 file backup-latest per folder (overwrite). Skip otomatis kalau tidak ada perubahan."
    echo ""
    CFG="/etc/vpn-backup/config"
    if [ -f "$CFG" ]; then
        echo -e "${BLUE}Konfigurasi saat ini:${NC}"
        echo -e "  Repo    : $(grep REPO_URL "$CFG" | cut -d= -f2)"
        echo -e "  Folder  : $(grep FOLDER_NAME "$CFG" | cut -d= -f2)"
        echo ""
        read -p "Tulis ulang? [y/N]: " REDO
        if [[ ! "$REDO" =~ ^[Yy]$ ]]; then
            echo -e "${YELLOW}Dibatalkan. Setup auto-backup sudah aktif.${NC}"
            return
        fi
    fi
    echo ""
    echo -e "${YELLOW}Masukkan repo GitHub private untuk backup.${NC}"
    read -p "Repo URL (Contoh: https://github.com/jhopan/vpn-backups.git): " REPO_URL
    REPO_URL=$(echo "$REPO_URL" | xargs)
    if [ -z "$REPO_URL" ]; then
        echo -e "${RED}Repo URL tidak boleh kosong!${NC}"
        return
    fi
    echo ""
    read -p "Username GitHub (Contoh: jhopan): " GH_USER
    GH_USER=$(echo "$GH_USER" | xargs)
    if [ -z "$GH_USER" ]; then
        echo -e "${RED}Username tidak boleh kosong!${NC}"
        return
    fi
    echo ""
    read -p "Token / Password GitHub (Personal Access Token): " GIT_TOKEN
    GIT_TOKEN=$(echo "$GIT_TOKEN" | xargs)
    if [ -z "$GIT_TOKEN" ]; then
        echo -e "${RED}Token tidak boleh kosong!${NC}"
        return
    fi
    # Nama folder WAJIB diisi (looping sampai ada isi)
    FOLDER_NAME=""
    while [ -z "$FOLDER_NAME" ]; do
        echo ""
        read -p "Nama folder di repo (wajib, tanpa spasi): " FOLDER_NAME
        FOLDER_NAME=$(echo "$FOLDER_NAME" | xargs | tr ' ' '_')
        if [ -z "$FOLDER_NAME" ]; then
            echo -e "${YELLOW}Nama folder tidak boleh kosong. Coba lagi.${NC}"
        fi
    done
    mkdir -p /etc/vpn-backup
    cat > "$CFG" <<CFGE
REPO_URL=${REPO_URL}
GH_USER=${GH_USER}
GH_TOKEN=${GIT_TOKEN}
FOLDER_NAME=${FOLDER_NAME}
CFGE
    chmod 600 "$CFG"

    # Simpan kredensial ke git credential store agar clone/push otomatis
    mkdir -p /root/.config/git
    git config --global credential.helper store
    AUTH=$(echo "$REPO_URL" | sed -E 's#https://#https://'"$GH_USER"':'$GIT_TOKEN'@#')
    echo "$AUTH" >> /root/.git-credentials
    chmod 600 /root/.git-credentials 2>/dev/null

    # Cron backup tiap jam (skip-if-quiet yang handle efisiensi)
    (crontab -l 2>/dev/null | grep -v 'vpn-backup' || true; echo "0 * * * * /usr/local/bin/vpn-backup") | crontab -

    echo ""
    echo -e "✅ ${GREEN}Setup backup GitHub berhasil!${NC}"
    echo -e "  Repo    : ${REPO_URL}"
    echo -e "  User    : ${GH_USER}"
    echo -e "  Folder  : ${FOLDER_NAME}"
    echo -e "  Cron    : tiap jam (skip otomatis kalau tidak berubah)"
    echo ""
    echo -e "Test backup sekarang? (pakai /usr/local/bin/vpn-backup)"
    read -p "Jalankan test sekarang? [y/N]: " TESTGO
    if [[ "$TESTGO" =~ ^[Yy]$ ]]; then
        /usr/local/bin/vpn-backup 2>&1
        echo ""
        echo -e "${BLUE}Lihat hasil di repo GitHub.${NC}"
    fi
    echo ""
    pause
}

restore_github() {
    echo ""
    echo -e "${CYAN}=== Restore dari GitHub Cloud ===${NC}"
    echo ""
    if [ ! -f "/usr/local/bin/vpn-restore" ]; then
        echo -e "${RED}Script vpn-restore tidak ditemukan. Install ulang.${NC}"
        read -p "Tekan ENTER untuk kembali..."
        return
    fi
    vpn-restore
    echo ""
    pause
}

speed_cap_menu() {
    while true; do
    clear
    echo -e "${CYAN}─── Batas Kecepatan (Mbps) ───${NC}"
    echo ""
    if [ ! -f /usr/local/bin/vpn-ratelimit ]; then
        echo -e "  ${YELLOW}Fitur ini belum siap di server ini.${NC}"
        echo -e "  ${GRAY}Coba jalankan installer ulang atau hubungi admin.${NC}"
        pause
        return
    fi
    /usr/local/bin/vpn-ratelimit status 2>/dev/null | sed 's/^/    /'
    echo ""
    echo -e "  ${GRAY}Fungsi: batasi bandwidth agar tidak kena suspend provider.${NC}"
    echo ""
    echo -e "  ${GREEN}1.${NC} Nyalakan batas"
    echo -e "  ${GREEN}2.${NC} Matikan batas (kecepatan penuh)"
    echo -e "  ${GREEN}3.${NC} Mode COMBO ${GRAY}(1 angka, dua arah sama)${NC}"
    echo -e "  ${GREEN}4.${NC} Mode SPLIT ${GRAY}(download & upload terpisah)${NC}"
    echo -e "  ${RED}0.${NC} Kembali"
    echo ""
    read -p "  Pilih [0-4]: " SC_CHOICE

    case $SC_CHOICE in
        1)
            echo ""
            /usr/local/bin/vpn-ratelimit on
            pause
            ;;
        2)
            echo ""
            /usr/local/bin/vpn-ratelimit off
            pause
            ;;
        3)
            echo ""
            read -p "  Total batas (Mbps, contoh 208): " NEWCAP
            NEWCAP=$(echo "$NEWCAP" | xargs)
            if [[ "$NEWCAP" =~ ^[0-9]+([.][0-9]+)?$ ]]; then
                sed -i "s/^MODE=.*/MODE=combo/" /etc/vpn-ratelimit.conf
                sed -i "s/^TOTAL_MBPS=.*/TOTAL_MBPS=$NEWCAP/" /etc/vpn-ratelimit.conf
                echo ""
                /usr/local/bin/vpn-ratelimit
            else
                echo -e "  ${RED}Angka tidak valid.${NC}"
            fi
            pause
            ;;
        4)
            echo ""
            read -p "  Download (Mbps): " INC
            read -p "  Upload (Mbps): " EGC
            INC=$(echo "$INC" | xargs); EGC=$(echo "$EGC" | xargs)
            if [[ "$INC" =~ ^[0-9]+([.][0-9]+)?$ ]] && [[ "$EGC" =~ ^[0-9]+([.][0-9]+)?$ ]]; then
                sed -i "s/^MODE=.*/MODE=split/" /etc/vpn-ratelimit.conf
                sed -i "s/^INGRESS_MBPS=.*/INGRESS_MBPS=$INC/" /etc/vpn-ratelimit.conf
                sed -i "s/^EGRESS_MBPS=.*/EGRESS_MBPS=$EGC/" /etc/vpn-ratelimit.conf
                echo ""
                /usr/local/bin/vpn-ratelimit
            else
                echo -e "  ${RED}Angka tidak valid.${NC}"
            fi
            pause
            ;;
        0) break ;;
        *) bad_choice ;;
    esac
    done
}

cloudfront_setting() {
    CF_CONFIG_FILE="/usr/local/etc/xray/cloudfront.conf"
    CFW_FILE="/etc/xray/cfproxy.conf"
    while true; do
    clear
    echo -e "${CYAN}─── Domain CDN ───${NC}"
    echo ""
    CF_DOMAIN=""
    [ -f "$CF_CONFIG_FILE" ] && [ -s "$CF_CONFIG_FILE" ] && CF_DOMAIN=$(head -n1 "$CF_CONFIG_FILE" | tr -d '[:space:]')
    CFW_DOMAIN=""
    [ -f "$CFW_FILE" ] && [ -s "$CFW_FILE" ] && CFW_DOMAIN=$(head -n1 "$CFW_FILE" | tr -d '[:space:]')

    if [ -n "$CF_DOMAIN" ]; then
        echo -e "  CloudFront : ${GREEN}$CF_DOMAIN${NC}"
    else
        echo -e "  CloudFront : ${YELLOW}belum diset${NC}"
    fi
    if [ -n "$CFW_DOMAIN" ]; then
        echo -e "  Cloudflare : ${GREEN}$CFW_DOMAIN${NC}"
    else
        echo -e "  Cloudflare : ${YELLOW}belum diset${NC}"
    fi
    echo ""
    echo -e "  ${GRAY}CloudFront : jalur CDN AWS — biasanya berbayar,"
    echo -e "               dipakai untuk akun berkuota.${NC}"
    echo -e "  ${GRAY}Cloudflare : proxy gratis — untuk akun unlimited.${NC}"
    echo ""
    echo -e "  ${GREEN}1.${NC} Set domain CloudFront"
    echo -e "  ${GREEN}2.${NC} Set domain Cloudflare"
    echo -e "  ${GREEN}3.${NC} Hapus CloudFront"
    echo -e "  ${GREEN}4.${NC} Hapus Cloudflare"
    echo -e "  ${RED}0.${NC} Kembali"
    echo ""
    read -p "  Pilih [0-4]: " CF_CHOICE

    case $CF_CHOICE in
        1)
            echo ""
            echo -e "  ${GRAY}Ambil dari AWS → CloudFront → Distributions → Domain name${NC}"
            read -p "  CloudFront domain: " NEW_CF
            NEW_CF=$(echo "$NEW_CF" | xargs)
            if [[ "$NEW_CF" =~ ^[a-zA-Z0-9.-]+\.[a-z]{2,}$ ]]; then
                echo "$NEW_CF" > "$CF_CONFIG_FILE"
                echo ""
                echo -e "  ${GREEN}✓ CloudFront: $NEW_CF${NC}"
                echo -e "  ${GRAY}Akun berjalur CloudFront sekarang dapat link CDN.${NC}"
                echo -e "  ${GRAY}Pastikan origin CF mengarah ke domain VPS ini.${NC}"
            else
                echo -e "  ${RED}Format domain tidak valid.${NC}"
            fi
            pause
            ;;
        2)
            echo ""
            echo -e "  ${GRAY}Domain yang di-proxy Cloudflare (orange cloud).${NC}"
            echo -e "  ${GRAY}Contoh: cf.domainkamu.com${NC}"
            read -p "  Cloudflare domain: " NEW_CFW
            NEW_CFW=$(echo "$NEW_CFW" | xargs)
            if [[ "$NEW_CFW" =~ ^[a-zA-Z0-9.-]+\.[a-z]{2,}$ ]]; then
                mkdir -p /etc/xray
                echo "$NEW_CFW" > "$CFW_FILE"
                chmod 600 "$CFW_FILE"
                echo ""
                echo -e "  ${GREEN}✓ Cloudflare: $NEW_CFW${NC}"
                echo -e "  ${GRAY}Akun berjalur Cloudflare sekarang dapat link proxy.${NC}"
            else
                echo -e "  ${RED}Format domain tidak valid.${NC}"
            fi
            pause
            ;;
        3)
            rm -f "$CF_CONFIG_FILE"
            echo -e "  ${GREEN}✓ CloudFront dihapus.${NC}"
            pause
            ;;
        4)
            rm -f "$CFW_FILE"
            echo -e "  ${GREEN}✓ Cloudflare dihapus.${NC}"
            pause
            ;;
        0) break ;;
        *) bad_choice ;;
    esac
    done
}

test_speed() {
    echo ""
    echo -e "${BLUE}Testing internet speed...${NC}"
    echo ""

    # Check if speedtest is installed
    if ! command -v speedtest &> /dev/null; then
        echo -e "  ${YELLOW}Tes kecepatan belum tersedia di server ini.${NC}"
        echo ""
        pause
        return
    fi

    # Run speedtest with auto-accept licenses
    speedtest --accept-license --accept-gdpr

    echo ""
    pause
}


# ── helper UX ────────────────────────────────────────────────────────
pause() { echo ""; read -p "  Tekan ENTER untuk kembali..." _; }

bad_choice() { echo -e "  ${RED}Pilihan tidak valid. Ketik angka yang tersedia.${NC}"; sleep 1; }

# ringkasan status untuk menu utama (1 baris, tidak bikin berat)
status_line() {
    [ -f /etc/xray/usage.json ] || return 0
    python3 - << 'PY' 2>/dev/null
import json, time, os
try:
    db = json.load(open('/etc/xray/usage.json'))
except Exception:
    raise SystemExit
now = int(time.time())
near = expired = 0
for d in db.values():
    if d.get('status') == 'expired':
        expired += 1
        continue
    exp = d.get('exp_date', 0)
    if exp and exp > now and (exp - now) <= 3*86400:
        near += 1
    lim = d.get('limit_gb', 0)
    if lim > 0:
        used = d.get('used_bytes', 0)
        if used >= lim * 1073741824 * 0.8:
            near += 1
parts = []
if near:
    parts.append("⚠️ %d hampir habis" % near)
if expired:
    parts.append("⛔ %d expired" % expired)
if parts:
    print("  " + " · ".join(parts))
PY
    # backup terakhir
    B=$(ls -t /root/.vpn-backup-fallback/*.tar.gz 2>/dev/null | head -1)
    [ -n "$B" ] && echo "  💾 backup lokal: $(date -r "$B" '+%d/%m %H:%M')"
    [ -f /etc/xray/installer.version ] && echo "  🏷  versi: $(cat /etc/xray/installer.version)"
}


# ── Info Server: ringkasan untuk dibagikan ke pelanggan ─────────────
info_server() {
    clear
    echo -e "${CYAN}─── Info Server ───${NC}"
    echo ""
    D=$(cat /root/.vpn-domain 2>/dev/null || echo "-")
    CF=$(head -n1 /usr/local/etc/xray/cloudfront.conf 2>/dev/null | tr -d '[:space:]')
    TLS=$(ss -tlnp 2>/dev/null | grep -oE ':(443)\b' | head -1 | tr -d ':')
    [ -z "$TLS" ] && TLS="443"
    echo -e "  ${BLUE}Domain${NC}      : $D"
    echo -e "  ${BLUE}Port TLS${NC}    : $TLS"
    echo -e "  ${BLUE}Port HTTP${NC}   : 80, 8080"
    echo -e "  ${BLUE}Path${NC}        : /vless"
    echo -e "  ${BLUE}Protokol${NC}    : VLESS + WebSocket"
    if [ -n "$CF" ]; then
        echo -e "  ${BLUE}CloudFront${NC}  : $CF"
    else
        echo -e "  ${BLUE}CloudFront${NC}  : (belum diset)"
    fi
    echo -e "  ${BLUE}Total akun${NC}  : $(python3 -c "import json;print(len(json.load(open('/etc/xray/usage.json'))))" 2>/dev/null || echo '?')"
    echo ""
    echo -e "  ${GRAY}Bagikan info ini ke pelanggan kalau mereka tanya.${NC}"
    echo -e "  ${GRAY}URL akun lengkap: menu → 1 → 5.${NC}"
    pause
}

# ── Siapa yang online sekarang ──────────────────────────────────────
online_now() {
    clear
    echo -e "${CYAN}─── Sedang Online ───${NC}"
    echo ""
    # daftar user yang punya koneksi aktif (dari access log 10 menit terakhir)
    python3 - << 'ONPY' 2>/dev/null
import re, datetime, collections
path = '/var/log/xray/access.log'
cut = datetime.datetime.now() - datetime.timedelta(minutes=10)
seen = collections.Counter()
last = {}
try:
    with open(path, errors='replace') as f:
        lines = f.readlines()[-8000:]
except Exception:
    print("  (log akses belum tersedia)")
    raise SystemExit
for ln in lines:
    if 'accepted' not in ln or 'email:' not in ln:
        continue
    p = ln.split()
    try:
        t = p[1].split('.')[0]
        dt = datetime.datetime.strptime(p[0] + ' ' + t, '%Y/%m/%d %H:%M:%S')
        if dt < cut:
            continue
        email = p[p.index('email:') + 1]
        tok = p[p.index('accepted') - 1]
        if tok.startswith(('tcp:', 'udp:')):
            tok = tok.split(':', 1)[1]
        ip = tok.split(':')[0]
        seen[email] += 1
        last[email] = ip
    except Exception:
        pass
if not seen:
    print("  Tidak ada koneksi aktif dalam 10 menit terakhir.")
else:
    print("  %-18s %8s  %s" % ("AKUN", "KONEKSI", "IP TERAKHIR"))
    print("  " + "─" * 52)
    for u, c in seen.most_common(20):
        print("  %-18s %8d  %s" % (u, c, last.get(u, "-")))
    print("")
    print("  Total: %d akun online" % len(seen))
ONPY
    pause
}

# ── Panduan singkat ─────────────────────────────────────────────────
show_help() {
    clear
    echo -e "${CYAN}─── Panduan Singkat ───${NC}"
    echo ""
    echo -e "  ${GREEN}Menambah akun${NC}"
    echo -e "    menu → 1 → 1, isi nama/kuota/perangkat/hari."
    echo -e "    URL langsung muncul di akhir."
    echo ""
    echo -e "  ${GREEN}Mengirim akun ke pelanggan${NC}"
    echo -e "    Salin URL vless:// lalu kirim lewat WA/Telegram."
    echo -e "    Untuk QR: pakai bot kendali (menu → 5 → 2)."
    echo ""
    echo -e "  ${GREEN}Arti angka 0${NC}"
    echo -e "    Kuota 0 = tanpa batas. Perangkat 0 = tanpa batas."
    echo -e "    Masa aktif 0 = tanpa expired."
    echo ""
    echo -e "  ${GREEN}Arti status${NC}"
    echo -e "    ${GREEN}active${NC}   = bisa dipakai"
    echo -e "    ${YELLOW}banned${NC}   = kuota habis, tambah kuota untuk aktif lagi"
    echo -e "    ${YELLOW}expired${NC}  = masa aktif habis, perpanjang"
    echo ""
    echo -e "  ${GREEN}Kalau pelanggan tidak bisa konek${NC}"
    echo -e "    1. Cek menu → 6 (Diagnosa), pastikan semua ✓"
    echo -e "    2. Cek akun masih active & sisa kuota"
    echo -e "    3. Minta pelanggan cek DNS domain mengarah ke IP VPS"
    echo ""
    echo -e "  ${GREEN}Kalau VPS mau dipindah / rebuild${NC}"
    echo -e "    Lewat bot: tekan Pindah VPS. Semua otomatis."
    echo ""
    pause
}


# ── Paket & Harga ───────────────────────────────────────────────────
PKG_FILE="/etc/xray/botpackages.json"

paket_menu() {
    while true; do
    clear
    echo -e "${CYAN}─── Paket & Harga ───${NC}"
    echo ""
    python3 - << 'PKPY'
import json
try:
    d = json.load(open('/etc/xray/botpackages.json'))
except Exception:
    d = {}
pkgs = d.get('packages') or []
if not pkgs:
    print("  Belum ada paket.")
else:
    print("  %-3s %-12s %-11s %5s %6s %4s %10s" % ("No", "Nama", "Jalur", "Hari", "Kuota", "IP", "Harga"))
    print("  " + "─" * 60)
    for i, p in enumerate(pkgs, 1):
        rt = (p.get('route') or 'cloudflare')
        rt = 'CloudFront' if rt == 'cloudfront' else 'Cloudflare'
        gb = ("%d GB" % p.get('gb', 0)) if p.get('gb') else "unli"
        print("  %-3d %-12s %-11s %5d %6s %4d %10s" % (
            i, (p.get('name') or '')[:12], rt, p.get('days', 0), gb,
            p.get('ip', 0), "Rp" + "{:,}".format(int(p.get('price', 0))).replace(",", ".")))
PKPY
    echo ""
    echo -e "  ${GREEN}1.${NC} Tambah paket"
    echo -e "  ${GREEN}2.${NC} Ubah harga"
    echo -e "  ${GREEN}3.${NC} Ubah kuota / hari / IP"
    echo -e "  ${GREEN}4.${NC} Hapus paket"
    echo -e "  ${RED}0.${NC} Kembali"
    echo ""
    read -p "  Pilih [0-4]: " PC
    case $PC in
      1) paket_add ;;
      2) paket_edit price ;;
      3) paket_edit other ;;
      4) paket_del ;;
      0) break ;;
      *) bad_choice ;;
    esac
    done
}

paket_add() {
    echo ""
    echo -e "  ${CYAN}Tambah Paket${NC}"
    echo -e "  ${GREEN}1.${NC} Cloudflare ${GRAY}(unlimited)${NC}"
    echo -e "  ${GREEN}2.${NC} CloudFront ${GRAY}(kuota GB)${NC}"
    read -p "  Jalur [1-2]: " R
    case $R in 2) RT="cloudfront" ;; *) RT="cloudflare" ;; esac
    read -p "  Nama paket (contoh: CF 22GB): " NM
    [ -z "$NM" ] && { echo -e "  ${YELLOW}Batal.${NC}"; pause; return; }
    read -p "  Masa aktif (hari): " DY
    DY=${DY:-30}
    GB=0
    if [ "$RT" = "cloudfront" ]; then
        read -p "  Kuota (GB): " GB
        GB=${GB:-22}
    fi
    read -p "  Batas perangkat (IP): " IPN
    IPN=${IPN:-3}
    read -p "  Harga (contoh 3000): " PR
    PR=${PR:-0}
    python3 - "$NM" "$DY" "$GB" "$IPN" "$PR" "$RT" << 'PY'
import json, sys, os
nm, dy, gb, ipn, pr, rt = sys.argv[1:7]
p = '/etc/xray/botpackages.json'
try:
    d = json.load(open(p))
except Exception:
    d = {}
d.setdefault('packages', []).append({
    'name': nm, 'days': int(dy), 'gb': int(gb), 'ip': int(ipn),
    'price': int(pr), 'route': rt,
})
tmp = p + '.tmp'
json.dump(d, open(tmp, 'w'), indent=2)
os.replace(tmp, p)
PY
    echo -e "  ${GREEN}✓ Paket $NM ditambahkan.${NC}"
    pause
}

paket_edit() {
    MODE="$1"
    read -p "  Nomor paket: " IDX
    python3 - "$IDX" "$MODE" << 'PY'
import json, sys
idx, mode = sys.argv[1], sys.argv[2]
p = '/etc/xray/botpackages.json'
try:
    d = json.load(open(p))
except Exception:
    d = {}
pkgs = d.get('packages') or []
if not idx.isdigit() or not (1 <= int(idx) <= len(pkgs)):
    print("NOMOR_SALAH"); raise SystemExit
pk = pkgs[int(idx) - 1]
if mode == 'price':
    print("PAKET|%s|%d" % (pk.get('name'), int(pk.get('price', 0))))
else:
    print("PAKET|%s|%d|%d|%d" % (pk.get('name'), pk.get('days', 0), pk.get('gb', 0), pk.get('ip', 0)))
PY
    if [ "$MODE" = "price" ]; then
        read -p "  Harga baru: " NEW
        python3 - "$IDX" "$NEW" << 'PY'
import json, sys, os
idx, new = sys.argv[1], sys.argv[2]
p = '/etc/xray/botpackages.json'
d = json.load(open(p))
if idx.isdigit() and new.isdigit():
    d['packages'][int(idx) - 1]['price'] = int(new)
    tmp = p + '.tmp'
    json.dump(d, open(tmp, 'w'), indent=2)
    os.replace(tmp, p)
    print("OK")
PY
        echo -e "  ${GREEN}✓ Harga diperbarui.${NC}"
    else
        read -p "  Hari baru: " DY
        read -p "  Kuota GB baru (0 = unli): " GB
        read -p "  IP baru: " IPN
        python3 - "$IDX" "$DY" "$GB" "$IPN" << 'PY'
import json, sys, os
idx, dy, gb, ipn = sys.argv[1:5]
p = '/etc/xray/botpackages.json'
d = json.load(open(p))
i = int(idx) - 1
if dy.isdigit(): d['packages'][i]['days'] = int(dy)
if gb.isdigit(): d['packages'][i]['gb'] = int(gb)
if ipn.isdigit(): d['packages'][i]['ip'] = int(ipn)
tmp = p + '.tmp'
json.dump(d, open(tmp, 'w'), indent=2)
os.replace(tmp, p)
PY
        echo -e "  ${GREEN}✓ Paket diperbarui.${NC}"
    fi
    pause
}

paket_del() {
    read -p "  Nomor paket yang dihapus: " IDX
    python3 - "$IDX" << 'PY'
import json, sys, os
idx = sys.argv[1]
p = '/etc/xray/botpackages.json'
d = json.load(open(p))
if idx.isdigit() and 1 <= int(idx) <= len(d.get('packages', [])):
    nm = d['packages'].pop(int(idx) - 1).get('name')
    tmp = p + '.tmp'
    json.dump(d, open(tmp, 'w'), indent=2)
    os.replace(tmp, p)
    print("Dihapus: %s" % nm)
PY
    pause
}

# ── Laporan Pendapatan ──────────────────────────────────────────────
revenue_menu() {
    while true; do
    clear
    echo -e "${CYAN}─── Pendapatan ───${NC}"
    echo ""
    /usr/local/bin/vpn-revenue report today 2>/dev/null | sed 's/^/  /'
    echo ""
    echo -e "  ${GREEN}1.${NC} Hari ini"
    echo -e "  ${GREEN}2.${NC} 7 hari terakhir"
    echo -e "  ${GREEN}3.${NC} 30 hari terakhir"
    echo -e "  ${GREEN}4.${NC} Semua"
    echo -e "  ${GREEN}5.${NC} Riwayat transaksi"
    echo -e "  ${RED}0.${NC} Kembali"
    echo ""
    read -p "  Pilih [0-5]: " RC
    case $RC in
      1) clear; /usr/local/bin/vpn-revenue report today | sed 's/^/  /'; pause ;;
      2) clear; /usr/local/bin/vpn-revenue report 7d | sed 's/^/  /'; pause ;;
      3) clear; /usr/local/bin/vpn-revenue report 30d | sed 's/^/  /'; pause ;;
      4) clear; /usr/local/bin/vpn-revenue report all | sed 's/^/  /'; pause ;;
      5) clear; /usr/local/bin/vpn-revenue list 25 | sed 's/^/  /'; pause ;;
      0) break ;;
      *) bad_choice ;;
    esac
    done
}

# Main loop
while true; do
    # Get fresh data
    get_system_info
    get_vpn_info
    get_bandwidth_info
    
    # Show menu
    show_menu
    
    # Get user input
    read -p "  Pilih [0-11]: " CHOICE
    
    case $CHOICE in
        1) user_menu ;;
        2) kuota_menu ;;
        3) speed_menu ;;
        4) services_menu ;;
        5) notif_menu_new ;;
        6) health_check ;;
        7) online_now ;;
        8) info_server ;;
        9) show_help ;;
        10) paket_menu ;;
        11) revenue_menu ;;
        0)
            echo ""
            echo -e "${GREEN}Terima kasih! Sampai jumpa!${NC}"
            echo ""
            exit 0
            ;;
        *)
            echo -e "${RED}Pilihan tidak valid!${NC}"
            sleep 1
            ;;
    esac
done


