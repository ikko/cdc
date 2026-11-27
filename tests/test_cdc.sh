#!/usr/bin/env bash
# Tests for cdc: every case runs as a snippet in the shell under test (bash, and zsh when installed) with that
# shell's glue sourced, so both glues are held to the same behaviour. Run: bash tests/test_cdc.sh
# Logic shared by both (cache caps, history trim, quoting, paths) is unit-tested in scanner/ (cargo test).
SRC=$(cd -- "$(dirname -- "$0")/.." && pwd)
DIRS=(); trap 'rm -rf "${DIRS[@]}"' EXIT
fail=0
assert() { [ "$2" = "$3" ] || { echo "FAIL[$B] $1: got '$2' want '$3'"; fail=1; }; }
run() { local s=$1; shift; "${X[@]}" -c ". \"\$G\" || exit 9; $s" _ "$@"; }   # snippet in the shell under test
at() { run 'cd "$1" || exit 9; shift; cdc "$@" >/dev/null 2>&1; echo "$? $PWD"' "$@"; }   # dir args… -> "rc pwd"
check() { # name expected-relative-path (or "" = cwd unchanged, rc!=0) cdc-args...   (from $T, HOME=$T)
  local n=$1 want=$2 r; shift 2; r=$(at "$T" "$@"); local rc=${r%% *} got=${r#* }; got=${got#"$T"}; got=${got#/}
  if [ -z "$want" ]; then [ "$rc" != 0 ] && [ -z "$got" ] || { echo "FAIL[$B] $n: rc=$rc cwd=$got"; fail=1; }
  else [ "$rc" = 0 ] && [ "$got" = "$want" ] || { echo "FAIL[$B] $n: rc=$rc got=$got want=$want"; fail=1; }; fi
}
cached() { grep -cxF "$1" "$CDC_CACHE"; }
complete_core() { (cd "${CROOT:-$T}" && CDC_PWD=$PWD "$SCAN" complete "$@") | LC_ALL=C sort | paste -sd' '; }

SCAN=${CDC_SCAN:-$SRC/scanner/target/release/cdc-scan}
[ -x "$SCAN" ] || { echo "FAIL no cdc-scan at $SCAN (cd scanner && cargo build --release)"; exit 1; }
export CDC_SCAN=$SCAN

suite() { # $1 = shell
  B=$1
  case $B in bash) X=(bash --norc --noprofile); G=$SRC/shell/cdc.bash;; zsh) X=(zsh -f); G=$SRC/shell/cdc.zsh;; esac
  export G T C; T=$(mktemp -d); C=$(mktemp -d); DIRS+=("$T" "$C")
  unset CDC_ROOT CDC_TTL; export HOME=$T CDC_CACHE=$C/dirs CDC_HISTORY=$C/hist CDC_IGNORE=$C/ignore CDC_WALKS=$C/walks
  mkdir -p "$T/a/folder.1" "$T/b/folder.2" "$T/.git/folder.9" "$T/sp ace/folder.3" "$T/x/folderly" \
           "$T/backup_of_x/folder.5" "$T/y/folder.7.egg-info" "$T/z/folder.8.bak"
  touch -d '2026-01-01' "$T/a/folder.1"; touch -d '2026-02-01' "$T/b/folder.2"
  touch -d '2026-03-01' "$T/.git/folder.9"; touch -d '2025-01-01' "$T/sp ace/folder.3"
  touch -d '2026-05-01' "$T/backup_of_x/folder.5" "$T/y/folder.7.egg-info" "$T/z/folder.8.bak"

  # resolution (the last three newest dirs are ignored by the built-in patterns)
  check stem-newest   b/folder.2 folder
  check exact         a/folder.1 folder.1
  check missing       ""         nope
  check pruned        ""         folder.9
  check ignored       ""         folder.5
  check ignored-glob  ""         folder.7.egg-info
  check space         "sp ace/folder.3" folder.3
  check glob-literal  ""         'fo*'
  check no-prefix     ""         folder.      # must not match folderly
  check no-arg        ""
  # cache
  assert cache-filled  "$(cached "$T/b/folder.2")" 1
  assert cache-pruned  "$(cached "$T/.git/folder.9")" 0
  assert cache-private "$(stat -c %a "$CDC_CACHE")" 600
  # freshness: a new sibling of a cached match is seen at once (its parent changed since the walk); a new match
  # elsewhere only after CDC_TTL hours (record aged here) or with -r; CDC_TTL=0 trusts the cache forever
  mkdir "$T/b/folder.4"; touch -d '2026-04-01' "$T/b/folder.4"
  check sibling-seen   b/folder.4 folder
  rmdir "$T/b/folder.4"
  check dead-skipped   b/folder.2 folder
  assert dead-purged   "$(cached "$T/b/folder.4")" 0
  mkdir "$T/b/folder.5"$'\n'x; check sibling-nl-skipped b/folder.2 folder   # S13 on the sibling path too
  assert sibling-nl-not-cached "$(grep -c "^$T/b/folder.5" "$CDC_CACHE")" 0; rmdir "$T/b/folder.5"$'\n'x
  mkdir -p "$T/n/folder.61"; touch -d '2026-04-02' "$T/n/folder.61"
  check cache-hit-stale b/folder.2 folder      # by design within the TTL
  age() { awk -F'\t' -v OFS='\t' -v t=$(( $(date +%s) - 25 * 3600 )) '$2 == "folder" { $1 = t } 1' "$CDC_WALKS" >"$C/w" && mv "$C/w" "$CDC_WALKS"; }
  age; CDC_TTL=0 check ttl-off b/folder.2 folder
  age; check ttl-expired n/folder.61 folder
  mkdir -p "$T/m/folder.62"; touch -d '2026-04-03' "$T/m/folder.62"
  check refresh        m/folder.62 -r folder
  rm -r "$T/n" "$T/m"
  check refresh-dead   b/folder.2 folder
  # one walk with many matches must not evict the rest of the cache: only its newest 100 enter
  mkdir -p "$T/mm/many."{1..150}; touch -d '2026-01-01' "$T/mm/many."*; touch -d '2026-02-01' "$T/mm/many.7"
  check many-newest    mm/many.7 many
  assert many-capped   "$(grep -c '/mm/many\.' "$CDC_CACHE")" 100
  assert many-kept-others "$(cached "$T/a/folder.1")" 1
  rm -r "$T/mm"
  # a newline in a name would split a path in the line-based files into two lines (SECURITY.md S13)
  mkdir -p "$T/evil"$'\n'"$T/q/inj.1" "$T/q/inj.1"; touch -d '2026-01-01' "$T/q/inj.1"
  check nl-skipped     q/inj.1 -r inj
  assert nl-not-cached "$(grep -c "^$T/evil" "$CDC_CACHE")" 0
  "$SCAN" hist-add "$T/x"$'\n'"$T/q"; assert nl-not-logged "$(grep -cx "$T/q" "$CDC_HISTORY")" 0
  rm -r "$T/evil"$'\n' "$T/q"
  printf '%s\n' "$T/y/folder.7.egg-info" >>"$CDC_CACHE"                    # stale entry now covered by an ignore glob
  check ignored-in-cache b/folder.2 folder
  assert ignored-purged "$(cached "$T/y/folder.7.egg-info")" 0
  # search roots: $HOME (default), <from> (explicit dir), -g (git root)
  assert from-pwd        "$(at "$T/b" . folder.2)" "0 $T/b/folder.2"
  assert from-pwd-only   "$(at "$T/b" . folder.1)" "1 $T/b"                 # cached a/folder.1 is not below b/
  assert root-home       "$(at "$T/b" folder.1)" "0 $T/a/folder.1"
  assert from-abs        "$(at "$T/b" "$T/a" folder)" "0 $T/a/folder.1"
  assert env-root        "$(CDC_ROOT=$T/a at "$T" folder)" "0 $T/a/folder.1"
  assert from-beats-env  "$(CDC_ROOT=$T/a at "$T/b" "$T/b" folder)" "0 $T/b/folder.2"
  assert env-root-bad    "$(CDC_ROOT=$T/nope at "$T" folder)" "2 $T"
  assert from-rel        "$(at "$T" a/ folder)" "0 $T/a/folder.1"
  assert from-dotdot     "$(at "$T/a" .. folder.3)" "0 $T/sp ace/folder.3"
  assert from-space      "$(at "$T" "sp ace" folder)" "0 $T/sp ace/folder.3"
  assert from-missing    "$(at "$T" nope folder)" "2 $T"
  assert three-args      "$(at "$T" a b folder)" "2 $T"
  git init -q "$T/repo" && mkdir -p "$T/repo/sub/deep" "$T/repo/other/folder.8"
  assert root-git        "$(at "$T/repo/sub/deep" -g folder.8)" "0 $T/repo/other/folder.8"
  assert root-git-only   "$(at "$T/repo/sub/deep" . folder.8)" "1 $T/repo/sub/deep"
  ln -s repo "$T/repolink"   # git prints the physical top level; cdc keeps the path the user came through
  assert root-git-link   "$(at "$T/repolink/sub/deep" -g folder.8)" "0 $T/repolink/other/folder.8"
  assert git-no-from     "$(at "$T/repo/sub/deep" -g .. folder.8)" "2 $T/repo/sub/deep"
  assert not-a-repo      "$(at "$T" -g x)" "2 $T"
  assert u-no-installer  "$(at "$T" -u x)" "1 $T"   # a glue sourced from a checkout has no install.sh beside it
  assert bad-option      "$(at "$T" -x)" "2 $T"
  # history: shared log, per-shell cursor
  rm -f "$CDC_HISTORY"
  (umask 022; check h0 a/folder.1 folder.1); assert hist-private "$(stat -c %a "$CDC_HISTORY")" 600
  rm -f "$CDC_HISTORY"
  assert nav "$(run 'cd "$T"; for a in folder.1 folder.2 folder.3; do cdc "$a" >/dev/null; done
      for s in - - - + + + - X +; do if [ "$s" = X ]; then cdc folder.1 >/dev/null; else cdc "$s" >/dev/null 2>&1; fi
        echo "$? ${PWD#"$T"/}"; done' | paste -sd'|')" \
    "0 b/folder.2|0 a/folder.1|1 a/folder.1|0 b/folder.2|0 sp ace/folder.3|1 sp ace/folder.3|0 b/folder.2|0 a/folder.1|1 a/folder.1"
  run 'cd "$T" && cdc . folder.2' >/dev/null   # another shell, same log
  assert shared-log "$(at "$T/x" -)" "0 $T/b/folder.2"
  # prompt hook: plain cd is logged once, navigation is not logged
  n0=$(wc -l <"$CDC_HISTORY")
  assert hook "$(run 'cd "$T/a"; _cdc_prompt; cd "$T/x"; _cdc_prompt; _cdc_prompt; cdc - >/dev/null; _cdc_prompt; echo ok')" ok
  assert hook-logs "$(( $(wc -l <"$CDC_HISTORY") - n0 ))" 2
  assert hook-entry "$(tail -n1 "$CDC_HISTORY" | cut -f2)" "$T/x"
  assert history-show "$(run 'cdc -H 2' | grep -c "^[ >] [0-9-]* [0-9:]*  $T/")" 2
  assert history-cursor "$(run 'cdc - >/dev/null; cdc -H 50' | grep -c '^>')" 1
  # n is a count: older lines left out -> a header on stderr; a non-number warns and shows the default
  assert history-header "$(run 'cdc -H 2' 2>&1 >/dev/null | grep -c '^cdc: the last 2 of [0-9]* history entries')" 1
  assert history-all-quiet "$(run 'cdc -H 999' 2>&1 >/dev/null | wc -l | tr -d ' ')" 0
  assert history-not-count "$(run 'cdc -H "Drop Box"' 2>&1 >/dev/null | grep -c "^cdc: -H takes a count: 'Drop Box'")" 1
  assert history-not-count-shows "$(run 'cdc -H "Drop Box"' 2>/dev/null | wc -l | tr -d ' ')" "$(run 'cdc -H' 2>/dev/null | wc -l | tr -d ' ')"
  # hook registration in interactive shells: once
  if [ "$B" = bash ]; then
    for pc in 'PROMPT_COMMAND="echo hi"' 'PROMPT_COMMAND=(echo)'; do
      assert "hook-once[$pc]" "$(bash --norc -ic "$pc; . '$G'; . '$G'; printf '%s\n' \"\${PROMPT_COMMAND[@]}\"" 2>/dev/null | grep -o _cdc_prompt | wc -l)" 1
    done
  else assert hook-once "$(zsh -f -ic ". '$G'; . '$G'; print -l \$precmd_functions" 2>/dev/null | grep -c _cdc_prompt)" 1; fi
  # eval "$(cdc-scan init SHELL)" (packages, cargo): no file to source, no CDC_SCAN; the engine and the man page are
  # found next to the binary, whose directory is quoted into the glue (here it holds a space and a quote)
  I="$C/i n'it"; mkdir -p "$I/man/man1"; cp "$SCAN" "$I/cdc-scan"; : >"$I/man/man1/cdc.1"
  assert init "$(cd "$T" && env -u CDC_SCAN -u MANPATH "${X[@]}" -c 'eval "$("$1" init "$2")"; cdc folder.1 >/dev/null; echo "$? $PWD|$_CDC_SCAN|$MANPATH"' _ "$I/cdc-scan" "$B")" \
    "0 $T/a/folder.1|$I/cdc-scan|$I/man:"
  rm -r "$I"
  # ordering: sub-second mtimes count in any locale; equal mtimes -> smaller path
  mkdir -p "$T/s1/subsec.1" "$T/s2/subsec.2" "$T/t1/tie" "$T/t2/tie"
  touch -d '2026-01-01 00:00:00.7' "$T/s1/subsec.1"; touch -d '2026-01-01 00:00:00.2' "$T/s2/subsec.2"
  touch -d '2026-01-01 00:00:00' "$T/t1/tie" "$T/t2/tie"
  for loc in C hu_HU.UTF-8; do
    LC_ALL=$loc check "subsecond-walk[$loc]" s1/subsec.1 -r subsec; LC_ALL=$loc check "subsecond-cache[$loc]" s1/subsec.1 subsec
  done 2>/dev/null
  check tie-walk t1/tie -r tie; check tie-cache t1/tie tie
  # unreadable dir: skipped silently; symlinks: not followed; non-UTF-8 names: reachable (where the FS has them:
  # APFS refuses them with EILSEQ)
  mkdir -p "$T/np/tie.9" "$T/real/linked.1"; ln -s "$T/real/linked.1" "$T/s1/linked.2"
  nonutf=; mkdir -p "$T/$(printf '\xff')/nonutf.1" 2>/dev/null && nonutf=1
  touch -d 2026-09-01 "$T/np/tie.9"; chmod 000 "$T/np"
  assert eacces-quiet "$(run 'cd "$T"; cdc -r tie 2>&1 >/dev/null; echo "$? $PWD"')" "0 $T/t1/tie"
  if [ -n "$nonutf" ]; then check nonutf-walk "$(printf '\xff')/nonutf.1" -r nonutf
    check nonutf-cache "$(printf '\xff')/nonutf.1" nonutf; else echo "note: no non-UTF-8 names on this FS: nonutf tests skipped"; fi
  check symlink-not-followed real/linked.1 -r linked
  # a name stored decomposed (NFD: a + U+0301) is found by the precomposed query a terminal sends (NFC: U+00E1)
  mkdir -p "$T/nfd/$(printf 'a\xcc\x81rv\xc3\xadz.1')"
  check nfd-walk "nfd/$(printf 'a\xcc\x81rv\xc3\xadz.1')" -r "$(printf '\xc3\xa1rv\xc3\xadz')"
  check nfd-cache "nfd/$(printf 'a\xcc\x81rv\xc3\xadz.1')" "$(printf '\xc3\xa1rv\xc3\xadz')"; rm -rf "${T:?}/nfd"
  chmod 755 "$T/np"; rm -rf "${T:?}/np" "$T/real" "${T:?}/$(printf '\xff')" "$T/s1" "$T/s2" "$T/t1" "$T/t2"
  # a directory name carrying an escape sequence is shown quoted, never raw, in -l and -H (SECURITY.md S5)
  e=$'evil.\e]0;pwned\a'; mkdir -p "$T/$e"; check esc-reachable "$e" -r evil
  assert esc-list "$(run 'cdc -l evil' | grep -c $'\e')" 0; assert esc-hist "$(run 'cdc -H 1' | grep -c $'\e')" 0
  assert esc-list-quoted "$(run 'cdc -l evil')" "$(printf '%q' "$T/$e")"
  # the timestamp field of a history line is printed as a number, whatever the file holds
  cp "$CDC_HISTORY" "$T/.hk"; printf '17\e]0;pwned\a000000\t%s\n' "$T" >>"$CDC_HISTORY"
  assert esc-hist-ts "$(run 'cdc -H 1' 2>&1 | grep -c $'\e')" 0; mv "$T/.hk" "$CDC_HISTORY"
  assert esc-print-quoted "$(run 'cd "$T"; cdc -p evil 2>&1')" "$(printf '%q' "$T/$e")"; rm -rf "${T:?}/$e"
  assert list-missing "$(run 'cdc -l evil')" "$(printf '%q' "$T/$e")  [missing]"
  # names starting with '-' need --
  mkdir -p "$T/-dash"; check dashdash -dash -- -dash; rmdir "$T/-dash"
  # CDC_XDEV (SECURITY.md S8): /dev/shm is its own mount below /dev (host and Docker). Default: entered; CDC_XDEV=1:
  # not walked into, a cached entry there is skipped but kept, the mount point itself still matches
  if [ -w /dev/shm ] && [ "$(stat -c %d /dev)" != "$(stat -c %d /dev/shm)" ]; then
    D=$(mktemp -d /dev/shm/cdcx.XXXXXX); mkdir "$D/xdevp.1"
    assert xdev-off            "$(at / -r /dev xdevp)" "0 $D/xdevp.1"
    assert xdev-cache-skipped  "$(CDC_XDEV=1 at / /dev xdevp)" "1 /"
    assert xdev-0-is-off       "$(CDC_XDEV=0 at / /dev xdevp)" "0 $D/xdevp.1"
    assert xdev-cache-kept     "$(cached "$D/xdevp.1")" 1
    assert xdev-walk           "$(CDC_XDEV=1 at / -r /dev xdevp)" "1 /"
    assert xdev-mountpoint     "$(CDC_XDEV=1 at / -r /dev shm)" "0 /dev/shm"
    rm -rf "$D"
  else echo "note: no separate /dev/shm mount: xdev tests skipped"; fi
  assert verbose "$(run 'cd "$T"; cdc -r -v folder.1 2>&1 >/dev/null' | grep -c '^cdc-scan: ')" 1
  assert verbose-cache "$(run 'cd "$T"; cdc -v folder.1 2>&1 >/dev/null' | grep -c '^cdc-scan: cache, ')" 1   # no walk ran
  # -p / CDC_PRINT: the dir landed in on stderr, like pwd; off by default and for CDC_PRINT=0
  assert print-off   "$(run 'cd "$T"; cdc folder.1 2>&1')" ""
  assert print-flag  "$(run 'cd "$T"; cdc -p folder.1 2>&1; echo "$PWD"' | paste -sd'|')" "$T/a/folder.1|$T/a/folder.1"
  assert print-env   "$(CDC_PRINT=1 run 'cd "$T"; cdc folder.1 2>&1')" "$T/a/folder.1"
  assert print-env-0 "$(CDC_PRINT=0 run 'cd "$T"; cdc folder.1 2>&1')" ""
  r=$(run 'cd "$T"; cdc folder.2 >/dev/null; cdc -p - 2>&1; echo "$? $PWD"')
  assert print-nav   "${r#*$'\n'}" "0 ${r%%$'\n'*}"
  assert flags-then-nav "$(run 'cd "$T"; cdc folder.2 >/dev/null; cdc -v - >/dev/null 2>&1; echo $?')" 0   # was: a dir named '-'
  assert nav-no-rescan  "$(at "$T" -r -)" "2 $T"
  # picker (fzf stub on PATH: takes the first candidate; a vanished newest history entry must not be offered)
  mkdir -p "$C/bin"; printf '#!/bin/sh\nhead -n1\n' >"$C/bin/fzf"; chmod +x "$C/bin/fzf"
  printf '%s\t%s\n' "$(date +%s%6N)" "$T/gone" >>"$CDC_HISTORY"
  assert pick-newest-existing "$(PATH=$C/bin:$PATH at "$T")" "0 $(grep -av "$T/gone" "$CDC_HISTORY" | tail -n1 | cut -f2)"
  # an fzf installed after the shell looked for it once is used at once (zsh: no rehash needed)
  mkdir -p "$C/late"; printf '#!/bin/sh\nIFS= read -r l; printf "%%s\\n" "$l"\n' >"$C/fzf.late"; chmod +x "$C/fzf.late"
  assert fzf-late "$(run 'PATH=$1/late; cd "$T"; cdc >/dev/null 2>&1; a=$?; /bin/cp "$1/fzf.late" "$1/late/fzf"
    cdc >/dev/null 2>&1; echo "$a $? $PWD"' "$C")" "2 0 $(grep -av "$T/gone" "$CDC_HISTORY" | tail -n1 | cut -f2)"
  # list / ignore / help / options
  assert list "$(run 'cdc -l folder.1')" "$T/a/folder.1"
  assert ignores-literal "$(run 'cd "$T"; touch x.bak; cdc -i; rm x.bak' | grep -cxF -e '*.bak' -e '*.egg-info' -e node_modules -e .gradle -e _build)" 5
  assert ignores-unique "$(run 'cdc -i' | LC_ALL=C sort | LC_ALL=C uniq -d)" ""
  mkdir -p "$T/j/.gradle/folder.6" "$T/e/_build/folder.6"; touch -d '2026-06-01' "$T/j/.gradle/folder.6" "$T/e/_build/folder.6"
  check lang-ignored   ""  -r folder.6                       # JVM and Elixir caches are pruned like node_modules
  printf '# mine\nfolder.3   # trailing\n.git\n\n' >"$CDC_IGNORE"
  assert ignore-file "$(run 'cdc -i' | tail -n1)" "folder.3"
  assert ignore-dedup "$(run 'cdc -i' | grep -cxF .git)" 1
  check custom-ignore  ""  -r folder.3
  printf '!.gradle\n' >"$CDC_IGNORE"                         # '!' drops a built-in
  assert unignore "$(run 'cdc -i' | grep -cxF .gradle)" 0
  check unignored      j/.gradle/folder.6 -r folder.6
  : >"$CDC_IGNORE"; rm -rf "$T/j" "$T/e"
  H=$(run 'cdc -h')
  grep -q 'fzf' <<<"$H" || { echo "FAIL[$B] help lacks fzf"; fail=1; }
  for o in -r -g -v -p -u -l -H -i -h -- '+' '[from]'; do grep -qF -- "cdc $o" <<<"$H" || { echo "FAIL[$B] help lacks $o"; fail=1; }; done
  grep -qF CDC_ROOT <<<"$H" || { echo "FAIL[$B] help lacks CDC_ROOT"; fail=1; }
  # shell completion through the glue (bash: COMP_WORDS; zsh's completion system needs a terminal: core tested below)
  if [ "$B" = bash ]; then
    assert complete-glue "$(run 'cd "$T"; COMP_WORDS=(cdc fold); COMP_CWORD=1; _cdc_complete; printf "%s\n" "${COMPREPLY[@]}"' | LC_ALL=C sort | paste -sd' ')" \
      "folder.1 folder.2 folder.3 folder.8 folderly"
    assert complete-path-space "$(run 'cd "$T"; COMP_WORDS=(cdc ./sp); COMP_CWORD=1; _cdc_complete; echo "${#COMPREPLY[@]}:${COMPREPLY[0]}"')" "1:./sp ace"
    mkdir "$T/b/sp ace.9"; assert complete-quoted "$(run 'cd "$T"; COMP_WORDS=(cdc "sp a"); COMP_CWORD=1; _cdc_complete; echo "${COMPREPLY[0]}"')" 'sp\ ace.9'; rmdir "$T/b/sp ace.9"
  fi
}

