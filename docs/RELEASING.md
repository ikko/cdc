# Releasing a version

A release is a pushed tag `vX.Y.Z`. `.github/workflows/release.yml` builds everything from that tag and publishes a
GitHub release; nothing is uploaded by hand. Work happens on Linux; macOS is covered by GitHub's Mac runner.

| Where | What it builds or checks |
|---|---|
| `release.yml` job `build` (Linux, Docker, Debian 11 toolchain) | six Linux binaries (x86_64, aarch64: glibc and musl; armv7, riscv64: glibc), the two `.deb` |
| `release.yml` job `macos` (GitHub's Apple Silicon runner) | both darwin binaries (the Apple SDK links x86_64 on arm64); the arm64 one runs, the x86_64 one under Rosetta if the runner has it |
| `release.yml` jobs `publish`, `apt` | one `SHA256SUMS`, `cdc.tar.gz`, attestations (public repository), the release, the apt repository on GitHub Pages (only with the secret `CDC_APT_GPG_KEY`) |
| `ci.yml` job `macos` | all suites on macOS, on every push (a private repository: only on a manual run, `gh workflow run ci.yml`) |

Binaries for macOS cannot be built on Linux (the Apple SDK is licensed for Apple hardware only), so they come from the
CI runner, not from a Mac on a USB stick: the release then holds only what was built from the tag and attested.

## Steps

1. **Linux (here).** All green: `cargo fmt --check`, `cargo clippy --all-targets -- -D warnings`, `cargo test`,
   `tests/test_cdc.sh`, `tests/test_install.sh`, `tests/test_interactive.py`; `bash packaging/build-release.sh`, then
   `tests/e2e/run.sh`, `bash.sh`, `apt.sh`, `arch.sh` (qemu: `sudo apt install qemu-user-binfmt`). Set `VERSION`
   (and `scanner/Cargo.toml` `version`), commit, push. CI must be green, its `macos` job included.
2. **Tag (here).** `git pull`, then `git tag vX.Y.Z && git push origin vX.Y.Z` (`release.yml` checks that the tag is
   `v$(cat VERSION)`). Watch the run: `gh run watch`.
3. **After the release.** In a clean container: `curl -fsSL https://raw.githubusercontent.com/ikko/cdc/main/install.sh | bash`,
   then `cdc -u` on an existing install; `gh attestation verify cdc.tar.gz -R ikko/cdc`.
