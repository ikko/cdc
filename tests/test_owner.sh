#!/usr/bin/env bash
# Ownership filter (SECURITY.md S1). Needs a directory owned by ANOTHER user, so it runs in Docker (tests/e2e/run.sh):
# root prepares $1 = a shared dir with build.1 (ours, older), build.2 (foreign, newer, its group one of ours) holding
# our deep, alien (foreign, no group of ours) holding our far, and prim (foreign, our PRIMARY group) holding our
# near, then runs this as the user.
SH=${1:?shared dir}; R=$(cd -- "$(dirname -- "$0")/.." && pwd)
fail=0; ok() { [ "$2" = "$3" ] || { echo "FAIL[$B] $1: got '$2' want '$3'"; fail=1; }; }
B=bash   # the rule lives in cdc-scan; one glue suffices
{ C=$(mktemp -d); export CDC_CACHE=$C/dirs CDC_HISTORY=$C/hist CDC_IGNORE=$C/ign
  source "$R/shell/cdc.bash"
  cd /; cdc "$SH" build >/dev/null;                       ok own-wins "$PWD" "$SH/build.1"
  cd /; CDC_ANY_OWNER=1 cdc -r "$SH" build >/dev/null;    ok any-owner "$PWD" "$SH/build.2"
  ok foreign-cached "$(grep -c "$SH/build.2" "$CDC_CACHE")" 1
  cd /; cdc "$SH" build >/dev/null;                       ok cache-filtered "$PWD" "$SH/build.1"
  ok foreign-purged "$(grep -c "$SH/build.2" "$CDC_CACHE")" 0
  cd /; cdc "$SH" build.2 >/dev/null 2>&1;                ok foreign-exact "$? $PWD" "1 /"
  # ours, inside a foreign dir: its owner can swap it between the check and the cd (SECURITY.md S18), so it counts
  # only where we share a group with the owner (a shared project), not below a stranger's directory
  ok shared-group-below "$(cd /; cdc "$SH" deep >/dev/null && echo "$PWD")" "$SH/build.2/deep"
  ok shared-group-cache "$(cd /; cdc "$SH" deep >/dev/null && echo "$PWD")" "$SH/build.2/deep"
  cd /; cdc "$SH" far >/dev/null 2>&1;                    ok foreign-below "$? $PWD" "1 /"
  cd /; cdc "$SH" near >/dev/null 2>&1;                   ok primary-group-below "$? $PWD" "1 /"   # one group for all users
  cd /; CDC_ANY_OWNER=1 cdc "$SH" far >/dev/null;         ok foreign-below-any "$PWD" "$SH/alien/far"
  cd /; cdc "$SH" far >/dev/null 2>&1;                    ok foreign-below-cache "$? $PWD" "1 /"
  rm -rf "$C"
}
[ $fail -eq 0 ] && echo "owner: all tests passed"; exit $fail
