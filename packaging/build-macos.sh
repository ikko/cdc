#!/usr/bin/env bash
# Build the macOS binaries of cdc-scan into dist/, on a Mac (Xcode command line tools + rustup; nothing is uploaded).
# Both targets build on either CPU: the Apple SDK links x86_64 and arm64. Run after packaging/build-release.sh (which
# empties dist/) to get all six binaries under one SHA256SUMS.
#   bash packaging/build-macos.sh
set -euo pipefail
[ "$(uname -s)" = Darwin ] || { echo "build-macos.sh: needs macOS (the Apple SDK)" >&2; exit 2; }
R=$(cd -- "$(dirname -- "$0")/.." && pwd)
V=$(cat "$R/VERSION")
targets=(x86_64-apple-darwin aarch64-apple-darwin)
src=$( (cd "$R" && cat scanner/Cargo.toml scanner/Cargo.lock scanner/src/*.rs shell/cdc.bash shell/cdc.zsh) |
  shasum -a 256 | cut -d' ' -f1)
mkdir -p "$R/dist"
# one SOURCES for the whole dist/: binaries from other sources must not end up next to these
if [ -r "$R/dist/SOURCES" ] && [ "$(cat "$R/dist/SOURCES")" != "$src" ] && ls "$R"/dist/cdc-scan-* >/dev/null 2>&1
then
  echo "build-macos.sh: dist/ holds binaries built from other sources; rerun packaging/build-release.sh" >&2; exit 1
fi
rustup target add "${targets[@]}" >/dev/null
for t in "${targets[@]}"; do
  cargo build --quiet --release --locked --manifest-path "$R/scanner/Cargo.toml" --target "$t" \
    --target-dir "$R/scanner/target/dist"
  cp "$R/scanner/target/dist/$t/release/cdc-scan" "$R/dist/cdc-scan-$V-$t"
done
cd "$R/dist"
shasum -a 256 cdc-scan-* >SHA256SUMS   # the same format as sha256sum: "<hash>  <file>"
echo "$src" >SOURCES
ls -l; cat SHA256SUMS
