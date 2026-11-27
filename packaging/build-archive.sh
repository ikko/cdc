#!/usr/bin/env bash
# The release archive: the committed tree (git archive HEAD) plus the binaries in dist/, under cdc/. install.sh
# fetches it (curl ... | bash, cdc -u: releases/latest/download/cdc.tar.gz) and installs from it without Rust.
#   bash packaging/build-archive.sh [OUT]   (default: cdc.tar.gz in the checkout; after build-release.sh/build-macos.sh)
set -euo pipefail
R=$(cd -- "$(dirname -- "$0")/.." && pwd); OUT=${1:-$R/cdc.tar.gz}
die() { echo "build-archive.sh: $*" >&2; exit 1; }
ls "$R"/dist/cdc-scan-* >/dev/null 2>&1 && [ -f "$R/dist/SHA256SUMS" ] || die "dist/ holds no binaries (packaging/build-release.sh)"
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
git -C "$R" archive --prefix=cdc/ HEAD | tar -xf - -C "$T"
mkdir -p "$T/cdc/dist"; cp "$R"/dist/cdc-scan-* "$R/dist/SHA256SUMS" "$T/cdc/dist/"
if [ -f "$R/dist/SOURCES" ]; then   # binaries built from the committed sources, else the installer would skip them
  h=$( (cd "$T/cdc" && cat scanner/Cargo.toml scanner/Cargo.lock scanner/src/*.rs shell/cdc.bash shell/cdc.zsh) |
    if command -v sha256sum >/dev/null; then sha256sum; else shasum -a 256; fi | cut -d' ' -f1)
  [ "$h" = "$(cat "$R/dist/SOURCES")" ] || die "dist/ was built from other sources than HEAD (uncommitted changes?)"
  cp "$R/dist/SOURCES" "$T/cdc/dist/"
fi
tar -czf "$OUT" -C "$T" cdc
echo "$OUT"
