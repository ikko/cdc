#!/usr/bin/env bash
# install.sh – install, upgrade or remove cdc for the current user. Idempotent: rerunning changes nothing.
#   bash install.sh [-y] [--update] [--prefix DIR] [--rc FILE] [--uninstall [--purge]] [-h]
# An existing different install is upgraded after a [Y/n] prompt; -y answers yes. Without a TTY and without -y
# an upgrade is refused (exit 3), so scripts never change an install silently. Shells: bash, and zsh if installed.
# Outside a checkout (curl ... | bash, the installed copy) or with --update (cdc -u): fetches the latest cdc from
# where the install came from (its SOURCE: a git URL or a release archive) and installs it, without asking.
# An existing install is updated where it is (found through the rc block), never a second one beside it.
# Runs on bash >= 3.2 (macOS /bin/bash), so zsh users need no newer bash; the bash glue itself needs bash >= 4.4.
# Exit: 0 ok · 2 usage, refused prefix · 3 upgrade needs -y · 4 no engine · 5 fetch failed · 6 another install running · 7 older than installed
[ -n "${BASH_VERSION-}" ] || { echo "cdc: run install.sh with bash" >&2; exit 2; }
set -euo pipefail
{ # one group to the last line: bash runs nothing before it has read all of it, so a download cut short
  # (curl ... | bash) is a syntax error, not half an install (SECURITY.md S14)

SELF=${BASH_SOURCE[0]-}   # empty when piped (curl ... | bash): then there is no checkout, $PWD is not one
SRC=; [ -z "$SELF" ] || SRC=$(cd -- "$(dirname -- "$SELF")" && pwd)
PREFIX=${CDC_PREFIX:-${XDG_DATA_HOME:-$HOME/.local/share}/cdc}; prefix_set=${CDC_PREFIX:+1}
OS=$(uname -s)
RC=${CDC_RC-}   # one rc file (its glue chosen by name: *zsh* -> zsh); default: every shell's own rc, see rcs()
url_set=${CDC_URL:+1}
CDC_URL=${CDC_URL:-https://github.com/ikko/cdc/releases/latest/download/cdc.tar.gz}   # release archive
GIT_URL=https://github.com/ikko/cdc.git   # fallback while there is no release (needs a public repository)
yes="" uninstall="" update="" purge=""
BEGIN='# >>> cdc >>>' END='# <<< cdc <<<'
junk=(); trap 'rm -rf -- ${junk[@]+"${junk[@]}"}' EXIT   # temp files of this run (bash < 4.4: empty array + set -u)

usage() { if [ -r "$SELF" ]; then sed -n '3,10s/^# \{0,1\}//p' "$SELF"; else echo "install.sh [-y] [--update] [--prefix DIR] [--rc FILE] [--uninstall [--purge]]"; fi; }
say() { printf 'cdc: %s\n' "$*"; }
die() { printf 'cdc: %s\n' "$2" >&2; exit "$1"; }

while [ $# -gt 0 ]; do
  case $1 in
    -y|--yes) yes=1;;
    --update) update=1;;
    --prefix) [ $# -ge 2 ] || die 2 "--prefix needs a directory"; PREFIX=$2; prefix_set=1; shift;;
    --rc) [ $# -ge 2 ] || die 2 "--rc needs a file"; RC=$2; shift;;
    --uninstall) uninstall=1;;
    --purge) purge=1;;
    -h|--help) usage; exit 0;;
    *) die 2 "unknown option '$1' (install.sh -h)";;
  esac
  shift
