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
# The sample built into the app (used when the community files can't be reached) must match the community's copy,
# or the app would label its notes differently offline (for example "AI, not checked" on notes a person has checked).
curl -fsSL https://raw.githubusercontent.com/cmgfender/factrack/dist/movies/tt0111161/bundle.json \
  -o Sources/FactrackMedia/Resources/tt0111161.bundle.json
echo "Vectors and the built-in sample updated from cmgfender/factrack@$REF. Run: swift test"
