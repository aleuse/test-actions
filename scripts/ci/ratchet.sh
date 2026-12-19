#!/usr/bin/env bash
# Ratchet de calidad del CI (y del oraculo local): los tests ejecutados no pueden bajar, los skips no pueden subir y todo
# skip lleva motivo. Fuente unica de verdad: ci/ratchet.json (versionado). Empeorarlo exige editarlo A MANO con el motivo en el
# commit; mejorarlo (subir el minimo, bajar el maximo) lo puede hacer `check --update`, que nunca empeora nada.
#
# Uso:
#   ratchet.sh counts <log-del-shard> <salida.json>
#       Extrae {shard, pass, fail, executed, arch} del log de scripts/dev/test-parallel.sh (el "recuento por crate"). Un log sin
#       resumen da executed=0 (no se inventa nada). Los fallos cuentan como ejecutados: bajar el minimo lo hace borrar tests.
#   ratchet.sh check --ratchet ci/ratchet.json --counts <counts.json>... --repo <nombre>=<dir>... [--partial] [--update]
#       Falla (rc 1, ::error) si: faltan counts de algun shard; executed total < min_tests_executed; los skips (entradas de
#       ci/integration-skip.txt + ci/runner-env-skip.txt + atributos #[ignore] de *.rs) de un repo superan su max_skipped o el
#       total supera max_skipped; hay una entrada de skip sin comentario de motivo o un #[ignore] sin `= "motivo"`.
#       --partial: ejecucion parcial (--shard/--only): no exige shards completos ni el minimo; los skips se siguen comprobando.
#       --update: reescribe ci/ratchet.json SOLO para endurecerlo (minimo hacia arriba, maximos hacia abajo).
# Requiere bash, jq, grep, awk.
set -euo pipefail
trap 'echo "::error title=ratchet::ratchet.sh aborto inesperadamente (linea $LINENO)"' ERR

err() { echo "::error title=ratchet::$*"; }

