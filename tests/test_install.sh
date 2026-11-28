#!/usr/bin/env bash
# Tests for install.sh in a sandbox $HOME. Run: bash tests/test_install.sh
R=$(cd -- "$(dirname -- "$0")/.." && pwd)
fail=0; W=$(cd -P "$(mktemp -d)" && pwd); trap 'rm -rf "$W"' EXIT   # physical: macOS /var -> /private/var
# the bash rc the installer writes: macOS terminals start login shells (~/.bash_profile)
BRC=.bashrc; [ "$(uname -s)" = Darwin ] && BRC=.bash_profile
# a minimal PATH without cargo, but with a bash >= 4.4 on macOS: Homebrew is /usr/local on Intel, /opt/homebrew on arm64
BP=/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin
ok() { [ "$2" = "$3" ] || { echo "FAIL $1: got '$2' want '$3'"; fail=1; }; }
inst() { PATH=$BP HOME=$W/h XDG_DATA_HOME='' CDC_PREFIX='' CDC_RC='' bash "$S/install.sh" "$@" </dev/null >"$W/out" 2>&1; }
P() { echo "$W/h/.local/share/cdc"; }
eq() { [ "$(cksum <"$1")" = "$(cksum <"$2")" ]; }
blocks() { grep -cxF '# >>> cdc >>>' "$W/h/$BRC"; }

S=$W/src; mkdir "$S"; (cd "$R" && tar --exclude=./.git --exclude=./scanner/target --exclude=./dist -cf - .) | tar -xf - -C "$S"
# the engine: the dev build, newer than its sources (installer step 2); dist/ binaries are tested below and in e2e
DEV=${CDC_SCAN:-$R/scanner/target/release/cdc-scan}; [ -x "$DEV" ] || { echo "FAIL build cdc-scan first"; exit 1; }
dev() { mkdir -p "$S/scanner/target/release"; cp "$DEV" "$S/scanner/target/release/cdc-scan"; touch "$S/scanner/target/release/cdc-scan"; }
fake() { # an engine that reports whatever $S/VERSION says: lets the version-change tests run without rebuilding
  printf '#!/bin/sh\n[ "$1" = --version ] && echo "cdc-scan $(cat %q)"\n' "$S/VERSION" >"$S/scanner/target/release/cdc-scan"
  touch "$S/scanner/target/release/cdc-scan"; }
dev
mkdir -p "$W/h"; printf 'export FOO=1\nalias ll="ls -l"\n' >"$W/h/$BRC"

inst;               ok fresh-rc "$?" 0
ok fresh-files "$(cd "$(P)" && find . -type f | LC_ALL=C sort | paste -sd' ')" "./REVISION ./SOURCE ./VERSION ./cdc-scan ./cdc.bash ./cdc.zsh ./install.sh ./man/man1/cdc.1"
# man cdc resolves in a shell that sourced cdc, and man's default pages still resolve (trailing ':' in MANPATH)
if env -u MANPATH man -w man 2>/dev/null | grep -q "/man1/man[.]"; then   # a working man-db (minimized Ubuntu ships a stub `man`)
  ok man-found "$(HOME=$W/h env -u MANPATH bash -c '. "$1"; man -w cdc; man -w man >/dev/null 2>&1 && echo defaults-kept' _ "$(P)/cdc.bash" 2>&1)" \
    "$(P)/man/man1/cdc.1
defaults-kept"
fi
ok fresh-block "$(blocks)" 1
ok foreign-kept "$(head -2 "$W/h/$BRC" | paste -sd'|')" 'export FOO=1|alias ll="ls -l"'
cp "$W/h/$BRC" "$W/rc1"
inst;               ok rerun-rc "$?" 0
ok rerun-idempotent "$(eq "$W/rc1" "$W/h/$BRC" && echo same)" same
grep -q 'already installed' "$W/out"; ok rerun-msg "$?" 0
grep -q 'name clash' "$W/out";   ok no-clash-self "$?" 1   # our block is in the rc now: it must not count

