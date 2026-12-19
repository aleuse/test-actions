#!/usr/bin/env bash
# T-13 (os): pruebas del drift check y del pin-bump (python3 stdlib + git real; `gh` es un doble). Uso: bash scripts/ci/test-pin-drift.sh
set -euo pipefail
cd "$(dirname "$0")/../.."
python3 -m unittest scripts/ci/test_pin_drift.py
