# Job «lint» representativo: carga Ruby determinista (parseo + hashing). Mismo resultado en x64 y arm64.
require "digest"
h = Digest::SHA256.digest("lint")
6_000_000.times { h = Digest::SHA256.digest(h) }
src = (1..40_000).map { |i| "def m#{i}(a, b = #{i}); a + b * #{i}; end\n" }.join
RubyVM::InstructionSequence.compile(src) # parseo/compilacion
puts Digest::SHA256.hexdigest(h + src)[0, 16]
exit(Digest::SHA256.hexdigest(h + src)[0, 16] == File.read("bench/expected-lint.txt").strip ? 0 : 1)