# sourcing the installed file defines cdc and finds a dir
mkdir -p "$W/h/p/x.1"
ok sourced "$(HOME=$W/h CDC_CACHE=$W/c CDC_HISTORY=$W/hh bash -c '. "$1"; cdc x >/dev/null && pwd' _ "$(P)/cdc.bash")" "$W/h/p/x.1"

# upgrade: refused without TTY and -y, applied with -y
fake; echo 0.9.9 >"$S/VERSION"
inst;               ok upgrade-no-tty "$?" 3
ok upgrade-untouched "$(cat "$(P)/VERSION")" "$(cat "$R/VERSION")"
inst -y;            ok upgrade-y "$?" 0
ok upgrade-version "$(cat "$(P)/VERSION")" 0.9.9
ok upgrade-one-block "$(blocks)" 1
if script -qec true /dev/null >/dev/null 2>&1; then ontty() { script -qec "$*" /dev/null; }   # util-linux
elif script -q /dev/null true </dev/null >/dev/null 2>&1; then   # BSD (macOS): at stdin's EOF it sends ^D and
  ontty() { local c=$*; { cat; sleep 1; } | script -q /dev/null sh -c "$c"; }   # unread input is lost: keep it open
else ontty() { return 1; }; fi
if ontty true </dev/null >/dev/null 2>&1; then   # interactive answer through a pseudo-TTY
  echo 0.9.10 >"$S/VERSION"
  printf 'n\n' | HOME=$W/h ontty "bash '$S/install.sh'" >/dev/null 2>&1
  ok tty-decline "$(cat "$(P)/VERSION")" 0.9.9
  printf '\n' | HOME=$W/h ontty "bash '$S/install.sh'" >/dev/null 2>&1
  ok tty-default-yes "$(cat "$(P)/VERSION")" 0.9.10
fi

# one version everywhere: VERSION file == Cargo.toml (the installer matches `cdc-scan --version` against VERSION)
ok version-sync "$(sed -n 's/^version = "\(.*\)"/\1/p' "$R/scanner/Cargo.toml")" "$(cat "$R/VERSION")"
# scanner: the dev binary newer than its sources and of the right version is copied
dev; cp "$R/VERSION" "$S/VERSION"; rm -rf "$S/dist"
inst -y;                         ok scanner-rc "$?" 0
ok scanner-copied "$(eq "$S/scanner/target/release/cdc-scan" "$(P)/cdc-scan" && echo same)" same
# no engine at all (no dist/, no dev build, no cargo on PATH): refused, the install is left as it was
mv "$S/scanner/target" "$W/target.off"; echo 0.9.11 >"$S/VERSION"
inst -y;                         ok no-engine-rc "$?" 4
ok no-engine-steps "$(grep -c 'sh.rustup.rs\|Nothing was changed\|rerun this installer' "$W/out")" 3
ok no-engine-untouched "$(cat "$(P)/VERSION")" "$(cat "$R/VERSION")"
mv "$W/target.off" "$S/scanner/target"; cp "$R/VERSION" "$S/VERSION"

