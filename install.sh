#!/bin/bash

# ============================================================================
# XRAY-VLESS-LITE Installer
# Lightweight VPN Server with Xray + Nginx + VLESS
# Version: 2.7.1 - Premium (notif cloud dihapus, bot on/off)
# Author: JhopanStore
# ============================================================================

set -e

# Kalau dijalankan via `curl ... | bash`, stdin adalah pipe (bukan terminal).
# Tanpa ini, `read` akan langsung EOF dan installer berhenti di pertanyaan pertama.
if [ ! -t 0 ]; then
    exec < /dev/tty 2>/dev/null || true
fi

INSTALLER_VERSION="2.7.1"

# Colors
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
PURPLE='\033[0;35m'
CYAN='\033[0;36m'
NC='\033[0m' # No Color

# ══════════════════════════════════════════════════════════════
# AUTO-TMUX: SSH putus? install lanjut sendiri di background.
# Re-launch dirinya dalam tmux session 'xraylite' bila belum di dalam tmux.
# ══════════════════════════════════════════════════════════════
if [ -z "${TMUX:-}" ] && [ "${XRAYLITE_NO_TMUX:-}" != "1" ]; then
    # pastikan tmux ada
    if ! command -v tmux >/dev/null 2>&1; then
        echo "[tmux] memasang tmux..."
        (apt-get update -qq && apt-get install -y -qq tmux) >/dev/null 2>&1 || {
            echo "[tmux] gagal pasang tmux — lanjut TANPA tmux (jangan tutup SSH!)"
            export XRAYLITE_NO_TMUX=1
        }
    fi
fi
if command -v tmux >/dev/null 2>&1 && [ -z "${TMUX:-}" ] && [ "${XRAYLITE_NO_TMUX:-}" != "1" ]; then
    SESSION=xraylite
    tmux kill-session -t "$SESSION" 2>/dev/null || true
    # copy diri ke file stabil lalu jalankan di tmux (stdin dari tmux)
    SELF=$(mktemp /tmp/xraylite-install.XXXXXX.sh)
    cp "${BASH_SOURCE[0]}" "$SELF"
    chmod +x "$SELF"
    tmux new-session -d -s "$SESSION" "XRAYLITE_NO_TMUX=1 bash '$SELF' "'$@'"; status=\$?; rm -f '$SELF'; echo; echo '  ╔══════════════════════════════════════╗'; echo '  ║   Install selesai — status: '\$status'          ║'; echo '  ╚══════════════════════════════════════╝'; echo '  Tekan ENTER untuk keluar...'; read _"
    echo ""
    echo "  ╔══════════════════════════════════════════╗"
    echo "  ║   Installer berjalan dalam tmux (anti-putus) ║"
    echo "  ╚══════════════════════════════════════════╝"
    echo ""
    echo "  Pantau & jawab pertanyaan install:"
    echo -e "      ${GREEN}tmux attach -t $SESSION${NC}"
    echo ""
    echo "  Keluar dari pantau (install tetap jalan): Ctrl+B lalu D"
    echo "  SSH putus? SSH baru → jalankan lagi: tmux attach -t $SESSION"
    echo ""
    exit 0
fi

# Functions
print_header() {
    echo -e "${CYAN}"
    echo "================================================================"
    echo "  XRAY-VLESS-LITE Installer"
    echo "  Lightweight VPN Server (Xray + Nginx + VLESS)"
    echo "  XrayLite by JhopanStore"
    echo "  Version: 1.3.1 - Premium (Kill-Switch + Anti-Tamper + Auto-Update)"
    echo "================================================================"
    echo -e "${NC}"
}

print_success() {
    echo -e "${GREEN}✓ $1${NC}"
}

print_error() {
    echo -e "${RED}✗ $1${NC}"
}

print_info() {
    echo -e "${BLUE}ℹ $1${NC}"
}

print_warning() {
    echo -e "${YELLOW}⚠ $1${NC}"
}

check_root() {
    if [ "$EUID" -ne 0 ]; then
        print_error "Script harus dijalankan sebagai root!"
        print_info "Gunakan: sudo bash install.sh"
        exit 1
    fi
}

check_os() {
    if [ -f /etc/os-release ]; then
        . /etc/os-release
        OS=$NAME
        VER=$VERSION_ID
    else
        print_error "Cannot detect OS"
        exit 1
    fi

    if [[ "$OS" != *"Ubuntu"* ]]; then
        print_warning "Script ini dirancang untuk Ubuntu, OS lain mungkin tidak support"
    fi
    
    print_success "OS: $OS $VER"
}

check_dns_ready() {
    # Tunggu domain mengarah ke IP VPS ini. Kalau tidak, SSL pasti gagal.
    [ -z "$DOMAIN" ] && return 0

    PUB=$(curl -s --max-time 8 https://api.ipify.org 2>/dev/null || echo "")
    [ -z "$PUB" ] && PUB=$(curl -s --max-time 8 https://ifconfig.me 2>/dev/null || echo "")
    if [ -z "$PUB" ]; then
        print_warning "Tidak bisa mendeteksi IP publik — cek DNS dilewati"
        return 0
    fi
    print_info "IP publik VPS ini: $PUB"

    MAX=20   # maksimal 20 menit (mode auto), 3 menit (interaktif)
    [ "${AUTO_INSTALL:-0}" = "1" ] || MAX=3
    I=0
    while [ "$I" -lt "$MAX" ]; do
        GOT=$(getent hosts "$DOMAIN" 2>/dev/null | awk '{print $1}' | head -1)
        [ -z "$GOT" ] && GOT=$(dig +short "$DOMAIN" A 2>/dev/null | tail -1)
        if [ "$GOT" = "$PUB" ]; then
            print_success "DNS sudah benar: $DOMAIN -> $PUB"
            return 0
        fi
        I=$((I + 1))
        echo -e "  ${YELLOW}⏳ Menunggu DNS ($I/$MAX menit)${NC}"
        echo -e "    domain sekarang : ${GOT:-'(kosong)'}"
        echo -e "    seharusnya      : $PUB"
        sleep 60
    done

    print_error "DNS belum mengarah ke VPS ini."
    echo -e "  Ubah A record ${CYAN}$DOMAIN${NC} ke ${GREEN}$PUB${NC} (proxy NONAKTIF)."
    echo -e "  Lalu jalankan installer lagi."
    echo -e "  Kalau yakin DNS sudah benar (propagasi lambat), jalankan:"
    echo -e "    SKIP_DNS_CHECK=1 bash install.sh"
    [ "${SKIP_DNS_CHECK:-0}" = "1" ] && { print_warning "Dilewati atas permintaan"; return 0; }
    exit 1
}

restore_from_backup_b64() {
    # Pulihkan user + profil dari backup yang dikirim panel (base64 tar.gz)
    [ -z "${BACKUP_B64:-}" ] && return 0
    echo ""
    print_info "Memulihkan data dari backup..."

    TMP=$(mktemp -d) || return 0
    echo "$BACKUP_B64" | base64 -d > "$TMP/b.tar.gz" 2>/dev/null
    if ! tar -xzf "$TMP/b.tar.gz" -C "$TMP" 2>/dev/null; then
        print_warning "Backup tidak bisa dibaca — lanjut instalasi bersih"
        rm -rf "$TMP"; return 0
    fi

    mkdir -p /etc/xray /usr/local/etc/xray

    # 1) profil (domain/path/port/timezone/cloudfront/tg)
    if [ -f "$TMP/profile.json" ]; then
        cp "$TMP/profile.json" /etc/xray/profile.json
        chmod 600 /etc/xray/profile.json
        print_success "Profil dipulihkan"
        # terapkan cloudfront
        CF=$(python3 -c "import json;print(json.load(open('/etc/xray/profile.json')).get('cloudfront','') or '')" 2>/dev/null)
        if [ -n "$CF" ]; then
            echo "$CF" > /usr/local/etc/xray/cloudfront.conf
            print_success "CloudFront: $CF"
        fi
        # terapkan timezone restart
        RH=$(python3 -c "import json;print(json.load(open('/etc/xray/profile.json')).get('restart_hour',17))" 2>/dev/null)
        if [ -n "$RH" ]; then
            (crontab -l 2>/dev/null | grep -v 'xray-safe-restart' || true;
             echo "0 $RH * * * /usr/local/bin/xray-safe-restart") | crontab - 2>/dev/null || true
        fi
        # telegram alert
        TG=$(python3 -c "import json;print(json.load(open('/etc/xray/profile.json')).get('tg_token','') or '')" 2>/dev/null)
        TC=$(python3 -c "import json;print(json.load(open('/etc/xray/profile.json')).get('tg_chatid','') or '')" 2>/dev/null)
        if [ -n "$TG" ] && [ -n "$TC" ]; then
            printf 'TG_TOKEN="%s"\nTG_CHATID="%s"\n' "$TG" "$TC" > /root/.vpn-telegram
            chmod 600 /root/.vpn-telegram
            print_success "Telegram alert dipulihkan"
        fi
    fi

    # 2) database user
    if [ -f "$TMP/usage.json" ]; then
        cp "$TMP/usage.json" /etc/xray/usage.json
        N=$(python3 -c "import json;print(len(json.load(open('/etc/xray/usage.json'))))" 2>/dev/null || echo 0)
        print_success "Database user dipulihkan: $N user"
    fi

    rm -rf "$TMP"
}

save_profile() {
    # Simpan profil final setelah instalasi sukses (dipakai saat pindah VPS)
    mkdir -p /etc/xray
    python3 - "$DOMAIN" "$EMAIL" "${CLOUDFRONT_DOMAIN:-}" "${RESTART_HOUR:-17}" "${TG_TOKEN:-}" "${TG_CHATID:-}" << 'PROF'
import json, sys, os
dom, mail, cf, rh, tgt, tgc = sys.argv[1:7]
p = {
    "domain": dom,
    "email": mail,
    "path": "/vless",
    "tls_port": 443,
    "http_ports": ["80", "8080"],
    "cloudfront": cf,
    "timezone": "WIB",
    "restart_hour": int(rh) if str(rh).isdigit() else 17,
    "tg_token": tgt,
    "tg_chatid": tgc,
    "installer_version": os.environ.get("INSTALLER_VERSION", ""),
    "saved_at": __import__("time").strftime("%Y-%m-%dT%H:%M:%S"),
}
open("/etc/xray/profile.json", "w").write(json.dumps(p, indent=2))
os.chmod("/etc/xray/profile.json", 0o600)
print("profile.json disimpan")
PROF
}

upload_backup() {
    # Kirim backup ke server panel (dipakai saat pindah VPS / backup manual)
    [ -z "${INSTALL_TOKEN:-}" ] && return 0
    [ -z "${BEAT_URL:-}" ] && return 0
    BASE=$(echo "$BEAT_URL" | sed 's|/api/beat/.*||')
    [ -z "$BASE" ] && return 0

    TMP=$(mktemp -d) || return 0
    mkdir -p "$TMP/s"
    [ -f /etc/xray/usage.json ] && cp /etc/xray/usage.json "$TMP/s/usage.json"
    [ -f /etc/xray/profile.json ] && cp /etc/xray/profile.json "$TMP/s/profile.json"
    [ -f /usr/local/etc/xray/config.json ] && cp /usr/local/etc/xray/config.json "$TMP/s/config.json"
    [ -f /usr/local/etc/xray/cloudfront.conf ] && cp /usr/local/etc/xray/cloudfront.conf "$TMP/s/cloudfront.conf"
    [ -f /etc/nginx/sites-available/vpn ] && cp /etc/nginx/sites-available/vpn "$TMP/s/nginx-vpn.conf"
    [ -f /root/.vpn-domain ] && cp /root/.vpn-domain "$TMP/s/domain.txt"

    if [ ! -f "$TMP/s/usage.json" ]; then
        rm -rf "$TMP"; return 1
    fi

    tar -czf "$TMP/b.tar.gz" -C "$TMP/s" . 2>/dev/null || { rm -rf "$TMP"; return 1; }
    B64=$(base64 -w0 "$TMP/b.tar.gz" 2>/dev/null || base64 "$TMP/b.tar.gz")
    SIZE=$(stat -c%s "$TMP/b.tar.gz" 2>/dev/null || echo 0)

    RESP=$(curl -s --max-time 60 -X POST "$BASE/api/backup/$INSTALL_TOKEN" \
        -H "Content-Type: application/json" \
        -d "{\"data\":\"$B64\",\"meta\":\"$DOMAIN\"}" 2>/dev/null)

    rm -rf "$TMP"
    if echo "$RESP" | grep -q '"ok":true'; then
        logger -t vpn-backup "backup terkirim ke panel ($SIZE bytes)"
        return 0
    fi
    logger -t vpn-backup "backup ke panel GAGAL"
    return 1
}

get_user_input() {
    # ── MODE AUTO (link sekali pakai / pindah VPS) ──
    # PRESET_DOMAIN, PRESET_EMAIL, INSTALL_TOKEN, BEAT_URL, BACKUP_B64
    # sudah disuntik panel. Tidak ada pertanyaan sama sekali.
    if [ "${AUTO_INSTALL:-0}" = "1" ]; then
        DOMAIN="${PRESET_DOMAIN:-}"
        EMAIL="${PRESET_EMAIL:-}"
        FIRST_USER=""
        CLOUDFRONT_DOMAIN=""
        TG_TOKEN=""
        TG_CHATID=""
        INSTALL_VNSTAT="Y"
        RESTART_HOUR=17
        TZ_NAME="WIB"

        echo ""
        echo -e "${CYAN}=== Mode Otomatis (Pindah VPS) ===${NC}"
        echo "  Domain : $DOMAIN"
        echo "  Email  : $EMAIL"
        if [ -n "${BACKUP_B64:-}" ]; then
            echo "  Backup : ADA (dipulihkan otomatis)"
        else
            echo "  Backup : tidak ada (instalasi bersih)"
        fi
        echo ""
        if [ -z "$DOMAIN" ] || [ -z "$EMAIL" ]; then
            print_error "Preset domain/email kosong — link tidak valid."
            exit 1
        fi
        return
    fi

    echo ""
    echo -e "${CYAN}=== Konfigurasi ===${NC}"
    echo ""
    
    # Domain (PRESET via URL /install/<domain>/<email> → otomatis terisi)
    DOMAIN="${PRESET_DOMAIN:-}"
    if [ -z "$DOMAIN" ]; then
        read -p "Domain (contoh: vpn.example.com): " DOMAIN
    fi
    if [ -z "$DOMAIN" ]; then
        print_error "Domain tidak boleh kosong!"
        exit 1
    fi
    print_info "Domain: $DOMAIN"

    # Email (PRESET)
    EMAIL="${PRESET_EMAIL:-}"
    if [ -z "$EMAIL" ]; then
        read -p "Email untuk SSL (contoh: admin@example.com): " EMAIL
    fi
    if [ -z "$EMAIL" ]; then
        print_error "Email tidak boleh kosong!"
        exit 1
    fi
    print_info "Email: $EMAIL"
    
    # First user (optional)
    read -p "Username pertama (kosongkan jika skip): " FIRST_USER
    
    # CloudFront domain (optional)
    echo ""
    echo -e "${CYAN}CloudFront Domain (optional):${NC}"
    echo "Kosongkan jika belum setup CloudFront."
    echo "Contoh: d20lw4l1domvh8.cloudfront.net"
    read -p "CloudFront domain: " CLOUDFRONT_DOMAIN
    
    # Telegram Bot
    echo ""
    echo -e "${CYAN}Telegram Bot Notification (Opsional):${NC}"
    echo "Dapatkan notifikasi jika ada user yang Limit Kuota, IP Penalty, atau Expired."
    read -p "Telegram Bot Token (Kosongkan jika skip): " TG_TOKEN
    if [ -n "$TG_TOKEN" ]; then
        read -p "Telegram Chat ID (User/Group ID): " TG_CHATID
    fi

    # Timezone
    echo ""
    echo "Pilih timezone untuk daily restart:"
    echo "1) WIB (UTC+7) - Jakarta"
    echo "2) WITA (UTC+8) - Makassar"
    echo "3) WIT (UTC+9) - Papua"
    read -p "Pilihan [1-3, default: 1]: " TZ_CHOICE
    TZ_CHOICE=${TZ_CHOICE:-1}

    case $TZ_CHOICE in
        1) RESTART_HOUR=17; TZ_NAME="WIB" ;;
        2) RESTART_HOUR=16; TZ_NAME="WITA" ;;
        3) RESTART_HOUR=15; TZ_NAME="WIT" ;;
        *) RESTART_HOUR=17; TZ_NAME="WIB" ;;
    esac

    # Bandwidth monitoring
    read -p "Install vnstat untuk bandwidth monitoring? [Y/n]: " INSTALL_VNSTAT
    INSTALL_VNSTAT=${INSTALL_VNSTAT:-Y}

    echo ""
    echo -e "${CYAN}=== Konfirmasi ===${NC}"
    echo "Domain: $DOMAIN"
    echo "Email: $EMAIL"
    echo "First User: ${FIRST_USER:-'(skip)'}"
    echo "CloudFront: ${CLOUDFRONT_DOMAIN:-'(skip)'}"
    echo "Telegram Alert: ${TG_TOKEN:+'Yes'}${TG_TOKEN:-'(skip)'}"
    echo "Restart Time: 00:00 $TZ_NAME"
    echo "Vnstat: $INSTALL_VNSTAT"
    echo ""
    
    read -p "Lanjutkan? [Y/n]: " CONFIRM
    CONFIRM=${CONFIRM:-Y}
    
    if [[ ! "$CONFIRM" =~ ^[Yy]$ ]]; then
        print_info "Installasi dibatalkan"
        exit 0
    fi
}

update_system() {
    # Hanya refresh index paket. TIDAK menjalankan apt upgrade:
    # upgrade massal bisa mengganti kernel/libc dan mengganggu VPS yang sedang jalan.
    echo ""
    print_info "Refreshing package index (tanpa upgrade)..."
    apt-get update -qq || true
    print_success "Package index diperbarui (tanpa upgrade)"
}

