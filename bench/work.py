#!/usr/bin/env python3
"""Carga determinista representativa de un shard de CI (CPU + memoria + compresion). Mismo resultado en x64 y arm64.
Uso: work.py <shard 1..3> -> imprime el checksum del shard; sale 1 si no coincide con bench/expected.txt."""
import hashlib, sys, zlib, random, time
shard = int(sys.argv[1]); t0 = time.time()
h = hashlib.sha256(f"shard{shard}".encode()).digest()
for _ in range(5_000_000 * shard):
    h = hashlib.sha256(h).digest()
rnd = random.Random(1000 + shard)
xs = [rnd.randrange(1 << 30) for _ in range(2_500_000)]
xs.sort()
acc = sum(xs[::997]) % (1 << 61)
buf = bytes((i * 31 + shard) & 0xFF for i in range(30_000_000))
z = zlib.compress(buf, 6)
out = hashlib.sha256(h + acc.to_bytes(8, "big") + len(z).to_bytes(8, "big")).hexdigest()
print(f"shard {shard}: {out} ({time.time()-t0:.1f}s)")
exp = dict(l.split() for l in open("bench/expected.txt") if l.strip())
sys.exit(0 if exp.get(str(shard)) == out else 1)