suite bash
if command -v zsh >/dev/null; then suite zsh
elif [ -n "$CDC_REQUIRE_ZSH" ]; then echo "FAIL no zsh but CDC_REQUIRE_ZSH is set"; fail=1
else echo "note: zsh not installed, only the bash glue was tested (tests/e2e/run.sh tests both)"; fi

# shell-independent: the documented surface, completion in the engine, the raw walk
B=core; T=$(mktemp -d); DIRS+=("$T"); export HOME=$T CDC_CACHE=$T/.c CDC_HISTORY=$T/.h CDC_IGNORE=$T/.i
mkdir -p "$T/a/folder.1" "$T/b/folder.2" "$T/x/folderly" "$T/repo/other/folder.8"; git init -q "$T/repo"
for o in -r -g -v -p -u -l -H -i -h -- '+' '[from]'; do grep -qF -- "cdc $o" "$SRC/README.md" || { echo "FAIL[$B] README lacks $o"; fail=1; }; done
for v in CDC_ROOT CDC_PRINT; do grep -qF $v "$SRC/README.md" || { echo "FAIL[$B] README lacks $v"; fail=1; }; done
# man page: every option and variable of `cdc -h` is in a .B* line (troff escapes stripped); groff lint if present
M=$(sed 's/\\-/-/g; s/\\f[BIRP]//g; s/\\ / /g' "$SRC/man/man1/cdc.1" | grep '^\.B')
for o in -r -g -v -p -u -l -H -i -h -- + CDC_ROOT CDC_SCAN CDC_ANY_OWNER CDC_CACHE CDC_HISTORY CDC_IGNORE CDC_XDEV CDC_TTL CDC_WALKS CDC_PRINT; do
  grep -qwF -- "$o" <<<"$M" || { echo "FAIL[$B] man lacks $o"; fail=1; }; done
