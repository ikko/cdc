#!/usr/bin/env bash
# A signed apt repository from .deb files: static files for any web host (GitHub Pages, ...). Rerun to add versions.
#   CDC_APT_KEY=<gpg key id> bash packaging/apt-repo.sh REPODIR DEB...
# Adds the debs to REPODIR/pool (older versions stay; apt takes the newest), rebuilds the indexes, signs Release
# (InRelease + Release.gpg) with CDC_APT_KEY and exports its public key to REPODIR/cdc.asc. Needs apt-ftparchive
# (apt-utils) and gpg. Users point apt at it with a deb822 file whose Signed-By is that key (README).
set -euo pipefail
[ $# -ge 2 ] || { echo "usage: CDC_APT_KEY=ID $0 REPODIR DEB..." >&2; exit 2; }
key=${CDC_APT_KEY:?set CDC_APT_KEY to the signing key}
out=$1; shift
mkdir -p "$out/pool/main/c/cdc"; cp -- "$@" "$out/pool/main/c/cdc/"
cd "$out"
d=dists/stable; rm -f "$d/Release" "$d/InRelease" "$d/Release.gpg"   # never hash a stale Release into a new one
for a in amd64 arm64; do
  mkdir -p "$d/main/binary-$a"
  apt-ftparchive --arch "$a" packages pool >"$d/main/binary-$a/Packages"
  gzip -9nkf "$d/main/binary-$a/Packages"
done
r=APT::FTPArchive::Release
apt-ftparchive -o $r::Origin=cdc -o $r::Label=cdc -o $r::Suite=stable -o $r::Codename=stable \
  -o $r::Architectures="amd64 arm64" -o $r::Components=main release "$d" >Release.tmp
mv Release.tmp "$d/Release"
gpg --batch --yes -u "$key" --clearsign -o "$d/InRelease" "$d/Release"
gpg --batch --yes -u "$key" --armor --detach-sign -o "$d/Release.gpg" "$d/Release"
gpg --batch --yes --armor --export "$key" >cdc.asc
