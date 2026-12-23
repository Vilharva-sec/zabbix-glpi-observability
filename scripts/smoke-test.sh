#!/usr/bin/env bash
# ==============================================================================
# Smoke test end-to-end para zabbix-glpi-observability
# Valida Compose, healthchecks, isolamento backend_net, HTTP, porta 8086 fechada,
# API Zabbix 7.0, Grafana (plugin + datasource + dashboard), GLPI cron/timezones
# e perfis opcionais (demo e proxy) quando estiverem ativos.
# Uso: ./scripts/smoke-test.sh [arquivo_env] [projeto_compose]
# ==============================================================================
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=scripts/lib/common.sh
. "${SCRIPT_DIR}/lib/common.sh"

ENV_FILE="${1:-.env}"
PROJECT="${2:-}"

load_env_file "$ENV_FILE"

GLPI_PORT="${GLPI_PORT:-8080}"
ZABBIX_WEB_PORT="${ZABBIX_WEB_PORT:-8082}"
GRAFANA_PORT="${GRAFANA_PORT:-3000}"
SCRUTINY_PORT="${SCRUTINY_PORT:-8081}"
MAILPIT_PORT="${MAILPIT_PORT:-8025}"
PROXY_HTTPS_PORT="${PROXY_HTTPS_PORT:-443}"
GF_SECURITY_ADMIN_USER="${GF_SECURITY_ADMIN_USER:-admin}"

COMPOSE=(docker compose --env-file "$ENV_FILE")
if [ -n "$PROJECT" ]; then
    COMPOSE+=(-p "$PROJECT")
fi
PROJECT_NAME="${PROJECT:-zabbix-glpi-observability}"

log_step "1. Validando docker-compose.yml..."
"${COMPOSE[@]}" config --quiet
log_ok "Sintaxe e variaveis obrigatorias validas."

log_step "2. Verificando saude de todos os servicos principais..."
for svc in banco-glpi banco-zabbix glpi zabbix-server zabbix-web grafana scrutiny; do
    cid="$("${COMPOSE[@]}" ps -q "$svc")"
    if [ -z "$cid" ]; then
        log_err "Servico '${svc}' nao esta rodando."
        exit 1
    fi
    status="$(docker inspect --format '{{.State.Health.Status}}' "$cid")"
    if [ "$status" != "healthy" ]; then
        log_err "Servico '${svc}' nao esta healthy (atual: ${status})."
        exit 1
    fi
    log_ok "${svc}: ${status}"
done

log_step "3. Verificando segmentacao e isolamento da rede backend_net (internal: true)..."
backend_internal="$(docker network inspect --format '{{.Internal}}' "${PROJECT_NAME}_backend_net")"
if [ "$backend_internal" != "true" ]; then
    log_err "Rede '${PROJECT_NAME}_backend_net' nao esta configurada como internal=true!"
    exit 1
fi
for db in banco-glpi banco-zabbix; do
    db_cid="$("${COMPOSE[@]}" ps -q "$db")"
    db_nets="$(docker inspect --format '{{range $k,$v := .NetworkSettings.Networks}}{{$k}} {{end}}' "$db_cid")"
    if grep -q "frontend_net" <<< "$db_nets"; then
        log_err "Banco '${db}' nao deveria estar conectado a frontend_net (${db_nets})!"
        exit 1
    fi
done
log_ok "${PROJECT_NAME}_backend_net internal=true e bancos isolados."

log_step "4. Validando endpoints HTTP em 127.0.0.1..."
curl -fsS -o /dev/null "http://127.0.0.1:${GLPI_PORT}/"
log_ok "GLPI (http://127.0.0.1:${GLPI_PORT})"
curl -fsS -o /dev/null "http://127.0.0.1:${ZABBIX_WEB_PORT}/"
log_ok "Zabbix Web (http://127.0.0.1:${ZABBIX_WEB_PORT})"
curl -fsS -o /dev/null "http://127.0.0.1:${GRAFANA_PORT}/api/health"
log_ok "Grafana (http://127.0.0.1:${GRAFANA_PORT})"
curl -fsS -o /dev/null "http://127.0.0.1:${SCRUTINY_PORT}/api/health"
log_ok "Scrutiny (http://127.0.0.1:${SCRUTINY_PORT})"

log_step "5. Garantindo que InfluxDB (8086) nao esta exposto no host..."
if curl -fsS --max-time 3 "http://127.0.0.1:8086/health" >/dev/null 2>&1; then
    log_err "Porta 8086 esta acessivel no host!"
    exit 1
fi
log_ok "Porta 8086 fechada no host."

