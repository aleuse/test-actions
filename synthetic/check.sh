#!/usr/bin/env bash
# Synthetic deterministic failure: the "nightly test" fails until synthetic/value.txt holds the expected value.
set -uo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
EXPECTED=42
GOT=$(tr -d '[:space:]' < "$HERE/value.txt")
if [ "$GOT" = "$EXPECTED" ]; then echo "synthetic-test: ok (value $GOT)"; exit 0; fi
echo "synthetic-test: FAILED: expected $EXPECTED, got $GOT"
exit 1