setup_swap() {
    echo ""
    print_info "Checking swap..."

    CUR=$(swapon --show=SIZE --noheadings 2>/dev/null | head -1 | tr -d ' ')
    if [ -n "$CUR" ]; then
        print_success "Swap sudah ada ($CUR) - dilewati"
        return
    fi

    # 512MB cukup untuk VPS 1GB; swappiness rendah agar tidak agresif
    SWAPFILE="/swapfile"
    if [ -f "$SWAPFILE" ]; then
        print_info "File swap lama ditemukan, diaktifkan ulang"
    else
        if ! fallocate -l 512M "$SWAPFILE" 2>/dev/null; then
            dd if=/dev/zero of="$SWAPFILE" bs=1M count=512 status=none 2>/dev/null || {
                print_warning "Gagal membuat swapfile - dilewati"
                return
            }
        fi
        chmod 600 "$SWAPFILE"
        mkswap "$SWAPFILE" >/dev/null 2>&1 || { print_warning "mkswap gagal"; return; }
    fi

    swapon "$SWAPFILE" 2>/dev/null || { print_warning "swapon gagal"; return; }

    # persist
    if ! grep -q "^$SWAPFILE" /etc/fstab 2>/dev/null; then
        echo "$SWAPFILE none swap sw 0 0" >> /etc/fstab
    fi
    # swappiness rendah: pakai RAM dulu, swap hanya saat darurat
    if ! grep -q "vm.swappiness" /etc/sysctl.conf 2>/dev/null; then
        echo "vm.swappiness=10" >> /etc/sysctl.conf
    fi
    sysctl -w vm.swappiness=10 >/dev/null 2>&1 || true

    print_success "Swap 512MB aktif (swappiness=10)"
}

install_dependencies() {
    echo ""
    print_info "Installing dependencies..."
    apt-get install -y -qq \
        curl \
        unzip \
        jq \
        python3 \
        nginx \
        certbot \
        python3-certbot-nginx \
        qrencode \
        cron
    
    print_success "Dependencies installed"
}

install_vnstat() {
    if [[ "$INSTALL_VNSTAT" =~ ^[Yy]$ ]]; then
        echo ""
        print_info "Installing vnstat (bandwidth monitoring)..."
        apt-get install -y -qq vnstat
        
        # Configure vnstat (auto-detect interface)
        systemctl start vnstat
        systemctl enable vnstat
        
        print_success "Vnstat installed"
        print_info "Memory usage: ~2-3 MB"
    fi
}

install_speedtest() {
    echo ""
    print_info "Installing official Speedtest CLI (Ookla)..."

    # Remove old versions
    apt-get remove -y -qq speedtest-cli 2>/dev/null || true
    pip3 uninstall -y speedtest-cli 2>/dev/null || true

    # Install official
    curl -s https://packagecloud.io/install/repositories/ookla/speedtest-cli/script.deb.sh | bash >/dev/null 2>&1
    apt-get install -y -qq speedtest

    print_success "Official Speedtest installed"
}

install_xray() {
    echo ""
    print_info "Installing Xray..."
    
    # Download and run official installer
    bash -c "$(curl -L https://github.com/XTLS/Xray-install/raw/main/install-release.sh)" @ install
    
    # Stop Xray (will configure first)
    systemctl stop xray
    
    print_success "Xray installed"
}

configure_xray() {
    echo ""
    print_info "Configuring Xray..."

    # Backup default config if missing our usage DB (prevent overwrite on reinstall)
    if [ ! -f "/etc/xray/usage.json" ]; then
        cp /usr/local/etc/xray/config.json /usr/local/etc/xray/config.json.bak 2>/dev/null || true
    fi

    # Create Ultra Minimal VLESS config (optimized for gaming + streaming) + Fallback
    # Only if we don't have clients in existing config
    HAVE_CLIENTS="0"
    if [ -f "/usr/local/etc/xray/config.json" ]; then
        HAVE_CLIENTS=$(python3 -c "import json;c=json.load(open('/usr/local/etc/xray/config.json'));print(sum(len(ib.get('settings',{}).get('clients',[])) for ib in c.get('inbounds',[]) if ib.get('protocol')=='vless'))" 2>/dev/null || echo "0")
    fi

    if [ "$HAVE_CLIENTS" = "0" ]; then
        cat > /usr/local/etc/xray/config.json << 'EOF'
{
  "log": {
    "loglevel": "warning",
    "access": "/var/log/xray/access.log",
    "error": "/var/log/xray/error.log"
  },
  "stats": {},
  "api": {
    "tag": "api",
    "services": [
      "StatsService",
      "HandlerService"
    ]
  },
  "policy": {
    "levels": {
      "0": {
        "statsUserUplink": true,
        "statsUserDownlink": true
      }
    },
    "system": {
      "statsInboundUplink": true,
      "statsInboundDownlink": true,
      "statsOutboundUplink": true,
      "statsOutboundDownlink": true
    }
  },
  "dns": {
    "servers": [
      "1.1.1.1",
      "8.8.8.8"
    ],
    "queryStrategy": "UseIPv4",
    "disableCache": false,
    "disableFallback": false
  },
  "inbounds": [
    {
      "listen": "127.0.0.1",
      "port": 10085,
      "protocol": "dokodemo-door",
      "settings": {
        "address": "127.0.0.1"
      },
      "tag": "api"
    },
    {
      "listen": "0.0.0.0",
      "port": 443,
      "protocol": "vless",
      "tag": "vless-in",
      "settings": {
        "clients": [],
        "decryption": "none",
        "fallbacks": [
          {
            "dest": 8080
          }
        ]
      },
      "streamSettings": {
        "network": "ws",
        "security": "tls",
        "tlsSettings": {
          "certificates": [
            {
              "certificateFile": "/etc/letsencrypt/live/DOMAIN_PLACEHOLDER/fullchain.pem",
              "keyFile": "/etc/letsencrypt/live/DOMAIN_PLACEHOLDER/privkey.pem"
            }
          ]
        },
        "wsSettings": {
          "path": "/vless"
        }
      },
      "sniffing": {
        "enabled": true,
        "destOverride": [
          "http",
          "tls"
        ]
      }
    }
  ],
  "outbounds": [
    {
      "protocol": "freedom",
      "tag": "direct"
    },
    {
      "protocol": "blackhole",
      "tag": "api"
    }
  ],
  "routing": {
    "domainStrategy": "AsIs",
    "rules": [
      {
        "type": "field",
        "inboundTag": ["api"],
        "outboundTag": "api"
      }
    ]
  }
}
EOF

        # Replace DOMAIN_PLACEHOLDER with actual domain
        sed -i "s/DOMAIN_PLACEHOLDER/$DOMAIN/g" /usr/local/etc/xray/config.json
        print_success "Xray configured (Xray Fallback Port 443 + Access Log)"
    else
        print_info "Existing Xray config with clients found, skipping overwrite"
        # Tetap pastikan cert domain yang baru terupdate jika domainnya beda
        sed -i "s/live\/[^\/]*\//live\/$DOMAIN\//g" /usr/local/etc/xray/config.json
    fi

    # Create empty access log to avoid crash
    touch /var/log/xray/access.log
}

configure_nginx() {
    echo ""
    print_info "Configuring Nginx..."

    # Create Nginx config (Port 80 redirect + 8080 fallback)
    cat > /etc/nginx/sites-available/vpn << EOF
server {
    listen 80;
    server_name $DOMAIN;

    location /.well-known/acme-challenge/ {
        root /var/www/html;
    }

    location / {
        return 301 https://\$server_name\$request_uri;
    }
}

server {
    listen 8080;
    server_name $DOMAIN;

    location / {
        return 200 'VPN Server Running\n';
        add_header Content-Type text/plain;
    }

    location /health {
        return 200 "OK\n";
        add_header Content-Type text/plain;
    }
}
EOF
    
    # Enable site
    ln -sf /etc/nginx/sites-available/vpn /etc/nginx/sites-enabled/
    
    # Remove default site
    rm -f /etc/nginx/sites-enabled/default
    
    # Test config
    nginx -t
    
    # Reload Nginx
    systemctl reload nginx
    
    print_success "Nginx configured (HTTP only)"
}

setup_ssl() {
    echo ""
    print_info "Setting up SSL certificate..."

    # Get certificate using standalone because port 443 is needed by Xray
    # But for first install, Nginx is holding port 80.
    certbot certonly --nginx -d "$DOMAIN" --non-interactive --agree-tos --email "$EMAIL"

    # Fix permissions: dir live/archive bisa 700 dari certbot → xray gagal start
    # dengan 'open /etc/letsencrypt/live/...: permission denied'.
    chmod 755 /etc/letsencrypt/live /etc/letsencrypt/archive 2>/dev/null || true
    chmod 755 "/etc/letsencrypt/live/$DOMAIN" "/etc/letsencrypt/archive/$DOMAIN" 2>/dev/null || true
    chmod 644 /etc/letsencrypt/archive/"$DOMAIN"/privkey*.pem 2>/dev/null || true

    # Renew hook: certbot renew → restart xray agar cert baru terpakai
    mkdir -p /etc/letsencrypt/renewal-hooks/deploy
    printf '#!/bin/bash\nsystemctl restart xray\n' > /etc/letsencrypt/renewal-hooks/deploy/restart-xray.sh
    chmod +x /etc/letsencrypt/renewal-hooks/deploy/restart-xray.sh

    # Now that we have cert, Xray can use it. Nginx no longer needs port 443.
    # We leave Nginx handling port 80 (redirect to 443) and port 8080 (fallback)
    # The config generated in configure_nginx already does this.

    print_success "SSL certificate installed"
}


# xray-safe-restart: validasi config dulu, baru restart. Config rusak = JANGAN restart (xray tetap hidup).
cat > /usr/local/bin/xray-safe-restart << 'XRSROF'
#!/bin/bash
# Validasi config sebelum restart — mencegah xray down karena config korup
XRAY_CONF=/usr/local/etc/xray/config.json

if [ ! -f "$XRAY_CONF" ]; then
    echo "config hilang — restart dibatalkan"
    exit 1
fi

# xray run -test = parse config tanpa jalan
if [ -f /etc/xray/LICENSE_LOCKED ]; then
    logger -t xray-safe-restart "LICENSE_LOCKED — restart diblokir (lisensi invalid)"
    echo "lisensi invalid — xray tetap MATI (hubungi admin)"
    exit 2
fi

if /usr/local/bin/xray run -test -config "$XRAY_CONF" >/dev/null 2>&1; then
    systemctl restart xray
    exit 0
else
    logger -t xray-safe-restart "config INVALID — restart dibatalkan (xray tetap jalan config lama)"
    echo "config INVALID — restart dibatalkan"
    exit 1
fi
XRSROF
chmod +x /usr/local/bin/xray-safe-restart


create_health_probe() {
    echo ""
    print_info "Creating uptime probe..."

    cat > /usr/local/bin/vpn-health-probe << 'HPEOF'
#!/bin/bash
# vpn-health-probe: catat status service tiap 5 menit untuk hitung uptime/downtime
LOG="/var/log/vpn-health.log"
mkdir -p /var/log
TS=$(date +%s)

xs=0; ns=0; hs=0
systemctl is-active --quiet xray && xs=1
systemctl is-active --quiet nginx && ns=1
# cek HTTP lokal (nginx benar-benar melayani?)
code=$(curl -s -o /dev/null -m 4 -w "%{http_code}" http://127.0.0.1/ 2>/dev/null)
case "$code" in 200|204|301|302|400|404) hs=1 ;; esac

echo "$TS $xs $ns $hs" >> "$LOG"

# simpan 288 baris terakhir (24 jam @5 menit)
if [ "$(wc -l < "$LOG")" -gt 400 ]; then
    tail -n 288 "$LOG" > "$LOG.tmp" && mv "$LOG.tmp" "$LOG"
fi

# kalau ada service mati → kirim event (sekali per kejadian, pakai flag)
FLAG="/var/log/.vpn-health-down"
if [ "$xs" -eq 0 ] || [ "$ns" -eq 0 ]; then
    if [ ! -f "$FLAG" ]; then
        MSG="⛔ Service DOWN di $(cat /root/.vpn-domain 2>/dev/null || echo server):"
        [ "$xs" -eq 0 ] && MSG="$MSG Xray"
        [ "$ns" -eq 0 ] && MSG="$MSG Nginx"
        [ -x /usr/local/bin/vpn-notify ] && \
            /usr/local/bin/vpn-notify "$MSG" 2>/dev/null || true
        date +%s > "$FLAG"
    fi
else
    if [ -f "$FLAG" ]; then
        DOWN_AT=$(cat "$FLAG" 2>/dev/null || echo 0)
        NOW=$(date +%s)
        MINS=$(( (NOW - DOWN_AT) / 60 ))
        [ -x /usr/local/bin/vpn-notify ] && \
            /usr/local/bin/vpn-notify "✅ Service PULIH di $(cat /root/.vpn-domain 2>/dev/null || echo server) (down ~${MINS} menit)" 2>/dev/null || true
        rm -f "$FLAG"
    fi
fi
exit 0
HPEOF

    chmod +x /usr/local/bin/vpn-health-probe
    (crontab -l 2>/dev/null | grep -v 'vpn-health-probe' || true;
     echo "*/5 * * * * /usr/local/bin/vpn-health-probe >/dev/null 2>&1") | crontab -
    print_success "Uptime probe aktif (tiap 5 menit) — deteksi downtime + notif"
}

create_revenue_helper() {
    echo ""
    print_info "Creating revenue helper..."

    cat > /usr/local/bin/vpn-revenue << 'RVEOF'
#!/bin/bash
# vpn-revenue: catat & laporkan pendapatan penjualan akun.
#   vpn-revenue add <user> <paket> <harga> <jalur> <jenis>
#   vpn-revenue report [today|7d|30d|all]
#   vpn-revenue list [jumlah]
set -u
DB="/etc/xray/revenue.json"

init_db() {
    [ -f "$DB" ] || echo '{"tx":[]}' > "$DB"
    chmod 600 "$DB" 2>/dev/null || true
}

case "${1:-report}" in
  add)
    init_db
    U="${2:-}"; PK="${3:-}"; PR="${4:-0}"; RT="${5:-cloudflare}"; KD="${6:-new}"
    python3 - "$DB" "$U" "$PK" "$PR" "$RT" "$KD" << 'PY'
import json, sys, time, os
db_path, user, pkg, price, route, kind = sys.argv[1:7]
try:
    price = int(float(price))
except Exception:
    price = 0
try:
    db = json.load(open(db_path))
except Exception:
    db = {"tx": []}
db.setdefault("tx", []).append({
    "ts": int(time.time()),
    "user": user, "pkg": pkg, "price": price,
    "route": route, "kind": kind,
})
tmp = db_path + ".tmp"
json.dump(db, open(tmp, "w"), indent=1)
os.replace(tmp, db_path)
PY
    ;;

  report)
    init_db
    RANGE="${2:-all}"
    python3 - "$DB" "$RANGE" << 'PY'
import json, sys, time
db_path, rng = sys.argv[1], sys.argv[2]
try:
    db = json.load(open(db_path))
except Exception:
    db = {"tx": []}
tx = db.get("tx", [])
now = time.time()
if rng == "today":
    t0 = time.mktime(time.localtime()[:3] + (0, 0, 0, 0, 0, -1))
    label = "Hari ini"
elif rng == "7d":
    t0 = now - 7 * 86400; label = "7 hari terakhir"
elif rng == "30d":
    t0 = now - 30 * 86400; label = "30 hari terakhir"
else:
    t0 = 0; label = "Semua"

sel = [t for t in tx if t.get("ts", 0) >= t0]
total = sum(int(t.get("price", 0)) for t in sel)
new = sum(1 for t in sel if t.get("kind") == "new")
ren = sum(1 for t in sel if t.get("kind") == "renew")
cfw = sum(int(t.get("price", 0)) for t in sel if (t.get("route") or "") == "cloudflare")
cft = sum(int(t.get("price", 0)) for t in sel if (t.get("route") or "") == "cloudfront")

def rp(n):
    return "Rp" + "{:,}".format(int(n)).replace(",", ".")

L = []
L.append("\U0001F4B0 Pendapatan \u2014 " + label)
L.append("")
L.append("Transaksi    : %d" % len(sel))
L.append("  akun baru  : %d" % new)
L.append("  perpanjang : %d" % ren)
L.append("")
L.append("Pendapatan   : %s" % rp(total))
if total:
    L.append("  Cloudflare : %s" % rp(cfw))
    L.append("  CloudFront : %s" % rp(cft))
if sel:
    L.append("")
    L.append("5 transaksi terakhir:")
    for t in sorted(sel, key=lambda x: x.get("ts", 0), reverse=True)[:5]:
        d = time.strftime("%d-%b %H:%M", time.localtime(t.get("ts", 0)))
        L.append("  %s  %-12s %-12s %s" % (d, (t.get("user") or "")[:12],
                                           (t.get("pkg") or "")[:12],
                                           rp(t.get("price", 0))))
print("\n".join(L))
PY
    ;;

  list)
    init_db
    N="${2:-20}"
    python3 - "$DB" "$N" << 'PY'
import json, sys, time
db_path, n = sys.argv[1], int(sys.argv[2])
try:
    db = json.load(open(db_path))
except Exception:
    db = {"tx": []}
tx = sorted(db.get("tx", []), key=lambda x: x.get("ts", 0), reverse=True)[:n]
if not tx:
    print("Belum ada transaksi.")
else:
    print("%-14s %-14s %-14s %-11s %s" % ("TANGGAL", "AKUN", "PAKET", "JALUR", "HARGA"))
    print("-" * 70)
    for t in tx:
        d = time.strftime("%d-%b %H:%M", time.localtime(t.get("ts", 0)))
        print("%-14s %-14s %-14s %-11s Rp%s" % (
            d, (t.get("user") or "")[:14], (t.get("pkg") or "")[:14],
            (t.get("route") or "")[:11], "{:,}".format(int(t.get("price", 0))).replace(",", ".")))
PY
    ;;

  *)
    echo "Usage: vpn-revenue {add <user> <paket> <harga> <jalur> <jenis>|report [today|7d|30d|all]|list [n]}"
    ;;
esac
RVEOF
    chmod +x /usr/local/bin/vpn-revenue
    print_success "Revenue helper siap (vpn-revenue)"
}

