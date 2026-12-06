#!/usr/bin/env bash
# Autodescoberta: inspeciona a VPS e escreve a configuração do vigia sem ninguém precisar de entrar nela.
# Escreve $VIGIA_AUTO_CONF (padrão /etc/hour-vigia/vigia.auto.env). O vigia.env manual, se existir, tem prioridade.
# Só lê. VIGIA_RAIZ permite testar com uma árvore falsa.
set -euo pipefail
R="${VIGIA_RAIZ:-}"
SAIDA="${VIGIA_AUTO_CONF:-/etc/hour-vigia/vigia.auto.env}"
tem() { command -v "$1" >/dev/null 2>&1; }

# 1. Bases SQLite: ficheiros cujo cabeçalho é "SQLite format 3", nas pastas típicas de apps.
dbs=""
while IFS= read -r f; do
  [[ "$(head -c 15 "$f" 2>/dev/null)" == "SQLite format 3" ]] && dbs+="${f#"$R"} "
done < <(find "$R/opt" "$R/srv" "$R/var/www" "$R/home" "$R/root" -xdev -type f \
           \( -name '*.db' -o -name '*.sqlite' -o -name '*.sqlite3' \) -size +0 \
           -not -path '*/node_modules/*' -not -path '*/.cache/*' -not -path '*/.npm/*' 2>/dev/null | sort)

# 2. Pastas de configuração a guardar.
pastas=""
for p in /etc/nginx /etc/caddy /etc/letsencrypt /etc/systemd/system /etc/hour-vigia; do
  [[ -d "$R$p" ]] && pastas+="$p "
done
while IFS= read -r d; do pastas+="${d#"$R"} "; done < <(
  find "$R/opt" "$R/srv" -maxdepth 3 -type d -name config -not -path '*/node_modules/*' 2>/dev/null | sort)

# 3. Domínios: server_name do nginx e certificados do Let's Encrypt.
dominios=$( { grep -rhoE '(^|[{;[:space:]])server_name\s+[^;]+' "$R/etc/nginx" 2>/dev/null | sed -E 's/.*server_name\s+//' | tr ' ' '\n';
              ls "$R/etc/letsencrypt/live" 2>/dev/null; } |
            grep -E '^[a-z0-9.-]+\.[a-z]{2,}$' | grep -vE '^(localhost|_|example\.)' | sort -u | tr '\n' ' ')

# 4. Serviços: unidades ativas que correm node/python/nginx/caddy/docker (as do sistema base ficam de fora).
servicos=""
if [[ -z "$R" ]] && tem systemctl; then
  while IFS= read -r u; do
    exe=$(systemctl show -p ExecStart --value "$u" 2>/dev/null | head -c 300)
    [[ "$exe" =~ (node|npm|pm2|python|uvicorn|gunicorn|nginx|caddy|dockerd|docker\ compose) ]] && servicos+="${u%.service} "
  done < <(systemctl list-units --type=service --state=running --no-legend --plain 2>/dev/null | awk '{print $1}')
fi

# 5. Portas: as que estão abertas ao público no momento da instalação passam a ser a linha de base.
portas="22 80 443"
if [[ -z "$R" ]] && tem ss; then
  portas=$(ss -Htln 2>/dev/null | awk '{print $4}' | grep -vE '^(127\.|\[::1\]|::1)' | sed 's/.*://' | sort -un | tr '\n' ' ')
fi

# 6. URLs: cada domínio por HTTPS deve responder < 500; sem domínios, o nginx local.
urls=""
for d in $dominios; do urls+="https://$d/=2xx3xx4xx "; done
[[ -z "$urls" && -d "$R/etc/nginx" ]] && urls="http://127.0.0.1/=2xx3xx4xx "

mkdir -p "$(dirname "$SAIDA")"
umask 077
cat >"$SAIDA" <<CONF
# Gerado por descobrir.sh em $(date -u +%FT%TZ). Não editar: sobrescreva em vigia.env.
VIGIA_SQLITE_DBS="${dbs% }"
BACKUP_PASTAS="${pastas% }"
VIGIA_DOMINIOS="${dominios% }"
VIGIA_SERVICOS="${servicos% }"
VIGIA_PORTAS_PERMITIDAS="${portas% }"
VIGIA_URLS="${urls% }"
CONF
cat "$SAIDA"