if command -v groff >/dev/null; then assert man-lint "$(groff -man -ww -z "$SRC/man/man1/cdc.1" 2>&1)" ""; fi
"$SCAN" go folder.1 >/dev/null 2>&1   # fill the cache
assert complete-prefix "$(complete_core fold)" "folder.1 folder.2 folder.8 folderly"
assert complete-exact  "$(complete_core folder.2)" 'folder.2'
assert complete-flag   "$(complete_core -)" "-- --help -H -g -h -i -l -p -r -u -v"
assert complete-after-flag "$(complete_core -r folder.2)" "folder.2"
assert complete-empty-cached "$(complete_core "")" "folder.1"
assert complete-env-root "$(CDC_ROOT=$T/b complete_core fold)" "folder.2"
assert complete-root-g "$(CROOT=$T/repo complete_core -g fold)" "folder.8"
assert complete-from "$(complete_core "$T/b" fold)" "folder.2"
# shellcheck disable=SC2088  # a literal ~ is what the shell hands to completion
assert complete-from-tilde "$(complete_core '~/b' fold)" "folder.2"
(cd "$T" && "$SCAN" complete ./a >/dev/null); assert complete-path "$?" 3
assert scan-version "$("$SCAN" --version)" "cdc-scan $(cat "$SRC/VERSION")"
mkdir -p "$T/k/folder.1"; assert scan-names-dedup "$("$SCAN" --root "$T" --stem folder.1 --names | tr '\0' ' ')" "folder.1 "; rm -r "$T/k"
for o in "--bogus" "--root" "--root $T" "--root $T --stem x --limit q" "--root $T --stem x --uid q" "hist-add"; do
  "$SCAN" $o >/dev/null 2>&1; assert "scan-usage[$o]" "$?" 2; done