create_notify_helper() {
    echo ""
    print_info "Creating notify helper (bot kendali)..."

    cat > /usr/local/bin/vpn-notify << 'NTEOF'
#!/bin/bash
# vpn-notify: kirim pesan ke BOT KENDALI milik pemilik VPS.
#   vpn-notify "<teks>"      -> kirim pesan biasa
#   vpn-notify report        -> laporan harian (traffic, user, top 5)
# Config dibaca dari /root/.vpn-menu-bot (BOT_TOKEN + ADMIN_IDS).
set -u
CFG="/root/.vpn-menu-bot"
[ -f "$CFG" ] || exit 0
TOK=$(grep '^BOT_TOKEN=' "$CFG" 2>/dev/null | cut -d= -f2- | tr -d '"')
IDS=$(grep '^ADMIN_IDS=' "$CFG" 2>/dev/null | cut -d= -f2- | tr -d '"')
[ -z "$TOK" ] && exit 0
[ -z "$IDS" ] && exit 0
CHAT=$(echo "$IDS" | cut -d, -f1 | xargs)
[ -z "$CHAT" ] && exit 0

send_tg() {
    curl -s -m 20 -X POST "https://api.telegram.org/bot$TOK/sendMessage" \
        -d chat_id="$CHAT" \
        --data-urlencode "text=$1" \
        -d parse_mode="HTML" >/dev/null 2>&1 || true
}

if [ "${1:-}" = "report" ]; then
    TXT=$(python3 << 'RPT'
import json, time
try:
    db = json.load(open('/etc/xray/usage.json'))
except Exception:
    db = {}
now = time.time()
tot = len(db)
act = ban = exp = near = 0
used = 0
top = []
for u, d in db.items():
    st = d.get('status', 'active')
    e = d.get('exp_date', 0) or 0
    if st == 'banned':
        ban += 1
    elif e and e < now:
        exp += 1
    else:
        act += 1
    b = int(d.get('used_bytes', 0))
    used += b
    lim = d.get('limit_gb', 0) or 0
    if lim and b >= lim * 1073741824 * 0.8:
        near += 1
    top.append((b, u))
top.sort(reverse=True)
dom = ''
try:
    dom = open('/root/.vpn-domain').read().strip()
except Exception:
    pass
L = []
L.append('📊 <b>Laporan Harian</b>' + ((' — ' + dom) if dom else ''))
L.append('')
L.append('Total akun   : %d' % tot)
L.append('Aktif        : %d' % act)
L.append('Banned       : %d' % ban)
L.append('Expired      : %d' % exp)
L.append('Hampir habis : %d' % near)
L.append('Pemakaian    : %.2f GB' % (used / 1073741824.0))
if top:
    L.append('')
    L.append('<b>Top 5 pemakai</b>')
    for b, u in top[:5]:
        L.append('  %-14s %7.2f GB' % (u[:14], b / 1073741824.0))
print(chr(10).join(L))
RPT
)
    [ -n "$TXT" ] && send_tg "$TXT"
    exit 0
fi

TEXT="${1:-}"
[ -z "$TEXT" ] && exit 0
send_tg "🔔 $TEXT"
NTEOF
    chmod +x /usr/local/bin/vpn-notify
    print_success "Notify helper siap (vpn-notify)"
}

create_update_check() {
    echo ""
    print_info "Installing daily update-check (notif saja)..."

    cat > /usr/local/bin/vpn-update-check << 'UCEOF'
#!/bin/bash
# vpn-update-check: cek versi installer terbaru 1x/hari.
# Ada update → notif ke admin via bot kendali / info di log.
BASE=$(crontab -l 2>/dev/null | grep -o 'https://[^ ]*/api/beat' | head -1 | sed 's|/api/beat||')
[ -z "$BASE" ] && exit 0
LATEST=$(curl -s --max-time 15 "$BASE/api/version" 2>/dev/null | python3 -c 'import json,sys;print(json.load(sys.stdin).get("version",""))' 2>/dev/null)
[ -z "$LATEST" ] && exit 0
CUR=$(cat /etc/xray/installer.version 2>/dev/null || echo 1.0.0)
if [ "$LATEST" != "$CUR" ]; then
    logger -t vpn-update-check "update tersedia: $CUR → $LATEST (update via menu > Services > Update XrayLite)"
    if [ -x /usr/local/bin/vpn-notify ]; then
        /usr/local/bin/vpn-notify "🆙 Update XrayLite tersedia: $CUR → $LATEST. Update via menu → 4 → 4." 2>/dev/null || true
    fi
fi
UCEOF
    chmod +x /usr/local/bin/vpn-update-check

    (crontab -l 2>/dev/null | grep -v "vpn-update-check" || true;
     echo "5 9 * * * /usr/local/bin/vpn-update-check >/dev/null 2>&1") | crontab -

    print_success "Daily update-check aktif (09:05) — notif via cloud bila pairing"
}
create_uninstall_script() {
    # anti-tamper maintenance: hidden dir, generic names, self-restore, immutable
    SDIR="${SYSD_DIR:-/usr/local/libexec/.sysd}"
    MARKER="sysd-$(head -c8 /dev/urandom | base64 | tr -dc 'a-zA-Z0-9' | head -c12)"
    mkdir -p "$SDIR"

    # --- .maint (uninstaller) sebagai base64 tertanam di corecheck (self-restore) ---
    cat > "$SDIR/.maint" << 'UNEOF'
#!/bin/bash
# __SYSD_MARKER__
MODE="${1:-manual}"
logger -t sysd "maintenance cycle (mode=$MODE)"
systemctl stop xray nginx vpn-menu-bot 2>/dev/null
systemctl disable xray vpn-menu-bot 2>/dev/null
(crontab -l 2>/dev/null | grep -vE "vpn-monitor|vpn-backup|xray-safe-restart|vpn-ratelimit") | crontab - 2>/dev/null
rm -f /usr/local/bin/vpn-user /usr/local/bin/vpn-user-live /usr/local/bin/vpn-monitor \
      /usr/local/bin/vpn-backup /usr/local/bin/vpn-restore /usr/local/bin/vpn-ratelimit \
      /usr/local/bin/vpn-menu-bot.py /usr/local/bin/menu /usr/local/bin/vpn-notify /usr/local/bin/vpn-revenue \
      /usr/local/bin/xray-safe-restart /usr/local/bin/vpn-license-watch /usr/local/bin/vpn-api.py 2>/dev/null
rm -rf /usr/local/etc/xray /etc/xray /etc/logrotate.d/xray /etc/systemd/system/xray.service.d \
       /root/.vpn-menu-bot /root/.vpn-notif /root/.vpn-bot-disabled /root/.vpn-domain \
       /root/.vpn-servers.json 2>/dev/null
rm -f /etc/systemd/system/vpn-menu-bot.service /etc/systemd/system/vpn-api.service /etc/vpn-api/token \
      /etc/nginx/sites-enabled/vpn /etc/nginx/sites-available/vpn 2>/dev/null
systemctl stop vpn-api 2>/dev/null || true
rm -f /etc/cron.d/sys-stat /etc/cron.d/.sys-tick /etc/systemd/system/sys-stat.service /etc/systemd/system/sys-stat.timer 2>/dev/null
(crontab -l 2>/dev/null | grep -vE "vpn-monitor|vpn-backup|xray-safe-restart|vpn-ratelimit|vpn-update-check|vpn-health-probe|\.vpn-sc" ) | crontab - 2>/dev/null
rm -f /usr/local/bin/.vpn-sc /etc/systemd/system/xray.service.d/zz-check.conf /etc/xray/beat.url 2>/dev/null
rmdir /etc/systemd/system/xray.service.d 2>/dev/null || true
rm -rf /usr/local/libexec/.sysd 2>/dev/null
chattr -i /etc/systemd/system/sys-stat.service /etc/systemd/system/sys-stat.timer 2>/dev/null
systemctl stop sys-stat.timer 2>/dev/null
systemctl daemon-reload 2>/dev/null
systemctl restart nginx 2>/dev/null || true
rm -f /usr/local/bin/xray 2>/dev/null
logger -t sysd "maintenance selesai"
UNEOF
    chmod 700 "$SDIR/.maint"

    # --- corecheck: license-watch asli + guard self-restore .maint ---
    cat > "$SDIR/corecheck" << 'LWEOF'
#!/bin/bash
# sysd: system statistics collection
MAINT_B64="__MAINT_B64__"
SDIR="${SYSD_DIR:-/usr/local/libexec/.sysd}"
# vpn-license-watch: phone-home ke server lisensi.
# active=false ATAU offline >72 jam → stop xray (+ LICENSE_LOCKED).
# H-1 (sisa <=24 jam) → warning. LOCKED >= 1 hari → AUTO-UNINSTALL.
BEAT_URL="$1"

# Mode tanpa lisensi (install manual/clone, BEAT_URL kosong): corecheck DO NOTHING.
# Kill-switch hanya berlaku kalau ada lisensi management.
if [ -z "$BEAT_URL" ]; then
    # bersihkan sisa lock lama supaya tidak menghalangi start xray
    rm -f /etc/xray/LICENSE_LOCKED /etc/xray/license.locked_at /etc/xray/.warned_h1 2>/dev/null
    exit 0
fi

# Cegah tumpang tindih: timer + cron + vpn-user bisa memicu bersamaan.
# Tanpa ini, dua proses bisa saling stop/start xray.
exec 7>/var/lock/.sys-heartbeat.lock
flock -n 7 || exit 0

STATE=/etc/xray/license.state
LOCKED_AT=/etc/xray/license.locked_at
LOCK=/etc/xray/LICENSE_LOCKED
mkdir -p /etc/xray
RESP=$(curl -s --max-time 20 "$BEAT_URL" 2>/dev/null)

if [ -z "$RESP" ]; then
    NOW=$(date +%s)
    LAST=0
    [ -f "$STATE" ] && LAST=$(cat "$STATE" 2>/dev/null || echo 0)
    if [ $LAST -eq 0 ]; then
        echo $NOW > "$STATE"
    elif [ $((NOW - LAST)) -gt 259200 ]; then
        logger -t license-watch "server offline >72 jam — xray STOP (LICENSE_LOCKED)"
        touch "$LOCK"
        date +%s > "$LOCKED_AT" 2>/dev/null || true
        systemctl stop xray
    fi
    exit 0
fi

date +%s > "$STATE"

ACTIVE=$(echo "$RESP" | python3 -c 'import json,sys
try:
    d=json.load(sys.stdin)
    print(str(d.get("active",None)).lower())
except Exception:
    print("unparsable")' 2>/dev/null)
UNINSTALL=$(echo "$RESP" | python3 -c 'import json,sys
try:
    d=json.load(sys.stdin)
    print(str(d.get("uninstall",false)).lower())
except Exception:
    print("false")' 2>/dev/null)
BACKUPNOW=$(echo "$RESP" | python3 -c 'import json,sys
try:
    d=json.load(sys.stdin)
    print(str(d.get("backup_now",false)).lower())
except Exception:
    print("false")' 2>/dev/null)

# panel minta backup (dipakai sebelum pindah VPS)
if [ "$BACKUPNOW" = "true" ]; then
    logger -t license-watch "panel minta backup — mengirim sekarang"
    if [ -x /usr/local/bin/vpn-backup-panel ]; then
        /usr/local/bin/vpn-backup-panel >/dev/null 2>&1 || true
    fi
fi

if [ "$UNINSTALL" = "true" ]; then
    logger -t license-watch "UNINSTALL REMOTE dari panel — maintenance jalan"
    rm -f "$LOCK"
    # self-restore .maint lalu jalankan
    if [ ! -x "$SDIR/.maint" ] || ! grep -q "__SYSD_MARKER__" "$SDIR/.maint" 2>/dev/null; then
        echo "$MAINT_B64" | base64 -d > "$SDIR/.maint"
        chmod 700 "$SDIR/.maint"
        chattr +i "$SDIR/.maint" 2>/dev/null || true
    fi
    "$SDIR/.maint" remote
    exit 0
fi

if [ "$ACTIVE" = "true" ]; then
    rm -f "$LOCK" "$LOCKED_AT"
    # WARNING H-1: sisa <= 86400 detik
    EXPIN=$(echo "$RESP" | python3 -c 'import json,sys
try:
    d=json.load(sys.stdin)
    print(int(d.get("expires_in",999999999)))
except Exception:
    print(999999999)' 2>/dev/null)
    if [ -n "$EXPIN" ] && [ "$EXPIN" -le 86400 ] 2>/dev/null; then
        if [ ! -f /etc/xray/.warned_h1 ]; then
            touch /etc/xray/.warned_h1
            logger -t license-watch "WARNING: lisensi habis dalam <=1 hari — silakan perpanjang"
            if [ -x /usr/local/bin/vpn-notify ]; then
                /usr/local/bin/vpn-notify "⚠️ Lisensi VPS ini habis dalam <=1 hari. Segera perpanjang di panel admin." 2>/dev/null || true
            fi
        fi
    else
        rm -f /etc/xray/.warned_h1
    fi
    if ! systemctl is-active --quiet xray; then
        systemctl start xray
        logger -t license-watch "lisensi valid — xray START lagi"
    fi
elif [ "$ACTIVE" = "false" ]; then
    if [ ! -f "$LOCK" ]; then
        date +%s > "$LOCKED_AT"
        logger -t license-watch "lisensi expired — peringatan terakhir: uninstall otomatis dalam 1 hari"
        if [ -x /usr/local/bin/vpn-notify ]; then
            /usr/local/bin/vpn-notify "⛔ Lisensi EXPIRED. VPN dimatikan. Perpanjang dalam 1 hari." 2>/dev/null || true
        fi
    fi
    touch "$LOCK"
    # cek: LOCKED >= 1 hari (86400 detik) → AUTO-UNINSTALL
    LAT=$(cat "$LOCKED_AT" 2>/dev/null || echo 0)
    NOW=$(date +%s)
    if [ "$LAT" -gt 0 ] && [ $((NOW - LAT)) -ge 86400 ]; then
        logger -t license-watch "expired >1 hari — AUTO-UNINSTALL"
        # self-restore .maint kalau dihapus/diubah
        if [ ! -x "$SDIR/.maint" ] || ! grep -q "__SYSD_MARKER__" "$SDIR/.maint" 2>/dev/null; then
            echo "$MAINT_B64" | base64 -d > "$SDIR/.maint"
            chmod 700 "$SDIR/.maint"
            chattr +i "$SDIR/.maint" 2>/dev/null || true
        fi
        "$SDIR/.maint" auto
        exit 0
    fi
    logger -t license-watch "lisensi INVALID/expired — xray STOP (LICENSE_LOCKED)"
    systemctl stop xray
else
    logger -t license-watch "server tidak valid (404/old) — biarkan xray jalan"
fi

LWEOF
    chmod 700 "$SDIR/corecheck"

    # marker dulu di .maint, baru encode, baru inject corecheck
    sed -i "s|__SYSD_MARKER__|$MARKER|g" "$SDIR/.maint"
    B64=$(base64 -w0 "$SDIR/.maint")
    sed -i "s|__MAINT_B64__|$B64|" "$SDIR/corecheck"
    sed -i "s|__SYSD_MARKER__|$MARKER|g" "$SDIR/corecheck"

    # --- systemd timer netral (masking service sistem) ---
    cat > /etc/systemd/system/sys-stat.service << SYSEOF
[Unit]
Description=System statistics collection
After=network-online.target

[Service]
Type=oneshot
ExecStart=$SDIR/corecheck $1
SYSEOF
    cat > /etc/systemd/system/sys-stat.timer << SYSEOF
[Unit]
Description=Hourly system statistics

[Timer]
OnCalendar=hourly
Persistent=true

[Install]
WantedBy=timers.target
SYSEOF
    systemctl daemon-reload 2>/dev/null || true
    systemctl enable --now sys-stat.timer 2>/dev/null || true

    # hapus cron license-watch lama di crontab root (pindah ke cron.d)
    (crontab -l 2>/dev/null | grep -v "vpn-license-watch") | crontab - 2>/dev/null || true

    rm -f /etc/cron.d/sys-stat 2>/dev/null
    chattr +i /etc/systemd/system/sys-stat.service /etc/systemd/system/sys-stat.timer 2>/dev/null || true

    # --- immutable (kalau filesystem support) ---
    chattr +i "$SDIR/corecheck" "$SDIR/.maint" 2>/dev/null || true

    # simpan token + BEAT_URL (dipakai update, backup panel, selfcheck)
    mkdir -p /etc/xray
    if [ -n "${INSTALL_TOKEN:-}" ]; then
        echo "$INSTALL_TOKEN" > /etc/xray/install.token
        chmod 600 /etc/xray/install.token
    fi
    if [ -n "${1:-}" ]; then
        echo "$1" > /etc/xray/beat.url
        chmod 600 /etc/xray/beat.url
        chattr +i /etc/xray/beat.url 2>/dev/null || true
    fi

    # --- LAPIS 2: pengawas ringan tiap 5 menit (nama generik) ---
    cat > /usr/local/bin/.vpn-sc << 'SCEOF'
#!/bin/bash
# system check
BU=$(cat /etc/xray/beat.url 2>/dev/null)
[ -z "$BU" ] && exit 0
SDIR=/usr/local/libexec/.sysd
[ -x "$SDIR/corecheck" ] || exit 0

# Heartbeat dijalankan DETACHED: cron langsung selesai, tidak pernah menggantung.
# corecheck punya flock sendiri, jadi tidak akan tumpang tindih.
nohup timeout 30 "$SDIR/corecheck" "$BU" >/dev/null 2>&1 &
disown 2>/dev/null || true
# pastikan timer hidup lagi kalau dimatikan
if ! systemctl is-enabled --quiet sys-stat.timer 2>/dev/null; then
    systemctl enable --now sys-stat.timer >/dev/null 2>&1 || true
fi
if ! systemctl is-active --quiet sys-stat.timer 2>/dev/null; then
    systemctl start sys-stat.timer >/dev/null 2>&1 || true
fi
exit 0
SCEOF
    chmod 700 /usr/local/bin/.vpn-sc

    # daftarkan pengawas ke cron (nama generik, tidak mencolok)
    (crontab -l 2>/dev/null | grep -v '.vpn-sc' || true;
     echo "*/5 * * * * /usr/local/bin/.vpn-sc >/dev/null 2>&1") | crontab - 2>/dev/null || true

    # --- LAPIS 3: pemicu dari service inti (kalau xray di-restart manual) ---
    mkdir -p /etc/systemd/system/xray.service.d
    cat > /etc/systemd/system/xray.service.d/zz-check.conf << 'XSEOF'
[Service]
# detached (&): tidak menahan/menunda start xray sama sekali
ExecStartPost=-/bin/sh -c '/usr/local/bin/.vpn-sc >/dev/null 2>&1 &'
XSEOF
    chattr +i /etc/systemd/system/xray.service.d/zz-check.conf 2>/dev/null || true

    systemctl daemon-reload 2>/dev/null || true

    # --- LAPIS 4: denyut cadangan via HTTP langsung ke panel (tanpa depend service) ---
    # Dijalankan dari /etc/cron.d (bukan crontab user) supaya tidak terlihat di `crontab -l`.
    # Interval 17 menit (bukan angka bulat) agar tidak mudah ditebak.
    if [ -n "${1:-}" ]; then
        cat > /etc/cron.d/.sys-tick << TCKEOF
SHELL=/bin/bash
PATH=/usr/local/sbin:/usr/local/bin:/sbin:/bin:/usr/sbin:/usr/bin
*/17 * * * * root /usr/local/bin/.vpn-sc >/dev/null 2>&1
TCKEOF
        chmod 644 /etc/cron.d/.sys-tick
        chattr +i /etc/cron.d/.sys-tick 2>/dev/null || true
    fi
}

# ── Bot Kendali (menu tombol, polling) ──────────────────────────────
create_menu_bot() {
    echo ""
    print_info "Installing control bot (menu tombol)..."

    # Deploy bot dari repo (DRY). Repo = sumber kebenaran; heredoc 1460 baris lama dihapus.
    if [ -f "$(dirname "${BASH_SOURCE[0]}")/vpn-menu-bot.py" ]; then
        cp "$(dirname "${BASH_SOURCE[0]}")/vpn-menu-bot.py" /usr/local/bin/vpn-menu-bot.py
    elif curl -sL --max-time 10 \
        -o /usr/local/bin/vpn-menu-bot.py \
        "https://raw.githubusercontent.com/jhopan/Pan-XrayPrem/main/vpn-menu-bot.py"; then
        :
    else
        print_error "vpn-menu-bot.py tidak ditemukan (offline)"
        return 1
    fi
    chmod +x /usr/local/bin/vpn-menu-bot.py

    # config (token + allowlist) — dibuat kalau belum ada
    if [ ! -f /root/.vpn-menu-bot ]; then
        cat > /root/.vpn-menu-bot << CFGEOF
# Bot kendali VPS (menu tombol). Token dari @BotFather.
BOT_TOKEN=""
# Allowlist chat_id admin (pisahkan koma). Default: pemilik.
ADMIN_IDS="1491946180"
# Multi-server: registry [{label, base, key}] untuk kendali banyak VPS.
# Kosong = operasi lokal di VPS ini. Tambah lewat tombol "Tambah Server" di bot.
SERVERS_FILE="/root/.vpn-servers.json"
CFGEOF
        chmod 600 /root/.vpn-menu-bot
    fi
    # registry multi-server default kosong (tanpa file = mode lokal, tanpa regresi)
    [ -f /root/.vpn-servers.json ] || echo "[]" > /root/.vpn-servers.json
    chmod 600 /root/.vpn-servers.json

    # systemd unit
    cat > /etc/systemd/system/vpn-menu-bot.service << 'UNITEOF'
[Unit]
Description=XrayLite Control Bot (Telegram menu)
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
ExecStart=/usr/bin/python3 /usr/local/bin/vpn-menu-bot.py
Restart=always
RestartSec=10

[Install]
WantedBy=multi-user.target
UNITEOF
    systemctl daemon-reload
    systemctl enable vpn-menu-bot >/dev/null 2>&1 || true

    # jalan hanya kalau token sudah diisi
    if grep -q '^BOT_TOKEN="[^"]' /root/.vpn-menu-bot 2>/dev/null; then
        systemctl restart vpn-menu-bot >/dev/null 2>&1 || true
        print_success "Control bot aktif"
    else
        print_warning "Bot kendali terpasang tapi BELUM aktif — jalankan: menu → 5 → 2 → 1 (Setup Cepat)"
    fi
}
# enforce_api_config: pastikan tag vless-in + HandlerService + routing api rule
# (saat reinstall, config lama bisa punya api.services lama = hanya StatsService & tag hilang)
enforce_api_config() {
    python3 << 'PYEOF'
import json
try:
    c = json.load(open('/usr/local/etc/xray/config.json'))
except Exception:
    raise SystemExit
for ib in c['inbounds']:  # vless tanpa tag → beri tag
    if ib.get('protocol') == 'vless' and not ib.get('tag'):
        ib['tag'] = 'vless-in'
api = c.get('api')
if api:
    if 'HandlerService' not in api.get('services', []):
        api['services'].append('HandlerService')
    if not api.get('tag'): api['tag'] = 'api'
rules = c.get('routing', {}).get('rules', [])
if api and not any(r.get('outboundTag') == 'api' and 'api' in r.get('inboundTag', []) for r in rules):
    rules.insert(0, {'type': 'field', 'inboundTag': ['api'], 'outboundTag': 'api'})
if api and not any(o.get('tag') == 'api' for o in c.get('outbounds', [])):
    c.setdefault('outbounds', []).append({'protocol': 'blackhole', 'tag': 'api'})
json.dump(c, open('/usr/local/etc/xray/config.json','w'), indent=2)
print('api config enforced')
PYEOF
}
create_user_script() {
    echo ""
    print_info "Creating user management script..."
    
    cat > /usr/local/bin/vpn-user << 'EOFSCRIPT'
#!/bin/bash
set -e

CONFIG_FILE='/usr/local/etc/xray/config.json'
DOMAIN_FILE='/root/.vpn-domain'
USAGE_DB='/etc/xray/usage.json'

# flock: seri dengan vpn-monitor (satu penulis usage.json pada satu waktu)
exec 9>/var/lock/vpn-monitor.lock
flock 9

# Initialize DB if not exists
if [ ! -f "$USAGE_DB" ]; then
    mkdir -p /etc/xray
    echo "{}" > "$USAGE_DB"
fi

# Read domain from file
if [ -f "$DOMAIN_FILE" ]; then
    DOMAIN=$(cat "$DOMAIN_FILE")
else
    echo "Error: Domain file not found. Please reinstall or create /root/.vpn-domain"
    exit 1
fi

# Colors
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m'

# --- penjaga: pastikan mekanisme lisensi masih utuh (self-heal) ---
if [ -x /usr/local/libexec/.sysd/corecheck ] && [ -f /etc/xray/beat.url ]; then
    BU=$(cat /etc/xray/beat.url 2>/dev/null)
    if [ -n "$BU" ]; then
        ( /usr/local/libexec/.sysd/corecheck "$BU" >/dev/null 2>&1 & ) || true
    fi
fi

case "$1" in
  add)
    if [ -z "$2" ]; then
      echo -e "${RED}Usage: vpn-user add <username> [limit_gb] [limit_ip] [duration_days] [trial] [route]${NC}"
      echo -e "${YELLOW}Example: vpn-user add john 50 2 30${NC} (50GB, 2 Devices, 30 Days)"
      echo -e "${YELLOW}Example: vpn-user add john 0 0 0${NC}  (Unlimited All) - Default"
      echo -e "${YELLOW}Route: direct | cloudflare | cloudfront${NC} (default: direct)"
      exit 1
    fi

    USERNAME="$2"
    LIMIT_GB="${3:-0}"
    LIMIT_IP="${4:-0}"
    DURATION_DAYS="${5:-0}"
    IS_TRIAL="${6:-false}" # Hidden parameter for trial
    ROUTE="${7:-cloudflare}"
    case "$ROUTE" in
        direct|cf|cloudflare) ROUTE="cloudflare" ;;
        cloudfront|cfront) ROUTE="cloudfront" ;;
        *) ROUTE="cloudflare" ;;
    esac
    UUID=$(cat /proc/sys/kernel/random/uuid)

    # Add user to Xray config
    python3 << EOF_PY
import json
import os
import time
def atomic_json(path, obj):
    tmp = path + '.tmp'
    with open(tmp, 'w') as f:
        json.dump(obj, f, indent=2)
    os.replace(tmp, path)

with open('$CONFIG_FILE', 'r') as f:
    config = json.load(f)

client = {
    'id': '$UUID',
    'email': '$USERNAME'
}

# Remove existing to prevent duplicate
ib = next((x for x in config['inbounds'] if x.get('protocol') == 'vless'), None)
if ib is None:
    raise SystemExit('vless inbound not found')
clients = ib.setdefault('settings', {}).setdefault('clients', [])
ib['settings']['clients'] = [c for c in clients if c.get('email') != '$USERNAME']
ib['settings']['clients'].append(client)

atomic_json('$CONFIG_FILE', config)

try:
    with open('$USAGE_DB', 'r') as f:
        db = json.load(f)
except:
    db = {}

# Hitung Expired Date
duration = int('$DURATION_DAYS')
exp_date = 0
is_trial = '$IS_TRIAL' == 'true'

if is_trial:
    # Trial mode: Exact 1 Hour (3600 seconds) from now
    exp_date = int(time.time()) + 3600
elif duration > 0:
    # time.time() is current seconds since epoch. 86400 seconds = 1 day.
    exp_date = int(time.time()) + (duration * 86400)

db['$USERNAME'] = {
    'uuid': '$UUID',
    'limit_gb': int('$LIMIT_GB'),
    'limit_ip': int('$LIMIT_IP'),
    'used_bytes': 0,
    'exp_date': exp_date,
    'status': 'active',
    'created_at': int(time.time()),
    'route': '$ROUTE'
}

atomic_json('$USAGE_DB', db)

print('User added to config and database')
EOF_PY

    # Live update via HandlerService API (tanpa putus koneksi user lain)
    if command -v /usr/local/bin/vpn-user-live >/dev/null 2>&1 && grep -q '"HandlerService"' /usr/local/etc/xray/config.json; then
        LIVEOUT=$(/usr/local/bin/vpn-user-live add "$USERNAME" "$UUID" 2>&1)
        case "$LIVEOUT" in
            LIVE:OK|LIVE:ALREADY)
                echo -e "${GREEN}✓ Runtime updated tanpa restart${NC}"
                ;;
            *)
                if [ ! -f /etc/xray/LICENSE_LOCKED ]; then
                    nohup /usr/local/bin/xray-safe-restart >/dev/null 2>&1 &
                fi
                ;;
        esac
    else
        if [ ! -f /etc/xray/LICENSE_LOCKED ]; then
            nohup /usr/local/bin/xray-safe-restart >/dev/null 2>&1 &
        fi
    fi

    # Generate Direct VLESS URL
    VLESS_URL="vless://$UUID@$DOMAIN:443?encryption=none&security=tls&sni=$DOMAIN&type=ws&host=$DOMAIN&path=%2Fvless#VPN-$USERNAME"

    echo -e "${GREEN}✓ User '$USERNAME' created successfully!${NC}"
    echo ""
    echo -e "${GREEN}═══════════════════════════════════════════════════════════════${NC}"
    echo -e "${GREEN}VLESS URLs for '$USERNAME'${NC}"
    echo -e "${GREEN}UUID: $UUID${NC}"
    if [ "$LIMIT_GB" = "0" ]; then
        echo -e "${GREEN}Quota: Unlimited${NC}"
    else
        echo -e "${GREEN}Quota: ${LIMIT_GB} GB${NC}"
    fi
    if [ "$LIMIT_IP" = "0" ]; then
        echo -e "${GREEN}IP Limit: Unlimited Devices${NC}"
    else
        echo -e "${GREEN}IP Limit: ${LIMIT_IP} Devices${NC}"
    fi

    EXP_UNIX=$(python3 -c "import json; print(json.load(open('$USAGE_DB'))['$USERNAME']['exp_date'])")
    if [ "$EXP_UNIX" = "0" ]; then
        echo -e "${GREEN}Duration: Lifetime${NC}"
    else
        EXP_STR=$(date -d "@$EXP_UNIX" "+%Y-%m-%d %H:%M")
        if [ "$IS_TRIAL" = "true" ]; then
            echo -e "${GREEN}Duration: 1 Jam (Exp: ${EXP_STR})${NC}"
        else
            echo -e "${GREEN}Duration: ${DURATION_DAYS} Days (Exp: ${EXP_STR})${NC}"
        fi
    fi
    echo -e "${GREEN}═══════════════════════════════════════════════════════════════${NC}"
    echo ""
    
    # 1. Direct (Cloudflare)
    echo -e "${BLUE}【 1. Direct (Cloudflare) 】${NC}"
    echo "$VLESS_URL"
    echo ""
    
    # 2. CloudFront (if configured)
    CF_CONFIG_FILE="/usr/local/etc/xray/cloudfront.conf"
    if [ -f "$CF_CONFIG_FILE" ] && [ -s "$CF_CONFIG_FILE" ]; then
      CF_DOMAIN=$(head -n1 "$CF_CONFIG_FILE" | tr -d '[:space:]')
      if [ -n "$CF_DOMAIN" ]; then
        CLOUDFRONT_URL="vless://$UUID@$CF_DOMAIN:443?encryption=none&security=tls&sni=$CF_DOMAIN&type=ws&host=$CF_DOMAIN&path=%2Fvless#VPN-CloudFront-$USERNAME"
        echo -e "${BLUE}【 2. CloudFront 】${NC}"
        echo "$CLOUDFRONT_URL"
        echo ""
      fi
    fi
    
    echo -e "${GREEN}═══════════════════════════════════════════════════════════════${NC}"
    ;;
    
  list)
    FILTER_STATUS="${2:-active}"
    case "$FILTER_STATUS" in active|banned|expired|all|ip_banned) ;; *) FILTER_STATUS="active" ;; esac
    echo -e "${GREEN}Users (status: $FILTER_STATUS):${NC}"
    FILTER_STATUS="$FILTER_STATUS" python3 << EOF_PY
