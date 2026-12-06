#!/usr/bin/env bash
# Instala o vigia numa VPS Debian/Ubuntu. Correr como root, depois de LER este ficheiro.
# Não mexe em firewall, ssh nem serviços existentes: só copia scripts e ativa timers.
set -euo pipefail
[[ $EUID -eq 0 ]] || { echo "correr como root" >&2; exit 1; }
aqui="$(cd "$(dirname "$0")" && pwd)"

apt-get install -y --no-install-recommends curl jq python3 openssl age rclone unzip
install -d -m 755 /opt/hour-vigia/bin /opt/hour-vigia/lib
install -m 755 "$aqui"/bin/*.sh /opt/hour-vigia/bin/
install -m 644 "$aqui"/lib/comum.sh /opt/hour-vigia/lib/
install -d -m 700 /etc/hour-vigia /var/lib/hour-vigia /var/log/hour-vigia /var/backups/hour
[[ -f /etc/hour-vigia/vigia.env ]] || install -m 600 "$aqui/vigia.env.exemplo" /etc/hour-vigia/vigia.env
install -m 644 "$aqui"/systemd/*.service "$aqui"/systemd/*.timer /etc/systemd/system/
install -m 644 "$aqui/logrotate.conf" /etc/logrotate.d/hour-vigia
systemctl daemon-reload
echo "Edite /etc/hour-vigia/vigia.env e depois:"
echo "  /opt/hour-vigia/bin/saude.sh            # primeira corrida à mão"
echo "  systemctl enable --now hour-vigia-saude.timer hour-vigia-backup.timer hour-vigia-verificar.timer"