# release binary: installed only if the copy that runs matches SHA256SUMS (tampered and no other engine: refused)
tgt() { bash -c "$(sed -n '/^target() {/,/^}/p' "$R/install.sh"); $1; OS=$2 target"; }
f=cdc-scan-$(cat "$S/VERSION")-$(tgt : "$(uname -s)"); mkdir -p "$S/dist"; rm -rf "$S/scanner/target"
printf '#!/bin/sh\necho "cdc-scan %s"\n' "$(cat "$S/VERSION")" >"$S/dist/$f"; (cd "$S/dist" && sha256sum "$f" >SHA256SUMS)
inst -y;                     ok dist-installed "$(eq "$S/dist/$f" "$(P)/cdc-scan" && echo same)" same
echo '# tampered' >>"$S/dist/$f"
inst -y;                     ok dist-tampered "$? $(eq "$S/dist/$f" "$(P)/cdc-scan" && echo installed || echo kept)" "4 kept"
# a dist/ built from other sources (same VERSION, a checkout edited since): skipped for the fresh dev build
printf '#!/bin/sh\necho "cdc-scan %s"\n' "$(cat "$S/VERSION")" >"$S/dist/$f"; (cd "$S/dist" && sha256sum "$f" >SHA256SUMS)
echo 0000 >"$S/dist/SOURCES"; dev
inst -y;                     ok dist-stale-skipped "$? $(eq "$S/scanner/target/release/cdc-scan" "$(P)/cdc-scan" && echo dev)" "0 dev"
rm -rf "$S/dist"; dev

# safety: never rm -rf a foreign directory
mkdir -p "$W/foreign"; touch "$W/foreign/keep"
inst --prefix "$W/foreign" -y;   ok foreign-prefix-rc "$?" 2
ok foreign-prefix-kept "$(ls "$W/foreign")" keep
# a PREFIX with shell metacharacters is quoted, not executed, when the rc is sourced
inst --prefix "$W/a b\"\$(touch $W/pwned)" -y; ok meta-prefix-rc "$?" 0
HOME=$W/h bash -c '. "$1"; type -t cdc' _ "$W/h/$BRC" >"$W/t" 2>&1; ok meta-sourced "$(cat "$W/t")" function
ok meta-no-exec "$([ -e "$W/pwned" ] && echo pwned || echo safe)" safe
inst -y   # no --prefix: the install is found through the rc block, its %q-quoted path unquoted without running it
ok meta-discovered "$(grep -c "already installed in $W/a b" "$W/out") $([ -e "$W/pwned" ] && echo pwned || echo safe)" "1 safe"
inst --prefix "$W/a b\"\$(touch $W/pwned)" --uninstall
inst --bogus;                    ok bad-option "$?" 2
# a prefix whose parent others can write is refused before anything is created (SECURITY.md S15)
mkdir "$W/shared"; chmod 1777 "$W/shared"
inst --prefix "$W/shared/x" -y;  ok prefix-shared-parent "$? $(ls -A "$W/shared")" "2 "
inst --prefix "$W/shared/new/x" -y;  ok prefix-shared-ancestor "$? $(ls -A "$W/shared")" "2 "   # mkdir -p would race there
inst --prefix "$W/h/none/../../shared/x" -y;  ok prefix-dotdot "$? $(ls -A "$W/shared") $([ -e "$W/h/none" ] || echo clean)" "2  clean"
ln -s shared "$W/sl"; inst --prefix "$W/sl/x" -y;  ok prefix-shared-symlink "$? $(ls -A "$W/shared")" "2 "
# a download cut short (curl ... | bash) runs nothing: no cdc line at all, bash's syntax error (SECURITY.md S14)
z=$(wc -c <"$S/install.sh")
for n in $((z / 2)) $((z * 3 / 4)) $((z - 3)); do
  head -c "$n" "$S/install.sh" | PATH=$BP HOME=$W/h XDG_DATA_HOME='' CDC_PREFIX='' CDC_RC='' \
    CDC_URL=file:///nonexistent/cdc.tar.gz CDC_GIT=file:///nonexistent/cdc.git bash >"$W/out" 2>&1
  ok "truncated-pipe[$n]" "$([ $? -ne 0 ] && echo refused) $(grep -c '^cdc:' "$W/out")" "refused 0"
done
inst --no-scanner;               ok no-scanner-gone "$?" 2
# zsh: --rc naming a zsh rc gets the zsh glue; a zsh (if installed) sources it and finds a dir
inst --rc "$W/h/.zshrc" -y;      ok zshrc-glue "$(grep -c '/cdc\.zsh$' "$W/h/.zshrc")" 1
if command -v zsh >/dev/null; then
  ok zsh-sourced "$(cd /; HOME=$W/h ZDOTDIR=$W/h CDC_CACHE=$W/c CDC_HISTORY=$W/hh zsh -ic 'cdc x >/dev/null && pwd' 2>/dev/null </dev/null)" "$W/h/p/x.1"