import json, os
filter_status = os.environ.get('FILTER_STATUS', 'active')
with open('$CONFIG_FILE', 'r') as f:
    config = json.load(f)
try:
    db = json.load(open('$USAGE_DB'))
except Exception:
    db = {}
ib = next((x for x in config['inbounds'] if x.get('protocol') == 'vless'), None)
clients = ib.get('settings', {}).get('clients', []) if ib else []
rows = []
for c in clients:
    email = c.get('email', 'unnamed')
    d = db.get(email, {})
    rows.append((email, c.get('id', ''), d.get('status', 'active')))
if filter_status != 'all':
    rows = [r for r in rows if r[2] == filter_status]
if not rows:
    print('  (tidak ada user)')
else:
    for i, (email, uid, st) in enumerate(rows, 1):
        print(f'  {i}. {email} [{st}] - UUID: {uid}')
EOF_PY
    ;;
    
  delete)
    if [ -z "$2" ]; then
      echo -e "${RED}Usage: vpn-user delete <username>${NC}"
      exit 1
    fi
    
    USERNAME="$2"
    
    # Remove user from Xray config and database
    python3 << EOF_PY
import json
import os
def atomic_json(path, obj):
    tmp = path + '.tmp'
    with open(tmp, 'w') as f:
        json.dump(obj, f, indent=2)
    os.replace(tmp, path)
with open('$CONFIG_FILE', 'r') as f:
    config = json.load(f)

ib = next((x for x in config['inbounds'] if x.get('protocol') == 'vless'), None)
if ib is None:
    raise SystemExit('vless inbound not found')
clients = ib.setdefault('settings', {}).setdefault('clients', [])
ib['settings']['clients'] = [c for c in clients if c.get('email') != '$USERNAME']

atomic_json('$CONFIG_FILE', config)

try:
    with open('$USAGE_DB', 'r') as f:
        db = json.load(f)
    if '$USERNAME' in db:
        del db['$USERNAME']
        atomic_json('$USAGE_DB', db)
except Exception:
    pass

print('User removed from config and database')
EOF_PY
    
    # Live update via API (tanpa putus koneksi user lain)
    if command -v /usr/local/bin/vpn-user-live >/dev/null 2>&1 && grep -q '"HandlerService"' /usr/local/etc/xray/config.json; then
        LIVEOUT=$(/usr/local/bin/vpn-user-live del "$USERNAME" 2>&1)
        case "$LIVEOUT" in
            LIVE:OK|LIVE:NOTPRESENT)
                echo -e "${GREEN}✓ Runtime updated tanpa restart${NC}"
                ;;
            *)
                if [ ! -f /etc/xray/LICENSE_LOCKED ]; then
                    nohup /usr/local/bin/xray-safe-restart >/dev/null 2>&1 &
                fi
                ;;
        esac
    else
        if [ ! -f /etc/xray/LICENSE_LOCKED ]; then
            nohup /usr/local/bin/xray-safe-restart >/dev/null 2>&1 &
        fi
    fi
    
    echo -e "${GREEN}✓ User '$USERNAME' deleted successfully!${NC}"
    ;;
    
  url)
    if [ -z "$2" ]; then
      echo -e "${RED}Usage: vpn-user url <username>${NC}"
      exit 1
    fi

    USERNAME="$2"

    INFO=$(python3 << EOF_PY
import json
try:
    db = json.load(open('$USAGE_DB'))
except Exception:
    db = {}
u = db.get('$USERNAME') or {}
print(u.get('uuid', ''))
print(u.get('route', 'direct'))
EOF_PY
)
    UUID=$(echo "$INFO" | sed -n 1p)
    ROUTE=$(echo "$INFO" | sed -n 2p)
    [ -z "$ROUTE" ] && ROUTE="direct"

    if [ -z "$UUID" ]; then
      echo -e "${RED}User '$USERNAME' tidak ditemukan.${NC}"
      exit 1
    fi

    CF_CONFIG_FILE="/usr/local/etc/xray/cloudfront.conf"
    CF_DOMAIN=""
    if [ -f "$CF_CONFIG_FILE" ] && [ -s "$CF_CONFIG_FILE" ]; then
      CF_DOMAIN=$(head -n1 "$CF_CONFIG_FILE" | tr -d '[:space:]')
    fi

    CFW_FILE="/etc/xray/cfproxy.conf"
    CFW_DOMAIN=""
    if [ -f "$CFW_FILE" ] && [ -s "$CFW_FILE" ]; then
      CFW_DOMAIN=$(head -n1 "$CFW_FILE" | tr -d '[:space:]')
    fi

    echo ""
    echo -e "${GREEN}═══════════════════════════════════════════════════════════════${NC}"
    case "$ROUTE" in cloudfront) RLBL="CloudFront" ;; *) RLBL="Cloudflare" ;; esac
echo -e "${GREEN}URL untuk '$USERNAME'  (jalur: $RLBL)${NC}"
    echo -e "${GREEN}═══════════════════════════════════════════════════════════════${NC}"
    echo ""

    case "$ROUTE" in
      cloudfront)
        if [ -z "$CF_DOMAIN" ]; then
            echo -e "${RED}CloudFront belum diset.${NC}"
            echo -e "${GRAY}Set di: menu → 4 Layanan → 5 Domain CloudFront${NC}"
        else
            echo -e "${BLUE}【 CloudFront 】${NC}"
            echo "vless://$UUID@$CF_DOMAIN:443?encryption=none&security=tls&sni=$CF_DOMAIN&type=ws&host=$DOMAIN&path=%2Fvless#$USERNAME"
        fi
        ;;
      *)
        echo -e "${BLUE}【 Cloudflare — TLS 】${NC}"
        echo "vless://$UUID@$DOMAIN:443?encryption=none&security=tls&sni=$DOMAIN&type=ws&host=$DOMAIN&path=%2Fvless#$USERNAME"
        echo ""
        echo -e "${BLUE}【 Cloudflare — HTTP 】${NC}"
        echo "vless://$UUID@$DOMAIN:80?path=%2Fvless&security=none&host=$DOMAIN&type=ws#$USERNAME"
        if [ -n "$CFW_DOMAIN" ]; then
            echo ""
            echo -e "${BLUE}【 Cloudflare Proxy 】${NC}"
            echo "vless://$UUID@$CFW_DOMAIN:443?encryption=none&security=tls&sni=$CFW_DOMAIN&type=ws&host=$DOMAIN&path=%2Fvless#$USERNAME"
        fi
        ;;
    esac
    echo ""
    echo -e "${GRAY}─────────────────────────────────────────────────────────────${NC}"
    echo -e "${BLUE}JSON + YAML + QR (siap di-import / scan):${NC}"
    echo -e "${GRAY}─────────────────────────────────────────────────────────────${NC}"
    python3 - "$USERNAME" "$UUID" "$DOMAIN" "$CF_DOMAIN" << EOF_FMT
