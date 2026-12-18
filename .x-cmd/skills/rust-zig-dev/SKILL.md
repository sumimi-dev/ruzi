---
name: rust-zig-dev
description: Building a Rust project with a C++ dependency for every platform from one machine, with zig — a build image, three wrappers (two compilers and a linker), framework stubs you write yourself, and two probes that catch a build that cannot write Parquet or cannot load an extension. Use when cross-compiling Rust + C++, when a macOS binary has to be built on Linux, or when cargo zigbuild fails with a SIGABRT and no message.
metadata:
  version: "0.1.0"
  license: Apache-2.0
  homepage: https://github.com/sumimi-dev/ruzi
---

# rust-zig-dev — Rust + C++ for every platform, from one machine

**What this is.** A build environment (the `ruzi` image) plus the method: how to
take a Rust project that carries a C++ dependency — DuckDB, say — and build it
for macOS, Linux and Windows from a single Linux box, with no toolchain from
the target vendor.

**Why zig.** It carries the target's system headers and its own libc++, so a
Linux machine has everything it needs for a macOS target. What it does not
carry is the *framework* stubs (macOS's CoreFoundation and Security) — those
you write yourself, and they are a page of YAML.

**The image** (`ghcr.io/sumimi-dev/ruzi`): **Rust 1.100.1** (pinned — the
Rust version is part of the artefact, and the distros' toolchains are too old
for an edition-2024 dependency tree) with the cross targets, zig 0.17.1,
cargo-zigbuild 0.25.0. Multi-arch (amd64 and arm64).

```bash
docker run --rm -v "$PWD:/src" -w /src ghcr.io/sumimi-dev/ruzi \
  cargo zigbuild --release --target aarch64-apple-darwin -p your-crate
```

## Three wrappers, and what each one is for

| wrapper | the problem | the fix |
|---|---|---|
| the C compiler | the `cc` crate passes `--target=arm64-apple-macosx`; **zig does not parse that** (zig knows `aarch64-macos`) | drop the argument — the generated wrapper's own `-target` is the right one |
| the C++ compiler | the same, for `CXX` | the same |
| the linker | zig splits a `-Wl,` list on commas, so `-Wl,-force_load <archive>` loses its parameter | rewrite it as `-Xlinker -force_load -Xlinker <archive>` |

**The compiler problem is invisible on a native build** — the `cc` crate passes
no target when host == target. Cross-building, **every C++ file dies with a
SIGABRT and no error message**. That is the symptom to recognise.

**The framework stubs.** Three frameworks, wanted by the Rust half and not by
the C++ half: the system trust store, the local time zone, the default user
name. They cannot be dropped (the crates that want them ask for those features
outright), so write the stubs: a `.tbd` file listing the symbols the product
imports, read out of **your own binary's import table** — Apple's linker drops
the references of code it strips, zig's does not, so the zig build is what the
stubs have to satisfy.

**Two traps in the stubs**: the CoreFoundation stub must **not** re-export
libobjc the way Apple's does (the real CoreFoundation does not export
`_objc_msgSend`, and the re-export makes the linker look for a path that is not
there), and the Objective-C runtime needs a stub of its own.

## Verify on the target, not on the builder

Two probes, because they cover different things:

- **the Parquet one** — `COPY … TO … (FORMAT PARQUET)`. If the C++ dependency
  writes Parquet, this is the statement that dies.
- **the extension one** — the official extension file, installed and loaded.
  Parquet is often *inside* the core, so the Parquet probe does not touch
  `dlopen` at all; only this one does.

And then the end-to-end: start the thing, log in, take an event, read a report
back, and **compare it with the native build** — the same numbers, not "it
seemed fine".

## The traps that cost a day each

- **`$GITHUB_PATH` takes effect in the *next* step** — calling the tool you
  just installed, in the same step, fails with "command not found".
- **Memory**: the C++ dependency compiles with about 2 GB per job. Sixteen jobs
  on a 16 GB machine die with a SIGABRT and no message — it looks like a
  compiler crash, and it is the machine running out.
- **Disk**: about 6 GB of object files per target.
- **A new zig is a new artefact** — the compiler is part of the binary, so
  measure before shipping it, and re-run the full verification.

## More

`docs/experience.md` — the numbers, the mechanism, and the whole story.