fi
inst --rc "$W/h/.zshrc" --uninstall; ok zshrc-removed "$(grep -c cdc "$W/h/.zshrc")" 0
# an old world-readable history becomes private; libc: glibc hosts get the gnu build even with a stray musl loader
mkdir -p "$W/h/.local"; echo x >"$W/h/.local/cdc.history"; chmod 664 "$W/h/.local/cdc.history"
inst -y;            ok hist-private "$(stat -c %a "$W/h/.local/cdc.history")" 600
if getconf GNU_LIBC_VERSION >/dev/null 2>&1; then ok target-gnu "$(tgt : Linux)" "$(uname -m)-unknown-linux-gnu"; fi
ok target-musl "$(tgt 'getconf() { return 1; }' Linux)" "$(uname -m)-unknown-linux-musl"
if getconf GNU_LIBC_VERSION >/dev/null 2>&1; then   # the names Rust gives 32-bit ARM and RISC-V
  ok target-armv7 "$(tgt 'uname() { echo armv7l; }' Linux)" armv7-unknown-linux-gnueabihf
  ok target-arm32-on-64 "$(tgt 'uname() { echo aarch64; }; getconf() { [ "$1" != LONG_BIT ] || echo 32; }' Linux)" armv7-unknown-linux-gnueabihf
  ok target-riscv "$(tgt 'uname() { echo riscv64; }' Linux)" riscv64gc-unknown-linux-gnu
fi
ok target-mac "$(tgt 'uname() { echo arm64; }' Darwin)" aarch64-apple-darwin
ok target-mac-intel "$(tgt 'uname() { echo x86_64; }; sysctl() { echo 0; }' Darwin)" x86_64-apple-darwin
ok target-rosetta "$(tgt 'uname() { echo x86_64; }; sysctl() { [ "$2" = sysctl.proc_translated ] && echo 1; }' Darwin)" aarch64-apple-darwin
# the install line printed for a missing package: this system's manager, sudo only when not root
pc() { local d=$W/pm$RANDOM; mkdir "$d"; for t in $1; do printf '#!/bin/sh\n' >"$d/$t"; chmod +x "$d/$t"; done
  PATH=$d /bin/bash -c "$(sed -n '/^pkg_cmd() {/,/^}/p' "$R/install.sh"); asroot=; ${2:-:}; OS=$3 pkg_cmd fzf" || echo none; }
ok pkg-apt "$(pc 'apt-get brew' '' Linux)" "sudo apt install fzf"
ok pkg-dnf "$(pc dnf '' Linux)" "sudo dnf install fzf"
ok pkg-pacman "$(pc pacman '' Linux)" "sudo pacman -S fzf"
ok pkg-apk-root "$(pc apk 'asroot=1' Linux)" "apk add fzf"
ok pkg-mac "$(pc '' '' Darwin)" "brew install fzf"
ok pkg-none "$(pc '' '' Linux)" none
# after an install: the note names fzf and this system's line; cdc -u (_CDC_RELOAD) does not repeat it
# a PATH without fzf and without package managers but a stand-in dnf: the note's line is known on every host
NF=$W/nofzf; mkdir "$NF"; for f in /opt/homebrew/bin/* /usr/local/bin/* /usr/bin/* /bin/* /usr/sbin/* /sbin/*; do
  case ${f##*/} in fzf|apt-get|dnf|pacman|zypper|apk|brew) ;; *) [ -e "$NF/${f##*/}" ] || [ -L "$NF/${f##*/}" ] || ln -s "$f" "$NF/";; esac; done