done
[ -z "$purge" ] || [ -n "$uninstall" ] || die 2 "--purge goes with --uninstall"
rcs_all() { # "<rc file>\t<shell>" lines: --rc, else bash's rc and, if zsh is installed (or has an rc), zsh's
  if [ -n "$RC" ]; then case ${RC##*/} in *zsh*) printf '%s\tzsh\n' "$RC";; *) printf '%s\tbash\n' "$RC";; esac; return; fi
  # macOS terminals start LOGIN shells: bash reads ~/.bash_profile there, not ~/.bashrc
  printf '%s\tbash\n' "$HOME/$([ "$OS" = Darwin ] && echo .bash_profile || echo .bashrc)"
  local z=${ZDOTDIR:-$HOME}/.zshrc
  if command -v zsh >/dev/null || [ -f "$z" ] || [ -n "$uninstall" ]; then printf '%s\tzsh\n' "$z"; fi
}
rcs() { # a fetched copy run by --update (below) refreshes the rc files that have our block and adds none
  local l k; l=$(rcs_all)
  if [ -n "${_CDC_UPDATE-}" ]; then
    k=$(printf '%s\n' "$l" | while IFS=$'\t' read -r rc sh; do
          if grep -qFx "$BEGIN" "$rc" 2>/dev/null; then printf '%s\t%s\n' "$rc" "$sh"; fi; done)
    [ -z "$k" ] || l=$k
  fi
  printf '%s\n' "$l"
}
rc_without_block() { [ -f "$1" ] && awk -v b="$BEGIN" -v e="$END" '$0==b{s=1;next} $0==e{s=0;next} !s' "$1" || true; }
rc_write() { # $1 = rc, $2 = new content; writes in place only if it differs (keeps symlinks, owner and mode of the rc)
  [ "$2" = "$(cat "$1" 2>/dev/null)" ] && return 0
  mkdir -p "$(dirname -- "$1")"; printf '%s\n' "$2" >"$1"
}
is_install() { [ -f "$1/VERSION" ] && [ -f "$1/cdc.bash" ]; }
installed() { # the prefixes our rc blocks source, one per line (an install made with --prefix lives elsewhere)
  local rc sh w p
  while IFS=$'\t' read -r rc sh; do
    w=$(awk -v b="$BEGIN" -v e="$END" '$0==b{s=1;next} $0==e{s=0} s' "$rc" 2>/dev/null |
        sed -n 's/^\[ -r \(.*\) \] && \. .*$/\1/p' | head -n1)
    [ -n "$w" ] || continue
    # the word was written with printf %q: unquote it the way the shell does (the rc runs at every shell start anyway)
    p=$(eval "printf '%s' $w" 2>/dev/null) || continue
    p=${p%/cdc.*}; is_install "$p" && printf '%s\n' "$p"
  done < <(rcs)
}

if [ -z "$prefix_set" ]; then   # update the existing install where it is, not a new one beside it
  found=$(installed | awk '!seen[$0]++')
  if [ -n "$found" ]; then
    PREFIX=$(printf '%s\n' "$found" | head -n1)
    [ "$found" = "$PREFIX" ] || say "rc files source different installs; using $PREFIX"
  fi
fi
case $PREFIX in /*) ;; *) PREFIX=$PWD/$PREFIX;; esac
PREFIX=${PREFIX%/}
case $PREFIX in *$'\n'*) die 2 "a prefix containing a newline is refused";; esac
# '..' after a component that does not exist yet would pass the ancestor check below on one directory and let
# mkdir -p build the tree in another (SECURITY.md S15)
case $PREFIX/ in */../*) die 2 "a prefix containing '..' is refused: give the directory itself";; esac
# PREFIX gets rm -rf'd on upgrade/uninstall: refuse anything that is not empty and not a cdc install
if [ -e "$PREFIX" ] && [ -n "$(ls -A -- "$PREFIX" 2>/dev/null)" ] && ! is_install "$PREFIX"; then
  die 2 "$PREFIX exists and is not a cdc install; refusing to touch it"
fi

lock() { # one installer at a time per prefix: two would race in the rm -rf/mv swap (mkdir is atomic everywhere)
  mkdir -p "$(dirname -- "$PREFIX")"
  mkdir "$PREFIX.lock" 2>/dev/null || die 6 "another install is running ($PREFIX.lock; if none is, remove it)"
  junk+=("$PREFIX.lock")
}

if [ -n "$uninstall" ]; then
  lock; found=; [ -d "$PREFIX" ] && found=1
  while IFS=$'\t' read -r rc sh; do
    grep -qFx "$BEGIN" "$rc" 2>/dev/null || continue
    found=1; rc_write "$rc" "$(rc_without_block "$rc")"; say "removed the block in $rc"
  done < <(rcs)
  if [ -n "$found" ]; then rm -rf -- "$PREFIX"; say "removed $PREFIX (open a new shell)"; else say "not installed"; fi
  # what cdc wrote while it was used (the engine's defaults, scanner/src/core.rs): named, and removed only on request
  kept=
  for f in "${CDC_CACHE:-$HOME/.local/cdc.dirs}" "${CDC_HISTORY:-$HOME/.local/cdc.history}" \
           "${CDC_WALKS:-$HOME/.local/cdc.walks}" "${CDC_IGNORE:-$HOME/.cdcignore}"; do
    [ -f "$f" ] || [ -L "$f" ] || continue   # never a directory
    if [ -n "$purge" ]; then rm -f -- "$f"; say "removed $f"; else kept="$kept $f"; fi
  done
  [ -z "$kept" ] || say "kept:$kept (remove them too: curl -fsSL https://raw.githubusercontent.com/ikko/cdc/main/install.sh | bash -s -- --uninstall --purge)"
  exit 0
fi

# Where the prefix lives must be ours: whoever can write its parent could plant $PREFIX between our rm and mv, and
# the rc would source their cdc.bash at every shell start (SECURITY.md S15). Judged on the physical path of the
# nearest existing ancestor (mkdir -p makes the rest): owned by us or root, not writable by others, sticky or not;
# above it: owned by us or root, writable by others only with the sticky bit (/tmp/<our 0700 dir>/x is fine).
# Unreadable: refused. Group-writable is accepted (user-private groups). Uninstall, above, stays possible.
par=$(dirname -- "$PREFIX"); while [ ! -d "$par" ]; do par=$(dirname -- "$par"); done
par=$(cd -P -- "$par" 2>/dev/null && pwd -P) || die 2 "cannot enter the directory of $PREFIX; refusing to install there"
me=$UID; a=$par; near=1   # bash sets UID (no id(1) needed)
while :; do
  m=$(ls -ldn -- "$a" 2>/dev/null) || die 2 "cannot read $a; refusing to install below it"
  set -f; set -- $m; set +f   # mode, links, uid, ...
  { [ "$3" = "$me" ] || [ "$3" = 0 ]; } || die 2 "$a belongs to another user; refusing to install below it"
  case $near${1:8:2} in 1w*|0w[-x]) die 2 "$a is writable by others; refusing to install below it";; esac
  [ "$a" != / ] || break; a=$(dirname -- "$a"); near=0
done

# Not in a checkout (curl ... | bash, the installed copy), or --update (cdc -u): fetch the latest cdc from where this
# install came from (SOURCE), and let ITS install.sh install it over this one. The install is untouched until then.
checkout() { [ -n "$SRC" ] && [ -f "$SRC/shell/cdc.bash" ] && [ -f "$SRC/VERSION" ]; }
if [ -n "$update" ] || ! checkout; then
  from=$(cat "$PREFIX/SOURCE" 2>/dev/null || true)   # "git <url>" | "release <url>"
  if [ -n "${CDC_GIT-}" ]; then from="git $CDC_GIT"; elif [ -n "$url_set" ]; then from="release $CDC_URL"; fi
  w=$(mktemp -d); junk+=("$w")
  fetch() { # $1 = git|release, $2 = URL -> $w/cdc
    rm -rf -- "$w/cdc"; mkdir -p "$w/cdc"; say "fetching $2"
    case $1 in
      git) command -v git >/dev/null && GIT_TERMINAL_PROMPT=0 git clone -q --depth 1 -- "$2" "$w/cdc";;
      release) if ! command -v curl >/dev/null && ! command -v wget >/dev/null; then say "a download needs curl or wget"; return 1; fi
               { if command -v curl >/dev/null; then curl -fsSL --show-error -- "$2"; else wget -nv -O- -- "$2"; fi; } |   # its error shows
                 tar -xzf - -C "$w/cdc" --strip-components=1 2>/dev/null;;
      *) false;;
    esac
  }
  # git: ask the remote for its HEAD first (cheap); the installed REVISION equal: nothing to clone or build
  if [ "${from%% *}" = git ] && is_install "$PREFIX" && command -v git >/dev/null; then
    rev=$(GIT_TERMINAL_PROMPT=0 git ls-remote -- "${from#* }" HEAD 2>/dev/null | cut -f1 || true)
    cur=$(cat "$PREFIX/REVISION" 2>/dev/null || true)
    if [ -n "$rev" ] && [ "$rev" = "$cur" ]; then say "up to date (${rev:0:12}, ${from#* })"; exit 0; fi
    [ -z "$rev" ] || say "update ${cur:0:12}${cur:+ -> }${rev:0:12}"
  fi
  got=
  if [ -n "$from" ]; then fetch "${from%% *}" "${from#* }" && got=1
  elif fetch release "$CDC_URL"; then from="release $CDC_URL"; got=1
  else say "no release archive there (none published yet, or the repository is private): trying git"
    fetch git "$GIT_URL" && from="git $GIT_URL" && got=1; fi
  { [ -n "$got" ] && [ -f "$w/cdc/install.sh" ]; } || die 5 "could not fetch cdc (${from:-$CDC_URL, $GIT_URL}); nothing changed"
  # never backwards on its own: a source that serves an older version (a replayed or re-pointed "latest", a
  # rewound branch) would bring back bugs fixed since (SECURITY.md S17)
  older() { # $1 < $2 as dotted numbers
    local i x y va vb; IFS=. read -r -a va <<<"$1"; IFS=. read -r -a vb <<<"$2"
    for i in 0 1 2 3; do
      x=${va[i]:-0} y=${vb[i]:-0}; x=${x%%[!0-9]*} y=${y%%[!0-9]*}; x=$((10#${x:-0})) y=$((10#${y:-0}))
      [ "$x" -eq "$y" ] || { [ "$x" -lt "$y" ]; return; }
    done; return 1
  }
  nv=$(cat "$w/cdc/VERSION" 2>/dev/null || true); ov=$(cat "$PREFIX/VERSION" 2>/dev/null || true)
  if [ -n "$ov" ] && older "$nv" "$ov" && [ -z "${CDC_DOWNGRADE-}" ]; then
    die 7 "${from#* } has $nv, older than the installed $ov: refused, nothing changed (CDC_DOWNGRADE=1 allows it)"
  fi
  [ "${from%% *}" != release ] || export CDC_URL="${from#* }"   # the fetched copy records it as its SOURCE
  a=(-y --prefix "$PREFIX"); [ -z "$RC" ] || a+=(--rc "$RC")
  st=0; _CDC_UPDATE=1 bash "$w/cdc/install.sh" "${a[@]}" || st=$?
  exit "$st"
fi

lock
new=$(cat "$SRC/VERSION")
# where updates come from (cdc -u): this checkout's git origin, else the release archive. REVISION: the commit
# installed (-dirty: local changes), so cdc -u can tell "up to date" without cloning; a release: its VERSION
revision=v$new
if [ -e "$SRC/.git" ] && o=$(git -C "$SRC" remote get-url origin 2>/dev/null); then
  source="git $o"; revision=$(git -C "$SRC" rev-parse HEAD)
  [ -z "$(git -C "$SRC" status --porcelain --untracked-files=no)" ] || revision=$revision-dirty
else source="release $CDC_URL"; fi
old=$(cat "$PREFIX/VERSION" 2>/dev/null || true)
sha256() { if command -v sha256sum >/dev/null; then sha256sum; else shasum -a 256; fi | cut -d' ' -f1; }   # macOS: shasum
runs() { [ -x "$1" ] && [ "$("$1" --version 2>/dev/null)" = "cdc-scan $new" ]; }   # right version AND runs here
target() { # release-binary suffix for this machine (Rust target triple)
  case $OS in
    # a shell under Rosetta sees x86_64 on Apple Silicon: the native binary is the faster choice there
    Darwin) local m; m=$(uname -m); [ "$(sysctl -n sysctl.proc_translated 2>/dev/null)" != 1 ] || m=arm64
            echo "${m/arm64/aarch64}-apple-darwin";;
    # glibc asks glibc itself: a stray /lib/ld-musl-* (musl-tools on Ubuntu) must not select the slower musl build
    *) local l=musl m; m=$(uname -m); getconf GNU_LIBC_VERSION >/dev/null 2>&1 && l=gnu
       case $m in   # uname names the kernel's CPU, Rust the target: 32-bit ARM userland (also on a 64-bit kernel:
         armv7l|armv8l) m=armv7 l=${l}eabihf;;   # Raspberry Pi OS 32-bit on a Pi 4), RISC-V with its extensions
         aarch64) [ "$(getconf LONG_BIT 2>/dev/null)" != 32 ] || { m=armv7; l=${l}eabihf; };;
         riscv64) m=riscv64gc;;
       esac; echo "$m-unknown-linux-$l";;
  esac
}
asroot=; [ "$EUID" != 0 ] || asroot=1
pkg_cmd() { # how to install package $1 with this system's package manager (one line), or where to read
  local s=sudo\ ; [ -z "$asroot" ] || s=
  if [ "$OS" = Darwin ]; then echo "brew install $1"; return; fi
  if command -v apt-get >/dev/null; then echo "${s}apt install $1"
  elif command -v dnf >/dev/null; then echo "${s}dnf install $1"
  elif command -v pacman >/dev/null; then echo "${s}pacman -S $1"
  elif command -v zypper >/dev/null; then echo "${s}zypper install $1"
  elif command -v apk >/dev/null; then echo "${s}apk add $1"
  elif command -v brew >/dev/null; then echo "brew install $1"
  else return 1; fi
}
bin=
{ # cdc-scan is the engine: 1. release binary for this platform  2. fresh dev build  3. cargo build
  f=cdc-scan-$new-$(target); b=$SRC/scanner/target/release/cdc-scan
  # copy into a private mktemp dir FIRST, then checksum and run that very copy: no predictable /tmp name, no swap
  # between check and use (it is the file that gets installed)
  d=''; sum=$(grep " $f\$" "$SRC/dist/SHA256SUMS" 2>/dev/null | cut -d' ' -f1 || true)   # no dist/: empty
  # a checkout whose sources changed since dist/ was built (same VERSION): its binaries are stale, do not use them
  if [ -n "$sum" ] && [ -r "$SRC/dist/SOURCES" ] && [ -d "$SRC/scanner/src" ] && [ "$(cat "$SRC/dist/SOURCES")" != \
       "$( (cd "$SRC" && cat scanner/Cargo.toml scanner/Cargo.lock scanner/src/*.rs shell/cdc.bash shell/cdc.zsh) | sha256)" ]; then
    say "dist/ was built from other sources: not used"; sum=''
  fi
  if [ -n "$sum" ] && [ -f "$SRC/dist/$f" ]; then d=$(mktemp -d); junk+=("$d"); cp "$SRC/dist/$f" "$d/cdc-scan"; chmod +x "$d/cdc-scan"; fi
  if [ -n "$d" ] && [ "$(sha256 <"$d/cdc-scan")" = "$sum" ] && runs "$d/cdc-scan"; then
    bin=$d/cdc-scan
  elif runs "$b" && [ -z "$(find "$SRC/scanner/src" "$SRC/scanner/Cargo.toml" "$SRC/shell" -newer "$b" 2>/dev/null)" ]; then bin=$b   # shell/: embedded by init
  elif command -v cargo >/dev/null; then
    say "building cdc-scan (cargo build --release)"
    cargo build --quiet --release --manifest-path "$SRC/scanner/Cargo.toml" && runs "$b" && bin=$b
  fi
}
# distro Rust is often older than the 1.80 the engine needs (Debian 12, Ubuntu 24.04): rustup on every system
[ -n "$bin" ] || die 4 "no cdc-scan for $(target): there is no release binary for this platform and no cargo to build one.
  Nothing was changed. To finish:
  1. install Rust (1.80 or newer): curl --proto '=https' --tlsv1.2 -sSf https://sh.rustup.rs | sh
  2. in the same shell: . \"\$HOME/.cargo/env\"
  3. rerun this installer (the same command)"

eq() { [ -f "$2" ] && [ "$(cksum <"$1")" = "$(cksum <"$2")" ]; }   # cksum is coreutils; cmp (diffutils) is often absent
same() { # installed tree equals what would be installed
  eq "$SRC/shell/cdc.bash" "$PREFIX/cdc.bash" && eq "$SRC/shell/cdc.zsh" "$PREFIX/cdc.zsh" \
    && eq "$SRC/man/man1/cdc.1" "$PREFIX/man/man1/cdc.1" && eq "$bin" "$PREFIX/cdc-scan" && [ "$old" = "$new" ] \
    && eq "$SRC/install.sh" "$PREFIX/install.sh" && [ "$(cat "$PREFIX/SOURCE" 2>/dev/null)" = "$source" ] \
    && [ "$(cat "$PREFIX/REVISION" 2>/dev/null)" = "$revision" ]
}

if [ -n "$old" ] && same; then
  say "$new already installed in $PREFIX"
elif [ -n "$old" ] && [ -z "$yes" ]; then
  [ -t 0 ] || die 3 "upgrade $old -> $new needs confirmation: rerun with -y"
  read -rp "cdc: $([ "$old" = "$new" ] && echo "update $new" || echo "upgrade $old -> $new") in $PREFIX? [Y/n] " a
  case $a in [nN]*) say "kept $old"; exit 0;; esac
fi

if [ -z "$old" ] || ! same; then   # stage, then swap: a failed copy never leaves a half-installed tree
  tmp=$PREFIX.new.$$; rm -rf -- "$tmp"; mkdir "$tmp"
  junk+=("$tmp")
  cp "$SRC/shell/cdc.bash" "$SRC/shell/cdc.zsh" "$SRC/VERSION" "$SRC/install.sh" "$tmp/"; cp "$bin" "$tmp/cdc-scan"
  printf '%s\n' "$source" >"$tmp/SOURCE"; printf '%s\n' "$revision" >"$tmp/REVISION"
  mkdir -p "$tmp/man/man1"; cp "$SRC/man/man1/cdc.1" "$tmp/man/man1/"
  rm -rf -- "$PREFIX"; mv -- "$tmp" "$PREFIX"
  case $old in "") say "installed $new in $PREFIX";; "$new") say "updated $new in $PREFIX";; *) say "upgraded $old -> $new in $PREFIX";; esac
fi

while IFS=$'\t' read -r rc sh; do
  q=$(printf '%q' "$PREFIX/cdc.$sh")   # quoted for the shell: a PREFIX with " or $( cannot inject code into the rc
  rest=$(rc_without_block "$rc")
  # login bash reads only the first of ~/.bash_profile ~/.bash_login ~/.profile: a new ~/.bash_profile must keep
  # loading the one read until now (rustup, for one, puts cargo's PATH in ~/.profile). Outside the block: it stays.
  if [ "$OS" = Darwin ] && [ "$rc" = "$HOME/.bash_profile" ] && [ ! -e "$rc" ]; then
    for f in .bash_login .profile; do
      [ -f "$HOME/$f" ] && { rest=". \"\$HOME/$f\"   # bash reads only the first of .bash_profile .bash_login .profile"; break; }
    done
  fi
  rc_write "$rc" "${rest:+$rest
}$BEGIN
[ -r $q ] && . $q
$END"
done < <(rcs)
# History from before 0.1.0 may be group/world readable; new ones are created 0600 (SECURITY.md S2)
h=${CDC_HISTORY:-$HOME/.local/cdc.history}
m=$(ls -ld -- "$h" 2>/dev/null || true)   # POSIX ls mode string (find -perm /077 is GNU-only)
if [ -f "$h" ] && [ -O "$h" ] && [ "${m:4:6}" != ------ ]; then chmod go= "$h" && say "made $h private (0600)"; fi
# Name clash: what already answers to `cdc` in a new interactive shell WITHOUT our block (so anything found is foreign,
# also when defined in a file the rc sources). Runs the user's rc: stdin closed, output dropped, time-limited.
clash() { # $1 = rc, $2 = shell
  local d t=(env); d=$(mktemp -d); junk+=("$d")
  # setsid: no controlling TTY, else an interactive shell under a TTY is stopped (SIGTTOU) and uutils timeout never kills it.
  # timeout only with setsid: it moves the shell to its own process group, which the TTY stops, and an interactive bash
  # ignores its SIGTERM (macOS + brew coreutils: hung forever). macOS has no setsid: perl's, with alarm as the limit.
  if command -v setsid >/dev/null; then t=(setsid); command -v timeout >/dev/null && t+=(timeout 10)
  elif command -v perl >/dev/null; then t=(perl -MPOSIX -e 'POSIX::setsid(); alarm 10; exec @ARGV or exit 127' --); fi
  if [ "$2" = zsh ]; then
    command -v zsh >/dev/null || return 0
    rc_without_block "$1" >"$d/.zshrc"
    ZDOTDIR=$d "${t[@]}" zsh -ic 'p=$(whence -p cdc) && echo "@@executable $p"
      a=$(alias cdc) && echo "@@alias $a"
      zmodload zsh/parameter; (( $+functions[cdc] )) && echo "@@function from ${functions_source[cdc]:-?}"'
  else
    rc_without_block "$1" >"$d/rc"
    "${t[@]}" bash --rcfile "$d/rc" -ic 'p=$(type -P cdc) && [ -x "$p" ] && echo "@@executable $p"
      a=$(alias cdc 2>/dev/null) && echo "@@$a"
      shopt -s extdebug; d=$(declare -F cdc) && echo "@@function from ${d#cdc * }"'
  fi </dev/null 2>/dev/null | sed -n 's/^@@/  /p' || true
}
while IFS=$'\t' read -r rc sh; do
  c=$(clash "$rc" "$sh")
  [ -z "$c" ] || say "name clash: a new $sh already has 'cdc' as
$c
  cdc's block in $rc wins over a function and shadows an executable (reach it with: command cdc);
  an alias hides cdc: remove it"
done < <(rcs)
r=$(rcs | cut -f1 | paste -sd, - | sed 's/,/, /g')
if [ -z "${_CDC_RELOAD-}" ] && ! command -v fzf >/dev/null; then   # said at install, not at every cdc -u
  say "optional: with fzf, a bare 'cdc' picks from your history and cache (works at once, also in open shells):
  $(pkg_cmd fzf || echo "see https://github.com/junegunn/fzf#installation")"
fi
if [ -n "${_CDC_RELOAD-}" ]; then say "ready in $r: loaded in this shell; shells already open get it when they start anew"
else say "ready in $r: open a new shell"; fi
exit 0
}
