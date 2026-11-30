#!/usr/bin/env bash
# Refresh the conformance vectors from the Factrack format repository (default: its main branch).
set -euo pipefail
REF="${1:-main}"
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
git clone --depth 1 --branch "$REF" https://github.com/cmgfender/factrack "$tmp/factrack"
rm -rf Tests/FactrackTests/vectors
cp -R "$tmp/factrack/tests/vectors" Tests/FactrackTests/vectors
rm -rf "$tmp"
echo "Vectors updated from cmgfender/factrack@$REF. Run: swift test"