printf '#!/bin/sh\n' >"$NF/dnf"; chmod +x "$NF/dnf"
want="  sudo dnf install fzf"; [ "$(id -u)" != 0 ] || want="  dnf install fzf"; [ "$(uname -s)" != Darwin ] || want="  brew install fzf"
H7=$W/h7; mkdir "$H7"; i7() { PATH=$1 HOME=$H7 XDG_DATA_HOME='' CDC_PREFIX='' CDC_RC='' bash "$S/install.sh" -y </dev/null >"$W/out" 2>&1; }
i7 "$NF"; ok fzf-note "$? $(grep -c "^cdc: optional: with fzf" "$W/out") $(grep -cxF "$want" "$W/out")" "0 1 1"
_CDC_RELOAD=1 i7 "$NF"; ok fzf-note-reload "$(grep -c fzf "$W/out")" 0
FZ=$W/fz; mkdir "$FZ"; printf '#!/bin/sh\n' >"$FZ/fzf"; chmod +x "$FZ/fzf"
i7 "$FZ:$NF"; ok fzf-present-no-note "$? $(grep -c 'optional: with fzf' "$W/out")" "0 0"

# name clash: what a new shell already calls `cdc` is reported (executable on the rc's PATH, alias, function from a
# file the rc sources); our own block never counts (no-clash checks above run with it present)
H2=$W/h2; mkdir -p "$H2/bin"; printf '#!/bin/sh\n' >"$H2/bin/cdc"; chmod +x "$H2/bin/cdc"; echo 'cdc() { :; }' >"$H2/other"
printf 'export PATH=$HOME/bin:$PATH\n. ~/other\nalias cdc="echo hi"\n' >"$H2/$BRC"
PATH=$BP HOME=$H2 XDG_DATA_HOME='' CDC_PREFIX='' CDC_RC='' bash "$S/install.sh" -y </dev/null >"$W/out" 2>&1
ok clash-listed "$(sed -n 's/^  \(executable\|alias\|function\)/\1/p' "$W/out" | paste -sd'|')" \
  "executable $H2/bin/cdc|alias cdc='echo hi'|function from $H2/other"
