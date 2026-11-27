# cdc – change directory to the Current one

**cd by name to the newest copy:** `project`, `project.1`, `project.2` → the one you work in now.

`cdc name` jumps to the **newest** directory called `name` or `name.*` anywhere below your home. No training, no
database to warm up: it works on the first call.

```
~$ cdc project            # -> ~/code/project.2   (newest of project, project.1, project.2)
~$ cdc project.1          # -> ~/code/project.1   (exact name)
~$ cdc . build            # search only below the current directory
~$ cdc -g src             # search from the git root
~$ cdc -                  # back in history;  cdc +  forward
~$ cdc pro<TAB>           # complete names from a live scan
```

**Why not [zoxide](https://github.com/ajeetdsouza/zoxide), [autojump](https://github.com/wting/autojump), [z](https://github.com/rupa/z)?** They return where you *went* most often. cdc returns what *exists*, newest first, so
a fresh clone or `project.3` wins immediately, and a tree you never visited works too. Both kinds can coexist.

## Install

```bash
curl -fsSL https://raw.githubusercontent.com/ikko/cdc/main/install.sh | bash      # the latest release
git clone https://github.com/ikko/cdc.git && cd cdc && bash install.sh              # or from a clone
```

Then open a new shell. Works in **bash** (≥ 4.4) and **zsh**: the [installer](install.sh) sets up each one you have.
Both lines work once the repository is public (until then: a clone with access). Without a published
[release](https://github.com/ikko/cdc/releases) the first line falls back to a clone, which needs git and Rust.

**Update:** `cdc -u` fetches the latest from where cdc was installed (the release, or the git repository it was
cloned from; a release download needs curl or wget), installs it in place and loads it into the running shell;
`cdc -u <name>` then jumps. A git install that is current says "up to date" without cloning. Rerunning either
install line does the same: it finds the existing install (also one made with `--prefix`) and updates it, never a
second copy beside it. From a clone, a newer version asks before it upgrades (`-y` skips the question). A package
updates with its manager.
**Uninstall:** `bash ~/.local/share/cdc/install.sh --uninstall` removes the install directory and cdc's block from
your rc files, and names what it keeps: the cache, history and walk records (`~/.local/cdc.dirs`, `cdc.history`,
`cdc.walks`) and your `~/.cdcignore`. Add `--purge` to remove those four files as well (also later, with the
`install.sh` of a clone or release). Nothing else was written. The installer tells you
if something else in your shell is already called `cdc`. Details: [docs/DETAILS.md#installsh](docs/DETAILS.md#installsh).

Without the installer (a package, or `cargo build` with `cdc-scan` on your `PATH`), one line in `~/.bashrc` or
`~/.zshrc` sets it up: `eval "$(cdc-scan init bash)"` or `eval "$(cdc-scan init zsh)"`.

**Debian, Ubuntu** (amd64, arm64; like the lines above, from the first public release on). The package holds the
engine and the man page; a package cannot edit your rc file, so the last line is yours. Either the `.deb`:

```bash
curl -fsSLO "https://github.com/ikko/cdc/releases/latest/download/cdc_$(dpkg --print-architecture).deb"
sudo apt install "./cdc_$(dpkg --print-architecture).deb"
echo 'eval "$(cdc-scan init bash)"' >>~/.bashrc      # zsh: eval "$(cdc-scan init zsh)" in ~/.zshrc
```

or the signed apt repository, which `apt upgrade` then keeps current (its key's fingerprint:
`C8A3 7DED E5B6 84FC 85EA 32D4 5946 7FD3 DB4B 699D`; check with `gpg --show-keys /etc/apt/keyrings/cdc.asc`):

```bash
sudo install -d /etc/apt/keyrings
sudo curl -fsSLo /etc/apt/keyrings/cdc.asc https://ikko.github.io/cdc/cdc.asc
printf 'Types: deb\nURIs: https://ikko.github.io/cdc\nSuites: stable\nComponents: main\nSigned-By: /etc/apt/keyrings/cdc.asc\n' |
  sudo tee /etc/apt/sources.list.d/cdc.sources
sudo apt update && sudo apt install cdc
echo 'eval "$(cdc-scan init bash)"' >>~/.bashrc
```

`tests/e2e/apt.sh` runs the repository lines against a local signed repository (install, `apt upgrade`, a wrong key
refused); the two URLs are filled by `release.yml` on a tag.

To remove the package: `sudo apt remove cdc`, delete the `eval "$(cdc-scan init …)"` line from your rc file and, if
you added the repository, `sudo rm /etc/apt/sources.list.d/cdc.sources /etc/apt/keyrings/cdc.asc`. A package never
touches a home directory, so the four files named under Uninstall stay until you delete them.

The engine, `cdc-scan` (Rust, no dependencies), is built with `cargo` (Rust ≥ 1.80) from a clone; release archives will
carry checksummed binaries that need no Rust: Linux x86_64/aarch64 (glibc and static musl), armv7 (32-bit Raspberry
Pi OS) and riscv64 (glibc; these two tested under emulation only), and macOS x86_64/arm64.
macOS works (tested on an Intel Mac with macOS 15; the arm64 binary builds but has not run on Apple Silicon yet).
On Windows use WSL.

## Usage

| Command | Effect |
|---|---|
| `cdc <name>` | cd to the newest dir named `<name>` or `<name>.*` below `$CDC_ROOT` (default `$HOME`) |
| `cdc [from] <name>` | search below `from` instead (`.`, `..`, `~/code`, any path) |
| `cdc -r <name>` | rescan: ignore the cache (finds dirs created since the last lookup) |
| `cdc -g <name>` | search from the git repository root |
| `cdc -v ...` | say how the answer was found: from the cache, or by a walk (threads, dirs, time) |
| `cdc -p ...` | print the directory landed in, like `pwd` (also with `-`, `+`) |
| `cdc -u [...]` | update cdc, then run the rest (see [Install](#install)) |
| `cdc` | pick from history and cache with `fzf` |
| `cdc -` / `cdc +` | back / forward in history (shared by all shells) |
| `cdc -l [substr]` · `cdc -H [n]` · `cdc -i` | list cache · history · ignore globs |
| `cdc -h` · `man cdc` | full reference |
| `cdc -- <name>` | a name starting with `-` |

**fzf is optional.** Only `cdc` without arguments needs it (the picker; without fzf it prints the usage line);
TAB completion and everything else do not. cdc does not install it:
`sudo apt install fzf` · `sudo dnf install fzf` · `sudo pacman -S fzf` · `sudo apk add fzf` · `brew install fzf`.
It works at once, also in shells already open (test `fzf-late`).

Lookups are cached (milliseconds); a miss, or a name not walked for a day, walks the tree in parallel. A new
sibling of a cached match (`project.3` next to `project.2`) is seen at once. `node_modules`, `.git`, `.venv` and other
package and build caches are skipped; add your own globs to `~/.cdcignore`. Only directories owned by you or root can
be the answer, so nobody can plant a newer `build` in a shared tree for you; yours below a colleague's directory
count when its group is one of your supplementary groups. Ctrl-C leaves you where you were.

| Setting | Effect |
|---|---|
| `CDC_ROOT` | default search root (default `$HOME`) |
| `CDC_XDEV=1` | do not enter other filesystems (NFS, sshfs) |
| `CDC_TTL` | hours a walk keeps the cache trusted for its name (default 24, `0` = always) |
| `CDC_ANY_OWNER=1` | accept directories of other users |
| `CDC_PRINT=1` | always print the directory landed in (as `-p`) |

Switches (`=1`) are off when unset, empty or `0`.

## cdc in five lines of bash

The whole idea fits in a shell function (GNU find; the test suite checks that it lands where cdc does).
The table below shows what the real tool adds.

```bash
cdc() {   # the core of cdc: the newest dir named $1 or $1.* below $HOME
  local d; d=$(find ~ -type d \( -name "$1" -o -name "$1.*" \) -printf '%T@\t%p\n' 2>/dev/null |
               sort -rn | head -n1 | cut -f2-)
  [ -n "$d" ] && cd -- "$d"
}
```

| The five lines | cdc |
|---|---|
| walk all of `~` on every call (cdc's `find` predecessor: 2.5 s) | cache: milliseconds; a miss walks in parallel: 0.2 s ([speed](docs/DETAILS.md#speed)) |
| enter `node_modules`, `.git`, `.venv`, … | skip package stores and build caches; your globs in `~/.cdcignore` |
| `$1` is a pattern: `cdc 'a*'` matches `abc` | the name is taken literally: `a*` is a directory called `a*` |
| anyone's directory can win (`/tmp/build`) | only yours or root's, and not below a stranger's directory (a shared project group makes a colleague's fine) |
| GNU only; equal times: any order; `cdc café` misses a `café` whose `é` is stored as `e` + accent (macOS copies) | macOS too; equal times: by path; an accented letter matches in both stored forms |
| that is all | history `-`/`+` across shells, fzf picker, TAB completion, `-g`, `-r`, `-u` |

## More
[docs/DETAILS.md](docs/DETAILS.md) (semantics, platforms, speed, tests) · [CONTRIBUTING.md](CONTRIBUTING.md) ·
[SECURITY.md](SECURITY.md) (reporting a vulnerability) ·
[releases](https://github.com/ikko/cdc/releases) (binaries, `.deb`, `cdc.tar.gz`; verify with
`gh attestation verify cdc.tar.gz -R ikko/cdc`)

Licence: [Apache-2.0](LICENSE), © 2026 Miklos Beky <miklos.beky@gmail.com> ([NOTICE](NOTICE)).
