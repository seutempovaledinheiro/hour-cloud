#!/usr/bin/env bash
# Checagem de saúde e segurança da VPS. Corre a cada 5 min (systemd timer).
# Só lê o sistema; não altera nada. Sai com 2 se houver CRITICO, 1 se ALERTA, 0 se tudo OK.
. "$(dirname "$(readlink -f "$0")")/../lib/comum.sh"

info() { printf 'INFO    %-22s %s\n' "$1" "$2"; }

# ---------- recursos ----------
checar_disco() {
  local alerta=${DISCO_ALERTA_PCT:-80} crit=${DISCO_CRIT_PCT:-90}
  while read -r mp pct; do
    local chave="disco${mp//\//_}"; [[ "$mp" == / ]] && chave=disco_raiz
    if   (( pct >= crit ));   then registrar CRITICO "$chave" "$mp em ${pct}%"
    elif (( pct >= alerta )); then registrar ALERTA  "$chave" "$mp em ${pct}%"
    else                           registrar OK      "$chave" "$mp em ${pct}%"; fi
  done < <(df -P -x tmpfs -x devtmpfs -x overlay -x squashfs 2>/dev/null | awk 'NR>1{gsub("%","",$5); print $6, $5}')
  while read -r mp pct; do
    (( pct >= crit )) && registrar CRITICO "inodes${mp//\//_}" "$mp inodes em ${pct}%" || registrar OK "inodes${mp//\//_}" "$mp inodes ${pct}%"
  done < <(df -Pi -x tmpfs -x devtmpfs -x overlay -x squashfs 2>/dev/null | awk 'NR>1 && $5!="-"{gsub("%","",$5); print $6, $5}')
}

checar_memoria() {
  local total disp pct
  total=$(awk '/^MemTotal:/{print $2}' /proc/meminfo)
  disp=$(awk '/^MemAvailable:/{print $2}' /proc/meminfo)
  pct=$(( disp * 100 / total ))
  if   (( pct <= ${MEM_CRIT_LIVRE_PCT:-5} ));    then registrar CRITICO memoria "só ${pct}% de RAM disponível"
  elif (( pct <= ${MEM_ALERTA_LIVRE_PCT:-15} )); then registrar ALERTA  memoria "só ${pct}% de RAM disponível"
  else registrar OK memoria "${pct}% de RAM disponível"; fi
  if journalctl -k --since "-10 min" -q 2>/dev/null | grep -qi "out of memory"; then
    registrar CRITICO oom "o kernel matou processos por falta de memória nos últimos 10 min"
  else registrar OK oom "sem OOM recente"; fi
}

checar_carga() {
  local l1 n lim
  l1=$(cut -d' ' -f1 /proc/loadavg); n=$(nproc)
  lim=$(( n * ${CARGA_ALERTA_POR_CPU:-2} ))
  if awk -v a="$l1" -v b="$lim" 'BEGIN{exit !(a>=b)}'; then registrar ALERTA carga "load ${l1} com ${n} CPU"
  else registrar OK carga "load ${l1} com ${n} CPU"; fi
}

# ---------- serviços ----------
checar_systemd() {
  tem systemctl || { info systemd "systemctl ausente"; return; }
  local falhas
  falhas=$(systemctl --failed --no-legend --plain 2>/dev/null | awk '{print $1}' | tr '\n' ' ')
  [[ -n "${falhas// }" ]] && registrar CRITICO systemd_falhas "unidades falhadas: $falhas" || registrar OK systemd_falhas "nenhuma unidade falhada"
  local s
  for s in ${VIGIA_SERVICOS:-}; do
    systemctl is-active --quiet "$s" && registrar OK "servico_$s" "ativo" || registrar CRITICO "servico_$s" "serviço $s parado"
  done
}

checar_urls() {
  # VIGIA_URLS="https://exemplo/health=200 http://127.0.0.1:8080/=2xx3xx"  (código exato ou classes Nxx)
  local item url esperado cod cod_ok
  for item in ${VIGIA_URLS:-}; do
    url="${item%=*}"; esperado="${item##*=}"
    cod=$(curl -ks -o /dev/null -m 10 -w '%{http_code}' "$url") || true
    [[ -n "$cod" ]] || cod=000
    if [[ "$esperado" == *xx* && "$cod" != 000 ]]; then [[ "$esperado" == *"${cod:0:1}xx"* ]] && cod_ok=1 || cod_ok=0
    else [[ "$cod" == "$esperado" ]] && cod_ok=1 || cod_ok=0; fi
    (( cod_ok )) && registrar OK "url_${url}" "HTTP $cod" || registrar CRITICO "url_${url}" "esperado $esperado, recebido $cod"
  done
}

checar_certificados() {
  local d fim dias
  for d in ${VIGIA_DOMINIOS:-}; do
    fim=$(echo | timeout 10 openssl s_client -servername "$d" -connect "$d:443" 2>/dev/null | openssl x509 -noout -enddate 2>/dev/null | cut -d= -f2)
    if [[ -z "$fim" ]]; then registrar CRITICO "tls_$d" "não consegui ler o certificado"; continue; fi
    dias=$(( ( $(date -d "$fim" +%s) - $(date +%s) ) / 86400 ))
    if   (( dias < 7 ));  then registrar CRITICO "tls_$d" "certificado expira em $dias dias"
    elif (( dias < 21 )); then registrar ALERTA  "tls_$d" "certificado expira em $dias dias"
    else registrar OK "tls_$d" "expira em $dias dias"; fi
  done
}