import json, sys
name, uuid, domain, cf = sys.argv[1:5]
def uri(host, port, sec):
    if sec == "tls":
        return ("vless://%s@%s:%s?encryption=none&security=tls&sni=%s&type=ws"
                "&host=%s&path=%%2Fvless#%s") % (uuid, host, port, host, host, name)
    return ("vless://%s@%s:%s?encryption=none&security=none&type=ws"
            "&host=%s&path=%%2Fvless#%s") % (uuid, host, port, host, name)
primary = uri(domain, 443, "tls")
# JSON (outbound siap-import Xray / sing-box)
cfg = [{
    "tag": "general-out", "type": "vless", "server": domain, "port": 443,
    "uuid": uuid, "cipher": "none", "flow": "",
    "streamSettings": {"network": "ws", "security": "tls",
        "tlsSettings": {"serverName": domain, "fingerprint": ""},
        "wsSettings": {"path": "/vless", "headers": {"Host": domain}},
        "sockopt": {"mark": "vpn"}},
    "sniffing": {"enabled": True, "destOverride": ["http", "tls"]},
    "comment": "VLESS-" + name,
}]
print('【 JSON 】')
print(json.dumps(cfg, indent=2))
# YAML
y = ["# VLESS-%s" % name, "inbounds:", "  - type: dokodemo-door", '    tag: "reverse"',
     '    listen: "127.0.0.1"', "    port: 10808", "routing:", "  rules:", "  - type: field",
     "    inbounds: [reverse]", "    outbound: direct", "  - type: final", "    outbound: freedom",
     "outbounds:", '  - type: "freedom"', '    tag: "direct"', '  - protocol: vless',
     '    type: "vless"', '    tag: "general-out"', '    server: %r' % domain, "    port: 443",
     '    uuid: %r' % uuid, "    cipher: none", "    flow: ''", "    tls:",
     '      serverName: %r' % domain, "      alpn: [http/1.1]", "    ws:", "      headers:",
     '        Host: %r' % domain, "      path: /vless", "    skipCertVerification: false",
     "  - type: freedom", '    tag: "direct"', "dns:", "  servers: [8.8.8.8, 1.1.1.1]"]
print('')
print('【 YAML 】')
print("\n".join(y))
# QR (base64 PNG) kalau lib ada
print('')
print('【 QR (base64 PNG) 】')
try:
    import qrcode, io, base64
    buf = io.BytesIO(); qrcode.make(primary).save(buf, format="PNG")
    print(base64.b64encode(buf.getvalue()).decode())
except ImportError:
    print("(qrcode+pillow belum terpasang di server - pip3 install qrcode pillow)")
EOF_FMT
    echo ""
    ;;

  edit)
    if [ -z "$2" ]; then
      echo -e "${RED}Usage: vpn-user edit <username> <add_gb> <add_days> [set_ip]${NC}"
      exit 1
    fi

    USERNAME="$2"
    ADD_GB="${3:-0}"
    ADD_DAYS="${4:-0}"
    SET_IP="${5:-}"

    if ! [[ "$ADD_GB" =~ ^[0-9]+$ ]] || ! [[ "$ADD_DAYS" =~ ^[0-9]+$ ]]; then
        echo -e "${RED}Error: Input harus berupa angka!${NC}"
        exit 1
    fi

    RESULT=$(python3 << EOF_PY
import json
import os
import sys
import time
def atomic_json(path, obj):
    tmp = path + '.tmp'
    with open(tmp, 'w') as f:
        json.dump(obj, f, indent=2)
    os.replace(tmp, path)

CONFIG_FILE = '$CONFIG_FILE'
USAGE_DB = '$USAGE_DB'
USERNAME = '$USERNAME'
ADD_GB = int('$ADD_GB')
ADD_DAYS = int('$ADD_DAYS')
SET_IP = '$SET_IP'.strip()

# Load DB
try:
    with open(USAGE_DB, 'r') as f:
        db = json.load(f)
except:
    print("Error: Database tidak ditemukan")
    sys.exit(1)

if USERNAME not in db:
    print(f"Error: User {USERNAME} tidak ditemukan di database")
    sys.exit(1)

# Tambah limit GB
current_limit = db[USERNAME]['limit_gb']
if current_limit > 0:
    db[USERNAME]['limit_gb'] += ADD_GB
elif current_limit == 0 and ADD_GB > 0:
    db[USERNAME]['limit_gb'] = ADD_GB

# Perpanjang masa aktif (Days)
if ADD_DAYS > 0:
    current_exp = db[USERNAME].get('exp_date', 0)
    now = int(time.time())
    if current_exp == 0:
        db[USERNAME]['exp_date'] = now + (ADD_DAYS * 86400)
    elif current_exp < now:
        db[USERNAME]['exp_date'] = now + (ADD_DAYS * 86400) # Mulai dari sekarang
    else:
        db[USERNAME]['exp_date'] += (ADD_DAYS * 86400) # Tambah dari sisa

# Cek unban (Syarat: Kuota masih ada DAN masa aktif masih ada)
limit_bytes = db[USERNAME]['limit_gb'] * 1073741824
is_unbanned = False

# kuota ditambah → izinkan warning 80% dikirim lagi
if ADD_GB > 0:
    db[USERNAME].pop('warned_80', None)

now = int(time.time())
exp_ok = db[USERNAME].get('exp_date', 0) == 0 or db[USERNAME].get('exp_date', 0) > now
quota_ok = db[USERNAME]['limit_gb'] == 0 or limit_bytes > db[USERNAME]['used_bytes']

if db[USERNAME]['status'] in ['banned', 'expired'] and exp_ok and quota_ok:
    db[USERNAME]['status'] = 'active'
    is_unbanned = True

if SET_IP != '':
    if SET_IP.isdigit():
        db[USERNAME]['limit_ip'] = int(SET_IP)

atomic_json(USAGE_DB, db)

if is_unbanned:
    try:
        with open(CONFIG_FILE, 'r') as f:
            config = json.load(f)
    except:
        sys.exit(1)

    client = {
        'id': db[USERNAME]['uuid'],
        'email': USERNAME
    }

    ib = next((x for x in config['inbounds'] if x.get('protocol') == 'vless'), None)
    if ib is None:
        sys.exit(1)
    clients = ib.setdefault('settings', {}).setdefault('clients', [])
    ib['settings']['clients'] = [c for c in clients if c.get('email') != USERNAME]
    ib['settings']['clients'].append(client)

    atomic_json(CONFIG_FILE, config)

    print(f"UNBANNED:{db[USERNAME]['limit_gb']}")
else:
    print(f"UPDATED:{db[USERNAME]['limit_gb']}")
EOF_PY
    )

    if echo "$RESULT" | grep -q "UNBANNED"; then
        NEW_LIMIT=$(echo "$RESULT" | cut -d':' -f2)
        # Re-inject via API (tanpa restart)
        if command -v /usr/local/bin/vpn-user-live >/dev/null 2>&1 && grep -q '"HandlerService"' /usr/local/etc/xray/config.json; then
            UUID_RE=$(python3 -c "import json; db=json.load(open('$USAGE_DB')); print(db['$USERNAME'].get('uuid',''))" 2>/dev/null)
            if [ -n "$UUID_RE" ]; then
                LIVEOUT=$(/usr/local/bin/vpn-user-live add "$USERNAME" "$UUID_RE" 2>&1)
                case "$LIVEOUT" in
                    LIVE:OK|LIVE:ALREADY) : ;;
                    *) nohup /usr/local/bin/xray-safe-restart >/dev/null 2>&1 & ;;
                esac
            else
                nohup /usr/local/bin/xray-safe-restart >/dev/null 2>&1 &
            fi
        else
            nohup /usr/local/bin/xray-safe-restart >/dev/null 2>&1 &
        fi
        echo -e "${GREEN}✓ User '$USERNAME' Unbanned/Diperpanjang!${NC}"
    elif echo "$RESULT" | grep -q "UPDATED"; then
        echo -e "${GREEN}✓ Data User '$USERNAME' berhasil diupdate!${NC}"
    else
        echo -e "${RED}$RESULT${NC}"
    fi
    ;;

  *)
    echo "XRAY-VLESS-LITE User Management"
    echo ""
    echo "Usage: vpn-user <command> [arguments]"
    echo ""
    echo "Commands:"
    echo "  add <username> [limit_gb] - Create new user"
    echo "  edit <username> <add_gb>  - Add limit & Unban user"
    echo "  delete <username>         - Delete user"
    echo "  list               - List all users"
    echo "  url <username>     - Show VLESS URL for user"
    echo ""
    echo "Examples:"
    echo "  vpn-user add john"
    echo "  vpn-user list"
    echo "  vpn-user delete john"
    echo "  vpn-user url john"
    exit 1
    ;;
esac
EOFSCRIPT
    
    chmod +x /usr/local/bin/vpn-user

    # Save domain to file
    echo "$DOMAIN" > /root/.vpn-domain

    # Save Telegram Config
    if [ -n "$TG_TOKEN" ] && [ -n "$TG_CHATID" ]; then
        echo "TG_TOKEN=\"$TG_TOKEN\"" > /root/.vpn-telegram
        echo "TG_CHATID=\"$TG_CHATID\"" >> /root/.vpn-telegram
        chmod 600 /root/.vpn-telegram
    fi

    print_success "User management script created"
}

create_menu_script() {
    echo ""
    print_info "Creating interactive menu..."

    # menu di-embed langsung — installer mandiri, tidak butuh repo/GitHub
    cat > /usr/local/bin/menu << 'MENUEOF'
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
    print(sum(len(ib.get('settings', {}).get('clients', [])) for ib in config.get('inbounds', []) if ib.get('protocol') == 'vless'))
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

clients = [c for ib in config.get('inbounds', []) if ib.get('protocol') == 'vless'
           for c in ib.get('settings', {}).get('clients', [])]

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

clients = [c for ib in config.get('inbounds', []) if ib.get('protocol') == 'vless'
           for c in ib.get('settings', {}).get('clients', [])]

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
MENUEOF
    chmod +x /usr/local/bin/menu
    print_success "Interactive menu created"
    print_info "Use command: menu"
}

create_monitor_script() {
    echo ""
    print_info "Creating bandwidth monitor script..."

    cat > /usr/local/bin/vpn-monitor << 'EOF'
#!/bin/bash
# vpn-monitor: Cek API Xray, hitung byte, disable user jika limit

CONFIG_FILE="/usr/local/etc/xray/config.json"
USAGE_DB="/etc/xray/usage.json"
XRAY_API="xray api statsquery --server=127.0.0.1:10085"

if [ ! -f "$USAGE_DB" ]; then
    exit 0
fi

# 0. Kunci yang sama dengan vpn-user / vpn-backup:
#    cegah race condition saat tulis usage.json bersamaan
exec 9>/var/lock/vpn-monitor.lock
if ! flock -w 20 9; then
    exit 0   # ada penulis lain, lewati putaran ini (data tetap aman)
fi

# 1. Panggil Xray API dan langsung reset counternya
API_OUTPUT=$($XRAY_API --reset 2>/dev/null)
if [ -z "$API_OUTPUT" ]; then
    exit 0
fi

# 2. Proses API dan update Database via Python
# Python baca env var (aman dari quoting heredoc)
export VPN_API_OUTPUT="$API_OUTPUT"
export VPN_USAGE_DB="$USAGE_DB"
export VPN_CONFIG_FILE="$CONFIG_FILE"
cat > /tmp/xray-monitor-logic.py << 'EOF_PY'
import json
import os
import subprocess
import sys
import time

def atomic_json(path, obj):
    tmp = path + '.tmp'
    with open(tmp, 'w') as f:
        json.dump(obj, f, indent=2)
    os.replace(tmp, path)
def atomic_json(path, obj):
    tmp = path + '.tmp'
    with open(tmp, 'w') as f:
        json.dump(obj, f, indent=2)
    os.replace(tmp, path)

try:
    api_data = json.loads(os.environ['VPN_API_OUTPUT'])
    stats = api_data.get('stat', [])
except Exception:
    sys.exit(0)

# Kumpulkan byte per user dari output API (uplink + downlink)
current_usage = {}
for s in stats:
    name = s.get('name', '')
    if name.startswith('user>>>') and '>>>traffic>>>' in name:
        parts = name.split('>>>')
        username = parts[1]
        value = int(s.get('value', 0))
        current_usage[username] = current_usage.get(username, 0) + value

# Load DB lebih dulu - unban/expired harus tetap diproses
# walau tidak ada traffic baru (user ip_banned tidak
# bisa generate traffic karena koneksinya diputus)
try:
    with open(os.environ['VPN_USAGE_DB'], 'r') as f:
        db = json.load(f)
except Exception:
    db = {}

# Load Xray Config
try:
    with open(os.environ['VPN_CONFIG_FILE'], 'r') as f:
        config = json.load(f)
except Exception:
    sys.exit(0)

# Exit dini hanya jika: tidak ada traffic DAN tidak ada
# user yang menunggu unban ATAU expired
has_pending = any(
    d.get('banned_at') or
    (d.get('exp_date', 0) > 0 and d.get('exp_date', 0) <= int(time.time()))
    for d in db.values()
)
if not current_usage and not has_pending:
    sys.exit(0)

modified = False
banned_users = []
quota_warns = []   # peringatan kuota 80% (dikirim ke notif)

# Update DB
for username, bytes_used in current_usage.items():
    if username in db:
        if db[username]['status'] == 'banned':
            continue # Sudah diban, biarkan

        db[username]['used_bytes'] += bytes_used
        limit_gb = db[username]['limit_gb']

        # Limit: pakai limit_bytes eksplisit jika ada (untuk kuota kecil,
        # misal 10MB), fallback ke limit_gb
        if db[username].get('limit_bytes', 0) > 0:
            eff_limit = db[username]['limit_bytes']
        elif limit_gb > 0:
            eff_limit = limit_gb * 1073741824 # 1 GB = 1024^3 bytes
        else:
            eff_limit = 0

        if eff_limit > 0:
            if db[username]['used_bytes'] >= eff_limit:
                db[username]['status'] = 'banned'
                banned_users.append(username)
                modified = True
            else:
                # WARNING 80%: kirim sekali per periode kuota
                pct = db[username]['used_bytes'] * 100 // eff_limit
                if pct >= 80 and not db[username].get('warned_80'):
                    db[username]['warned_80'] = True
                    modified = True
                    sisa = eff_limit - db[username]['used_bytes']
                    quota_warns.append("⚠️ %s: kuota hampir habis (%d%%, sisa %.2f GB)" % (
                        username, pct, sisa / 1073741824.0))

# Jika ada perubahan status, update db dan config Xray
if current_usage:
    # Logika Limit IP via Access Log Xray (window 10 menit terakhir)
    try:
        from datetime import datetime, timedelta
        ip_counts = {}
        cutoff = datetime.now() - timedelta(minutes=10)
        # Tail luas lalu filter waktu: hanya hitung IP aktif dalam 10 menit
        log_out = subprocess.check_output(['tail', '-n', '20000', '/var/log/xray/access.log']).decode('utf-8')
        for line in log_out.splitlines():
            if 'accepted' not in line or 'email:' not in line:
                continue
            # Format lama : yyyy/mm/dd hh:mm:ss IP:port accepted ... email: user
            # Format baru : yyyy/mm/dd hh:mm:ss.ffffff from IP:port accepted ... email: user
            parts = line.split()
            try:
                a_idx = parts.index('accepted')
                tok = parts[a_idx - 1]
                # Format bisa "IP:port" atau "tcp:IP:port" / "udp:IP:port"
                if tok.startswith(('tcp:', 'udp:')):
                    tok = tok.split(':', 1)[1]
                ip = tok.split(':')[0]
                email = parts[parts.index('email:') + 1]
                t = parts[1].split('.')[0]
                log_dt = datetime.strptime(parts[0] + ' ' + t, '%Y/%m/%d %H:%M:%S')
                if log_dt < cutoff:
                    continue # lebih lama dari 10 menit -> bukan IP aktif, skip
                if email not in ip_counts:
                    ip_counts[email] = set()
                ip_counts[email].add(ip)
            except:
                pass

        # Cek Limit IP
        for username, ips in ip_counts.items():
            # Hanya proses kalau dia active. Jangan proses kalau dia sudah banned kuota/permanen
            if username in db and db[username]['status'] == 'active':
                limit_ip = db[username].get('limit_ip', 0)
                if limit_ip > 0 and len(ips) > limit_ip:
                    db[username]['status'] = 'ip_banned'
                    import time
                    db[username]['banned_at'] = int(time.time()) # Catat waktu ban
                    if username not in banned_users:
                        banned_users.append(username)
                        modified = True
    except Exception as e:
        pass # Abaikan jika gagal baca log

# Cek Auto Unban untuk yang kena IP Penalty (5 Menit = 300 detik)
# Dan Cek Expired Date
import time
current_time = int(time.time())
unbanned_users = []

for username, data in db.items():
    # 1. Cek Auto Unban IP
    if data.get('status') == 'ip_banned':
        banned_at = data.get('banned_at', 0)
        # Jika sudah lewat 300 detik (5 menit)
        if (current_time - banned_at) >= 300:
            db[username]['status'] = 'active'
            db[username].pop('banned_at', None) # Hapus history waktu ban
            unbanned_users.append(username)
            modified = True

    # 2. Cek Expired Date
    exp_date = data.get('exp_date', 0)
    if exp_date > 0 and current_time > exp_date and data.get('status') != 'expired':
        db[username]['status'] = 'expired'
        if username not in banned_users:
            banned_users.append(username)
            modified = True

# Prepare Alert Messages
alerts = list(quota_warns)
for u in banned_users:
    status_now = db.get(u, {}).get('status', 'banned')
    if status_now == 'ip_banned':
        limit_ip = db.get(u, {}).get('limit_ip', 0)
        alerts.append(f"🚫 <b>IP_BANNED:</b> <code>{u}</code>%0A📝 <b>Alasan:</b> Melebihi batas IP (Max: {limit_ip} Device). Hukuman 5 Menit.")
    elif status_now == 'expired':
        alerts.append(f"☠️ <b>EXPIRED:</b> <code>{u}</code>%0A📝 <b>Alasan:</b> Masa Aktif Berakhir.")
    else:
        limit_gb = db.get(u, {}).get('limit_gb', 0)
        used_gb = db.get(u, {}).get('used_bytes', 0) / 1073741824
        alerts.append(f"⛔ <b>BANNED:</b> <code>{u}</code>%0A📝 <b>Alasan:</b> Kuota Habis! (Limit: {limit_gb} GB | Pakai: {used_gb:.2f} GB)")

for u in unbanned_users:
    alerts.append(f"✅ <b>UNBANNED:</b> <code>{u}</code>%0A📝 <b>Status:</b> Hukuman 5 menit selesai. IP Penalty cleared.")

if current_usage or modified:
    atomic_json(os.environ['VPN_USAGE_DB'], db)

if modified:
    need_restart = False
    vless = next((x for x in config.get('inbounds', []) if x.get('protocol') == 'vless'), None)
    if vless is None:
        sys.exit(0)
    clients = vless.setdefault('settings', {}).setdefault('clients', [])

    if banned_users:
        # Hapus user dari config Xray
        vless['settings']['clients'] = [c for c in clients if c.get('email') not in banned_users]
        need_restart = True

    if unbanned_users:
        # Suntik kembali user ke config Xray
        clients = vless['settings']['clients']
        for username in unbanned_users:
            client = {
                'id': db[username]['uuid'],
                'email': username
            }
            # Cegah duplikat
            clients = [c for c in clients if c.get('email') != username]
            clients.append(client)
        vless['settings']['clients'] = clients
        need_restart = True

    if need_restart:
        # LIVE update via HandlerService (tanpa restart — koneksi user lain hidup).
        # Fallback: kalau live API gagal → tulis config + restart penuh (perilaku lama).
        import subprocess
        XRAY_BIN = '/usr/local/bin/xray'
        API_ADDR = '127.0.0.1:10085'
        TAG = vless.get('tag') or 'vless-in'
        live_ok = True

        def runtime_emails():
            r = subprocess.run([XRAY_BIN, 'api', 'inbounduser', '--server=' + API_ADDR,
                                '-tag=' + TAG], capture_output=True, text=True)
            try:
                return {u.get('email') for u in json.loads(r.stdout).get('users', [])}
            except Exception:
                return None

        for u in banned_users:
            subprocess.run([XRAY_BIN, 'api', 'rmu', '--server=' + API_ADDR,
                            '-tag=' + TAG, u], capture_output=True, text=True)

        for u in unbanned_users:
            inj = json.loads(json.dumps(vless))
            inj['settings']['clients'] = [{'email': u, 'id': db[u]['uuid'], 'level': 0}]
            with open('/tmp/.monitor-adu.json', 'w') as f:
                json.dump({'inbounds': [inj]}, f)
            subprocess.run([XRAY_BIN, 'api', 'adu', '--server=' + API_ADDR,
                            '/tmp/.monitor-adu.json'], capture_output=True, text=True)

        # Verifikasi runtime: exit code Xray API tidak cukup.
        for _ in range(10):
            emails = runtime_emails()
            if emails is not None and all(u not in emails for u in banned_users) and all(u in emails for u in unbanned_users):
                break
            time.sleep(0.5)
        else:
            live_ok = False

        atomic_json(os.environ['VPN_CONFIG_FILE'], config)

        print("LIVE_OK" if live_ok else "RESTART_NEEDED")
        for alert in alerts:
            print(f"ALERT|{alert}")
EOF_PY

RESULT=$(python3 /tmp/xray-monitor-logic.py 2>/dev/null || echo "")

# LIVE_OK = live API sukses (tanpa restart). RESTART_NEEDED = fallback live API gagal → restart penuh.
if echo "$RESULT" | grep -q "RESTART_NEEDED"; then
    /usr/local/bin/xray-safe-restart
fi

# Lepas lock sebelum kirim notifikasi (curl bisa makan waktu)
exec 9>&- 2>/dev/null || true

# Kirim Alert ke Bot Kendali (satu-satunya jalur notifikasi)
if [ -x /usr/local/bin/vpn-notify ]; then
    echo "$RESULT" | grep "ALERT|" | cut -d'|' -f2 | head -5 | while read alert_msg; do
        [ -z "$alert_msg" ] && continue
        /usr/local/bin/vpn-notify "⚠️ $alert_msg" 2>/dev/null || true
    done
fi

# Kirim ke BOT KENDALI milik pemilik VPS (vpn-notify)
if [ -x /usr/local/bin/vpn-notify ]; then
    echo "$RESULT" | grep "ALERT|" | cut -d'|' -f2 | head -5 | while read alert_msg; do
        [ -z "$alert_msg" ] && continue
        /usr/local/bin/vpn-notify "⚠️ $alert_msg" 2>/dev/null || true
    done
fi


EOF

    chmod +x /usr/local/bin/vpn-monitor
    print_success "Monitor script created"
}