# ...and an alias no longer breaks sourcing: our function is still defined (from our file)
ok clash-alias-sources "$(HOME=$H2 bash --rcfile "$H2/$BRC" -ic 'shopt -s extdebug; d=$(declare -F cdc); echo "@@${d#cdc * }"' </dev/null 2>/dev/null | sed -n 's/^@@//p')" \
  "$H2/.local/share/cdc/cdc.bash"

if command -v zsh >/dev/null; then   # the same probe in zsh: an alias and a function from a sourced file
  H3=$W/h3; mkdir -p "$H3"; echo 'cdc() { :; }' >"$H3/other"; printf '. ~/other\nalias cdc="echo hi"\n' >"$H3/.zshrc"
  PATH=$BP HOME=$H3 ZDOTDIR='' XDG_DATA_HOME='' CDC_PREFIX='' CDC_RC='' bash "$S/install.sh" -y </dev/null >"$W/out" 2>&1
  ok zsh-clash-listed "$(sed -n 's/^  \(alias\|function\)/\1/p' "$W/out" | paste -sd'|')" "alias cdc='echo hi'|function from $H3/other"
fi
if [ "$(uname -s)" = Darwin ]; then   # a new ~/.bash_profile keeps loading ~/.profile (login bash reads only one)
  H4=$W/h4; mkdir -p "$H4"; echo 'export FROM_PROFILE=1' >"$H4/.profile"
  PATH=$BP HOME=$H4 XDG_DATA_HOME='' CDC_PREFIX='' CDC_RC='' bash "$S/install.sh" -y </dev/null >"$W/out" 2>&1
  ok profile-kept "$(HOME=$H4 bash -lc 'echo "$FROM_PROFILE $(type -t cdc)"' </dev/null 2>/dev/null)" "1 function"
  PATH=$BP HOME=$H4 bash "$S/install.sh" --uninstall >"$W/out" 2>&1
  ok profile-kept-uninstalled "$(HOME=$H4 bash -lc 'echo "$FROM_PROFILE $(type -t cdc)"' </dev/null 2>/dev/null)" "1 "
fi
# updates: from where the install came (SOURCE: git URL or release archive), into the install that exists (found
# through the rc block, also with a non-default prefix), never a second one beside it. Fixture: a git repo whose
# fake release engine (dist/, checksummed) answers --version with its VERSION and hands the rest to the dev build.
G=$W/g; mkdir "$G"; (cd "$S" && tar --exclude=./scanner/target --exclude=./dist -cf - .) | tar -xf - -C "$G"
git -C "$G" init -q
gv() { # $1 = version: VERSION + its fake release engine, committed
  local f; f=cdc-scan-$1-$(tgt : "$(uname -s)"); echo "$1" >"$G/VERSION"; mkdir -p "$G/dist"; rm -f "$G"/dist/cdc-scan-*
  printf '#!/bin/sh\n[ "$1" = --version ] && { echo "cdc-scan %s"; exit 0; }\nexec %q "$@"\n' "$1" "$DEV" >"$G/dist/$f"
  (cd "$G/dist" && sha256sum "$f" >SHA256SUMS)
  git -C "$G" add -Af . && git -C "$G" -c user.name=t -c user.email=t@t commit -qm "$1"
}
H5=$W/h5; mkdir -p "$H5/p/x.1"; A=$W/alt
in5() { PATH=$BP HOME=$H5 XDG_DATA_HOME='' CDC_PREFIX='' CDC_RC='' "$@" >"$W/out" 2>&1; }   # stdin: caller's
b5() { grep -cxF '# >>> cdc >>>' "$H5/$BRC"; }
beside() { [ -e "$H5/.local/share/cdc" ] && echo beside || echo none; }
gv 0.9.30; git clone -q "file://$G" "$W/gc"
in5 bash "$W/gc/install.sh" --prefix "$A" -y </dev/null;  ok alt-installed "$? $(cat "$A/VERSION")" "0 0.9.30"
ok source-recorded "$(cat "$A/SOURCE") $(cat "$A/REVISION")" "git file://$G $(git -C "$G" rev-parse HEAD)"
ok installer-kept "$(eq "$W/gc/install.sh" "$A/install.sh" && echo same)" same
cp "$H5/$BRC" "$W/rc5"; in5 bash "$W/gc/install.sh" </dev/null
ok rerun-finds-prefix "$(grep -c "already installed in $A\$" "$W/out") $(eq "$W/rc5" "$H5/$BRC" && echo rc-same)" "1 rc-same"
in5 bash "$A/install.sh" </dev/null   # nothing new upstream: no clone, no build
ok up-to-date "$? $(grep -c '^cdc: up to date' "$W/out") $(grep -c fetching "$W/out")" "0 1 0"
gv 0.9.31; in5 bash "$A/install.sh" </dev/null          # the installed copy is no checkout: it fetches
ok update-git "$? $(cat "$A/VERSION") $(beside) $(b5) $(cat "$A/SOURCE")" "0 0.9.31 none 1 git file://$G"
ok update-shows-revs "$(grep -c "^cdc: update [0-9a-f]\{12\} -> $(git -C "$G" rev-parse HEAD | cut -c1-12)\$" "$W/out")" 1
gv 0.9.32; git clone -q "file://$G" "$W/gc2"; in5 bash "$W/gc2/install.sh" -y </dev/null   # "rerun the installer from GitHub"
ok prefix-discovered "$? $(cat "$A/VERSION") $(beside) $(b5)" "0 0.9.32 none 1"
gv 0.9.33; (cd "$W" && in5 bash -s <"$S/install.sh")   # curl ... | bash: no BASH_SOURCE, $PWD is not a checkout
ok stdin-update "$? $(cat "$A/VERSION") $(beside)" "0 0.9.33 none"
cp "$A/VERSION" "$W/v5"; CDC_GIT=file://$W/nope in5 bash "$A/install.sh" --update </dev/null
ok fetch-fails "$? $(eq "$W/v5" "$A/VERSION" && echo kept)" "5 kept"
# the source serves an older version than the installed one: refused, unless asked for (SECURITY.md S17)
cp -r "$A" "$W/akeep"; echo 0.9.99 >"$A/VERSION"; echo x >"$A/REVISION"; in5 bash "$A/install.sh" --update </dev/null
ok downgrade-refused "$? $(cat "$A/VERSION") $(grep -c 'older than the installed 0.9.99' "$W/out")" "7 0.9.99 1"
CDC_DOWNGRADE=1 in5 bash "$A/install.sh" --update </dev/null; ok downgrade-asked "$? $(cat "$A/VERSION")" "0 0.9.33"
rm -rf "$W/akeep"
# cdc -u: updates, loads the new glue in this shell, then runs the rest (a real lookup through the fake engine)
gv 0.9.34
ok glue-u "$(cd / && HOME=$H5 CDC_CACHE=$W/c5 CDC_HISTORY=$W/h5h PATH=$BP bash -c '. "$1"; cdc -u x >"$2" 2>&1; echo "$? $PWD $(cat "$_CDC_DIR/VERSION")"' _ "$A/cdc.bash" "$W/uout")" \
  "0 $H5/p/x.1 0.9.34"
ok glue-u-loaded-msg "$(grep -c 'loaded in this shell' "$W/uout") $(grep -c 'open a new shell' "$W/uout")" "1 0"
mkdir "$A.lock"; in5 bash "$W/gc2/install.sh" -y </dev/null   # another installer at work: refused, nothing touched
ok lock-busy "$? $(cat "$A/VERSION")" "6 0.9.34"; rmdir "$A.lock"
if command -v zsh >/dev/null; then gv 0.9.35
  ok zsh-glue-u "$(cd / && HOME=$H5 ZDOTDIR=$H5 CDC_CACHE=$W/c5 CDC_HISTORY=$W/h5h PATH=$BP zsh -fc '. $1; cdc -u >/dev/null 2>&1; echo "$? $(cat $_CDC_DIR/VERSION)"' _ "$A/cdc.zsh")" "0 0.9.35"
fi
ok u-without-installer "$(bash -c '. "$1"; cdc -u 2>&1; echo "rc=$?"' _ "$R/shell/cdc.bash" | paste -sd'|')" \
  "cdc: -u: not installed by install.sh (a package: update with its manager)|rc=1"
# release archive (packaging/build-archive.sh): a first install by curl ... | bash, then updates from the archive
# (file:// URLs need curl: busybox wget cannot read them)
if command -v curl >/dev/null; then
bash "$G/packaging/build-archive.sh" "$W/cdc.tar.gz" >/dev/null; H6=$W/h6; mkdir -p "$H6"
in6() { PATH=$BP HOME=$H6 XDG_DATA_HOME='' CDC_PREFIX='' CDC_RC='' CDC_URL=file://$W/cdc.tar.gz "$@" >"$W/out" 2>&1; }
(cd "$W" && in6 bash -s <"$S/install.sh")
ok release-bootstrap "$? $(cat "$H6/.local/share/cdc/VERSION") $(cat "$H6/.local/share/cdc/SOURCE")" \
  "0 $(cat "$G/VERSION") release file://$W/cdc.tar.gz"
gv 0.9.36; bash "$G/packaging/build-archive.sh" "$W/cdc.tar.gz" >/dev/null
in6 bash "$H6/.local/share/cdc/install.sh" --update </dev/null
ok update-release "$? $(cat "$H6/.local/share/cdc/VERSION")" "0 0.9.36"
PATH=$BP HOME=$H6 CDC_URL=file://$W/none.tar.gz bash "$H6/.local/share/cdc/install.sh" --update </dev/null >"$W/out" 2>&1
ok fetch-reason "$? $(grep -c '^curl: ' "$W/out") $(cat "$H6/.local/share/cdc/VERSION")" "5 1 0.9.36"
else echo "note: no curl: release-archive tests skipped (tests/e2e installs it)"; fi
# no download tool at all: said so, nothing changed (PATH without curl and wget, the tools the installer needs kept)
NT=$W/nt; mkdir -p "$NT"; for t in bash sh cat mkdir mktemp rm dirname uname sed awk grep cut head ls git; do
  p=$(command -v "$t") && ln -s "$p" "$NT/$t"; done
cp "$A/VERSION" "$W/v5"; PATH=$NT HOME=$H5 CDC_URL=file://$W/none.tar.gz bash "$A/install.sh" --update </dev/null >"$W/out" 2>&1
ok no-download-tool "$? $(grep -c 'needs curl or wget' "$W/out") $(eq "$W/v5" "$A/VERSION" && echo kept)" "5 1 kept"

# rc is a symlink: written through, link kept
mv "$W/h/$BRC" "$W/h/real_rc"; ln -s real_rc "$W/h/$BRC"
# state files: a plain uninstall keeps and names them; --purge removes them (files only, the env's paths, nothing else)
state() { local f n=0; for f in "$W/h/.local/cdc.dirs" "$W/h/.local/cdc.history" "$W/h/.local/cdc.walks" "$W/h/.cdcignore"; do
  [ -e "$f" ] && n=$((n+1)); done; echo $n; }
mkstate() { mkdir -p "$W/h/.local"; for f in .local/cdc.dirs .local/cdc.history .local/cdc.walks .cdcignore; do echo x >"$W/h/$f"; done; }
mkstate; echo mine >"$W/h/.local/other"
inst --purge;                    ok purge-alone "$? $(state) $([ -e "$(P)" ] && echo installed)" "2 4 installed"
inst --uninstall;                ok uninstall-rc "$?" 0
ok uninstall-keeps-state "$(state) $(grep -c "^cdc: kept: $W/h/.local/cdc.dirs $W/h/.local/cdc.history $W/h/.local/cdc.walks $W/h/.cdcignore (remove them too: curl -fsSL https://raw.githubusercontent.com/ikko/cdc/main/install.sh | bash -s -- --uninstall --purge)\$" "$W/out")" "4 1"
ok uninstall-link "$([ -L "$W/h/$BRC" ] && echo link)" link
ok uninstall-block "$(blocks)" 0
ok uninstall-prefix "$([ -e "$(P)" ] && echo exists || echo gone)" gone
ok uninstall-foreign "$(cat "$W/h/real_rc" | paste -sd'|')" 'export FOO=1|alias ll="ls -l"'
inst --uninstall;                ok uninstall-again "$?" 0
grep -q 'not installed' "$W/out"; ok uninstall-again-msg "$?" 0
inst --uninstall --purge   # after a plain uninstall: still cleans
ok purge-after-uninstall "$? $(state) $(cat "$W/h/.local/other") $(grep -c '^cdc: removed .*cdc' "$W/out") $(grep -c kept "$W/out")" "0 0 mine 4 0"
mkstate; echo y >"$W/hist.alt"; rm "$W/h/.local/cdc.walks"; mkdir "$W/h/.local/cdc.walks"
CDC_HISTORY=$W/hist.alt inst --uninstall --purge
ok purge-env "$([ -e "$W/hist.alt" ] && echo alt-kept) $([ -f "$W/h/.local/cdc.history" ] && echo default-kept)" " default-kept"
ok purge-dir "$([ -d "$W/h/.local/cdc.walks" ] && echo dir-kept)" dir-kept

[ $fail -eq 0 ] && echo "install: all tests passed"; exit $fail
