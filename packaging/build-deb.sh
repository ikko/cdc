#!/usr/bin/env bash
# Debian packages from the glibc release binaries in dist/ (first: bash packaging/build-release.sh). Local only.
#   bash packaging/build-deb.sh [OUTDIR [VERSION]]   -> OUTDIR (default dist/)/cdc_VERSION_{amd64,arm64}.deb
# The package holds the engine, the man page, licence and changelog (lintian-clean). An apt package cannot edit ~/.bashrc, so the shell
# function comes from one line the user adds: eval "$(cdc-scan init bash)" (or zsh in ~/.zshrc).
set -euo pipefail
R=$(cd -- "$(dirname -- "$0")/.." && pwd)
V=$(cat "$R/VERSION"); OUT=${1:-$R/dist}; PV=${2:-$V}
command -v dpkg-deb >/dev/null || { echo "build-deb: needs dpkg-deb (Debian/Ubuntu, or the Docker test)" >&2; exit 1; }
mkdir -p "$OUT"; umask 022; MAINT="Miklos Beky <miklos.beky@gmail.com>"
export SOURCE_DATE_EPOCH=${SOURCE_DATE_EPOCH:-$(git -C "$R" log -1 --format=%ct 2>/dev/null || date +%s)}  # reproducible
for a in x86_64:amd64 aarch64:arm64; do
  bin=$R/dist/cdc-scan-$V-${a%%:*}-unknown-linux-gnu
  [ -x "$bin" ] || { echo "build-deb: missing $bin (run packaging/build-release.sh)" >&2; exit 1; }
  w=$(mktemp -d); trap 'rm -rf "$w"' EXIT; chmod 755 "$w"
  install -D -m755 "$bin" "$w/usr/bin/cdc-scan"
  install -d -m755 "$w/usr/share/man/man1" "$w/DEBIAN"
  gzip -9n <"$R/man/man1/cdc.1" >"$w/usr/share/man/man1/cdc.1.gz"; chmod 644 "$w/usr/share/man/man1/cdc.1.gz"
  ln -s cdc.1.gz "$w/usr/share/man/man1/cdc-scan.1.gz"
  # machine-readable copyright (DEP-5); Debian ships the Apache-2.0 text itself, a package refers to it
  install -d -m755 "$w/usr/share/doc/cdc"
  cat >"$w/usr/share/doc/cdc/copyright" <<CPY
Format: https://www.debian.org/doc/packaging-manuals/copyright-format/1.0/
Upstream-Name: cdc
Source: https://github.com/ikko/cdc

Files: *
Copyright: 2026 Miklos Beky <miklos.beky@gmail.com>
License: Apache-2.0
 On Debian systems, the full text of the Apache License, Version 2.0 can be
 found in /usr/share/common-licenses/Apache-2.0.
CPY
  chmod 644 "$w/usr/share/doc/cdc/copyright"
  printf 'cdc (%s) stable; urgency=medium\n\n  * Upstream release: https://github.com/ikko/cdc/releases\n\n -- %s  %s\n' \
    "$PV" "$MAINT" "$(LC_ALL=C date -u -R -d "@$SOURCE_DATE_EPOCH")" | gzip -9n >"$w/usr/share/doc/cdc/changelog.gz"
  chmod 644 "$w/usr/share/doc/cdc/changelog.gz"
  # libc6 >= 2.31: the floor of the Debian 11 build (the binary needs GLIBC_2.30); libgcc-s1: Rust's unwinder
  cat >"$w/DEBIAN/control" <<CTL
Package: cdc
Version: $PV
Architecture: ${a#*:}
Maintainer: $MAINT
Installed-Size: $(du -sk --exclude=DEBIAN "$w" | cut -f1)
Depends: libc6 (>= 2.31), libgcc-s1
Suggests: fzf, git
Section: utils
Priority: optional
Homepage: https://github.com/ikko/cdc
Description: cd to the newest directory with a given name (bash, zsh)
 cdc name jumps to the newest directory called name or name.* below your
 home: the current one of project, project.1, project.2. No training: it
 finds what exists, not where you went. Lookups are cached; a miss walks the
 tree in parallel.
 .
 Setup: add one line to ~/.bashrc or ~/.zshrc and open a new shell:
   eval "\$(cdc-scan init bash)"
   eval "\$(cdc-scan init zsh)"
CTL
  dpkg-deb --root-owner-group -Zxz --build "$w" "$OUT/cdc_${PV}_${a#*:}.deb" >/dev/null
  rm -rf "$w"; trap - EXIT
done
ls "$OUT"/cdc_"$PV"_*.deb
