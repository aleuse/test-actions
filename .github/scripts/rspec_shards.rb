#!/usr/bin/env ruby
# frozen_string_literal: true

# Prints the spec files of one shard of the RSpec matrix, one path per line.
#
#   ruby .github/scripts/rspec_shards.rb <shard 1..N> <N>
#
# Files are balanced by the time they took in a recorded full run
# (.github/rspec-file-timings.json, summed per file from its JUnit report).
# Greedy longest-processing-time: the slowest file goes first, each file goes to
# the shard with the least accumulated time. Files missing from the timing map
# (new specs) get the median recorded time, so they still spread across shards.
# Every file in spec/ lands in exactly one shard.

require "json"

shard = Integer(ARGV.fetch(0))
total = Integer(ARGV.fetch(1))
abort "shard must be within 1..#{total}" unless (1..total).cover?(shard)

# RSPEC_TIMINGS_FILE solo se usa en pruebas/simulaciones (D-13); ningun workflow la define, asi que CI usa siempre el archivo de abajo.
timings_path = ENV.fetch("RSPEC_TIMINGS_FILE", File.join(__dir__, "..", "rspec-file-timings.json"))
timings = JSON.parse(File.read(timings_path))
median = timings.values.sort[timings.size / 2]

files = Dir.glob("spec/**/*_spec.rb").sort
weighted = files.map { |file| [ file, timings.fetch(file, median) ] }
                .sort_by { |file, seconds| [ -seconds, file ] }

loads = Array.new(total, 0.0)
buckets = Array.new(total) { [] }
weighted.each do |file, seconds|
  index = loads.each_index.min_by { |i| [ loads[i], i ] }
  buckets[index] << file
  loads[index] += seconds
end

puts buckets.fetch(shard - 1)