# a walk longer than 50 ms takes the load-adaptive path; on a TTY the progress line is drawn and erased
BIG=$(mktemp -d); DIRS+=("$BIG"); (cd "$BIG" && for i in {1..40}; do mkdir -p "$i"/{1..40}/{1..40}; done)   # one call with 64000 paths: E2BIG on macOS CI
if [ -r /proc/stat ]; then
  assert scan-adaptive "$("$SCAN" --root "$BIG" --stem none -v 2>&1 >/dev/null | grep -c 'idle cores [0-9]')" 1
else   # no load to sample (macOS): all cores; Apple Silicon (two core kinds): the P-cores
  n=$(getconf _NPROCESSORS_ONLN); p=$n
  [ "$(sysctl -n hw.nperflevels 2>/dev/null)" -gt 1 ] 2>/dev/null && p=$(sysctl -n hw.perflevel0.physicalcpu)
  v=$("$SCAN" --root "$BIG" --stem none -v 2>&1 >/dev/null); echo "note: $v"
  assert scan-all-cores "$(echo "$v" | grep -o '^cdc-scan: [0-9]*/[0-9]*') $(echo "$v" | grep -o '[0-9]* dirs')" "cdc-scan: $p/$n 65641 dirs"
fi
if script -qec true /dev/null >/dev/null 2>&1; then ontty() { script -qec "$*" /dev/null; }   # util-linux
elif script -q /dev/null true >/dev/null 2>&1; then ontty() { script -q /dev/null sh -c "$*"; }   # BSD (macOS)
else ontty() { return 1; }; fi
if ontty true >/dev/null 2>&1; then
  out=$(ontty "'$SCAN' --root '$BIG' --stem none" | od -An -c | tr -d ' \n')
  [[ $out == *scanningwith* && $out == *'\r033[K' ]] && out=drawn-and-erased
  assert scan-tty-progress "$out" drawn-and-erased
