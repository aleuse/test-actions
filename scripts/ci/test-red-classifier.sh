#!/usr/bin/env bash
# T-08 (os): pruebas unitarias del clasificador de rojos (python3 stdlib, sin red). Uso: bash scripts/ci/test-red-classifier.sh
set -euo pipefail
cd "$(dirname "$0")/../../ci/red-classifier"
python3 -m unittest discover -s . -p 'test_*.py'
