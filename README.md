# ruzi

**The build environment for Rust + zig cross builds.**

A Rust project that carries a C++ dependency — DuckDB, say — can be built for
every platform from one machine, with no toolchain from the target vendor:
zig carries the target's system headers and its own libc++.

This repository is three things:

| | |
|---|---|
| **an image** | `ghcr.io/sumimi-dev/ruzi` — Rust 1.100.1 with the cross targets, zig 0.17.1, cargo-zigbuild 0.25.0. Multi-arch (amd64 and arm64), built by `.github/workflows/publish.yml` |
| **a skill** | `.x-cmd/skills/rust-zig-dev/SKILL.md` — the method: the three wrappers, the framework stubs, the two probes |
| **the record** | `docs/experience.md` — what was measured, what the mechanism is, and the traps |

---

## Use it

### Locally

```bash
# the image (once)
docker build -t ruzi .

# build for a macOS target, from this machine
docker run --rm -v "$PWD:/src" -w /src ruzi \
  cargo zigbuild --release --target aarch64-apple-darwin -p your-crate
```

`scripts/build-macos.sh` does that with the pieces a real cross build needs
(the wrappers, the stub directory, the framework search paths):

```bash
scripts/build-macos.sh aarch64-apple-darwin
```

**Two things the image cannot know** ⇒ ⇒ — the base image it pulls (a mirror,
when Docker Hub is out of reach) and a proxy, when the network wants one:

```bash
docker build -t ruzi \
  --build-arg BASE_IMAGE=public.ecr.aws/docker/library/rust:1.100.1-bookworm \
  --build-arg HTTPS_PROXY=http://host.docker.internal:2023 .

HTTPS_PROXY=http://host.docker.internal:2023 ./scripts/build-macos.sh aarch64-apple-darwin
```

**The proxy is worth it**: without it the crates come down at a crawl and the
build takes twenty minutes instead of three.

### In CI

```yaml
- uses: docker/login-action@v3
  with:
    registry: ghcr.io
    username: ${{ github.actor }}
    password: ${{ secrets.GITHUB_TOKEN }}

- run: docker run --rm -v "$PWD:/src" -w /src ghcr.io/sumimi-dev/ruzi \
       ./scripts/build-macos.sh aarch64-apple-darwin
```

**The image is a toolchain, not a build**: it has no source in it. Mount the
source, run the build, and the artefacts come out under `target/`.

## What it is not

- **Not a wrapper for the wrappers.** The three wrappers (two compilers and a
  linker) belong to *your* project: they know your target and your stubs.
  The skill says how to write them; `scripts/build-macos.sh` is a worked
  example.
- **Not enough on its own.** A macOS link needs the framework stubs, and the
  search path for them lives in **your** project ⇒ ⇒ ⇒ running `cargo
  zigbuild` straight in the container fails with *"unable to find system
  framework CoreFoundation. searched paths: none"* ⇒ ⇒ ⇒ ⇒ ⇒ ⇒ ⇒ ⇒ ⇒ — the
  project's own script carries the `-F`, `-L` and `-lobjc` ⇒ ⇒ ⇒ ⇒ ⇒ ⇒ ⇒.
- **Not a promise about the target.** A binary built here still has to be
  **verified on the target** — the skill says how, and the two probes are ten
  lines each.

## The image

| | |
|---|---|
| base | `rust:1.100.1-bookworm` (**the Rust version is pinned** — see [the experience](#11-the-rust-version-is-part-of-the-artefact)) |
| zig | 0.17.1 (pinned — the compiler is part of the artefact) |
| cargo-zigbuild | 0.25.0 |
| Rust targets | the two Apple ones, the two Linux ones, the two musl ones, the two Windows (mingw) ones |
| tags | `latest`, `sha-<commit>`, `v<version>` |

**About 6 GB of disk per target** (the C++ dependency's object files) and
**about 2 GB of memory per compile job** ⇒ ⇒ a machine with 16 GB wants four
jobs, not sixteen.

## Licence

Apache-2.0. See [LICENSE](LICENSE).