fi
if [ "$(uname -s)" = Darwin ]; then   # the firmlinked data volume is not walked a second time from above
  assert scan-firmlink-alias "$("$SCAN" --root /System/Volumes --stem Users --xdev | tr '\0' ' ')" ""
fi
assert scan-threads "$("$SCAN" --root "$T" --stem folder --threads 3 -v 2>&1 >/dev/null | grep -o '^cdc-scan: 3/')" "cdc-scan: 3/"
touch -d 2026-01-01 "$T/a/folder.1"; touch -d 2026-02-01 "$T/b/folder.2"; touch -d 2026-03-01 "$T/repo/other/folder.8"
assert scan-order "$("$SCAN" --root "$T" --stem folder --uid "$UID" | tr '\0' ' ' | sed "s|$T/||g")" "repo/other/folder.8 b/folder.2 a/folder.1 "
# README's "in essence" five lines land where cdc does (the newer x/folderly must lose); GNU find only (-printf)
if find "$T" -maxdepth 0 -printf '' 2>/dev/null; then
  f=$(sed -n '/^cdc() {   # the core of cdc/,/^}/p' "$SRC/README.md")
  assert readme-core "$(bash -c "$f"'
    cdc folder && pwd' 2>&1)" "$T/repo/other/folder.8"
fi
[ $fail -eq 0 ] && echo "cdc: all tests passed"; exit $fail
