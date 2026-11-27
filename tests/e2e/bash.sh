#!/usr/bin/env bash
# The bash floor in Docker (official bash images, Alpine + coreutils for the test harness). bash 3.2 (macOS /bin/bash):
# the bash glue refuses (with a hint when interactive), install.sh still works and sets up zsh (the macOS default
# shell). 4.4 and 5.0 run the full suite.
#   bash tests/e2e/bash.sh        (first: bash packaging/build-release.sh)
R=$(cd -- "$(dirname -- "$0")/../.." && pwd); rc=0
out=$(docker run --rm -v "$R:/r:ro" bash:3.2 sh -c 'apk add -q zsh >/dev/null 2>&1; adduser -D u; cp -r /r /home/u/c; chown -R u /home/u/c
  su u -c "cd ~/c; bash -ic \". shell/cdc.bash; echo src=\\\$?\" </dev/null; bash -c \". shell/cdc.bash; echo quiet=\\\$?\"
    bash install.sh -y; echo inst=\$?; mkdir -p ~/p/x.1
    zsh -ic \"cdc x >/dev/null && echo zsh=\\\$PWD\" </dev/null"' 2>&1)
if [ "$(grep -c 'needs bash >= 4.4' <<<"$out")" = 1 ] && grep -q src=1 <<<"$out" && grep -q quiet=1 <<<"$out" && grep -q inst=0 <<<"$out" && grep -q 'zsh=/home/u/p/x.1' <<<"$out"
then echo "PASS bash 3.2: glue refused, install.sh + zsh work"; else echo "FAIL bash 3.2: $out"; rc=1; fi
for v in 4.4 5.0; do
  out=$(docker run --rm -v "$R:/r:ro" "bash:$v" sh -c 'apk add -q coreutils git >/dev/null 2>&1; adduser -D u
    cp -r /r /home/u/c; chown -R u /home/u/c
    su u -c "cd ~/c && CDC_SCAN=\$PWD/dist/cdc-scan-$(cat /r/VERSION)-\$(uname -m)-unknown-linux-musl bash tests/test_cdc.sh"' 2>&1)
  if tail -1 <<<"$out" | grep -q 'all tests passed'; then echo "PASS bash $v"; else echo "FAIL bash $v"; grep FAIL <<<"$out" | head; rc=1; fi
done
exit $rc
