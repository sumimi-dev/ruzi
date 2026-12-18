# The build environment for Rust + zig cross builds.
#
# **What is in here** — a Rust toolchain with the cross targets, zig, and
# cargo-zigbuild ⇒ ⇒ so one machine can build a Rust project (with its C++
# dependency) for every platform ⇒ ⇒ ⇒.
#
# **The versions are pinned** ⇒ ⇒ — zig is part of the artefact (its libc++
# goes into the binary) ⇒ ⇒ ⇒ ⇒ so a new zig has to be measured before it
# ships ⇒ ⇒ ⇒ ⇒ ⇒ ⇒ ⇒.
#
# **The image is multi-arch** ⇒ ⇒ — the same image runs on an x86_64 runner
# and on an arm64 one ⇒ ⇒ ⇒ ⇒ and the native builds are as fast as the
# machine they run on ⇒ ⇒ ⇒ ⇒ ⇒ ⇒ ⇒.
# **The base image** ⇒ ⇒ — it is an argument so that a mirror can be used
# (`--build-arg BASE_IMAGE=…`) ⇒ ⇒ ⇒ ⇒ ⇒ ⇒ ⇒.
#
# **The Rust version is pinned too** — a floating `rust:1-bookworm` tag means
# the toolchain changes under you, and Rust's version is part of the artefact:
# the standard library it links against, and the MSRV of the dependency tree.
#
# **Why 1.100.1** — the current stable, and the newest toolchain that reads a
# lock file version 4 and resolves an **edition 2024** dependency tree
# (Rust 1.85+). The toolchains the distros ship are **too old for that**:
# Ubuntu 24.04 has 1.75, Debian 12 has 1.63 — both refuse an edition-2024
# crate outright (`feature edition2024 is required`), and 1.75 cannot even
# parse the lock file (`lock file version 4 requires -Znext-lockfile-bump`).
# To follow the security patches instead of the exact patch, use
# `rust:1.100-bookworm`.
ARG BASE_IMAGE=rust:1.100.1-bookworm
FROM ${BASE_IMAGE}

ARG ZIG_VERSION=0.17.1
ARG CARGO_ZIGBUILD_VERSION=0.25.0

# **A proxy for the fetches** ⇒ ⇒ — some networks need one, and the build
# passes it in: `--build-arg HTTPS_PROXY=http://host.docker.internal:2023`
# ⇒ ⇒ ⇒ ⇒ (it is not set in CI ⇒ ⇒ ⇒ ⇒ the fetches go straight out) ⇒ ⇒ ⇒ ⇒.
ARG HTTPS_PROXY

# The tools a build script wants: a C compiler for the host (the `cc` crate
# compiles for the *host* too), curl and git for the fetches, xz for the
# archives.
RUN apt-get update \
 && apt-get install -y --no-install-recommends \
      build-essential ca-certificates curl git pkg-config xz-utils \
 && rm -rf /var/lib/apt/lists/*

# **zig** — the official tarball, named after the machine it runs on.
RUN set -eux; \
    arch="$(uname -m)"; \
    case "$arch" in \
      x86_64) zig_arch=x86_64 ;; \
      aarch64) zig_arch=aarch64 ;; \
      *) echo "no zig for $arch" >&2; exit 1 ;; \
    esac; \
    curl -fsSL -o /tmp/zig.tar.xz \
      "https://ziglang.org/download/${ZIG_VERSION}/zig-${zig_arch}-linux-${ZIG_VERSION}.tar.xz"; \
    mkdir -p /opt/zig; \
    tar xf /tmp/zig.tar.xz -C /opt/zig --strip-components=1; \
    rm /tmp/zig.tar.xz; \
    ln -s /opt/zig/zig /usr/local/bin/zig; \
    zig version

# **cargo-zigbuild** — it generates the per-target wrappers and points the
# environment at them.
RUN cargo install cargo-zigbuild --version "${CARGO_ZIGBUILD_VERSION}" --locked \
 && cargo zigbuild --help > /dev/null

# **The Rust targets** — the two Apple ones (cross-compiled), the two Linux
# ones (native), musl (the static ones), and the two Windows ones (mingw —
# zig carries the target's import libraries).
RUN rustup target add \
      aarch64-apple-darwin x86_64-apple-darwin \
      x86_64-unknown-linux-gnu aarch64-unknown-linux-gnu \
      x86_64-unknown-linux-musl aarch64-unknown-linux-musl \
      x86_64-pc-windows-gnu aarch64-pc-windows-gnu

# The source goes in here.
WORKDIR /src

# **The build needs a lot of disk** ⇒ ⇒ — DuckDB from source is about 6 GB of
# object files per target ⇒ ⇒ ⇒ ⇒ and the compiler needs about 2 GB of
# memory per job ⇒ ⇒ ⇒ ⇒ ⇒ ⇒ ⇒.
LABEL org.opencontainers.image.title="ruzi"
LABEL org.opencontainers.image.description="The build environment for Rust + zig cross builds"
LABEL org.opencontainers.image.source="https://github.com/sumimi-dev/ruzi"
