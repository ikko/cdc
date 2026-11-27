#!/usr/bin/env bash
# The apt channel end to end, in Docker, nothing published: .deb files and a signed repository (throwaway ed25519
# key) are built by a Debian 13 "publisher"; clean clients add it the documented way (deb822 + Signed-By), then:
#   apt install -> the user's one-line setup works (bash; zsh on one client) -> the publisher adds a newer version
#   -> apt upgrade takes it. A client pinned to another key must refuse the repository.
# Clients: Debian 11 (glibc floor, gpgv), Debian 13 (apt 3 / sqv, the strict signature policy), Ubuntu 24.04.
#   bash tests/e2e/apt.sh      (first: bash packaging/build-release.sh)
set -uo pipefail
R=$(cd -- "$(dirname -- "$0")/../.." && pwd); V=$(cat "$R/VERSION"); V2="$V+up1"
W=$(mktemp -d "$R/.e2e.XXXXXX"); C=(); rc=0   # in the checkout: colima mounts only $HOME (not $TMPDIR)
cleanup() { [ ${#C[@]} -eq 0 ] || docker rm -f "${C[@]}" >/dev/null; rm -rf "$W"; }; trap cleanup EXIT
ok() { if [ "$2" = "$3" ]; then echo "PASS $1"; else echo "FAIL $1: got '$2' want '$3'"; rc=1; fi; }

docker build -q -t cdc-apt-pub - >/dev/null <<'EOF' || exit 1
FROM debian:13-slim
RUN apt-get update -qq && apt-get install -y -qq --no-install-recommends apt-utils gnupg >/dev/null
EOF
for i in debian:11 debian:13 ubuntu:24.04; do docker pull -q "$i" >/dev/null || exit 1; done
pub() { docker run --rm -u "$(id -u):$(id -g)" -e HOME=/w -e GNUPGHOME=/w/gnupg -e CDC_APT_KEY=cdc@invalid \
  -v "$R:/r:ro" -v "$W:/w" cdc-apt-pub bash -ec "$1"; }
pub 'mkdir -m700 /w/gnupg
  for k in cdc other; do gpg -q --batch --passphrase "" --quick-gen-key "$k test <$k@invalid>" ed25519 sign never; done
  gpg -q --armor --export other@invalid >/w/other.asc
  bash /r/packaging/build-deb.sh /w/v1 >/dev/null; bash /r/packaging/apt-repo.sh /w/repo /w/v1/*.deb' || exit 1
ok deb-files "$(cd "$W/repo/pool/main/c/cdc" && ls)" "cdc_${V}_amd64.deb
cdc_${V}_arm64.deb"

# the documented user setup; `apt-get update` only of this source (no network, so no distro mirror noise)
add_repo() { docker exec "$1" sh -c "mkdir -p /etc/apt/keyrings && cp $2 /etc/apt/keyrings/cdc.asc
  printf 'Types: deb\nURIs: file:/repo\nSuites: stable\nComponents: main\nSigned-By: /etc/apt/keyrings/cdc.asc\n' \
    >/etc/apt/sources.list.d/cdc.sources"; }
upd() { docker exec "$1" apt-get update -o Dir::Etc::sourcelist=sources.list.d/cdc.sources \
  -o Dir::Etc::sourceparts=- -o APT::Get::List-Cleanup=0 2>&1; }
ver() { docker exec "$1" dpkg-query -W -f='${Version}' cdc 2>/dev/null; }
use() { docker exec -u u "$1" "$2" -ic "cdc x >/dev/null && echo \$PWD" 2>/dev/null | tail -n1; }   # $2: bash|zsh

for img in debian:11 debian:13 ubuntu:24.04; do
  c=$(docker run -d -v "$W/repo:/repo:ro" "$img" sleep infinity) || { rc=1; continue; }; C+=("$c")
  add_repo "$c" /repo/cdc.asc
  out=$(upd "$c"); ok "$img:update-clean" "$(grep -cE '^(W|E|Err):' <<<"$out")" 0
  [ "$rc" = 0 ] || grep -E '^(W|E|Err):' <<<"$out"
  docker exec "$c" sh -c 'DEBIAN_FRONTEND=noninteractive apt-get install -y -qq cdc >/dev/null 2>&1'
  ok "$img:installed" "$(ver "$c")" "$V"
  docker exec "$c" sh -c 'useradd -m -s /bin/bash u && su u -c "mkdir -p ~/p/x.1 && echo \"eval \\\"\\\$(cdc-scan init bash)\\\"\" >>~/.bashrc"'
  ok "$img:bash-setup" "$(use "$c" bash)" /home/u/p/x.1
  if [ "$img" = debian:13 ]; then   # zsh from the distro mirror (network)
    docker exec "$c" sh -c 'apt-get update -qq >/dev/null 2>&1; apt-get install -y -qq zsh >/dev/null 2>&1
      su u -c "echo \"eval \\\"\\\$(cdc-scan init zsh)\\\"\" >~/.zshrc"'
    ok "$img:zsh-setup" "$(use "$c" zsh)" /home/u/p/x.1
  fi
done

# a newer version appears in the repository; apt upgrade takes it on every client
pub "bash /r/packaging/build-deb.sh /w/v2 '$V2' >/dev/null; bash /r/packaging/apt-repo.sh /w/repo /w/v2/*.deb" || exit 1
for c in "${C[@]}"; do
  img=$(docker inspect -f '{{.Config.Image}}' "$c")
  upd "$c" >/dev/null; docker exec "$c" sh -c 'DEBIAN_FRONTEND=noninteractive apt-get upgrade -y -qq >/dev/null 2>&1'
  ok "$img:upgraded" "$(ver "$c")" "$V2"
  ok "$img:works-after-upgrade" "$(use "$c" bash)" /home/u/p/x.1
done

# pinned to another key: the repository is refused and nothing installs
c=$(docker run -d -v "$W/repo:/repo:ro" -v "$W/other.asc:/other.asc:ro" debian:13 sleep infinity); C+=("$c")
add_repo "$c" /other.asc
out=$(upd "$c"); ok wrong-key-refused "$(grep -qE 'NO_PUBKEY|not signed' <<<"$out" && echo yes)" yes
docker exec "$c" apt-get install -y -qq cdc >/dev/null 2>&1; ok wrong-key-no-install "$?" 100
exit $rc
