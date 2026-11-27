# cdc – details

Reference for packagers, contributors and the curious. Users: `cdc -h` and `man cdc`.

## Architecture

`cdc` is a shell function (a child process cannot change its caller's directory). All logic is in `cdc-scan`
(Rust, std only): lookup, the parallel walk, cache, history, listing, completion, ignores, help. The glue per shell
(`shell/cdc.bash`, `shell/cdc.zsh`, ~60 lines each) runs `cdc-scan go …`, reads `<cursor>\t<dir>` and `cd`s; it
keeps this shell's history cursor and logs plain `cd` from a prompt hook. A new shell needs only new glue. The
glues are held to the same behaviour: `tests/test_cdc.sh` runs every case in bash and in zsh.

## install.sh

| `install.sh` | |
|---|---|
| (no option) | installs into the existing install (the dir its rc block sources, any prefix), else `${CDC_PREFIX:-~/.local/share/cdc}`; adds one marked block to `~/.bashrc` (macOS: `~/.bash_profile`) and, if zsh is installed, to `${ZDOTDIR:-~}/.zshrc`. A new macOS `~/.bash_profile` first sources `~/.bash_login` or `~/.profile` if one exists (login bash reads only the first of the three; rustup writes `~/.profile`) |
| rerun, same version | no change (the rc file is byte-identical, tested) |
| rerun, other version | asks `upgrade X -> Y? [Y/n]`; without a TTY it refuses (exit 3) |
| `-y` | answer yes (scripts, CI) |
| `--update` | fetch the latest cdc from the install's `SOURCE` and install it in place, without asking (`cdc -u` runs this) |
| no checkout around it | `curl … \| bash`, or the installed copy: the same fetch as `--update` (first install: the latest release archive, else a clone of `https://github.com/ikko/cdc.git`); a release download needs curl or wget, a clone git; a failed fetch changes nothing (exit 5) |
| `--prefix DIR` | other install dir; a non-empty non-cdc `DIR` is refused; a newline or a `..` component in it is refused; a `DIR` below a directory that others can write or that belongs to another user (`/tmp/x`) is refused |
| `--rc FILE` | only this rc file; a name containing `zsh` gets the zsh glue |
| `--uninstall` | remove the dir and the rc blocks; the state files that exist are kept and named: cache, history, walk records, `~/.cdcignore` (the `CDC_CACHE`, `CDC_HISTORY`, `CDC_WALKS`, `CDC_IGNORE` paths if set) |
| `--uninstall --purge` | remove those state files too (regular files and symlinks only, each named); works after a plain uninstall as well. `--purge` alone is a usage error (exit 2). The `.deb` has no `postrm` for this: a package must not touch home directories |
| no engine | no release binary for this platform and no cargo: refused (exit 4), nothing changed; it prints the steps (rustup, then rerun) |
| fzf missing | after an install (not after `cdc -u`) one note: what fzf adds and this system's install line (apt, dnf, pacman, zypper, apk, brew) |
| installed files | `cdc.bash`, `cdc.zsh`, `cdc-scan`, `man/`, `VERSION`, `install.sh` (for `cdc -u`), `SOURCE`: `git <origin URL>` when installed from a git checkout (updates follow its default branch), else `release <archive URL>` (the latest release); `REVISION`: the commit installed (`-dirty` with local changes) or `v<VERSION>`. A git update asks the remote for its `HEAD` first (`git ls-remote`): equal to `REVISION` → "up to date", no clone, no build; else it shows `old -> new` |
| concurrent runs | one installer per prefix (`<prefix>.lock`, removed at exit); a second one is refused (exit 6) |
| fetched copy | runs as `install.sh -y --prefix <the install>`; it refreshes only the rc files that already hold the block (an update adds no new one) |
| `CDC_DOWNGRADE=1` | let an update install an older version than the installed one (else exit 7, nothing changed; versions compare as dotted numbers, an equal one is installed) |
| `CDC_GIT=URL`, `CDC_URL=URL` | fetch from this git repository / release archive instead (forks, mirrors, tests); it becomes the install's `SOURCE` |
| every run | name check per shell: lists what a new bash/zsh (your rc without cdc's block) already calls `cdc`: an executable on its `PATH`, an alias, a function and its file (tested) |

Exit codes of `install.sh` (and of a failed `cdc -u`): `0` ok · `2` usage, refused prefix · `3` upgrade needs `-y` ·
`4` no engine · `5` fetch failed · `6` another install running · `7` the source is older than the install; `cdc -u` without `install.sh` in the install: `1`.

`install.sh` runs on bash ≥ 3.2 (macOS `/bin/bash`); the bash glue needs bash ≥ 4.4 and refuses older, with a hint
in interactive shells (a tool's `bash -lc` stays quiet).

## Engine and platforms

`cdc-scan` is picked in this order: release binary for this platform from `dist/` (SHA-256 checked, must report the
right `--version`; in a checkout also built from these sources, `dist/SOURCES`) → a fresh local build (newer than
`scanner/` and `shell/`) → `cargo build` (Rust ≥ 1.80). `dist/` is not in git: release archives carry
it, so they need no Rust toolchain; a clone builds.

| Platform | Binary | Notes |
|---|---|---|
| Linux x86_64, aarch64, glibc ≥ 2.31 | `*-linux-gnu` | Debian 11+, Ubuntu 20.04+, Fedora, Arch, RHEL 9+, Jetson L4T 35+ |
| Linux x86_64, aarch64, musl (Alpine) | `*-linux-musl`, static | auto threads capped at 2: musl's allocator serialises threads |
| macOS 15 x86_64, macOS 26 arm64 (both tested) | `*-apple-darwin`, built by `release.yml` on GitHub's Apple Silicon runner (`packaging/build-macos.sh`) | zsh (default shell) works with `/bin/bash` 3.2 running the installer; bash glue needs `brew install bash`. Binaries need macOS 11+ (arm64) / 10.12+ (x86_64). A shell under Rosetta still gets the arm64 binary (`sysctl.proc_translated`). Apple Silicon: auto threads capped at the performance cores |
| Linux armv7 (32-bit ARM, hard float), riscv64, glibc ≥ 2.31 | `armv7-*-gnueabihf`, `riscv64gc-*-gnu` | built by `build-release.sh`; run under emulation only (`tests/e2e/arch.sh`, qemu-user), never on hardware. A 32-bit userland on a 64-bit ARM kernel (Raspberry Pi OS 32-bit on a Pi 4) gets the armv7 binary. No `.deb`, no musl build |
| other Unix CPUs (ARMv6: Pi Zero/1; Alpine on armv7/riscv64) | none | `cargo build` |
| Windows | – | use WSL: it is Linux (not tested here) |

Tested (2026-11-09): x86_64 by the Docker e2e (`tests/e2e/run.sh`: Ubuntu 24.04, Debian 12, Fedora 41, Alpine 3.20,
Arch; bash and zsh); aarch64 natively on an NVIDIA DGX Spark, Ubuntu 24.04 (before the zsh port: all suites, both
builds, the same e2e except Arch, which publishes no arm64 image). The other distro names follow from the glibc floor
(Jetson L4T 35 = Ubuntu 20.04, glibc 2.31); they are not tested. macOS (2026-11-20): an Intel MacBook Pro
(i7-8750H, macOS 15.7): all four suites, the real install with `/bin/bash` 3.2, zsh and brew bash 5.3 login shells,
`cdc-scan init zsh`, the install from a `dist/` darwin binary; the Docker e2e (colima) passed there too. Apple Silicon (2026-11-27): a MacBook Air M2, macOS 26.6: all four suites, the install without
Rust from `dist/` and from the release archive, the piped install and `cdc -u` with `/bin/bash` 3.2, zsh.

macOS specifics:
- **Privacy dialogs.** The first walks from a terminal app enter `~/Downloads`, `~/Library/...` and other protected
  folders; macOS asks once per app and folder ("... would like to access ..."), and the walk waits until the dialog
  is answered. Afterwards nothing is asked again; folders that stay denied are skipped silently.
- **`~/Library`** is most of a home's directories (81% on the test Mac) but not ignored by default:
  `echo Library >> ~/.cdcignore` skips it (and any other dir named Library).
- **Firmlinks.** The data volume is mounted at `/System/Volumes/Data` and firmlinked into `/` (`/Users`,
  `/Applications`, ...). A walk from above does not enter it a second time, so `cdc / name` lands in `/Users/...`;
  as an explicit root it works. `CDC_XDEV=1 cdc / name` still finds `/Users` (same device).

Build the binaries locally: `bash packaging/build-release.sh` (Docker, Debian 11 toolchain; empties `dist/`), then on a
Mac `bash packaging/build-macos.sh` (both darwin targets; one `SHA256SUMS` for all eight). `bash packaging/build-archive.sh`
packs `cdc.tar.gz`: the committed tree (`git archive HEAD`) plus `dist/`; it refuses binaries built from other sources.
`release.yml` does all of this on a pushed tag `v*` (none exists before the launch) and publishes a GitHub release:
the binaries, the `.deb` files and `cdc.tar.gz`, with artifact attestations once the repository is public
(`gh attestation verify cdc.tar.gz -R ikko/cdc`). The steps of a release: [RELEASING.md](RELEASING.md).

`cdc-scan init bash|zsh` prints the glue (embedded at build time) with its engine directory filled in; a package or
`cargo build` needs only `eval "$(cdc-scan init bash)"` in the rc file. `install.sh` sources the files instead (no
process per shell start).

### Debian/Ubuntu packages and an apt repository (prepared; published by the first tag)

| Script | |
|---|---|
| `packaging/build-deb.sh [OUTDIR [VERSION]]` | `cdc_<v>_{amd64,arm64}.deb` from the glibc binaries: `/usr/bin/cdc-scan`, man page, licence, changelog; `Depends: libc6 (>= 2.31), libgcc-s1`; lintian-clean, reproducible (`SOURCE_DATE_EPOCH` = last commit) |
| `CDC_APT_KEY=ID packaging/apt-repo.sh REPODIR DEB...` | adds the debs to `pool/`, rebuilds `Packages`, `Release`, signs `InRelease` and `Release.gpg`, exports `cdc.asc`; static files for any host (GitHub Pages) |

An apt package cannot edit `~/.bashrc`; the user adds the `init` line (the package description says so).
The client setup is in the README (the `.deb` from the release, or the repository at `https://ikko.github.io/cdc`).
`release.yml` on a tag `v*`: job `publish` adds `cdc_amd64.deb` and `cdc_arm64.deb` (names without the version, so
`releases/latest/download/…` is one URL) to the release; job `apt` builds the repository with `apt-repo.sh`, signs
it with the key in the secret `CDC_APT_GPG_KEY` and deploys it to GitHub Pages (skipped without the secret). The
repository holds the newest version only. Neither has run yet: no tag exists.

`tests/e2e/apt.sh` runs exactly this against a `file:` repository signed with a throwaway ed25519 key: install,
the `init` line in bash (and zsh on Debian 13), a newer version taken by `apt upgrade`, and refusal of a client
pinned to another key; clients Debian 11, Debian 13 (apt 3, sqv), Ubuntu 24.04 (x86_64). The arm64 package was
installed and used once on the DGX Spark (Ubuntu 24.04 container, 2026-11-09).

Requirements: bash ≥ 4.4 or zsh, and `cdc-scan`. Optional: git (`-g`; install and `cdc -u` from git), fzf
(picker), curl or wget (install and `cdc -u` from a release).

## Semantics

- **Matching.** `<name>` is literal (no globs); `<name>.*` matches at the dot boundary: `folder` matches `folder`,
  `folder.1`, never `folderly`. Newest mtime (nanoseconds) wins across exact and stem matches; equal mtimes go to
  the bytewise smaller path, in any locale (tested, incl. `hu_HU`). Case-sensitive, also on macOS's
  case-insensitive filesystem. Accented Latin letters (U+00C0–U+017F) match in either Unicode form: `cdc árvíz`
  (a terminal sends the precomposed NFC form) finds `árvíz.1` stored decomposed (NFD: `a` + U+0301, typical of
  HFS+ copies and some archives), and the other way round; table generated by `packaging/gen-nfd.py`.
- **Cache.** Lookups consult `~/.local/cdc.dirs` first (milliseconds), but only for a name walked at or above the
  search root within `CDC_TTL` hours (default 24; `~/.local/cdc.walks` records when). Otherwise the root is walked
  again and its **newest 100** matches are cached (one walk of `lib`, 11 000 matches in the author's home, must not
  evict every other name). A new sibling of a cached match (`folder.3` next to `folder.2`) is seen at once: its
  parent changed since the walk, so that one directory is read again. A match created elsewhere is seen after the
  TTL, or at once with `cdc -r <name>`. Misses are not cached. Dead, ignored and foreign-owned entries are purged when
  a lookup touches them; they are judged by the same code as the walk, so cache and walk cannot disagree.
- **Ownership.** Only directories owned by you or root can be the answer. Below a directory of another user
  (under the search root) yours count only if that directory's group is one of your supplementary groups (a shared
  project directory: people you share such a group with are trusted; a stranger's directory in `/tmp` is not, nor
  one that merely has your primary group, which is everyone's on systems with one `users` or `staff` group), because a
  directory's owner can rename or replace what is in it between cdc's check and the `cd`; nor below one that others can write without the sticky bit. This stops
  name squatting in shared trees such as `cdc /tmp build`. `CDC_ANY_OWNER=1` lifts it. See `SECURITY.md`.
- **Ignore.** Built in: VCS metadata, package stores, build caches and toolchain homes of the common languages
  (`node_modules .venv __pycache__ .cargo .gradle .m2 .stack _build .dart_tool .nuget ...`; `cdc -i` prints them).
  Generic names (`target build dist vendor deps out bin pkg go`) are not built in: add them to `~/.cdcignore`
  (one glob per line, `*` and `?`, `#` comments); a `!glob` line drops a built-in. Ignored dirs are neither entered
  nor offered.
- **History.** `~/.local/cdc.history` (mode 600), one `<epoch µs><TAB><path>` line per visit, shared by all shells;
  plain `cd` is logged by a prompt hook (bash `PROMPT_COMMAND`, zsh `precmd`; interactive shells, registered once).
  `-`/`+` move a per-shell cursor.
- **Limits.** Paths containing a newline are skipped (SECURITY.md S13). Symlinks are not followed. A dead network
  mount below the root can block a walk in the kernel (Ctrl-C cannot interrupt it): use `CDC_XDEV=1` there. A
  directory with an mtime in the future (a tree copied from a machine with a wrong clock) wins until the clock passes
  it. The TAB completion of a non-empty prefix walks the tree live (0.27 s on the author's home).

| Path / variable | Meaning |
|---|---|
| `${CDC_CACHE:-~/.local/cdc.dirs}` | cache, newest discovered first, ≤ 5000 lines |
| `${CDC_HISTORY:-~/.local/cdc.history}` | history, cut to 1000 lines when past 2000 |
| `${CDC_IGNORE:-~/.cdcignore}` | extra ignore globs, `!glob` drops a built-in |
| `${CDC_WALKS:-~/.local/cdc.walks}` | `<epoch s><TAB><name><TAB><root>` per walk, newest first, ≤ 1000 lines |
| `CDC_TTL` | hours a walk keeps the cache trusted for its name (default 24; `0` = always) |
| `CDC_ROOT` | default search root (a directory), default `$HOME` |
| `CDC_SCAN` | path of `cdc-scan` (default: next to the sourced glue) |
| `CDC_ANY_OWNER=1` | accept directories owned by other users |
| `CDC_XDEV=1` | stay on the search root's filesystem: other mounts (NFS, sshfs) are not entered; their mount points can still match |
| `CDC_PRINT=1` | print the directory landed in on stderr after every lookup and `-`/`+` (as `-p`); `show()`-quoted like `-l` if it holds control characters; the fzf picker stays silent |

Switches (`CDC_ANY_OWNER`, `CDC_XDEV`, `CDC_PRINT`) are off when unset, empty or `0`.

Exit codes: `0` ok · `1` not found / nothing to navigate · `2` usage.

## Speed

Full walk of the author's `$HOME` (≈350 000 directories after pruning), 2026-11-05, Intel Core Ultra 5 225
(10 cores), warm cache. Reproduce with `cdc -r -v <name>`; numbers depend on machine and tree.

| Engine | Time |
|---|---|
| glibc, auto threads (10) | 0.21–0.26 s |
| glibc, 1 thread | 1.0 s |
| musl static, 2 threads (auto cap) | 1.3 s |
| (before 0.1.0: the `find` fallback) | 2.5 s |

Cached lookups take milliseconds. The musl build gains from a second thread on x86 and a Raspberry Pi and loses on a DGX Spark, hence its cap of 2.

## Verification

```bash
bash tests/test_cdc.sh            # every case in bash AND zsh (if installed), plus engine-level completion and walk
bash tests/test_install.sh        # install/upgrade/uninstall in a sandbox $HOME, both shells' rc files
python3 tests/test_interactive.py # pseudo-terminal, bash and zsh: Ctrl-C, TAB through the shell's completion
(cd scanner && cargo test)        # glob, stem, owner, xdev, verdicts, cache cap, history trim, quoting, paths
bash tests/e2e/run.sh             # all of the above (zsh required) + ownership on clean distros in Docker
bash tests/e2e/bash.sh            # bash 3.2: glue refused, installer + zsh work; suite on bash 4.4 and 5.0
bash tests/e2e/apt.sh             # .deb + signed apt repo: install, init line, apt upgrade, wrong key refused
bash tests/e2e/arch.sh            # armv7 and riscv64 binaries under qemu emulation (skipped where none is registered)
```

The suite fails if a documented flag disappears from `cdc -h`, the man page or the README.

CI (`.github/workflows/ci.yml`) runs all of this on every push: shellcheck, rustfmt, clippy `-D warnings`, the MSRV
build, the suites on Ubuntu 24.04 (arm64 too once the repository is public), macOS (public, or a manual run: macOS
minutes count 10x in a private repository) and the Docker e2e. `release.yml` builds the binaries and `.deb` files: a
manual run keeps them as a workflow artifact, a tag `v*` publishes a release (see above). Contributing:
[CONTRIBUTING.md](../CONTRIBUTING.md).
