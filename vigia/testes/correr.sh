#!/usr/bin/env bash
# Testes locais do vigia (não tocam no sistema: tudo em pasta temporária, sem envio de alertas).
# Uso: testes/correr.sh   (precisa de bash, python3, gzip, tar, sha256sum, jq)
set -uo pipefail
raiz="$(cd "$(dirname "$0")/.." && pwd)"
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
export VIGIA_ESTADO="$T/estado" VIGIA_LOG="$T/log" VIGIA_SEM_ENVIO=1 VIGIA_CONF=/nao/existe VIGIA_AUTO_CONF=/nao/existe VIGIA_SEGREDOS=/nao/existe
falhas=0
esperar() { # descricao codigo-esperado comando...
  local d="$1" e="$2"; shift 2
  local saida c; saida=$("$@" 2>&1); c=$?
  if [[ "$c" == "$e" ]]; then echo "ok   - $d"; else echo "FALHA- $d (saiu $c, esperado $e)"; echo "$saida" | sed 's/^/       /'; falhas=$((falhas+1)); fi
}

python3 -c "import sqlite3,sys;c=sqlite3.connect(sys.argv[1]);c.execute('create table t(x)');c.execute('insert into t values(1)');c.commit()" "$T/hour.db"
mkdir -p "$T/cfg"; echo a=1 >"$T/cfg/x.conf"
export BACKUP_DIR="$T/bk" VIGIA_SQLITE_DBS="$T/hour.db" BACKUP_PASTAS="$T/cfg"

esperar "backup cria cópia verificada"            0 "$raiz/bin/backup.sh"
esperar "verificação aceita backup íntegro"        0 "$raiz/bin/verificar-backup.sh"
esperar "saúde vê backup recente"                  0 env VIGIA_CHECAGENS=backup "$raiz/bin/saude.sh"
d=$(find "$T/bk" -mindepth 1 -maxdepth 1 -type d | head -1); echo lixo >>"$d/hour.db.sqlite.gz"
esperar "verificação apanha ficheiro adulterado"   2 "$raiz/bin/verificar-backup.sh"
esperar "saúde fica crítica após verificação falhar" 2 env VIGIA_CHECAGENS=backup "$raiz/bin/saude.sh"
esperar "recusa enviar backup sem cifra"           2 env RCLONE_DESTINO=remoto:x "$raiz/bin/backup.sh"
printf 'nao e sqlite' >"$T/mau.db"
esperar "recusa base SQLite corrompida"            2 env VIGIA_SQLITE_DBS="$T/mau.db" "$raiz/bin/backup.sh"
esperar "recusa backup vazio"                      2 env VIGIA_SQLITE_DBS= BACKUP_PASTAS= "$raiz/bin/backup.sh"
esperar "URL inacessível é crítica"                2 env VIGIA_CHECAGENS=urls VIGIA_URLS="http://127.0.0.1:9/=200" "$raiz/bin/saude.sh"

# autodescoberta numa árvore falsa
F="$T/raiz"; mkdir -p "$F/opt/app/data" "$F/opt/app/config" "$F/opt/app/node_modules/x" "$F/etc/nginx/sites-enabled" "$F/etc/letsencrypt/live/api.hour.app"
python3 -c "import sqlite3,sys;c=sqlite3.connect(sys.argv[1]);c.execute('create table t(x)');c.commit()" "$F/opt/app/data/hour.db"
cp "$F/opt/app/data/hour.db" "$F/opt/app/node_modules/x/ignorar.db"; echo texto >"$F/opt/app/data/falso.db"
printf 'server { server_name painel.hour.app; }\nserver { server_name _; }\n' >"$F/etc/nginx/sites-enabled/x"
VIGIA_RAIZ="$F" VIGIA_AUTO_CONF="$T/auto.env" "$raiz/bin/descobrir.sh" >/dev/null
# shellcheck disable=SC1091
( . "$T/auto.env"
  [[ "$VIGIA_SQLITE_DBS" == "/opt/app/data/hour.db" ]] && echo "ok   - descobre só a base SQLite real" || { echo "FALHA- bases: $VIGIA_SQLITE_DBS"; exit 1; }
  [[ "$VIGIA_DOMINIOS" == "api.hour.app painel.hour.app" ]] && echo "ok   - descobre domínios (nginx + letsencrypt)" || { echo "FALHA- domínios: $VIGIA_DOMINIOS"; exit 1; }
  [[ "$BACKUP_PASTAS" == *"/etc/nginx"*"/opt/app/config"* ]] && echo "ok   - descobre pastas de config" || { echo "FALHA- pastas: $BACKUP_PASTAS"; exit 1; }
) || falhas=$((falhas+1))

# classes de código HTTP (2xx3xx4xx) com servidor local
porta=18$((RANDOM % 900 + 100))
python3 -m http.server "$porta" --bind 127.0.0.1 -d "$T" >/dev/null 2>&1 & srv=$!
for _ in 1 2 3 4 5 6 7 8 9 10; do curl -s -o /dev/null "http://127.0.0.1:$porta/" && break; sleep 0.3; done
esperar "URL dentro da classe esperada é OK"   0 env NO_PROXY=127.0.0.1 VIGIA_CHECAGENS=urls VIGIA_URLS="http://127.0.0.1:$porta/=2xx3xx4xx" "$raiz/bin/saude.sh"
esperar "URL fora da classe esperada é crítica" 2 env NO_PROXY=127.0.0.1 VIGIA_CHECAGENS=urls VIGIA_URLS="http://127.0.0.1:$porta/nao-existe=2xx3xx" "$raiz/bin/saude.sh"
kill "$srv" 2>/dev/null

# deduplicação: o mesmo problema só gera 1 envio até mudar de estado
rm -f "${VIGIA_ESTADO:?}"/estado.url_*
n=0; for _ in 1 2 3; do n=$((n + $(VIGIA_CHECAGENS=urls VIGIA_URLS="http://127.0.0.1:9/=200" "$raiz/bin/saude.sh" | grep -c 'ENVIO'))); done
[[ $n == 1 ]] && echo "ok   - alerta repetido não é reenviado" || { echo "FALHA- alerta enviado $n vezes"; falhas=$((falhas+1)); }

# auditoria com um lockfile mínimo e sem vulnerabilidades
if command -v npm >/dev/null; then
  mkdir -p "$T/proj"; printf '{"name":"x","version":"1.0.0","lockfileVersion":3,"requires":true,"packages":{"":{"name":"x","version":"1.0.0"}}}' >"$T/proj/package-lock.json"
  echo '{"name":"x","version":"1.0.0"}' >"$T/proj/package.json"
  esperar "auditoria de projeto limpo" 0 "$raiz/bin/auditar-deps.sh" "$T/proj"
fi

echo; (( falhas == 0 )) && echo "TODOS OS TESTES PASSARAM" || echo "$falhas TESTE(S) FALHARAM"
exit $(( falhas > 0 ))
