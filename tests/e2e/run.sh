#!/usr/bin/env bash
# End-to-end on clean distros in Docker (local only): install from the checkout (release binary from dist/), run every
# suite as a normal bash user against the INSTALLED scanner, test the ownership filter with a foreign-owned dir,
# upgrade, uninstall.   bash tests/e2e/run.sh [image...]      (first: bash packaging/build-release.sh)
set -uo pipefail
R=$(cd -- "$(dirname -- "$0")/../.." && pwd)
IMAGES=("$@"); [ ${#IMAGES[@]} -gt 0 ] || IMAGES=(ubuntu:24.04 debian:12 fedora:41 alpine:3.20 archlinux:latest)
LOG=$(mktemp -d); rc=0
for img in "${IMAGES[@]}"; do
  log=$LOG/${img//[:\/]/_}.log
  if docker run --rm -v "$R:/repo:ro" "$img" sh -euc '
    { case "$(. /etc/os-release; echo $ID)" in
        ubuntu|debian) apt-get update -qq && apt-get install -y -qq bash zsh git python3 bsdutils curl ;;
        fedora) dnf -q -y install zsh git python3 util-linux findutils procps-ng ;;
        alpine) apk add -q bash zsh git python3 coreutils util-linux shadow curl ;;
        arch) pacman -Syu --noconfirm -q zsh git python ;;   # -Sy alone: a partial upgrade
      esac; } >/dev/null 2>&1
    useradd -m -s /bin/bash -u 1500 u 2>/dev/null || adduser -D -s /bin/bash -u 1500 u
    useradd -M -u 1501 other 2>/dev/null || adduser -D -H -u 1501 other
    groupadd proj 2>/dev/null || addgroup proj; usermod -aG proj u 2>/dev/null || addgroup u proj
    S=/srv/shared; mkdir -p $S/build.1 $S/build.2/deep $S/alien/far $S/prim/near; chmod 1777 $S
    chown u $S/build.1 $S/build.2/deep $S/alien/far $S/prim/near; chown other:proj $S/build.2; chown other $S/alien
    chown other:$(id -g u) $S/prim
    touch -d 2026-01-01 $S/build.1; touch -d 2026-02-01 $S/build.2
    cp -r /repo /home/u/cdc; rm -rf /home/u/cdc/scanner/target; chown -R u /home/u/cdc
    su u -s /bin/bash -c "set -e; cd ~/cdc; bash install.sh -y; export CDC_SCAN=~/.local/share/cdc/cdc-scan CDC_REQUIRE_ZSH=1
      v=\$(grep \"^\$(sha256sum <\$CDC_SCAN | cut -d\\  -f1) \" dist/SHA256SUMS | sed \"s/.*-linux-//\")
      echo \"scanner: \$(\$CDC_SCAN --version) \$v\"; [ \"\$v\" = \$( [ -e /etc/alpine-release ] && echo musl || echo gnu ) ]
      bash tests/test_cdc.sh; bash tests/test_install.sh; python3 tests/test_interactive.py; bash tests/test_owner.sh $S
      bash install.sh -y | grep -q \"already installed\"; bash install.sh --uninstall"
  ' >"$log" 2>&1; then printf 'PASS %-18s %s\n' "$img" "$(grep -m1 '^scanner:' "$log")"
  else printf 'FAIL %s\n' "$img"; grep -E 'FAIL|rror|not found' "$log" | head -15 | sed 's/^/   /'; rc=1; fi
done
echo "logs: $LOG"; exit $rc
