#!/usr/bin/env bash
# The armv7 and riscv64 release binaries, run under emulation (no such hardware here): in a clean container of that
# architecture and without cargo, install.sh must take the dist/ binary; then the suite runs on it.
#   bash packaging/build-release.sh && bash tests/e2e/arch.sh
# Needs qemu-user registered with binfmt_misc: CI does it (docker/setup-qemu-action); on a workstation
#   docker run --privileged --rm tonistiigi/binfmt --install arm,riscv64
# Without it a platform is skipped (CDC_REQUIRE_EMU=1: that is a failure).
set -u
R=$(cd -- "$(dirname -- "$0")/../.." && pwd); LOG=$(mktemp -d); rc=0
# The per-architecture repositories (arm32v7/, riscv64/), not `--platform ... debian:12`: that would re-point the
# local tag debian:12 at a foreign architecture, and the next tests/e2e/run.sh would run on it.
for c in linux/arm/v7=arm32v7/debian:12=armv7-unknown-linux-gnueabihf=qemu-arm \
         linux/riscv64=riscv64/debian:13=riscv64gc-unknown-linux-gnu=qemu-riscv64; do
  IFS='=' read -r p img t q <<<"$c"; log=$LOG/${t}.log
  if [ ! -e "/proc/sys/fs/binfmt_misc/$q" ]; then
    echo "SKIP $p (no emulation; see the head of this file)"; [ -z "${CDC_REQUIRE_EMU-}" ] || rc=1; continue
  fi
  if docker run --rm --platform "$p" -e T="$t" -v "$R:/repo:ro" "$img" sh -euc '
    apt-get update -qq >/dev/null 2>&1 && apt-get install -y -qq bash zsh git python3 bsdutils curl >/dev/null 2>&1
    useradd -m -s /bin/bash u; cp -r /repo /home/u/cdc; rm -rf /home/u/cdc/scanner/target; chown -R u /home/u/cdc
    su u -s /bin/bash -c "set -e; cd ~/cdc; bash install.sh -y; export CDC_SCAN=~/.local/share/cdc/cdc-scan CDC_REQUIRE_ZSH=1
      grep -q \"^\$(sha256sum <\$CDC_SCAN | cut -d\\  -f1)  cdc-scan-.*-$T\\\$\" dist/SHA256SUMS
      echo \"scanner: \$(\$CDC_SCAN --version) $T\"; bash tests/test_cdc.sh"
  ' >"$log" 2>&1; then printf 'PASS %-16s %s\n' "$p" "$(grep -m1 '^scanner:' "$log")"
  else printf 'FAIL %s\n' "$p"; grep -E 'FAIL|rror|not found' "$log" | head -15 | sed 's/^/   /'; rc=1; fi
done
echo "logs: $LOG"; exit $rc
