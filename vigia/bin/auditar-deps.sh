#!/usr/bin/env bash
# Auditoria semanal de dependências npm.
# Uso: auditar-deps.sh CAMINHO [CAMINHO...]
#   CAMINHO pode ser uma pasta (procura package-lock.json fora de node_modules)
#   ou um .zip de código-fonte (como os do repo hour), que é extraído para uma pasta temporária.
# Não instala nada nem corre scripts do projeto: usa só "npm audit --package-lock-only".
# Gera relatório Markdown em $VIGIA_ESTADO/auditoria/AAAA-MM-DD.md e compara com a execução anterior.
. "$(dirname "$(readlink -f "$0")")/../lib/comum.sh"

(( $# > 0 )) || { echo "uso: $0 CAMINHO..." >&2; exit 64; }
tem npm || { registrar CRITICO auditoria "npm não instalado"; exit 2; }

pasta_rel="$VIGIA_ESTADO/auditoria"; mkdir -p "$pasta_rel"
hoje=$(date -u +%F)
rel="$pasta_rel/$hoje.md"
resumo="$pasta_rel/$hoje.tsv"     # projeto  critical  high  moderate  low
anterior=$(find "$pasta_rel" -name '*.tsv' ! -name "$hoje.tsv" 2>/dev/null | sort | tail -1)
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
: >"$resumo"

{
  echo "# Auditoria de dependências — $hoje"
  echo
  echo "| Projeto | Crítica | Alta | Moderada | Baixa | Diretas afetadas (crítica/alta) |"
  echo "|---|---:|---:|---:|---:|---|"
} >"$rel"

auditar_lock() { # pasta-com-lock rotulo
  local json
  json=$( cd "$1" && npm audit --package-lock-only --json 2>/dev/null ) || true
  if ! jq -e '.metadata.vulnerabilities' >/dev/null 2>&1 <<<"$json"; then
    echo "| $2 | ? | ? | ? | ? | npm audit falhou |" >>"$rel"
    printf '%s\t-1\t-1\t-1\t-1\n' "$2" >>"$resumo"; return
  fi
  jq -r --arg p "$2" '.metadata.vulnerabilities as $v
     | [.vulnerabilities[] | select(.isDirect and (.severity=="critical" or .severity=="high")) | .name] | unique | join(", ") as $d
     | "| \($p) | \($v.critical) | \($v.high) | \($v.moderate) | \($v.low) | \($d) |"' <<<"$json" >>"$rel"
  jq -r --arg p "$2" '.metadata.vulnerabilities | [$p, .critical, .high, .moderate, .low] | @tsv' <<<"$json" >>"$resumo"
}

for alvo in "$@"; do
  if [[ -f "$alvo" && "$alvo" == *.zip ]]; then
    d="$tmp/$(basename "$alvo" .zip)"; mkdir -p "$d"
    unzip -q -o "$alvo" -d "$d"
    raiz="$d"; prefixo="$(basename "$alvo")"
  elif [[ -d "$alvo" ]]; then
    raiz="$alvo"; prefixo="$(basename "$(readlink -f "$alvo")")"
  else
    echo "| $alvo | ? | ? | ? | ? | caminho inválido |" >>"$rel"; continue
  fi
  while IFS= read -r lock; do
    dir=$(dirname "$lock"); sub="${dir#"$raiz"}"
    auditar_lock "$dir" "${prefixo}${sub:+$sub}"
  done < <(find "$raiz" -name package-lock.json -not -path '*/node_modules/*' | sort)
done

# comparação com a semana anterior e alertas
tot_c=$(awk -F'\t' '$2>0{s+=$2}END{print s+0}' "$resumo")
tot_h=$(awk -F'\t' '$3>0{s+=$3}END{print s+0}' "$resumo")
falhas=$(awk -F'\t' '$2<0' "$resumo" | wc -l)
{
  echo
  echo "Total: **$tot_c críticas**, **$tot_h altas**."
  if [[ -n "$anterior" ]]; then
    echo
    echo "## Mudanças desde $(basename "$anterior" .tsv)"
    join -t $'\t' -a1 <(sort "$resumo") <(sort "$anterior") |
      awk -F'\t' '{ if (NF<6) print "- "$1": novo projeto"; else if ($2!=$6 || $3!=$7) print "- "$1": críticas "$6" → "$2", altas "$7" → "$3 }'
  fi
  echo
  echo "Sem ação automática: correções passam por PR com testes, nunca por \`npm audit fix --force\`."
} >>"$rel"

subiu=0
if [[ -n "$anterior" ]]; then
  ant_c=$(awk -F'\t' '$2>0{s+=$2}END{print s+0}' "$anterior")
  ant_h=$(awk -F'\t' '$3>0{s+=$3}END{print s+0}' "$anterior")
  (( tot_c > ant_c || tot_h > ant_h )) && subiu=1
fi

if (( falhas > 0 )); then
  registrar ALERTA auditoria "$falhas projeto(s) não auditados; ver $rel"
elif (( tot_c > 0 || subiu )); then
  registrar ALERTA auditoria "$tot_c críticas e $tot_h altas (subiu: $subiu); ver $rel"
else
  registrar OK auditoria "$tot_c críticas, $tot_h altas"
fi
echo "Relatório: $rel"
