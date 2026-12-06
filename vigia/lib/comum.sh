#!/usr/bin/env bash
# Funções partilhadas pelos scripts do vigia. Carregar com: . "$(dirname "$0")/../lib/comum.sh"
set -euo pipefail

# Ordem: autodescoberta -> ajustes manuais -> segredos (o último ganha).
VIGIA_AUTO_CONF="${VIGIA_AUTO_CONF:-/etc/hour-vigia/vigia.auto.env}"
VIGIA_CONF="${VIGIA_CONF:-/etc/hour-vigia/vigia.env}"
VIGIA_SEGREDOS="${VIGIA_SEGREDOS:-/etc/hour-vigia/vigia.segredos.env}"
for _f in "$VIGIA_AUTO_CONF" "$VIGIA_CONF" "$VIGIA_SEGREDOS"; do
  # shellcheck disable=SC1090
  [[ -r "$_f" ]] && . "$_f"
done
unset _f

VIGIA_ESTADO="${VIGIA_ESTADO:-/var/lib/hour-vigia}"
VIGIA_LOG="${VIGIA_LOG:-/var/log/hour-vigia/vigia.log}"
VIGIA_HOST="${VIGIA_HOST:-$(hostname -s 2>/dev/null || echo vps)}"
mkdir -p "$VIGIA_ESTADO" "$(dirname "$VIGIA_LOG")"

# Contadores do ciclo atual
VIGIA_N_CRIT=0
VIGIA_N_ALERTA=0
VIGIA_N_OK=0

log() { printf '%s %s\n' "$(date -u +%FT%TZ)" "$*" >>"$VIGIA_LOG"; }

# enviar_alerta "texto": Telegram e/ou webhook. Nunca falha o script.
enviar_alerta() {
  local texto="[$VIGIA_HOST] $1"
  local enviado=0
  if [[ "${VIGIA_SEM_ENVIO:-0}" == "1" ]]; then
    printf 'ENVIO(simulado): %s\n' "$texto"; return 0
  fi
  if [[ -n "${TELEGRAM_BOT_TOKEN:-}" && -n "${TELEGRAM_CHAT_ID:-}" ]]; then
    curl -fsS -m 15 -o /dev/null \
      --data-urlencode "chat_id=${TELEGRAM_CHAT_ID}" \
      --data-urlencode "text=${texto}" \
      "https://api.telegram.org/bot${TELEGRAM_BOT_TOKEN}/sendMessage" && enviado=1 || log "falha ao enviar Telegram"
  fi
  if [[ -n "${ALERTA_WEBHOOK_URL:-}" ]]; then
    jq -n --arg t "$texto" '{text:$t}' | curl -fsS -m 15 -o /dev/null \
      -H 'Content-Type: application/json' --data-binary @- "$ALERTA_WEBHOOK_URL" && enviado=1 || log "falha ao enviar webhook"
  fi
  [[ $enviado == 1 ]] || log "ALERTA NÃO ENVIADO (sem canal configurado): $texto"
}

# registrar NIVEL CHAVE MENSAGEM
#   NIVEL: OK | ALERTA | CRITICO
# Só envia alerta quando o estado de CHAVE muda, ou a cada VIGIA_LEMBRETE_H horas se continuar mau.
registrar() {
  local nivel="$1" chave="$2" msg="$3"
  local f="$VIGIA_ESTADO/estado.${chave//[^a-zA-Z0-9_.-]/_}"
  local anterior="OK" desde=0 agora
  agora=$(date +%s)
  if [[ -f "$f" ]]; then read -r anterior desde <"$f" || true; fi
  printf '%-7s %-22s %s\n' "$nivel" "$chave" "$msg"
  log "$nivel $chave $msg"
  case "$nivel" in
    CRITICO) VIGIA_N_CRIT=$((VIGIA_N_CRIT+1));;
    ALERTA)  VIGIA_N_ALERTA=$((VIGIA_N_ALERTA+1));;
    *)       VIGIA_N_OK=$((VIGIA_N_OK+1));;
  esac
  local lembrete=$(( ${VIGIA_LEMBRETE_H:-6} * 3600 ))
  if [[ "$nivel" != "$anterior" ]]; then
    if [[ "$nivel" == "OK" ]]; then
      enviar_alerta "RESOLVIDO $chave: $msg"
    else
      enviar_alerta "$nivel $chave: $msg"
    fi
    printf '%s %s\n' "$nivel" "$agora" >"$f"
  elif [[ "$nivel" != "OK" && $((agora - desde)) -ge $lembrete ]]; then
    enviar_alerta "AINDA $nivel $chave: $msg"
    printf '%s %s\n' "$nivel" "$agora" >"$f"
  fi
}

# ping de "estou vivo" para um serviço externo (healthchecks.io ou similar)
ping_batimento() {
  local url="${1:-}" sufixo="${2:-}"
  [[ -n "$url" ]] || return 0
  curl -fsS -m 10 -o /dev/null "${url}${sufixo}" || log "falha no batimento $url"
}

tem() { command -v "$1" >/dev/null 2>&1; }