log_step "6. Validando API JSON-RPC do Zabbix 7.0..."
zbx_ver="$(curl -fsS -X POST "http://127.0.0.1:${ZABBIX_WEB_PORT}/api_jsonrpc.php" \
    -H "Content-Type: application/json-rpc" \
    -d '{"jsonrpc":"2.0","method":"apiinfo.version","params":[],"id":1}')"
grep -q '"result":"7.0.' <<< "$zbx_ver"
log_ok "apiinfo.version: ${zbx_ver}"

log_step "7. Validando plugin, datasource e dashboard provisionado no Grafana..."
plugin_resp="$(curl -fsS -u "${GF_SECURITY_ADMIN_USER}:${GF_SECURITY_ADMIN_PASSWORD}" \
    "http://127.0.0.1:${GRAFANA_PORT}/api/plugins/alexanderzobnin-zabbix-app/settings")"
grep -q '"enabled":true' <<< "$plugin_resp"
log_ok "Plugin alexanderzobnin-zabbix-app habilitado."

ds_health="$(curl -fsS -u "${GF_SECURITY_ADMIN_USER}:${GF_SECURITY_ADMIN_PASSWORD}" \
    "http://127.0.0.1:${GRAFANA_PORT}/api/datasources/uid/zabbix-observability/health")"
grep -q '"status":"OK"' <<< "$ds_health"
log_ok "Datasource Zabbix health: ${ds_health}"

dash_resp="$(curl -fsS -u "${GF_SECURITY_ADMIN_USER}:${GF_SECURITY_ADMIN_PASSWORD}" \
    "http://127.0.0.1:${GRAFANA_PORT}/api/dashboards/uid/zabbix-stack-overview")"
grep -q '"uid":"zabbix-stack-overview"' <<< "$dash_resp"
log_ok "Dashboard provisionado (zabbix-stack-overview) carregado."

log_step "8. Validando cron do GLPI e suporte a timezone no MariaDB..."
glpi_logs="$("${COMPOSE[@]}" logs --no-color glpi)"
grep -q "GLPI Cron" <<< "$glpi_logs"
log_ok "GLPI Cron scheduler ativo."
tz_check="$("${COMPOSE[@]}" exec -T glpi php bin/console system:check_requirements 2>&1 || true)"
tz_line="$(grep -i "timezone" <<< "$tz_check" || true)"
[ -n "$tz_line" ] && printf '    %s\n' "$tz_line"

# Verificacao opcional do profile "demo" caso esteja ativo
agent_cid="$("${COMPOSE[@]}" ps -q zabbix-agent2 2>/dev/null || true)"
mailpit_cid="$("${COMPOSE[@]}" ps -q mailpit 2>/dev/null || true)"
if [ -n "$agent_cid" ] || [ -n "$mailpit_cid" ]; then
    log_step "9. Validando servicos do profile 'demo'..."
    if [ -n "$agent_cid" ]; then
        agent_status="$(docker inspect --format '{{.State.Health.Status}}' "$agent_cid")"
        [ "$agent_status" = "healthy" ] || { log_err "zabbix-agent2: ${agent_status}"; exit 1; }
        log_ok "zabbix-agent2: ${agent_status}"
    fi
    if [ -n "$mailpit_cid" ]; then
        mailpit_status="$(docker inspect --format '{{.State.Health.Status}}' "$mailpit_cid")"
        [ "$mailpit_status" = "healthy" ] || { log_err "mailpit: ${mailpit_status}"; exit 1; }
        curl -fsS -o /dev/null "http://127.0.0.1:${MAILPIT_PORT}/readyz"
        log_ok "mailpit: ${mailpit_status} (http://127.0.0.1:${MAILPIT_PORT})"
    fi
fi

# Verificacao opcional do profile "proxy" (Caddy TLS local + headers) caso esteja ativo
caddy_cid="$("${COMPOSE[@]}" ps -q caddy 2>/dev/null || true)"
if [ -n "$caddy_cid" ]; then
    log_step "10. Validando profile 'proxy' (Caddy TLS local + headers de seguranca)..."
    caddy_status="$(docker inspect --format '{{.State.Health.Status}}' "$caddy_cid")"
    [ "$caddy_status" = "healthy" ] || { log_err "caddy: ${caddy_status}"; exit 1; }
    proxy_headers="$(curl -fsSkI --resolve "grafana.localhost:${PROXY_HTTPS_PORT}:127.0.0.1" \
        "https://grafana.localhost:${PROXY_HTTPS_PORT}/api/health")"
    grep -qi "Strict-Transport-Security:" <<< "$proxy_headers"
    grep -qi "X-Content-Type-Options: nosniff" <<< "$proxy_headers"
    grep -qi "X-Frame-Options: SAMEORIGIN" <<< "$proxy_headers"
    log_ok "Caddy HTTPS (:${PROXY_HTTPS_PORT}) e headers de seguranca verificados."
fi

log_step "Smoke test concluido com sucesso!"
