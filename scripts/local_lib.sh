#!/usr/bin/env bash
# Общие функции для локальных скриптов deploy/backup/restore.

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
CYAN='\033[0;36m'
NC='\033[0m'

info()    { echo -e "${CYAN}[INFO]${NC}  $*"; }
success() { echo -e "${GREEN}[OK]${NC}    $*"; }
warn()    { echo -e "${YELLOW}[WARN]${NC}  $*"; }
die()     { echo -e "${RED}[ERROR]${NC} $*" >&2; exit 1; }

shell_quote() {
    printf '%q' "$1"
}

init_ssh_options() {
    SSH_PORT="${SSH_PORT:-22}"
    SSH_USER="${SSH_USER:-root}"
    _KNOWN_HOSTS="${HOME}/.ssh/known_hosts"
    _SSH_SOCKET="${TMPDIR:-/tmp}/ssh-ctl-$$-${SSH_USER}.sock"

    SSH_OPTS=(
        -o StrictHostKeyChecking=accept-new
        -o UserKnownHostsFile="$_KNOWN_HOSTS"
        -o ConnectTimeout="${SSH_CONNECT_TIMEOUT:-10}"
        -o ControlMaster=auto
        -o ControlPath="$_SSH_SOCKET"
        -o ControlPersist=180
        -p "$SSH_PORT"
        ${SSH_EXTRA[@]+"${SSH_EXTRA[@]}"}
    )
    SCP_OPTS=(
        -o StrictHostKeyChecking=accept-new
        -o UserKnownHostsFile="$_KNOWN_HOSTS"
        -o ConnectTimeout="${SSH_CONNECT_TIMEOUT:-10}"
        -o ControlMaster=auto
        -o ControlPath="$_SSH_SOCKET"
        -o ControlPersist=180
        -P "$SSH_PORT"
        ${SSH_EXTRA[@]+"${SSH_EXTRA[@]}"}
    )
}

# ssh_detect_country_code — определяет ISO-2 код страны ЗАПРОСОМ С САМОГО СЕРВЕРА.
# Логика-определитель (несколько источников + fallback) дублирует detect_country_code
# из steps/_lib.sh — здесь она отправляется в `bash -s` на сервер по SSH, т.к. на
# этом этапе steps/ ещё не скопированы. Печатает код в верхнем регистре или пусто.
# Требует уже поднятого SSH-коннекта (SSH_OPTS/SSH_USER заданы, сервер доступен).
ssh_detect_country_code() {
    local remote_script code
    # Тело в одинарных кавычках heredoc → на сервер уходит дословно, без локальной
    # интерполяции. Вне $(...) вложенных heredoc'ов нет — парсится надёжно.
    remote_script=$(cat <<'REMOTE_CC'
command_exists(){ command -v "$1" >/dev/null 2>&1; }
http_get() {
    local url="$1"
    if command_exists curl; then
        curl -fsSL --connect-timeout 4 --max-time 7 "$url" 2>/dev/null || true
    elif command_exists wget; then
        wget -qO- --timeout=7 "$url" 2>/dev/null || true
    fi
}
resp=""; code=""
for attempt in 1 2; do
    for entry in \
        "json:https://ip-api.com/json/?fields=countryCode" \
        "plain:https://ipinfo.io/country" \
        "json:https://api.country.is/" \
        "plain:https://ifconfig.co/country-iso"
    do
        kind="${entry%%:*}"
        url="${entry#*:}"
        resp=$(http_get "$url")
        [ -z "$resp" ] && continue
        if [ "$kind" = "json" ]; then
            code=$(printf '%s' "$resp" | grep -oE '"country(Code)?":"[A-Za-z]{2}"' | grep -oE '[A-Za-z]{2}"' | tr -d '"' | head -n1)
        else
            code=$(printf '%s' "$resp" | head -n1 | tr -d '[:space:]')
            printf '%s' "$code" | grep -qE '^[A-Za-z]{2}$' || code=""
        fi
        code=$(printf '%s' "$code" | tr '[:lower:]' '[:upper:]')
        if printf '%s' "$code" | grep -qE '^[A-Z]{2}$'; then
            printf '%s' "$code"
            exit 0
        fi
    done
    sleep 1
done
exit 0
REMOTE_CC
)
    code=$(ssh "${SSH_OPTS[@]}" "${SSH_USER}@${SERVER_IP}" 'bash -s' <<<"$remote_script" 2>/dev/null || true)
    printf '%s' "$code" | tr -d '[:space:]'
}
