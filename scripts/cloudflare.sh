#!/usr/bin/env bash
# =============================================================================
# cloudflare.sh — создаёт/обновляет A-запись домена в Cloudflare и ждёт
# пока DNS резолвится на нужный IP.
#
# Использование (вызывается из deploy.sh):
#   CF_API_TOKEN=xxx CF_ZONE_ID=xxx cf_setup_dns "$DOMAIN" "$SERVER_IP"
# =============================================================================

# cf_country_code <ip> — определяет ISO-2 код страны сервера по IP (ip-api.com, без ключа).
# Печатает двухбуквенный код в нижнем регистре или пустую строку при ошибке.
cf_country_code() {
    local ip="$1" json code
    json=$(curl -fsSL --connect-timeout 5 --max-time 8 \
        "http://ip-api.com/json/${ip}?fields=countryCode" 2>/dev/null || true)
    code=$(printf '%s' "$json" | grep -oE '"countryCode":"[A-Z]{2}"' | grep -oE '[A-Z]{2}' || true)
    printf '%s' "$code" | tr '[:upper:]' '[:lower:]'
}

# cf_zone_name — возвращает имя зоны (например desertgamer.me) по CF_ZONE_ID.
# Требует: CF_API_TOKEN, CF_ZONE_ID в окружении.
cf_zone_name() {
    [[ -z "${CF_API_TOKEN:-}" ]] && die "CF_API_TOKEN не задан."
    [[ -z "${CF_ZONE_ID:-}"   ]] && die "CF_ZONE_ID не задан."

    local name
    name=$(curl -fsSL --connect-timeout 10 --max-time 15 \
        -H "Authorization: Bearer ${CF_API_TOKEN}" -H "Content-Type: application/json" \
        "https://api.cloudflare.com/client/v4/zones/${CF_ZONE_ID}" \
        | grep -o '"name":"[^"]*"' | head -1 | grep -o '"[^"]*"$' | tr -d '"' || true)

    [[ -z "$name" ]] && die "Cloudflare: не удалось получить имя зоны (проверьте CF_ZONE_ID/CF_API_TOKEN)."
    printf '%s' "$name"
}

# cf_gen_domain <ip> [cc] — генерирует домен вида <cc>-<rand>.<zone> по локации сервера.
# Если <cc> передан (например определён по SSH с самого сервера) — используем его как есть,
# иначе определяем страну локально по IP. Печатает домен в stdout (лог — в stderr).
cf_gen_domain() {
    local ip="$1" cc="${2:-}" zone rand
    zone=$(cf_zone_name)

    # cc может прийти готовым (SSH-определение); нормализуем в нижний регистр.
    cc=$(printf '%s' "$cc" | tr '[:upper:]' '[:lower:]')
    [[ "$cc" =~ ^[a-z]{2}$ ]] || cc=$(cf_country_code "$ip")
    [[ -z "$cc" ]] && cc="vpn"

    # 4 hex-символа из /dev/urandom — шанс коллизии в зоне ничтожен.
    rand=$(head -c2 /dev/urandom | od -An -tx1 | tr -d ' \n')
    printf '%s' "${cc}-${rand}.${zone}"
}

# cf_upsert_dns <domain> <ip> — создаёт или обновляет A-запись через Cloudflare API.
# Требует: CF_API_TOKEN, CF_ZONE_ID в окружении.
cf_upsert_dns() {
    local domain="$1" ip="$2"

    [[ -z "${CF_API_TOKEN:-}" ]] && die "CF_API_TOKEN не задан."
    [[ -z "${CF_ZONE_ID:-}"   ]] && die "CF_ZONE_ID не задан."

    local api="https://api.cloudflare.com/client/v4/zones/${CF_ZONE_ID}/dns_records"
    local auth_header="Authorization: Bearer ${CF_API_TOKEN}"

    # Ищем существующую A-запись для домена
    local existing_id
    existing_id=$(curl -fsSL --connect-timeout 10 --max-time 15 \
        -H "$auth_header" -H "Content-Type: application/json" \
        "${api}?type=A&name=${domain}" \
        | grep -o '"id":"[^"]*"' | head -1 | grep -o '"[^"]*"$' | tr -d '"' || true)

    if [[ -n "$existing_id" ]]; then
        info "Cloudflare: обновляю A-запись ${domain} → ${ip} (id: ${existing_id})"
        curl -fsSL --connect-timeout 10 --max-time 15 \
            -X PUT -H "$auth_header" -H "Content-Type: application/json" \
            --data "{\"type\":\"A\",\"name\":\"${domain}\",\"content\":\"${ip}\",\"ttl\":60,\"proxied\":false}" \
            "${api}/${existing_id}" >/dev/null \
            || die "Cloudflare: не удалось обновить A-запись."
    else
        info "Cloudflare: создаю A-запись ${domain} → ${ip}"
        curl -fsSL --connect-timeout 10 --max-time 15 \
            -X POST -H "$auth_header" -H "Content-Type: application/json" \
            --data "{\"type\":\"A\",\"name\":\"${domain}\",\"content\":\"${ip}\",\"ttl\":60,\"proxied\":false}" \
            "$api" >/dev/null \
            || die "Cloudflare: не удалось создать A-запись."
    fi

    success "Cloudflare: A-запись ${domain} → ${ip} установлена."
}

# cf_wait_dns <domain> <ip> — ждёт пока публичные резолверы вернут нужный IP.
# Опрашивает 1.1.1.1 и 8.8.8.8 каждые 5 секунд, таймаут 3 минуты.
cf_wait_dns() {
    local domain="$1" ip="$2"
    local waited=0 max=180 step=5 resolved

    info "Cloudflare: жду пока ${domain} резолвится в ${ip}..."
    while (( waited < max )); do
        resolved=$(dig +short A "$domain" @1.1.1.1 +time=3 +tries=1 2>/dev/null | grep -F "$ip" || true)
        if [[ -n "$resolved" ]]; then
            success "Cloudflare: ${domain} резолвится в ${ip} (через ${waited}с)."
            return 0
        fi
        sleep "$step"
        (( waited += step ))
        info "Cloudflare: ещё не резолвится, жду... (${waited}/${max}с)"
    done

    warn "Cloudflare: ${domain} не резолвится в ${ip} за ${max}с — продолжаю деплой, Caddy будет ждать сам."
}

# cf_setup_dns <domain> <ip> — точка входа: upsert + wait.
cf_setup_dns() {
    local domain="$1" ip="$2"
    cf_upsert_dns "$domain" "$ip"
    cf_wait_dns   "$domain" "$ip"
}
