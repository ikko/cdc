#!/usr/bin/env bash
# Build release binaries of cdc-scan into dist/, locally, in Docker (nothing is uploaded). The whole checkout is
# mounted: the engine embeds shell/cdc.{bash,zsh} for `cdc-scan init`.
#   bash packaging/build-release.sh
# glibc builds (fast allocator) are linked in Debian 11 (glibc 2.31), so they run on Debian 11+, Ubuntu 20.04+, RHEL 9+,
# Fedora, Arch, Jetson L4T 35+. musl static builds are for Alpine and other musl systems (slower allocator, see main.rs).
set -euo pipefail
R=$(cd -- "$(dirname -- "$0")/.." && pwd)
V=$(cat "$R/VERSION")
IMG=cdc-build:bullseye
mkdir -p "$R/dist"
docker build -q -t "$IMG" - >/dev/null <<'EOF'
# pinned like the actions: the image that builds the published binaries must not change under a tag. To bump:
# docker buildx imagetools inspect rust:1-slim-bullseye   (the index digest: it serves every build host)
FROM rust:1-slim-bullseye@sha256:1e4acf0228e68cd94b5ab7a5e0b1ab48963ed55117d0f3b785fc117ee32adef8
RUN apt-get update -qq && apt-get install -y -qq gcc-aarch64-linux-gnu libc6-dev-arm64-cross \
    gcc-arm-linux-gnueabihf libc6-dev-armhf-cross gcc-riscv64-linux-gnu libc6-dev-riscv64-cross >/dev/null \
 && rustup target add aarch64-unknown-linux-gnu x86_64-unknown-linux-musl aarch64-unknown-linux-musl \
    armv7-unknown-linux-gnueabihf riscv64gc-unknown-linux-gnu \
 && ln -s "$(rustc --print sysroot)/lib/rustlib/x86_64-unknown-linux-gnu/bin/rust-lld" /usr/bin/riscv64-linux-gnu-ld.lld
# riscv64: Debian 11's ld (binutils 2.35) rejects the ISA string of today's Rust objects; gcc drives Rust's own lld
ENV CARGO_TARGET_AARCH64_UNKNOWN_LINUX_GNU_LINKER=aarch64-linux-gnu-gcc \
    CARGO_TARGET_ARMV7_UNKNOWN_LINUX_GNUEABIHF_LINKER=arm-linux-gnueabihf-gcc \
    CARGO_TARGET_RISCV64GC_UNKNOWN_LINUX_GNU_LINKER=riscv64-linux-gnu-gcc \
    CARGO_TARGET_RISCV64GC_UNKNOWN_LINUX_GNU_RUSTFLAGS="-C link-arg=-fuse-ld=lld" \
    CARGO_TARGET_AARCH64_UNKNOWN_LINUX_MUSL_LINKER=rust-lld
EOF
targets=(x86_64-unknown-linux-gnu aarch64-unknown-linux-gnu x86_64-unknown-linux-musl aarch64-unknown-linux-musl
  armv7-unknown-linux-gnueabihf riscv64gc-unknown-linux-gnu)   # the last two: glibc only, run under emulation only
docker run --rm -u "$(id -u):$(id -g)" -e CARGO_HOME=/tmp/cargo -v "$R:/src" -w /src/scanner "$IMG" \
  sh -c "for t in ${targets[*]}; do cargo build --quiet --release --locked --target \$t --target-dir /src/scanner/target/dist || exit 1; done"
cd "$R/dist"; rm -f cdc-scan-* SHA256SUMS
for t in "${targets[@]}"; do cp "$R/scanner/target/dist/$t/release/cdc-scan" "cdc-scan-$V-$t"; done
sha256sum cdc-scan-* >SHA256SUMS
# which sources these binaries were built from: install.sh in a checkout skips a dist/ that no longer matches
(cd "$R" && cat scanner/Cargo.toml scanner/Cargo.lock scanner/src/*.rs shell/cdc.bash shell/cdc.zsh) | sha256sum | cut -d' ' -f1 >SOURCES
ls -l; cat SHA256SUMS