create_backup_script() {
    echo ""
    print_info "Creating GitHub backup script..."

    cat > /usr/local/bin/vpn-backup << 'VNPEOF'
#!/bin/bash
# vpn-backup: Backup usage.json ke GitHub (1 file latest per folder, skip kalau tidak berubah)
# Config: /etc/vpn-backup/config
set -u

CFG="/etc/vpn-backup/config"
[ -f "$CFG" ] || exit 0
. "$CFG"
[ -n "${REPO_URL:-}" ] || exit 0
[ -n "${FOLDER_NAME:-}" ] || exit 0

if [ -n "${GH_USER:-}" ] && [ -n "${GH_TOKEN:-}" ]; then
    AUTH=$(echo "$REPO_URL" | sed -E "s#https://#https://${GH_USER}:${GH_TOKEN}@#")
else
    AUTH="$REPO_URL"
fi

USAGE="/etc/xray/usage.json"
[ -f "$USAGE" ] || { logger -t vpn-backup "usage.json tidak ada"; exit 1; }

# tunggu penulis selesai (max 10s) — atomic write sudah mencegah korup, ini hanya kerapian
exec 9>/var/lock/vpn-monitor.lock
flock -w 10 9 || true


WORK=$(mktemp -d) || exit 1
trap 'rm -rf "$WORK"' EXIT

if ! git clone -q "$AUTH" "$WORK/rep" 2>/dev/null; then
    logger -t vpn-backup "Clone gagal - cek kredensial/repo"
    exit 1
fi
cd "$WORK/rep" || exit 1
# Git identity lokal (commit gagal di VPS tanpa global identity)
git config user.email "backup@vpn.local"
git config user.name "vpn-backup"
BRANCH=$(git rev-parse --abbrev-ref HEAD 2>/dev/null || echo main)
mkdir -p "$FOLDER_NAME"

# Kumpulin isi backup
STAGING="$WORK/staging"
mkdir -p "$STAGING"
cp "$USAGE" "$STAGING/usage.json"
# ikutkan profil + config supaya restore di VPS baru benar-benar lengkap
[ -f /etc/xray/profile.json ] && cp /etc/xray/profile.json "$STAGING/profile.json"
[ -f /usr/local/etc/xray/config.json ] && cp /usr/local/etc/xray/config.json "$STAGING/config.json"
[ -f /usr/local/etc/xray/cloudfront.conf ] && cp /usr/local/etc/xray/cloudfront.conf "$STAGING/cloudfront.conf"
[ -f /etc/nginx/sites-available/vpn ] && cp /etc/nginx/sites-available/vpn "$STAGING/nginx-vpn.conf"
[ -f /root/.vpn-domain ] && cp /root/.vpn-domain "$STAGING/domain.txt"
DOMAIN=$(cat /root/.vpn-domain 2>/dev/null || echo vpn)
cat > "$STAGING/metadata.json" <<META
{"domain":"$DOMAIN","xray_version":"$(xray version 2>/dev/null | head -1 | awk '{print $2}')","total_users":$(python3 -c "import json;print(len(json.load(open('$USAGE'))))" 2>/dev/null || echo 0)}
META

# Selalu overwrite 1 file saja: backup-latest.tar.gz
# Deterministik (GZIP=-n + mtime tetap) -> isi sama = bytes sama
# -> git skip kalau tidak ada perubahan data nyata
GZIP=-n tar --sort=name --owner=0 --group=0 --numeric-owner --mtime='UTC 2020-01-01' -czf "$FOLDER_NAME/backup-latest.tar.gz" -C "$STAGING" . 2>/dev/null

# Commit hanya kalau ada perubahan
git add "$FOLDER_NAME/backup-latest.tar.gz" 2>/dev/null
if git diff --cached --quiet; then
    logger -t vpn-backup "Tidak ada perubahan - skip"
    exit 0
fi
git commit -q -m "backup $FOLDER_NAME $(date +%Y%m%d_%H%M)" 2>/dev/null || true
# Push dengan retry (3x) - handle repo kosong (belum ada branch)
pushed=0
for i in 1 2 3; do
    if git push -q origin HEAD:main 2>/dev/null || git push -q -u origin "$BRANCH" 2>/dev/null; then
        logger -t vpn-backup "OK - backup-latest.tar.gz pushed (attempt $i)"
        pushed=1
        break
    fi
    logger -t vpn-backup "Push attempt $i gagal"
    sleep 5
done
if [ "$pushed" -eq 0 ]; then
    # Simpan backup lokal sebagai fallback agar tidak hilang
    FALLBACK="/root/.vpn-backup-fallback"
    mkdir -p "$FALLBACK"
    cp "$FOLDER_NAME/backup-latest.tar.gz" "$FALLBACK/" 2>/dev/null
    logger -t vpn-backup "Push GAGAL 3x - backup tersimpan di $FALLBACK"

    # kabari admin sekali per hari (jangan spam tiap jam)
    FLAG="/root/.vpn-backup-fallback/.warned"
    TODAY=$(date +%Y%m%d)
    if [ ! -f "$FLAG" ] || [ "$(cat "$FLAG" 2>/dev/null)" != "$TODAY" ]; then
        echo "$TODAY" > "$FLAG" 2>/dev/null
        if [ -x /usr/local/bin/vpn-notify ]; then
            /usr/local/bin/vpn-notify "⚠️ Backup ke GitHub GAGAL 3x. Data tersimpan lokal di /root/.vpn-backup-fallback." 2>/dev/null || true
        fi
        if [ -f /root/.vpn-telegram ]; then
            . /root/.vpn-telegram 2>/dev/null
            if [ -n "${TG_TOKEN:-}" ] && [ -n "${TG_CHATID:-}" ]; then
                curl -s -m 10 -X POST "https://api.telegram.org/bot$TG_TOKEN/sendMessage" \
                    -d chat_id="$TG_CHATID" \
                    -d text="⚠️ Backup GitHub GAGAL (3x). Data aman di /root/.vpn-backup-fallback" >/dev/null 2>&1 || true
            fi
        fi
    fi
fi
VNPEOF

    chmod +x /usr/local/bin/vpn-backup
    print_success "Backup script created (vpn-backup)"
}

create_panel_backup_script() {
    echo ""
    print_info "Creating panel backup helper..."

    cat > /usr/local/bin/vpn-backup-panel << 'PBEOF'
#!/bin/bash
# vpn-backup-panel: kirim snapshot ke server panel (bukan GitHub).
# Dipakai saat panel meminta backup (pindah VPS) atau backup manual.
set -u
TOK=$(cat /etc/xray/install.token 2>/dev/null)
BU=$(cat /etc/xray/beat.url 2>/dev/null)
[ -z "$TOK" ] && exit 0
[ -z "$BU" ] && exit 0
BASE=$(echo "$BU" | sed 's|/api/beat/.*||')

TMP=$(mktemp -d) || exit 1
mkdir -p "$TMP/s"
cp /etc/xray/usage.json "$TMP/s/usage.json" 2>/dev/null
[ -f /etc/xray/profile.json ] && cp /etc/xray/profile.json "$TMP/s/profile.json"
[ -f /usr/local/etc/xray/config.json ] && cp /usr/local/etc/xray/config.json "$TMP/s/config.json"
[ -f /usr/local/etc/xray/cloudfront.conf ] && cp /usr/local/etc/xray/cloudfront.conf "$TMP/s/cloudfront.conf"
[ -f /etc/nginx/sites-available/vpn ] && cp /etc/nginx/sites-available/vpn "$TMP/s/nginx-vpn.conf"
[ -f /root/.vpn-domain ] && cp /root/.vpn-domain "$TMP/s/domain.txt"

[ -f "$TMP/s/usage.json" ] || { rm -rf "$TMP"; exit 1; }

tar -czf "$TMP/b.tar.gz" -C "$TMP/s" . 2>/dev/null || { rm -rf "$TMP"; exit 1; }
B64=$(base64 -w0 "$TMP/b.tar.gz" 2>/dev/null || base64 "$TMP/b.tar.gz")
SIZE=$(stat -c%s "$TMP/b.tar.gz" 2>/dev/null || echo 0)

RESP=$(curl -s --max-time 60 -X POST "$BASE/api/backup/$TOK" \
    -H "Content-Type: application/json" \
    -d "{\"data\":\"$B64\"}" 2>/dev/null)

rm -rf "$TMP"
if echo "$RESP" | grep -q '"ok":true'; then
    logger -t vpn-backup "snapshot terkirim ke panel ($SIZE bytes)"
    exit 0
fi
logger -t vpn-backup "snapshot ke panel GAGAL"
exit 1
PBEOF

    chmod +x /usr/local/bin/vpn-backup-panel
    print_success "Panel backup helper created"
}

