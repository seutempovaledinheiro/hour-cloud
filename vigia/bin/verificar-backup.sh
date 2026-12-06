#!/usr/bin/env bash
# Verifica o backup mais recente: idade, somas SHA-256, tamanho face ao anterior,
# e (se RCLONE_DESTINO) que a cópia remota bate certo com a local.
# Em sucesso grava o carimbo em $VIGIA_ESTADO/ultimo_backup_verificado (lido pelo saude.sh).
. "$(dirname "$(readlink -f "$0")")/../lib/comum.sh"

BACKUP_DIR="${BACKUP_DIR:-/var/backups/hour}"
mapfile -t dirs < <(find "$BACKUP_DIR" -mindepth 1 -maxdepth 1 -type d -name '20*Z' 2>/dev/null | sort)
falhar() { registrar CRITICO backup_verificado "$1"; ping_batimento "${HC_VERIFICA_URL:-}" /fail; exit 2; }

(( ${#dirs[@]} > 0 )) || falhar "nenhum backup encontrado em $BACKUP_DIR"
ultimo="${dirs[-1]}"
nome=$(basename "$ultimo")

idade=$(( $(date +%s) - $(stat -c %Y "$ultimo") ))
(( idade <= ${BACKUP_MAX_IDADE_H:-26} * 3600 )) || falhar "backup mais recente ($nome) tem $((idade/3600))h"

[[ -s "$ultimo/SHA256SUMS" ]] || falhar "$nome sem SHA256SUMS"
( cd "$ultimo" && sha256sum --quiet -c SHA256SUMS ) >>"$VIGIA_LOG" 2>&1 || falhar "$nome: soma SHA-256 não bate"

tam=$(du -sb "$ultimo" | cut -f1)
if (( ${#dirs[@]} > 1 )); then
  tam_ant=$(du -sb "${dirs[-2]}" | cut -f1)
  if (( tam_ant > 0 && tam * 100 / tam_ant < ${BACKUP_ENCOLHER_PCT:-50} )); then
    registrar ALERTA backup_tamanho "$nome tem $tam bytes, anterior tinha $tam_ant (encolheu demais)"
  else
    registrar OK backup_tamanho "$tam bytes"
  fi
fi

if [[ -n "${RCLONE_DESTINO:-}" ]]; then
  rclone check "$ultimo" "$RCLONE_DESTINO/$nome" --one-way >>"$VIGIA_LOG" 2>&1 || falhar "$nome: cópia remota ausente ou diferente"
fi

date +%s -r "$ultimo" > "$VIGIA_ESTADO/ultimo_backup_verificado"
registrar OK backup_verificado "$nome íntegro ($tam bytes)"
ping_batimento "${HC_VERIFICA_URL:-}"