cmd=${1:-}; shift || true
case "$cmd" in
  counts)
    log=${1:?uso: ratchet.sh counts <log> <salida.json>}; out=${2:?falta la salida}
    shard=0
    part=$(sed -n 's/^partición \([0-9]*\)\/[0-9]*:.*/\1/p' "$log" | head -1)
    if [ -n "$part" ]; then shard=$part
    elif [[ "$(basename "$log")" =~ shard-([0-9]+) ]]; then shard=${BASH_REMATCH[1]}; fi
    read -r pass fail < <(sed -n 's/.*pasan=\([0-9]*\) fallan=\([0-9]*\).*/\1 \2/p' "$log" | awk '{p+=$1; f+=$2} END{print p+0, f+0}')
    arch=${RATCHET_ARCH:-$(uname -m)}; [ "$arch" = arm64 ] && arch=aarch64
    jq -n --argjson shard "$shard" --argjson pass "$pass" --argjson fail "$fail" --arg arch "$arch" \
      '{shard:$shard, pass:$pass, fail:$fail, executed:($pass+$fail), arch:$arch}' > "$out"
    cat "$out"
    ;;
  check)
    ratchet="" counts=() repos=() partial=0 update=0
    while [ $# -gt 0 ]; do
      case "$1" in
        --ratchet) ratchet=$2; shift 2 ;;
        --counts) counts+=("$2"); shift 2 ;;
        --repo) repos+=("$2"); shift 2 ;;
        --partial) partial=1; shift ;;
        --update) update=1; shift ;;
        *) echo "argumento desconocido: $1" >&2; exit 2 ;;
      esac
    done
    [ -f "$ratchet" ] || { err "no existe $ratchet"; exit 1; }
    jq -e '(.min_tests_executed|type=="number") and (.max_skipped|type=="number") and (.repos|type=="object")
           and all(.repos[]; (.max_skipped|type=="number"))' "$ratchet" >/dev/null 2>&1 \
      || { err "$ratchet invalido: se esperan min_tests_executed, max_skipped (numeros) y repos.<nombre>.max_skipped"; exit 1; }
    bad=0
    # --- tests ejecutados -------------------------------------------------------------------------------------------------
    min=$(jq -r .min_tests_executed "$ratchet"); want_shards=$(jq -r '.shards // 0' "$ratchet")
    executed=0; got_shards=""
    if [ "${#counts[@]}" -gt 0 ]; then
      # Cada counts: {shard (entero 1..shards), executed (entero >= 0)}; sin ids invalidos ni repetidos (aplica tambien a --partial).
      jq -e -s --argjson n "$want_shards" 'all(.[]; (.executed|type=="number") and (.shard|type=="number")
            and (.executed == (.executed|floor)) and (.executed >= 0)
            and (.shard == (.shard|floor)) and (.shard >= 1) and ($n == 0 or .shard <= $n))' "${counts[@]}" >/dev/null 2>&1 \
        || { err "shards: counts mal formado o con id de shard fuera de 1..$want_shards (un log sin 'particion i/N' da shard 0)"; bad=1; counts=(); }
      if [ "$(jq -s 'map(.shard) | length - (unique | length)' "${counts[@]}" 2>/dev/null || echo 1)" != 0 ]; then
        err "shards: counts duplicados (el mismo shard informado dos veces)"; bad=1
      fi
    fi
    if [ "${#counts[@]}" -gt 0 ]; then
      executed=$(jq -s 'map(.executed) | add // 0' "${counts[@]}")
      got_shards=$(jq -s 'map(.shard) | unique | length' "${counts[@]}")
    fi
    # D-14: el mínimo puede depender de la arquitectura de los shards (hay pruebas #[cfg(target_arch = "x86_64")]: hoy solo
    # hardening::filter_kills_the_x32_abi_bypass, 1 prueba, dentro del margen -3 del mínimo). Los counts llevan `arch` (los antiguos, sin él,
    # son x86_64). En otra arquitectura, si ci/ratchet.json trae min_tests_executed_by_arch.<arch> manda ese; si no, sigue mandando
    # min_tests_executed (comportamiento de hoy, también para ci-local en el Mac arm64) con un aviso. Counts de arquitecturas mezcladas: error.
    arch=x86_64; amin=""
    if [ "${#counts[@]}" -gt 0 ]; then
      archs=$(jq -rs 'map(.arch // "x86_64") | unique | join(",")' "${counts[@]}")
      case "$archs" in
        *,*) err "counts de arquitecturas mezcladas ($archs): build-tests y los shards deben correr en la misma"; bad=1 ;;
        *) arch=$archs ;;
      esac
    fi
    if [ "$arch" != x86_64 ]; then
      amin=$(jq -r --arg a "$arch" '.min_tests_executed_by_arch[$a] // empty' "$ratchet")
      if [ -n "$amin" ]; then min=$amin
      else echo "ratchet: aviso: sin min_tests_executed_by_arch.$arch en $ratchet; se usa min_tests_executed ($min, medido en x86_64)"; fi
    fi
    if [ "$partial" = 0 ]; then
      if [ "$want_shards" -gt 0 ] && [ "${got_shards:-0}" != "$want_shards" ]; then
        err "shards: se esperaban counts de $want_shards shards y hay ${got_shards:-0}; un shard que no informa no puede hacer pasar el ratchet"; bad=1
      fi
      if [ "$executed" -lt "$min" ]; then
        err "min_tests_executed: se ejecutaron $executed pruebas (minimo $min). No se pueden borrar ni omitir pruebas para pasar; si es deliberado, edita ci/ratchet.json con el motivo en el commit"; bad=1
      fi
    fi
    # --- skips por repo ---------------------------------------------------------------------------------------------------
    total_skipped=0 declare_measured=""
    for spec in ${repos[@]+"${repos[@]}"}; do
      name=${spec%%=*}; dir=${spec#*=}
      [ -d "$dir" ] || { err "repo $name: no existe el directorio $dir"; bad=1; continue; }
      entries=0
      for f in ci/integration-skip.txt ci/runner-env-skip.txt; do
        [ -f "$dir/$f" ] || continue
        n=$(grep -cvE '^\s*(#|$)' "$dir/$f" || true); entries=$((entries + n))
        # Entrada sin comentario de motivo (con texto) en su bloque (el bloque se corta con una linea en blanco).
        awk -v f="$name:$f" '
          /^[[:space:]]*$/ { have = 0; next }
          /^[[:space:]]*#/ { t = $0; sub(/^[[:space:]]*#[[:space:]]*/, "", t); if (length(t) >= 8) have = 1; next }
          { if (!have) printf "%s:%d: %s\n", f, NR, $0 }' "$dir/$f" > "$dir/.ratchet-unjustified.$$" || true
        if [ -s "$dir/.ratchet-unjustified.$$" ]; then
          err "skip sin motivo (comentario # con el motivo justo encima): $(tr '\n' ' ' < "$dir/.ratchet-unjustified.$$")"; bad=1
        fi
        rm -f "$dir/.ratchet-unjustified.$$"
      done
      ign=$(grep -rE --include='*.rs' --exclude-dir=target --exclude-dir=.git '^\s*#\[ignore' "$dir" 2>/dev/null | wc -l | tr -d ' ' || true)
      nomotive=$(grep -rE --include='*.rs' --exclude-dir=target --exclude-dir=.git '^\s*#\[ignore' "$dir" 2>/dev/null \
                 | grep -vE '#\[ignore\s*=\s*"[^"]{8,}' | head -5 || true)
      if [ -n "$nomotive" ]; then err "#[ignore] sin motivo en $name (usa #[ignore = \"motivo\"]): $(echo "$nomotive" | cut -c1-160 | tr '\n' ' ')"; bad=1; fi
      skipped=$((entries + ign)); total_skipped=$((total_skipped + skipped))
      declare_measured="$declare_measured $name=$skipped"
      cap=$(jq -r --arg n "$name" '.repos[$n].max_skipped // empty' "$ratchet")
      if [ -z "$cap" ]; then err "repo $name: falta repos.$name.max_skipped en $ratchet"; bad=1
      elif [ "$skipped" -gt "$cap" ]; then
        err "max_skipped ($name): $skipped skips (entradas de skip + #[ignore]) por encima del maximo $cap. Arregla la prueba en vez de omitirla; si es deliberado, edita ci/ratchet.json con el motivo en el commit"; bad=1
      fi
    done
    cap_total=$(jq -r .max_skipped "$ratchet")
    if [ "${#repos[@]}" -gt 0 ] && [ "$total_skipped" -gt "$cap_total" ]; then
      err "max_skipped (total): $total_skipped skips por encima del maximo $cap_total"; bad=1
    fi
    echo "ratchet: ejecutadas=$executed (min $min) skips:${declare_measured:- n/a} total=$total_skipped (max $cap_total)"
    # --- endurecer --------------------------------------------------------------------------------------------------------
    new=$(cat "$ratchet")
    if [ "$partial" = 0 ] && [ "$executed" -gt "$min" ]; then
      if [ "$arch" = x86_64 ]; then
        echo "ratchet: sube min_tests_executed de $min a $executed"
        new=$(echo "$new" | jq --argjson v "$executed" '.min_tests_executed = $v')
      elif [ -n "${amin:-}" ]; then
        echo "ratchet: sube min_tests_executed_by_arch.$arch de $min a $executed"
        new=$(echo "$new" | jq --arg a "$arch" --argjson v "$executed" '.min_tests_executed_by_arch[$a] = $v')
      fi
    fi
    for spec in ${repos[@]+"${repos[@]}"}; do
      name=${spec%%=*}
      m=$(echo "$declare_measured" | tr ' ' '\n' | sed -n "s/^$name=//p")
      cap=$(jq -r --arg n "$name" '.repos[$n].max_skipped // empty' "$ratchet")
      if [ -n "$cap" ] && [ "$m" -lt "$cap" ]; then
        echo "ratchet: baja max_skipped de $cap a $m (repo $name)"
        new=$(echo "$new" | jq --arg n "$name" --argjson v "$m" '.repos[$n].max_skipped = $v')
      fi
    done
    if [ "${#repos[@]}" -gt 0 ] && [ "$total_skipped" -lt "$cap_total" ]; then
      echo "ratchet: baja max_skipped de $cap_total a $total_skipped (total)"
      new=$(echo "$new" | jq --argjson v "$total_skipped" '.max_skipped = $v')
    fi
    if [ "$update" = 1 ] && [ "$bad" = 0 ]; then echo "$new" | jq . > "$ratchet.tmp" && mv "$ratchet.tmp" "$ratchet"; echo "ratchet: $ratchet endurecido"; fi
    [ "$bad" = 0 ] || exit 1
    echo "ratchet: OK"
    ;;
  *) echo "uso: ratchet.sh counts|check ... (ver cabecera)" >&2; exit 2 ;;
esac