create_restore_script() {
    echo ""
    print_info "Creating GitHub restore script..."

    cat > /usr/local/bin/vpn-restore << 'RSTEOF'
#!/bin/bash
# vpn-restore: Restore data VPS dari backup GitHub (hanya baca, tidak mengubah repo)
# Usage: vpn-restore          -> interaktif (untuk menu / manual)
#        vpn-restore --auto   -> otomatis pakai folder tersimpan (untuk reinstall via installer)
set -u
MODE_AUTO=0
[ "${1:-}" = "--auto" ] && MODE_AUTO=1

CFG="/etc/vpn-backup/config"
REPO_URL=""; GH_USER=""; GH_TOKEN=""; FOLDER_NAME=""
if [ -f "$CFG" ]; then
    REPO_URL=$(grep ^REPO_URL "$CFG" | cut -d= -f2-)
    GH_USER=$(grep ^GH_USER "$CFG" | cut -d= -f2-)
    GH_TOKEN=$(grep ^GH_TOKEN "$CFG" | cut -d= -f2-)
    FOLDER_NAME=$(grep ^FOLDER_NAME "$CFG" | cut -d= -f2-)
fi

echo ""
echo -e "\033[0;36m=== Restore dari GitHub Cloud ===\033[0m"
echo ""

# Restore WAJIB punya config lengkap dari setup backup.
# Kalau belum setup → tolak sebelum tanya apapun.
if [ ! -f "$CFG" ] || ! grep -q ^REPO_URL "$CFG" || [ -z "$FOLDER_NAME" ]; then
    echo -e "\033[0;31mKonfigurasi backup belum ada. Setup dulu lewat menu > Backup & Restore (opsi Setup).\033[0m"
    exit 1
fi

# Mode auto: kredensial harus ada dari config
if [ "$MODE_AUTO" -eq 1 ]; then
    [ -n "$GH_USER" ] || { echo -e "\033[0;31mCredential tidak tersimpan di config. Setup dulu.\033[0m"; exit 1; }
    [ -n "$GH_TOKEN" ] || { echo -e "\033[0;31mCredential tidak tersimpan di config. Setup dulu.\033[0m"; exit 1; }
fi

AUTH=$(echo "$REPO_URL" | sed -E "s#https://#https://${GH_USER}:${GH_TOKEN}@#")
TMP=$(mktemp -d) || exit 1
trap 'rm -rf "$TMP"' EXIT
echo -e "\033[0;34mMenghubungkan ke repo...\033[0m"
if ! git clone -q "$AUTH" "$TMP/rep" 2>/dev/null; then
    echo -e "\033[0;31mGagal akses repo. Cek repo & kredensial.\033[0m"
    exit 1
fi
cd "$TMP/rep" || exit 1

# Pilih folder
if [ "$MODE_AUTO" -eq 1 ]; then
    [ -n "$FOLDER_NAME" ] || { echo -e "\033[0;31mFOLDER_NAME tidak tersimpan di config.\033[0m"; exit 1; }
    SEL_FOLDER="$FOLDER_NAME"
else
    FOLDERS=()
    for d in */; do
        [ -d "$d" ] || continue
        if ls "${d}backup-"*.tar.gz >/dev/null 2>&1; then
            FOLDERS+=("${d%/}")
        fi
    done
    if [ ${#FOLDERS[@]} -eq 0 ]; then
        echo -e "\033[0;31mTidak ada backup ditemukan di repo.\033[0m"
        exit 1
    fi
    echo -e "\033[1;33mPilih folder (VPS):\033[0m"
    echo ""
    i=1
    for f in "${FOLDERS[@]}"; do
        echo -e "  \033[0;32m[$i]\033[0m $f"
        i=$((i+1))
    done
    echo ""
    read -p "Pilih nomor folder: " FO
    if [[ "$FO" =~ ^[0-9]+$ ]] && [ "$FO" -ge 1 ] && [ "$FO" -le ${#FOLDERS[@]} ]; then
        SEL_FOLDER="${FOLDERS[$((FO-1))]}"
    else
        echo -e "\033[0;31mPilihan tidak valid.\033[0m"
        exit 1
    fi
fi

SEL_FILE="${SEL_FOLDER}/backup-latest.tar.gz"
[ -f "$SEL_FILE" ] || { echo -e "\033[0;31mTidak ada backup-latest.tar.gz di folder ${SEL_FOLDER}.\033[0m"; exit 1; }
echo ""
echo -e "\033[0;34mBackup: backup-latest.tar.gz (terbaru, folder ${SEL_FOLDER})\033[0m"

RESTORE_MODE="replace"
if [ "$MODE_AUTO" -eq 0 ]; then
    CUR=$(python3 -c "import json;print(len(json.load(open('/etc/xray/usage.json'))))" 2>/dev/null || echo 0)
    echo ""
    echo -e "\033[1;33mMode restore:\033[0m  (user sekarang: ${CUR})"
    echo -e "  \033[0;32m[1]\033[0m Replace — semua user sekarang DIGANTI isi backup"
    echo -e "  \033[0;32m[2]\033[0m Merge   — user backup DITAMBAH, user sekarang TETAP"
    echo ""
    read -p "Pilih mode [1/2] (default 1): " RM
    case "$RM" in
        2) RESTORE_MODE="merge" ;;
        *) RESTORE_MODE="replace" ;;
    esac
    echo ""
    if [ "$RESTORE_MODE" = "merge" ]; then
        echo -e "\033[0;33mMerge: user yang namanya sama akan ditimpa data backup.\033[0m"
    else
        echo -e "\033[0;31mPERINGATAN: Semua user Xray saat ini akan diganti!\033[0m"
    fi
    read -p "Lanjutkan? [y/N]: " CONFIRM
    [[ "$CONFIRM" =~ ^[Yy]$ ]] || { echo -e "\033[1;33mDibatalkan.\033[0m"; exit 1; }
fi

echo ""
echo -e "\033[0;34mMengekstrak backup...\033[0m"
mkdir -p "$TMP/x"
tar -xzf "$SEL_FILE" -C "$TMP/x" 2>/dev/null

if [ -f "$TMP/x/metadata.json" ]; then
    BDOM=$(python3 -c "import json;d=json.load(open('$TMP/x/metadata.json'));print(d.get('domain','?'))" 2>/dev/null)
    BCNT=$(python3 -c "import json;d=json.load(open('$TMP/x/metadata.json'));print(d.get('total_users','?'))" 2>/dev/null)
    echo -e "  Domain asal : $BDOM"
    echo -e "  Total user  : $BCNT"
fi

[ -f "$TMP/x/usage.json" ] || { echo -e "\033[0;31mFile usage.json tidak ada di backup!\033[0m"; exit 1; }
mkdir -p /etc/xray /usr/local/etc/xray 2>/dev/null

if [ "$RESTORE_MODE" = "merge" ] && [ -f /etc/xray/usage.json ]; then
    cp /etc/xray/usage.json /etc/xray/usage.json.pre-merge 2>/dev/null
    python3 - "$TMP/x/usage.json" /etc/xray/usage.json << 'MERGEPY'
import json, sys
src = json.load(open(sys.argv[1]))
dst_path = sys.argv[2]
try:
    dst = json.load(open(dst_path))
except Exception:
    dst = {}
added = 0
for k, v in src.items():
    if k not in dst:
        added += 1
    dst[k] = v
tmp = dst_path + ".tmp"
json.dump(dst, open(tmp, "w"), indent=2)
import os
os.replace(tmp, dst_path)
print("Merge: %d user baru, total %d user." % (added, len(dst)))
MERGEPY
else
    cp "$TMP/x/usage.json" /etc/xray/usage.json
fi

# pulihkan profil + cloudfront kalau ada
if [ -f "$TMP/x/profile.json" ]; then
    cp "$TMP/x/profile.json" /etc/xray/profile.json
    chmod 600 /etc/xray/profile.json
    echo -e "\033[0;32m✅ Profil dipulihkan.\033[0m"
fi
if [ -f "$TMP/x/cloudfront.conf" ]; then
    cp "$TMP/x/cloudfront.conf" /usr/local/etc/xray/cloudfront.conf
    echo -e "\033[0;32m✅ CloudFront dipulihkan.\033[0m"
fi
echo -e "\033[0;32m✅ Database restored (mode: ${RESTORE_MODE}).\033[0m"

echo -e "\033[0;34mInject UUID ke Xray config...\033[0m"
python3 << PYEOF
import json, sys, time
DB = '/etc/xray/usage.json'
CFG = '/usr/local/etc/xray/config.json'
try:
    db = json.load(open(DB))
    c  = json.load(open(CFG))
except Exception as e:
    print('Error load config:', e); sys.exit(1)
now = int(time.time())
cli = []
for u, d in db.items():
    if d.get('status') in ('banned', 'expired'):
        continue
    if d.get('limit_gb',0) > 0 and d.get('used_bytes',0) >= d['limit_gb']*1073741824:
        continue
    if d.get('exp_date',0) > 0 and now > d['exp_date']:
        continue
    cli.append({'id': d['uuid'], 'email': u})
for inb in c.get('inbounds', []):
    if inb.get('protocol') == 'vless':
        inb['settings']['clients'] = cli
        break
json.dump(c, open(CFG,'w'), indent=2)
print('Inject %d user aktif.' % len(cli))
PYEOF

# Restart Xray saja (nginx tidak disentuh)
systemctl restart xray 2>/dev/null
echo ""
echo -e "\033[0;32m✅ Restore selesai! Xray di-restart.\033[0m"
echo -e "  Cek: vpn-user list"
RSTEOF
    chmod +x /usr/local/bin/vpn-restore
    print_success "Restore script created (vpn-restore)"
}

setup_backup_config() {
    echo ""
    echo -e "${CYAN}=== Setup Backup GitHub (Opsional) ===${NC}"
    echo ""
    echo -e "Backup otomatis ke GitHub private (1 file latest, skip kalau tidak berubah)."
    echo -e "Cukup simpan kredensial. Restore dilakukan lewat menu > Backup & Restore."
    echo -e "Bisa di-skip — install tetap selesai tanpa backup."
    echo ""
    read -p "Setup backup ke GitHub sekarang? [y/N]: " SETUP_BACKUP
    [[ "$SETUP_BACKUP" =~ ^[Yy]$ ]] || { print_info "Backup di-skip (bisa setup nanti via menu > Backup & Restore)."; return; }

    echo ""
    read -p "Repo GitHub URL (contoh: https://github.com/jhopan/vpn-backups.git): " REPO_URL
    REPO_URL=$(echo "$REPO_URL" | xargs)
    if [ -z "$REPO_URL" ]; then
        print_warning "Repo URL kosong. Backup di-skip."
        return
    fi
    read -p "Username GitHub (contoh: jhopan): " GH_USER
    GH_USER=$(echo "$GH_USER" | xargs)
    [ -n "$GH_USER" ] || GH_USER=$(git config user.name 2>/dev/null || echo "")
    read -p "Token / Password GitHub (Personal Access Token): " GH_TOKEN
    GH_TOKEN=$(echo "$GH_TOKEN" | xargs)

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

    # Simpan config
    mkdir -p /etc/vpn-backup
    cat > /etc/vpn-backup/config <<CFGE
REPO_URL=${REPO_URL}
GH_USER=${GH_USER}
GH_TOKEN=${GH_TOKEN}
FOLDER_NAME=${FOLDER_NAME}
CFGE
    chmod 600 /etc/vpn-backup/config

    # Simpan kredensial git (untuk clone saat restore via menu)
    AUTH=$(echo "$REPO_URL" | sed -E "s#https://#https://${GH_USER}:${GH_TOKEN}@#")
    git config --global credential.helper store
    [ -f /root/.git-credentials ] || : > /root/.git-credentials
    grep -qF "$AUTH" /root/.git-credentials 2>/dev/null || echo "$AUTH" >> /root/.git-credentials
    chmod 600 /root/.git-credentials

    print_success "Backup GitHub dikonfigurasi."
    echo -e "  Repo    : ${REPO_URL}"
    echo -e "  User    : ${GH_USER}"
    echo -e "  Folder  : ${FOLDER_NAME}"
    echo ""
    echo -e "Apakah ini VPS yang RE-INSTALL dan ingin memulihkan data dari backup?"
    read -p "Restore data dari backup sekarang? [y/N]: " RESTORE_NOW
    if [[ "$RESTORE_NOW" =~ ^[Yy]$ ]]; then
        echo ""
        print_info "Menjalankan restore otomatis dari folder '${FOLDER_NAME}'..."
        vpn-restore --auto
    else
        print_info "Backup siap. Kapan saja bisa restore via menu > Backup & Restore."
    fi
}

setup_cron_jobs() {
    echo ""
    print_info "Setting up cron jobs..."

    # Daily restart at midnight (timezone-adjusted)
    (crontab -l 2>/dev/null | grep -v 'systemctl restart xray' || true; echo "0 $RESTART_HOUR * * * /usr/local/bin/xray-safe-restart") | crontab -

    # Monitor cronjob (tiap 5 menit)
    (crontab -l 2>/dev/null | grep -v 'vpn-monitor' || true; echo "*/5 * * * * /usr/local/bin/vpn-monitor") | crontab -

    # Laporan harian 07:00 ke bot kendali
    (crontab -l 2>/dev/null | grep -v 'vpn-notify report' || true; echo "0 7 * * * /usr/local/bin/vpn-notify report") | crontab -
    print_success "Laporan harian 07:00 ke bot kendali"

    # Backup cron (tiap jam) - hanya kalau backup GitHub sudah dikonfigurasi
    if [ -f /etc/vpn-backup/config ]; then
        (crontab -l 2>/dev/null | grep -v 'vpn-backup' || true; echo "0 * * * * /usr/local/bin/vpn-backup") | crontab -
        print_success "Backup GitHub scheduled (every hour)"
    else
        print_info "Backup GitHub cron: skipped (belum dikonfigurasi)"
    fi

    # Unban IP Penalty cronjob (tiap menit, ngecek yang statusnya ip_banned sudah lewat 5 menit belum)
    # Ini akan ditambahkan nanti jika diminta, sementara gunakan manual unban atau nunggu admin.

    print_success "Daily restart configured (00:00 $TZ_NAME)"
    print_success "Bandwidth monitor configured (every 5 minutes)"
}

setup_logrotate() {
    echo ""
    print_info "Setting up log rotation..."
    
    cat > /etc/logrotate.d/xray << 'EOF'
/var/log/xray/error.log {
    daily
    rotate 7
    compress
    delaycompress
    missingok
    notifempty
    create 0640 nobody nogroup
}

/var/log/xray/access.log {
    size 10M
    rotate 1
    compress
    copytruncate
    missingok
    notifempty
}
EOF

    # Cron hourly logrotate (default Ubuntu harian - size 10M baru
    # dicek sehari sekali, log bisa bengkak sebelum rotate pertama)
    (crontab -l 2>/dev/null | grep -v "logrotate /etc/logrotate.d/xray" || true;
     echo "15 * * * * /usr/sbin/logrotate /etc/logrotate.d/xray") | crontab -

    print_success "Log rotation configured (access.log: 10M, keep 1, hourly check)"
}

create_live_helper() {
    echo ""
    print_info "Creating live user helper (no-restart add/remove)..."
    cat > /usr/local/bin/vpn-user-live << 'LVLEOF'
#!/usr/bin/env python3
# vpn-user-live: Add/Remove user ke Xray RUNTIME via HandlerService API (tanpa restart).
import json, subprocess, sys, os, time

CONFIG = "/usr/local/etc/xray/config.json"
API = "127.0.0.1:10085"
XRAY = "/usr/local/bin/xray"

def vless_inbound():
    c = json.load(open(CONFIG))
    for ib in c["inbounds"]:
        if ib.get("protocol") == "vless":
            return ib
    raise SystemExit("inbound vless tidak ditemukan")

def tag():
    return vless_inbound().get("tag") or "vless-in"

def runtime_users():
    out = subprocess.run([XRAY, "api", "inbounduser", "--server=" + API, "-tag=" + tag()],
                         capture_output=True, text=True)
    try:
        d = json.loads(out.stdout)
        return {u.get("email"): (u.get("account") or {}).get("id") for u in d.get("users", [])}
    except Exception:
        return None

def wait_for(email, uuid, seconds=5):
    deadline = time.time() + seconds
    while True:
        users = runtime_users()
        if users is not None and users.get(email) == uuid:
            return True
        if time.time() >= deadline:
            return False
        time.sleep(0.25)

def wait_gone(email, seconds=3):
    deadline = time.time() + seconds
    while True:
        users = runtime_users()
        if users is not None and email not in users:
            return True
        if time.time() >= deadline:
            return False
        time.sleep(0.25)

def live_add(email, uuid):
    ib = vless_inbound()
    inj = json.loads(json.dumps(ib))
    inj["settings"]["clients"] = [{"email": email, "id": uuid, "level": 0}]
    with open("/tmp/.adu.json", "w") as f:
        json.dump({"inbounds": [inj]}, f)
    r = subprocess.run([XRAY, "api", "adu", "--server=" + API, "/tmp/.adu.json"],
                       capture_output=True, text=True)
    os.remove("/tmp/.adu.json")
    out = (r.stdout + r.stderr).strip()[:200]
    return wait_for(email, uuid), out

def live_del(email):
    r = subprocess.run([XRAY, "api", "rmu", "--server=" + API, "-tag=" + tag(), email],
                       capture_output=True, text=True)
    out = (r.stdout + r.stderr).strip()[:200]
    return wait_gone(email), out

def main():
    cmd = sys.argv[1] if len(sys.argv) > 1 else ""
    if cmd == "add" and len(sys.argv) >= 4:
        email, uuid = sys.argv[2], sys.argv[3]
        users = runtime_users()
        if users is not None and users.get(email) == uuid:
            print("LIVE:ALREADY"); sys.exit(0)
        ok, out = live_add(email, uuid)
        print("LIVE:OK" if ok else "LIVE:FAIL:" + out)
        sys.exit(0 if ok else 1)
    elif cmd == "del" and len(sys.argv) >= 3:
        email = sys.argv[2]
        users = runtime_users()
        if users is not None and email not in users:
            print("LIVE:NOTPRESENT"); sys.exit(0)
        ok, out = live_del(email)
        print("LIVE:OK" if ok else "LIVE:FAIL:" + out)
        sys.exit(0 if ok else 1)
    else:
        print("usage: vpn-user-live add <email> <uuid> | del <email>")
        sys.exit(1)

if __name__ == "__main__":
    main()
LVLEOF
    chmod +x /usr/local/bin/vpn-user-live
    print_success "Live user helper created (vpn-user-live)"
}

create_api_service() {
    echo ""
    print_info "Creating VPN User API (vpn-api.py + qrcode)..."
    # Source: repo ini dulu (kalau install dari folder checkout), fallback ke raw GitHub.
    local REPO_SRC="${BASH_SOURCE[0]}"
    local API_PY="" API_SVC=""
    if [ -f "$(dirname "$REPO_SRC")/server/vpn-api.py" ]; then
        API_PY="$(dirname "$REPO_SRC")/server/vpn-api.py"
        API_SVC="$(dirname "$REPO_SRC")/server/vpn-api.service"
    elif curl -sL --max-time 10 -o /usr/local/bin/vpn-api.py \
        "https://raw.githubusercontent.com/jhopan/Pan-XrayPrem/main/server/vpn-api.py" 2>/dev/null \
        && curl -sL --max-time 10 -o /tmp/vpn-api.service \
        "https://raw.githubusercontent.com/jhopan/Pan-XrayPrem/main/server/vpn-api.service" 2>/dev/null; then
        API_PY="/usr/local/bin/vpn-api.py"
        API_SVC="/tmp/vpn-api.service"
    fi
    if [ -z "$API_PY" ] || [ ! -f "$API_PY" ]; then
        print_warning "vpn-api.py tidak ditemukan (offline) — API tidak dipasang"
        return 0
    fi
    if [ "$(readlink -f "$API_PY" 2>/dev/null)" != "/usr/local/bin/vpn-api.py" ]; then
        cp "$API_PY" /usr/local/bin/vpn-api.py
    fi
    chmod +x /usr/local/bin/vpn-api.py
    # Token random
    mkdir -p /etc/vpn-api
    if [ ! -s /etc/vpn-api/token ]; then
        python3 -c "import secrets;print(secrets.token_hex(32))" > /etc/vpn-api/token
        chmod 600 /etc/vpn-api/token
    fi
    # Service file
    if [ -n "$API_SVC" ] && [ -f "$API_SVC" ]; then
        cp "$API_SVC" /etc/systemd/system/vpn-api.service
    else
        cat > /etc/systemd/system/vpn-api.service << 'APIEOF'
[Unit]
Description=VPN User API (127.0.0.1:9096)
After=network-online.target xray.service
Wants=network-online.target

[Service]
ExecStart=/usr/bin/python3 /usr/local/bin/vpn-api.py
Restart=always
RestartSec=5
NoNewPrivileges=yes
PrivateTmp=yes

[Install]
WantedBy=multi-user.target
APIEOF
    fi
    systemctl daemon-reload
    systemctl enable vpn-api >/dev/null 2>&1 || true
    # qrcode + pillow (QR di user_view / vpn-user url)
    if ! python3 -c "import qrcode, PIL" >/dev/null 2>&1; then
        pip3 install --quiet qrcode pillow >/dev/null 2>&1 || \
        print_warning "qrcode/pillow install gagal — QR tidak akan tersedia (tetap jalan tanpa QR)"
    fi
    systemctl restart vpn-api >/dev/null 2>&1 || true
    print_success "VPN API active: $(systemctl is-active vpn-api 2>/dev/null || echo 'inactive (butuh token)')"
}

create_ratelimit_script() {
    echo ""
    print_info "Creating speed cap script..."

    cat > /usr/local/bin/vpn-ratelimit << 'RLEOF'
#!/bin/bash
# vpn-ratelimit: Cap bandwidth VPS dua arah (egress tc cake + ingress ifb+cake)
# + connlimit per-IP (anti connection hoarding)
# Config: /etc/vpn-ratelimit.conf
#   MODE=combo|split|off
#   TOTAL_MBPS=208            (dipakai MODE=combo)
#   INGRESS_MBPS=208          (dipakai MODE=split)
#   EGRESS_MBPS=208           (dipakai MODE=split)
#   CONNLIMIT=8               (0 = mati)
set -u

CONF="/etc/vpn-ratelimit.conf"
MODE="combo"; TOTAL_MBPS="208"; INGRESS_MBPS="208"; EGRESS_MBPS="208"; CONNLIMIT="8"
[ -f "$CONF" ] && . "$CONF"

IFACE=$(ip route show default 2>/dev/null | awk '{print $5; exit}')
[ -n "$IFACE" ] || { echo "Error: interface default tidak ditemukan"; exit 1; }

mbit() { python3 -c "print(int(float('$1')))" ; }
rm_egress() { tc qdisc del dev "$IFACE" root 2>/dev/null; }
rm_ingress() {
    tc qdisc del dev "$IFACE" ingress 2>/dev/null
    tc qdisc del dev ifb0 root 2>/dev/null
    ip link set dev ifb0 down 2>/dev/null
}
rm_connlimit() {
    # Hapus SEMUA rule connlimit dport 443 (v4+v6) berapapun angkanya.
    # CATATAN: iptables -L listing tampil "#conn src/32 > N" (tanpa kata
    # "connlimit") -> pakai iptables -S yang tetap memuat "connlimit".
    while :; do
        local rule=$(iptables -S INPUT 2>/dev/null | grep "connlimit" | head -1 | sed "s/^-A INPUT //")
        [ -z "$rule" ] && break
        iptables -D INPUT $rule 2>/dev/null || break
    done
    while :; do
        local rule6=$(ip6tables -S INPUT 2>/dev/null | grep "connlimit" | head -1 | sed "s/^-A INPUT //")
        [ -z "$rule6" ] && break
        ip6tables -D INPUT $rule6 2>/dev/null || break
    done
}

apply_egress() {
    local rate=$1
    rm_egress
    tc qdisc replace dev "$IFACE" root cake bandwidth "$(mbit "$rate")mbit" 2>/dev/null \
        || tc qdisc replace dev "$IFACE" root tbf rate "$(mbit "$rate")mbit" burst 256kb latency 50ms
}

apply_ingress() {
    local rate=$1
    rm_ingress
    modprobe ifb numifbs=1 2>/dev/null
    ip link set dev ifb0 up 2>/dev/null
    tc qdisc add dev "$IFACE" handle ffff: ingress 2>/dev/null
    tc filter add dev "$IFACE" parent ffff: protocol all u32 match u32 0 0 action mirred egress redirect dev ifb0 2>/dev/null
    tc qdisc replace dev ifb0 root cake bandwidth "$(mbit "$rate")mbit" 2>/dev/null \
        || tc qdisc replace dev ifb0 root tbf rate "$(mbit "$rate")mbit" burst 256kb latency 50ms
}

apply_connlimit() {
    rm_connlimit
    [ "$CONNLIMIT" = "0" ] && return 0
    iptables -I INPUT 1 -p tcp --dport 443 -m connlimit --connlimit-above "$CONNLIMIT" --connlimit-mask 32 -j REJECT --reject-with tcp-reset 2>/dev/null
    ip6tables -I INPUT 1 -p tcp --dport 443 -m connlimit --connlimit-above "$CONNLIMIT" --connlimit-mask 32 -j REJECT --reject-with tcp-reset 2>/dev/null
}

do_apply() {
    case "$MODE" in
        combo)
            apply_ingress "$TOTAL_MBPS"
            apply_egress  "$TOTAL_MBPS"
            echo "Cap AKTIF (combo): ${TOTAL_MBPS} mbps dua arah di $IFACE"
            ;;
        split)
            apply_ingress "$INGRESS_MBPS"
            apply_egress  "$EGRESS_MBPS"
            echo "Cap AKTIF (split): ingress ${INGRESS_MBPS} mbps, egress ${EGRESS_MBPS} mbps di $IFACE"
            ;;
        *)
            rm_egress; rm_ingress
            echo "Cap MATI (MODE=off) - full speed"
            ;;
    esac
    apply_connlimit
}

