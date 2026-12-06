#!/usr/bin/env bash
# Backup diário: bases SQLite (cópia consistente a quente) + pastas de configuração.
# Verifica a cópia ANTES de cifrar, cifra com age (se AGE_RECIPIENT), grava SHA256SUMS,
# envia para fora da VPS com rclone (se RCLONE_DESTINO) e aplica retenção local.
. "$(dirname "$(readlink -f "$0")")/../lib/comum.sh"
umask 077

BACKUP_DIR="${BACKUP_DIR:-/var/backups/hour}"
carimbo=$(date -u +%Y%m%dT%H%M%SZ)
destino="$BACKUP_DIR/$carimbo"
trabalho=$(mktemp -d); trap 'rm -rf "$trabalho"' EXIT
mkdir -p "$destino"

falhar() { registrar CRITICO backup "$1"; rm -rf "$destino"; ping_batimento "${HC_BACKUP_URL:-}" /fail; exit 2; }

copiar_sqlite() { # origem destino
  python3 - "$1" "$2" <<'PY'
import sqlite3, sys
src = sqlite3.connect(f"file:{sys.argv[1]}?mode=ro", uri=True)
dst = sqlite3.connect(sys.argv[2])
src.backup(dst)
ok = dst.execute("PRAGMA integrity_check").fetchone()[0]
n = dst.execute("SELECT count(*) FROM sqlite_master WHERE type='table'").fetchone()[0]
dst.close(); src.close()
if ok != "ok" or n == 0:
    sys.exit(f"integridade={ok} tabelas={n}")
PY
}

cifrar_ou_mover() { # ficheiro-plano nome-final
  if [[ -n "${AGE_RECIPIENT:-}" ]]; then
    age -r "$AGE_RECIPIENT" -o "$destino/$2.age" "$1" || return 1
  else
    mv "$1" "$destino/$2"
  fi
}

itens=0
for db in ${VIGIA_SQLITE_DBS:-}; do
  [[ -f "$db" ]] || falhar "base SQLite não encontrada: $db"
  nome="$(basename "$db").sqlite"
  copiar_sqlite "$db" "$trabalho/$nome" || falhar "cópia de $db falhou na verificação"
  gzip -9 "$trabalho/$nome"
  cifrar_ou_mover "$trabalho/$nome.gz" "$nome.gz" || falhar "não consegui cifrar $nome"
  itens=$((itens+1))
done

if [[ -n "${BACKUP_PASTAS:-}" ]]; then
  # shellcheck disable=SC2086
  tar -czf "$trabalho/pastas.tar.gz" --ignore-failed-read ${BACKUP_EXCLUIR:+--exclude=$BACKUP_EXCLUIR} $BACKUP_PASTAS 2>>"$VIGIA_LOG" \
    || falhar "tar das pastas falhou"
  tar -tzf "$trabalho/pastas.tar.gz" >/dev/null || falhar "tar gerado está corrompido"
  cifrar_ou_mover "$trabalho/pastas.tar.gz" pastas.tar.gz || falhar "não consegui cifrar pastas.tar.gz"
  itens=$((itens+1))
fi

(( itens > 0 )) || falhar "nada configurado para backup (VIGIA_SQLITE_DBS / BACKUP_PASTAS vazios)"
( cd "$destino" && sha256sum -- * > SHA256SUMS )

if [[ -n "${RCLONE_DESTINO:-}" ]]; then
  if [[ -z "${AGE_RECIPIENT:-}" ]]; then
    falhar "recuso enviar backup sem cifra para fora da VPS (defina AGE_RECIPIENT)"
  fi
  rclone copy "$destino" "$RCLONE_DESTINO/$carimbo" --immutable 2>>"$VIGIA_LOG" || falhar "envio rclone falhou"
fi

# retenção local
find "$BACKUP_DIR" -mindepth 1 -maxdepth 1 -type d -name '20*Z' -mtime +"${BACKUP_RETER_DIAS:-14}" -exec rm -rf {} +

registrar OK backup "backup $carimbo com $itens itens"
ping_batimento "${HC_BACKUP_URL:-}"
