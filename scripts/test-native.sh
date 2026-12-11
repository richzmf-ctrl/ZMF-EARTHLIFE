#!/usr/bin/env bash
# Compiles and runs the ELE native C++ core tests (works on macOS and Linux).
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT="${TMPDIR:-/tmp}/ele_native_tests"
CXX="${CXX:-clang++}"
"$CXX" -std=c++17 -O2 -Wall -Wextra -Werror \
  -I "$ROOT/Packages/EarthLifeCore/Sources/ELENative/include" \
  "$ROOT/Packages/EarthLifeCore/Sources/ELENative/ELENative.cpp" \
  "$ROOT/Tests/Native/native_tests.cpp" -o "$OUT"
"$OUT"
