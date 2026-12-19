#!/usr/bin/env ruby
# frozen_string_literal: true

# Refresca los pesos de shards de RSpec (T-01, tanda fase 2). NO escribe en .github/rspec-file-timings.json:
# produce un candidato que entra por PR revisado (un push de la rama con los pesos = un run real, §9.3).
#
#   ruby .github/scripts/refrescar_pesos.rb --out <candidato.json> [--shards N] <corrida> [<corrida> ...]
#
# Cada <corrida> es un directorio con los JUnit de sus shards (rspec-results-shard-*/rspec.xml o rspec.xml
# sueltos) o directamente un fichero .xml. Por corrida se suma el `time` de cada <testcase> por su atributo `file`
# (mismo criterio con el que se genero rspec-file-timings.json). Con varias corridas se toma la MEDIANA por archivo
# de las corridas en que aparece (TR-50b: con N >= 10 corridas verdes). Archivos sin dato reciben la mediana global,
# igual que rspec_shards.rb.
#
# Simula el reparto LPT de rspec_shards.rb con los pesos candidatos y con los comprometidos y reporta max/min de
# la carga por shard (criterio objetivo: max/min <= 1,2). Es una simulacion in-sample sobre los mismos JUnit.
#
# Sin dependencias fuera de la stdlib (no usa REXML: el JUnit de RspecJunitFormatter se lee con expresiones regulares
# sobre las etiquetas <testcase>).

require "json"

module RefrescarPesos
  TESTCASE = /<testcase\b([^>]*)>/
  ATTR = /(\w+)="([^"]*)"/

  module_function

  # Devuelve [[file, seconds], ...] de un JUnit. Ignora testcases sin file o sin time.
  def parse_junit(xml)
    xml.scan(TESTCASE).each_with_object([]) do |(attrs), out|
      fields = attrs.scan(ATTR).to_h
      file = fields["file"]
      time = fields["time"]
      next if file.nil? || time.nil?

      out << [ file.delete_prefix("./"), Float(time) ]
    end
  end

  # Suma por archivo para una corrida (lista de rutas XML).
  def run_timings(xml_paths)
    xml_paths.each_with_object(Hash.new(0.0)) do |path, sums|
      parse_junit(File.read(path)).each { |file, seconds| sums[file] += seconds }
    end
  end

  def xml_files_in(dir)
    return [ dir ] if File.file?(dir) && dir.end_with?(".xml")

    Dir.glob(File.join(dir, "**", "*.xml")).sort
  end

# Carga real por shard de UNA corrida: suma de testcases de cada JUnit (lo que de verdad tardo cada shard).
def shard_loads(dir)
  xml_files_in(dir).map { |path| parse_junit(File.read(path)).sum { |_file, seconds| seconds } }
end

  def median(values)
    sorted = values.sort
    mid = sorted.size / 2
    sorted.size.odd? ? sorted[mid] : (sorted[mid - 1] + sorted[mid]) / 2.0
  end

  # Mediana por archivo sobre las corridas en las que aparece.
  def merge_runs(runs)
    per_file = Hash.new { |h, k| h[k] = [] }
    runs.each { |sums| sums.each { |file, seconds| per_file[file] << seconds } }
    per_file.transform_values { |values| median(values).round(3) }
  end

  # Peso de los archivos sin dato: EXACTAMENTE el de rspec_shards.rb (`sorted[n / 2]`, elemento central superior en conteo par; no promedia
  # los dos centrales ni usa la media) para que la simulacion coincida con el reparto real. `median` de arriba es la mediana estadistica entre corridas.
  def fallback_weight(timings)
    timings.values.sort[timings.size / 2]
  end

  # Mismo algoritmo que .github/scripts/rspec_shards.rb (greedy LPT, archivos sin peso = mediana global).
  def lpt_loads(files, timings, shards)
    fallback = fallback_weight(timings)
    weighted = files.map { |file| [ file, timings.fetch(file, fallback) ] }
                    .sort_by { |file, seconds| [ -seconds, file ] }
    loads = Array.new(shards, 0.0)
    weighted.each do |_file, seconds|
      index = loads.each_index.min_by { |i| [ loads[i], i ] }
      loads[index] += seconds
    end
    loads
  end

  def balance(files, timings, shards)
    loads = lpt_loads(files, timings, shards)
    { max: loads.max.round(1), min: loads.min.round(1), ratio: (loads.max / loads.min).round(3) }
  end
end

if $PROGRAM_NAME == __FILE__
  args = ARGV.dup
  out = nil
  shards = 6
  committed = File.join(__dir__, "..", "rspec-file-timings.json")
  while args.first&.start_with?("--")
    flag = args.shift
    case flag
    when "--out" then out = args.shift
    when "--shards" then shards = Integer(args.shift)
    when "--committed" then committed = args.shift
    else abort "opcion desconocida: #{flag}"
    end
  end
  abort "uso: --out <candidato.json> [--shards N] <corrida>..." if out.nil? || args.empty?
  abort "--out no puede ser el fichero comprometido (entra por PR)" if File.expand_path(out) == File.expand_path(committed)

  runs = args.map { |dir| RefrescarPesos.run_timings(RefrescarPesos.xml_files_in(dir)) }
  abort "ninguna corrida tiene testcases con file y time" if runs.all?(&:empty?)

  candidate = RefrescarPesos.merge_runs(runs.reject(&:empty?))
  File.write(out, JSON.pretty_generate(candidate.sort.to_h) + "\n")

  files = Dir.glob("spec/**/*_spec.rb").sort
  committed_timings = JSON.parse(File.read(committed))
  warn "archivos spec/ en el arbol: #{files.size}"
  warn "con peso en el candidato: #{files.count { |f| candidate.key?(f) }} (#{(100.0 * files.count { |f| candidate.key?(f) } / [ files.size, 1 ].max).round(1)} %)"
  warn "candidato: #{RefrescarPesos.balance(files, candidate, shards)}"
  warn "comprometido: #{RefrescarPesos.balance(files, committed_timings, shards)}"
  real = RefrescarPesos.shard_loads(args.first)
  warn "real de la corrida #{args.first} (#{real.size} shards): max/min=#{(real.max / real.min).round(3)} (max #{real.max.round(1)} s, min #{real.min.round(1)} s)" if real.size > 1 && real.min.positive?
  warn "escrito #{out} (#{candidate.size} archivos)"
end