# ---------- segurança ----------
checar_ssh() {
  tem sshd || { info ssh "sshd ausente"; return; }
  local cfg; cfg=$(sshd -T 2>/dev/null || true)
  [[ -z "$cfg" ]] && { info ssh "sshd -T precisa de root"; return; }
  grep -qi '^permitrootlogin \(no\|prohibit-password\)' <<<"$cfg" \
    && registrar OK ssh_root "login root por senha bloqueado" \
    || registrar CRITICO ssh_root "PermitRootLogin permite senha"
  grep -qi '^passwordauthentication no' <<<"$cfg" \
    && registrar OK ssh_senha "só chave" \
    || registrar ALERTA ssh_senha "PasswordAuthentication ligado"
}

checar_firewall() {
  if tem ufw && ufw status 2>/dev/null | grep -q "Status: active"; then registrar OK firewall "ufw ativo"
  elif tem nft && [[ $(nft list ruleset 2>/dev/null | grep -c 'hook input') -gt 0 ]]; then registrar OK firewall "nftables com regras de entrada"
  else registrar CRITICO firewall "nenhum firewall ativo detectado"; fi
  if tem fail2ban-client; then
    fail2ban-client ping >/dev/null 2>&1 && registrar OK fail2ban "ativo" || registrar ALERTA fail2ban "fail2ban parado"
  else registrar ALERTA fail2ban "fail2ban não instalado"; fi
}

checar_portas() {
  # Portas TCP a escutar em interfaces públicas que não estão na lista permitida.
  tem ss || return 0
  local permitidas=" ${VIGIA_PORTAS_PERMITIDAS:-22 80 443} " extra=""
  local p
  for p in $(ss -Htlnp 2>/dev/null | awk '{print $4}' | grep -vE '^(127\.|\[::1\]|::1)' | sed 's/.*://' | sort -un); do
    [[ "$permitidas" == *" $p "* ]] || extra+="$p "
  done
  [[ -n "$extra" ]] && registrar ALERTA portas "portas abertas fora da lista: $extra" || registrar OK portas "só portas permitidas"
}

checar_ssh_falhas() {
  tem journalctl || return 0
  local n
  n=$(journalctl -u ssh -u sshd --since "-1 hour" -q 2>/dev/null | grep -c "Failed password\|Invalid user" || true)
  (( n >= ${SSH_FALHAS_ALERTA_H:-200} )) && registrar ALERTA ssh_ataques "$n tentativas de login falhadas na última hora" || registrar OK ssh_ataques "$n falhas/h"
}

checar_atualizacoes() {
  if [[ -f /var/run/reboot-required ]]; then registrar ALERTA reboot "o sistema pede reinício (kernel/libc)"; else registrar OK reboot "sem reinício pendente"; fi
  tem apt-get || return 0
  local n
  n=$(apt-get -s -o Debug::NoLocking=1 upgrade 2>/dev/null | grep -c '^Inst .*security' || true)
  (( n > 0 )) && registrar ALERTA atualizacoes "$n pacotes com atualização de segurança pendente" || registrar OK atualizacoes "sem atualizações de segurança pendentes"
}

checar_relogio() {
  tem timedatectl || return 0
  timedatectl show -p NTPSynchronized --value 2>/dev/null | grep -q yes && registrar OK relogio "NTP sincronizado" || registrar ALERTA relogio "relógio não sincronizado"
}

# ---------- backups (lê o resultado do verificar-backup.sh) ----------
checar_backup() {
  local f="$VIGIA_ESTADO/ultimo_backup_verificado" max=$(( ${BACKUP_MAX_IDADE_H:-26} * 3600 ))
  if [[ ! -f "$f" ]]; then registrar CRITICO backup_idade "nenhum backup verificado registado"; return; fi
  local estado_v=""; [[ -f "$VIGIA_ESTADO/estado.backup_verificado" ]] && read -r estado_v _ <"$VIGIA_ESTADO/estado.backup_verificado"
  if [[ "$estado_v" == "CRITICO" ]]; then registrar CRITICO backup_idade "a última verificação de backup falhou"; return; fi
  local idade=$(( $(date +%s) - $(cat "$f") ))
  (( idade > max )) && registrar CRITICO backup_idade "último backup verificado há $((idade/3600))h" || registrar OK backup_idade "verificado há $((idade/3600))h"
}

main() {
  echo "== vigia saúde $(date -u +%FT%TZ) em $VIGIA_HOST =="
  local c
  for c in ${VIGIA_CHECAGENS:-disco memoria carga systemd urls certificados ssh firewall portas ssh_falhas atualizacoes relogio backup}; do
    "checar_$c" || log "checagem $c falhou ao correr"
  done
  echo "== resumo: $VIGIA_N_CRIT críticos, $VIGIA_N_ALERTA alertas, $VIGIA_N_OK ok =="
  ping_batimento "${HC_SAUDE_URL:-}" "$([[ $VIGIA_N_CRIT -gt 0 ]] && echo /fail || true)"
  (( VIGIA_N_CRIT > 0 )) && exit 2
  (( VIGIA_N_ALERTA > 0 )) && exit 1
  exit 0
}
[[ "${BASH_SOURCE[0]}" == "$0" ]] && main "$@"