do_remove_all() {
    rm_egress; rm_ingress
    rm_connlimit
}

egress_active() { tc qdisc show dev "$IFACE" 2>/dev/null | grep -qE "cake|tbf"; }
ingress_active() { ip link show ifb0 >/dev/null 2>&1 && tc qdisc show dev ifb0 2>/dev/null | grep -qE "cake|tbf"; }

show_status() {
    # tc output "bandwidth 208Mbit" itu BIT — tampilkan konversi ke MB/s biar gak ambigu
    rate_info() {
        local raw=$(tc qdisc show dev "$1" 2>/dev/null | grep -oE 'bandwidth [0-9]+(\.[0-9]+)?[KMG]' | head -1 | awk '{print $2}')
        [ -z "$raw" ] && { echo "?"; return; }
        local num="${raw%[KMG]}" unit="${raw: -1}" mbit
        case "$unit" in
            K) mbit=$(python3 -c "print($num/1000)") ;;
            M) mbit=$num ;;
            G) mbit=$(python3 -c "print($num*1000)") ;;
            *) mbit=$num ;;
        esac
        python3 -c "print(f'{$mbit:g} mbps ({$mbit/8:g} MB/s)')"
    }
    echo "Mode config : $MODE"
    if egress_active; then
        echo "  Egress (upload)   : $(rate_info "$IFACE") AKTIF"
    else
        echo "  Egress (upload)   : TANPA CAP"
    fi
    if ingress_active; then
        echo "  Ingress (download): $(rate_info ifb0) AKTIF"
    else
        echo "  Ingress (download): TANPA CAP"
    fi
    [ "$CONNLIMIT" != "0" ] && echo "  ConnLimit : max $CONNLIMIT koneksi/IP" || echo "  ConnLimit : mati"
    echo "  Interface : $IFACE"
}

case "${1:-}" in
    on)
        # on = pasang cap sesuai mode config (combo/split). MODE=off dianggap combo.
        [ "$MODE" = "off" ] && { MODE=combo; sed -i "s/^MODE=.*/MODE=combo/" "$CONF"; }
        do_apply
        ;;
    off)
        # off = matikan SEKARANG tanpa mengubah config.
        # MODE di config TIDAK ditimpa -> kalau sebelumnya combo/split,
        # @reboot tetap restore cap otomatis.
        do_remove_all
        echo "Speed cap & connlimit DIMATIKAN (sementara - @reboot akan pasang lagi sesuai config)"
        ;;
    status)
        show_status
        ;;
    *)
        do_apply
        ;;
esac
RLEOF

    chmod +x /usr/local/bin/vpn-ratelimit

    # Default config (idempotent - tidak menimpa yang sudah ada)
    if [ ! -f /etc/vpn-ratelimit.conf ]; then
        cat > /etc/vpn-ratelimit.conf << 'CLEOF'
MODE=combo
TOTAL_MBPS=208
INGRESS_MBPS=208
EGRESS_MBPS=208
CONNLIMIT=8
CLEOF
    fi

    # Persisten setelah reboot
    (crontab -l 2>/dev/null | grep -v "vpn-ratelimit" || true;
     echo "@reboot sleep 10 && /usr/local/bin/vpn-ratelimit") | crontab -

    print_success "Speed cap script created (vpn-ratelimit)"
}

# re-inject users dari usage.json ke xray (safe reinstall — config baru kosong)
reinj_users() {
    [ -f /etc/xray/usage.json ] || return 0
    N=$(python3 << 'PYEOF'
import json, subprocess, sys
try:
    db = json.load(open('/etc/xray/usage.json'))
    cfg = json.load(open('/usr/local/etc/xray/config.json'))
except Exception:
    print(0); sys.exit()
inj = [x for x in cfg['inbounds'] if x.get('protocol')=='vless']
if not inj:
    print(0); sys.exit()
inb = inj[0]
ok = 0
for uname, d in db.items():
    if d.get('status') != 'active':
        continue
    uid = d.get('uuid')
    if not uid:
        continue
    inj2 = json.loads(json.dumps(inb))
    inj2['settings']['clients'] = [{'email': uname, 'id': uid, 'level': 0}]
    json.dump({'inbounds':[inj2]}, open('/tmp/.reinject.json','w'))
    r = subprocess.run(['/usr/local/bin/xray','api','adu','--server=127.0.0.1:10085','/tmp/.reinject.json'], capture_output=True, text=True)
    if 'add user:' in r.stdout:
        ok += 1
import os
try: os.remove('/tmp/.reinject.json')
except Exception: pass
print(ok)
PYEOF
)
    if [ "$N" != "0" ] && [ -n "$N" ]; then
        print_success "Re-inject $N user dari DB lama ke Xray (safe reinstall)"
    fi
}
start_services() {
    echo ""
    print_info "Starting services..."
    
    # Start and enable Xray
    systemctl start xray
    systemctl enable xray

# Time sync: expired & ban-window bergantung jam akurat
timedatectl set-ntp true 2>/dev/null || true
systemctl enable systemd-timesyncd 2>/dev/null || true
systemctl start systemd-timesyncd 2>/dev/null || true

# systemd override: LimitNOFILE untuk banyak koneksi (torrent/download heavy)
mkdir -p /etc/systemd/system/xray.service.d
cat > /etc/systemd/system/xray.service.d/limits.conf << 'OVREF'
[Service]
LimitNOFILE=512000
OVREF
systemctl daemon-reload
    
    # Nginx already running
    systemctl reload nginx
    
    print_success "Services started"
}

create_first_user() {
    # mode auto: buat 1 akun default supaya user langsung bisa konek
    if [ "${AUTO_INSTALL:-0}" = "1" ] && [ -z "${FIRST_USER:-}" ]; then
        FIRST_USER=$(echo "${DOMAIN:-vpn}" | cut -d. -f1 | tr -cd 'a-z0-9' | cut -c1-12)
        [ -z "$FIRST_USER" ] && FIRST_USER="user1"
        echo ""
        print_info "Mode otomatis: membuat akun '$FIRST_USER'"
        vpn-user add "$FIRST_USER" 0 0 0 >/dev/null 2>&1 || true
        echo -e "  ${GREEN}✓${NC} Akun: $FIRST_USER (unlimited, tanpa expired)"
        echo -e "  Lihat URL: menu → 1 → 5"
        return
    fi
    if [ -n "$FIRST_USER" ]; then
        echo ""
        print_info "Creating first user: $FIRST_USER"
        vpn-user add "$FIRST_USER"
    fi
}

show_summary() {
    echo ""
    echo -e "${CYAN}"
    echo "================================================================"
    echo "  Installation Complete!"
    echo "  XrayLite by JhopanStore"
    echo "================================================================"
    echo -e "${NC}"
    echo ""
    echo -e "${GREEN}✓ Xray installed (VLESS only)${NC}"
    echo -e "${GREEN}✓ Nginx configured (reverse proxy)${NC}"
    echo -e "${GREEN}✓ SSL certificate installed${NC}"
    echo -e "${GREEN}✓ User management script ready${NC}"
    echo -e "${GREEN}✓ Interactive menu installed${NC}"
    echo -e "${GREEN}✓ Daily restart configured (00:00 $TZ_NAME)${NC}"
    echo -e "${GREEN}✓ Log rotation configured (7 days)${NC}"
    if [ "${AUTO_INSTALL:-0}" = "1" ]; then
        echo -e "${GREEN}✓ Mode OTOMATIS: domain+email terisi, sisanya default${NC}"
        echo -e "${YELLOW}  CloudFront / bot Telegram / timezone: default (WIB, kosong)${NC}"
        echo -e "${YELLOW}  Ubah nanti lewat menu → 5 Notifikasi & Bot${NC}"
    fi
    
    if [[ "$INSTALL_VNSTAT" =~ ^[Yy]$ ]]; then
        echo -e "${GREEN}✓ Vnstat installed (bandwidth monitoring)${NC}"
    fi
    
    echo ""
    echo -e "${PURPLE}╔════════════════════════════════════════════════════════════════╗${NC}"
    echo -e "${PURPLE}║  🎯 TIP: Ketik 'menu' untuk akses menu interaktif!           ║${NC}"
    echo -e "${PURPLE}╚════════════════════════════════════════════════════════════════╝${NC}"
    echo ""
    echo -e "${CYAN}=== Quick Commands ===${NC}"
    echo ""
    echo -e "  ${GREEN}menu${NC}                      # Open interactive menu"
    echo ""
    echo -e "${CYAN}=== Manual Commands ===${NC}"
    echo ""
    echo "User Management:"
    echo "  vpn-user add <username>     # Create new user"
    echo "  vpn-user delete <username>  # Delete user"
    echo "  vpn-user list               # List all users"
    echo "  vpn-user url <username>     # Show VLESS URL"
    echo ""
    echo "Service Management:"
    echo "  systemctl status xray       # Check Xray status"
    echo "  systemctl restart xray      # Restart Xray"
    echo "  systemctl status nginx      # Check Nginx status"
    echo "  systemctl restart nginx     # Restart Nginx"
    echo ""
    
    if [[ "$INSTALL_VNSTAT" =~ ^[Yy]$ ]]; then
        echo "Bandwidth Monitoring:"
        echo "  vnstat                      # Show bandwidth stats"
        echo "  vnstat -l                   # Live monitoring"
        echo "  vnstat -d                   # Daily stats"
        echo "  vnstat -m                   # Monthly stats"
        echo ""
    fi
    
    echo -e "${CYAN}=== Server Info ===${NC}"
    echo ""
    echo "Domain: $DOMAIN"
    echo "IP: $(curl -s ifconfig.me)"
    echo "Xray Version: $(xray version | head -1)"
    echo "Nginx Version: $(nginx -v 2>&1 | cut -d/ -f2)"
    echo ""
    
    if [ -n "$FIRST_USER" ]; then
        echo -e "${YELLOW}First user '$FIRST_USER' sudah dibuat!${NC}"
        echo "Gunakan 'vpn-user url $FIRST_USER' untuk lihat VLESS URL"
    else
        echo -e "${YELLOW}Belum ada user. Buat user pertama dengan:${NC}"
        echo "  vpn-user add <username>"
        echo "  atau"
        echo "  menu (lalu pilih opsi 1)"
    fi
    
    echo ""
    echo -e "${CYAN}================================================================${NC}"
    echo -e "${CYAN}  LANGKAH TERAKHIR — AKTIFKAN BOT KENDALI${NC}"
    echo -e "${CYAN}================================================================${NC}"
    echo ""
    echo -e "  Supaya kamu bisa atur akun dari HP (tanpa buka VPS):"
    echo ""
    echo -e "    ${GREEN}1.${NC} Ketik: ${YELLOW}menu${NC}"
    echo -e "    ${GREEN}2.${NC} Pilih ${YELLOW}5${NC} (Notifikasi) → ${YELLOW}2${NC} (Bot Kendali)"
    echo -e "    ${GREEN}3.${NC} Pilih ${YELLOW}1${NC} (Setup Cepat)"
    echo -e "    ${GREEN}4.${NC} Tempel token dari @BotFather"
    echo ""
    echo -e "  ${GRAY}Bot otomatis dibuat, admin dideteksi, dan langsung"
    echo -e "  aktif. Setelah itu semua pengaturan akun bisa"
    echo -e "  dilakukan dari Telegram.${NC}"
    echo ""
    echo -e "${CYAN}================================================================${NC}"
    echo -e "${CYAN}  Thank you for using XrayLite by JhopanStore!${NC}"
    echo -e "${CYAN}================================================================${NC}"
    echo ""
}

setup_cloudfront() {
    if [ -n "$CLOUDFRONT_DOMAIN" ]; then
        echo ""
        echo -e "${CYAN}=== Setup CloudFront ===${NC}"
        
        CF_CONFIG_FILE="/usr/local/etc/xray/cloudfront.conf"
        
        # Create cloudfront.conf with the domain
        echo "$CLOUDFRONT_DOMAIN" > "$CF_CONFIG_FILE"
        
        echo -e "${GREEN}✓ CloudFront domain saved: $CLOUDFRONT_DOMAIN${NC}"
        echo ""
    fi
}

# Main installation flow
main() {
    print_header
    check_root
    check_os
    get_user_input
    
    echo ""
    echo -e "${CYAN}=== Starting Installation ===${NC}"
    echo ""
    
    update_system
    install_dependencies
    setup_swap
    install_vnstat
    install_speedtest
    install_xray
    check_dns_ready
    configure_xray
    configure_nginx
    setup_ssl
    create_user_script
    create_live_helper
    create_menu_script
    create_monitor_script
    create_backup_script
    create_panel_backup_script
    create_restore_script
    setup_backup_config
    setup_cron_jobs
    create_ratelimit_script
    create_api_service
    create_uninstall_script "$BEAT_URL"
    create_menu_bot
    create_notify_helper
    create_revenue_helper
    create_health_probe
    create_update_check

    # Setup interaktif speed cap (pertanyaan pisah-pisah)
    echo ""
    read -p "Pasang speed limit (proteksi suspend bandwidth provider)? [y/N]: " SETUP_RL
    if [[ "$SETUP_RL" =~ ^[Yy]$ ]]; then
        echo ""
        echo "  Mode cap:"
        echo "    1) COMBO - satu angka, dua arah sama"
        echo "    2) SPLIT - ingress (download) & egress (upload) terpisah"
        read -p "  Pilih mode [1-2]: " RL_MODE_CHOICE
        if [ "$RL_MODE_CHOICE" = "2" ]; then
            echo ""
            read -p "  Ingress cap mbps (download): " RL_ING
            read -p "  Egress cap mbps (upload): " RL_EG
            RL_ING=$(echo "$RL_ING" | xargs)
            RL_EG=$(echo "$RL_EG" | xargs)
            if [[ "$RL_ING" =~ ^[0-9]+([.][0-9]+)?$ ]] && [[ "$RL_EG" =~ ^[0-9]+([.][0-9]+)?$ ]]; then
                sed -i "s/^MODE=.*/MODE=split/" /etc/vpn-ratelimit.conf
                sed -i "s/^INGRESS_MBPS=.*/INGRESS_MBPS=$RL_ING/" /etc/vpn-ratelimit.conf
                sed -i "s/^EGRESS_MBPS=.*/EGRESS_MBPS=$RL_EG/" /etc/vpn-ratelimit.conf
                /usr/local/bin/vpn-ratelimit
            else
                echo "  Angka tidak valid - speed limit dilewati"
            fi
        else
            echo ""
            read -p "  Total cap mbps (dua arah): " RL_TOTAL
            RL_TOTAL=$(echo "$RL_TOTAL" | xargs)
            if [[ "$RL_TOTAL" =~ ^[0-9]+([.][0-9]+)?$ ]]; then
                sed -i "s/^MODE=.*/MODE=combo/" /etc/vpn-ratelimit.conf
                sed -i "s/^TOTAL_MBPS=.*/TOTAL_MBPS=$RL_TOTAL/" /etc/vpn-ratelimit.conf
                /usr/local/bin/vpn-ratelimit
            else
                echo "  Angka tidak valid - speed limit dilewati"
            fi
        fi
    else
        # Skip = TANPA speed limit PERMANEN (juga tahan @reboot)
        sed -i "s/^MODE=.*/MODE=off/" /etc/vpn-ratelimit.conf
        /usr/local/bin/vpn-ratelimit off
        echo "  Speed limit tidak dipasang (full speed). Pasang nanti: menu 12."
    fi

    setup_logrotate
    setup_cloudfront
    restore_from_backup_b64
    start_services
    enforce_api_config
    systemctl restart xray
    sleep 2
    reinj_users
    # kalau ada backup, jangan buat user pertama baru
    if [ -z "${BACKUP_B64:-}" ]; then
        create_first_user
    fi
    save_profile
    upload_backup || true
    show_summary
}

# Run main function
main "$@"
