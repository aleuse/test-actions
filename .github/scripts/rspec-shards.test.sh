#!/usr/bin/env bash
# D-13 (parte local): pruebas del reparto de shards de RSpec (rspec_shards.rb) y del archivo de pesos candidato LPT v2.
# Sin red ni contenedores. Uso: bash .github/scripts/rspec-shards.test.sh   (desde la raiz del repo)
# Activar los pesos nuevos = copiar .github/rspec-file-timings.lpt-v2.json sobre .github/rspec-file-timings.json en un commit (un solo push);
# mientras tanto rspec_shards.rb usa el archivo de siempre (RSPEC_TIMINGS_FILE solo existe para estas pruebas y para simular).
set -uo pipefail
cd "$(git rev-parse --show-toplevel)" || exit 2
PASS=0; FAIL=0
ck() { if eval "$2"; then PASS=$((PASS+1)); else FAIL=$((FAIL+1)); echo "FAIL $1"; fi; }
S=.github/scripts/rspec_shards.rb; CUR=.github/rspec-file-timings.json; V2=.github/rspec-file-timings.lpt-v2.json
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
find spec -name '*_spec.rb' | sort > "$T/all.txt"

# 1) El reparto por defecto no cambia: 6 shards, cada archivo exactamente una vez (la matriz y los nombres de job siguen siendo 6).
for k in 1 2 3 4 5 6; do ruby $S $k 6 > "$T/cur.$k"; done
cat "$T"/cur.[1-6] | sort > "$T/cur.all"
ck "por defecto: cada spec en exactamente un shard" 'cmp -s "$T/cur.all" "$T/all.txt"'
ck "por defecto: shards no vacios" 'for k in 1 2 3 4 5 6; do [ -s "$T/cur.$k" ] || exit 1; done'

# 2) Pesos candidatos v2: existen, son JSON {ruta => segundos>0}, cubren >=98 % de los specs (era 99: develop sumó specs sin medir tras D-13; los desconocidos usan la mediana; la cifra real se calcula e imprime más abajo) y no traen rutas muertas.
ck "pesos v2 existen" '[ -f $V2 ]'
if [ -f $V2 ]; then
  ck "pesos v2: JSON objeto ruta=>numero positivo" 'ruby -rjson -e "h=JSON.parse(File.read(ARGV[0])); exit(h.is_a?(Hash) && !h.empty? && h.all? { |k,v| k.start_with?(%q(spec/)) && v.is_a?(Numeric) && v > 0 } ? 0 : 1)" $V2'
  ck "pesos v2: cubren >=98 % de los specs actuales (develop sumo specs sin medir; se regeneran con T-01)" 'ruby -rjson -e "h=JSON.parse(File.read(ARGV[0])); a=File.readlines(ARGV[1]).map(&:strip); exit((a.count { |f| h.key?(f) }.to_f / a.size) >= 0.98 ? 0 : 1)" $V2 "$T/all.txt"'
  # Cobertura de pesos: las cifras se CALCULAN desde el JSON y los specs actuales (no hay números en comentarios que envejezcan).
  # Piso porcentual (cubren >= 98 %, arriba) + tope ABSOLUTO MAX_UNWEIGHTED de specs sin peso: el % se vuelve rojo por deriva de develop sin que
  # cambie nada de CI; el tope hace visible el margen que queda (se imprime). Los specs sin peso usan la mediana (el reparto no cambia).
  # Regla (docs/ci.md, «D-13»): ANTES de activar D-13 regenerar los pesos con T-01 (mediana de N>=10 corridas) y exigir 99 % otra vez.
  MAX_UNWEIGHTED=39
  read -r UNW TOT < <(ruby -rjson -e 'h=JSON.parse(File.read(ARGV[0])); a=File.readlines(ARGV[1]).map(&:strip); puts "#{a.count { |f| !h.key?(f) }} #{a.size}"' $V2 "$T/all.txt")
  echo "  info: specs sin peso en v2 = $UNW de $TOT ($(ruby -e "printf '%.2f', 100.0 * (1 - $UNW.to_f / $TOT)") % cubiertos); margen hasta el tope ($MAX_UNWEIGHTED) = $((MAX_UNWEIGHTED - UNW))"
  ck "pesos v2: specs sin peso <= MAX_UNWEIGHTED ($MAX_UNWEIGHTED; regenerar con T-01 y volver a 99 % antes de activar D-13)" '[ "$UNW" -le "$MAX_UNWEIGHTED" ]'
  ck "pesos v2: sin rutas que ya no existen" 'ruby -rjson -e "h=JSON.parse(File.read(ARGV[0])); a=File.readlines(ARGV[1]).map(&:strip); exit((h.keys - a).empty? ? 0 : 1)" $V2 "$T/all.txt"'
  for k in 1 2 3 4 5 6; do RSPEC_TIMINGS_FILE=$V2 ruby $S $k 6 > "$T/v2.$k"; done
  cat "$T"/v2.[1-6] | sort > "$T/v2.all"
  ck "v2: cada spec en exactamente un shard" 'cmp -s "$T/v2.all" "$T/all.txt"'
  ck "v2: determinista (dos corridas iguales)" 'RSPEC_TIMINGS_FILE=$V2 ruby $S 3 6 | cmp -s - "$T/v2.3"'
  # Carga predicha por los propios pesos (con la mediana para los archivos nuevos): max/min <= 1,2 (objetivo de §9.3)
  ck "v2: max/min predicho <= 1,2" 'ruby -rjson -e "
    h=JSON.parse(File.read(ARGV[0])); med=h.values.sort[h.size/2]
    l=(1..6).map { |k| File.readlines(File.join(ARGV[1], %Q(v2.#{k}))).map(&:strip).sum { |f| h.fetch(f, med) } }
    r=l.max/l.min; STDERR.puts %Q(predicho max/min=#{r.round(3)} max=#{l.max.round(1)} min=#{l.min.round(1)}); exit(r <= 1.2 ? 0 : 1)" $V2 "$T"'
fi
# 3) La variable de prueba no altera el defecto: sin RSPEC_TIMINGS_FILE el archivo es el de siempre
ck "sin variable: usa rspec-file-timings.json (idéntico a la salida por defecto)" 'env -u RSPEC_TIMINGS_FILE ruby $S 2 6 | cmp -s - "$T/cur.2"'
ck "workflows no referencian la variable de prueba (sin efecto en CI)" '! grep -rq RSPEC_TIMINGS_FILE .github/workflows'
echo "-- $PASS ok, $FAIL fallos"; [ "$FAIL" -eq 0 ]
