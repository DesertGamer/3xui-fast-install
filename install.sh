#!/usr/bin/env bash
# =============================================================================
# install.sh — запускает установку прямо на сервере без deploy.sh
#
# Использование на VPS:
#   DOMAIN=vpn.example.com bash install.sh
#   VLESS_PORT=8443 HY2_PORT=63001 DOMAIN=vpn.example.com bash install.sh
#
# Cloudflare (опционально) — домен создаётся автоматически по локации сервера:
#   CF_API_TOKEN=xxx CF_ZONE_ID=xxx bash install.sh
#   Если DOMAIN не задан, генерируется <локация>-<rand>.<зона> и создаётся A-запись.
# =============================================================================
set -euo pipefail

SCRIPT_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
STEPS_DIR="$SCRIPT_ROOT/steps"

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[0;33m'
CYAN='\033[0;36m'
NC='\033[0m'

info()    { echo -e "${CYAN}[INFO]${NC}  $*"; }
success() { echo -e "${GREEN}[OK]${NC}    $*"; }
warn()    { echo -e "${YELLOW}[WARN]${NC}  $*" >&2; }
die()     { echo -e "${RED}[ERROR]${NC} $*" >&2; exit 1; }

# shellcheck source=scripts/cloudflare.sh
source "$SCRIPT_ROOT/scripts/cloudflare.sh"

[[ $EUID -ne 0 ]] && die "Запустите скрипт от root: sudo bash install.sh"
[[ -d "$STEPS_DIR" ]] || die "Папка steps не найдена рядом с install.sh."
[[ -f "$STEPS_DIR/setup.sh" ]] || die "Файл steps/setup.sh не найден."

# ─── IP сервера — нужен для геолокации и A-записи Cloudflare ──────────────────
SERVER_IP="${SERVER_IP:-$(curl -fsSL --connect-timeout 5 --max-time 8 https://api.ipify.org 2>/dev/null || true)}"

# ─── Домен ────────────────────────────────────────────────────────────────────
# Если DOMAIN не задан, но есть Cloudflare-креды — генерируем поддомен
# вида <локация>-<rand>.<зона> автоматически и создаём A-запись → IP сервера.
if [[ -z "${DOMAIN:-}" ]]; then
    if [[ -n "${CF_API_TOKEN:-}" && -n "${CF_ZONE_ID:-}" ]]; then
        [[ -z "$SERVER_IP" ]] && die "Не удалось определить внешний IP сервера (задайте SERVER_IP=...)."
        info "DOMAIN не задан — генерирую поддомен в Cloudflare по локации сервера..."
        DOMAIN=$(cf_gen_domain "$SERVER_IP")
        success "Сгенерирован домен: ${DOMAIN}"
    else
        read -rp "Введите домен (например vpn.example.com): " DOMAIN
        [[ -z "$DOMAIN" ]] && die "Домен не может быть пустым."
    fi
fi
export DOMAIN

# ─── Cloudflare A-запись (опционально) ────────────────────────────────────────
if [[ -n "${CF_API_TOKEN:-}" && -n "${CF_ZONE_ID:-}" ]]; then
    [[ -z "$SERVER_IP" ]] && die "Не удалось определить внешний IP сервера (задайте SERVER_IP=...)."
    cf_setup_dns "$DOMAIN" "$SERVER_IP"
fi

chmod +x "$STEPS_DIR"/*.sh

if bash "$STEPS_DIR/setup.sh"; then
    true
else
    die "Установка не завершена. Лог: /root/3xui-install-full.log"
fi
