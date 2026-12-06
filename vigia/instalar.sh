#!/usr/bin/env bash
# Instalação não interativa do vigia (Debian/Ubuntu, root). Pensada para ser chamada pelo
# workflow .github/workflows/vigia-vps.yml: ninguém precisa de entrar na VPS.
# Idempotente: correr de novo atualiza scripts e refaz a autodescoberta.
# Não mexe em firewall, ssh, nginx nem nos serviços da Hour: só copia scripts e ativa timers.
set -euo pipefail
[[ $EUID -eq 0 ]] || { echo "correr como root" >&2; exit 1; }
aqui="$(cd "$(dirname "$0")" && pwd)"
export DEBIAN_FRONTEND=noninteractive

# Dependências: as essenciais têm de instalar; age/rclone são opcionais (só para cifra/envio externo).
apt-get update -qq
apt-get install -y -qq --no-install-recommends curl jq python3 openssl gzip tar unzip >/dev/null
for opc in age rclone; do apt-get install -y -qq --no-install-recommends "$opc" >/dev/null 2>&1 || echo "aviso: $opc não instalado"; done

install -d -m 755 /opt/hour-vigia/bin /opt/hour-vigia/lib
install -m 755 "$aqui"/bin/*.sh /opt/hour-vigia/bin/
install -m 644 "$aqui"/lib/comum.sh /opt/hour-vigia/lib/
install -d -m 700 /etc/hour-vigia /var/lib/hour-vigia /var/log/hour-vigia /var/backups/hour
[[ -f /etc/hour-vigia/vigia.env ]] || install -m 600 "$aqui/vigia.env.exemplo" /etc/hour-vigia/vigia.env
install -m 644 "$aqui/logrotate.conf" /etc/logrotate.d/hour-vigia

echo "== autodescoberta =="
/opt/hour-vigia/bin/descobrir.sh

install -m 644 "$aqui"/systemd/*.service "$aqui"/systemd/*.timer /etc/systemd/system/
systemctl daemon-reload
systemctl enable --now hour-vigia-saude.timer hour-vigia-backup.timer hour-vigia-verificar.timer

echo "== primeiro backup =="
/opt/hour-vigia/bin/backup.sh && /opt/hour-vigia/bin/verificar-backup.sh || echo "aviso: primeiro backup falhou (ver acima)"
echo "== primeira checagem =="
/opt/hour-vigia/bin/saude.sh || true
