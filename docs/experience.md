# The Rust + zig experience

What it took to build a Rust product with a C++ dependency for every platform
from one machine, what the numbers came out as, and the traps that cost a day
each.

**The project it came from** — an analytics server whose data engine is
DuckDB: a Rust half and a C++ half in one binary, six artefacts (macOS, Linux
and Windows, each in arm64 and x64).

---

## 1. The problem was a queue, not a compiler

The release needed six artefacts. GitHub's macOS runners were busy for hours —
measured: the job waited fifteen minutes and never got one, and the release
job it blocks never ran. The macOS artefacts were built on the maintainer's
machine and uploaded by hand.

Of the six, only two were held back by that queue. Linux and Windows have
runners to spare. **So the question was narrow: can a Linux runner build the
macOS artefacts?** The answer turned out to be yes, and the two artefacts were
the last thing standing between "the release needs a human" and "the release
is one tag".

## 2. The wall on Linux is a C++ ABI, and it is not a wall on macOS

**On Linux, zig's build of DuckDB cannot be shipped.** Zig's `cc` compiles the
core against **libc++** (`std::__1::`); DuckDB's official extensions are built
against **libstdc++** (`std::__cxx11::`). `std::string` is 32 bytes in one and
24 in the other, and the extension's init is handed an object the core built
(`duckdb::ExtensionLoader&`) ⇒ ⇒ ⇒ the extension writes 32 bytes where the core
reads 24 ⇒ ⇒ ⇒ **SIGSEGV the moment an extension is loaded**.

**On macOS the same split does not exist**: Apple's extensions are libc++ too,
the same family as zig's core. So the C++ side of the problem disappears, and
what is left is the tooling.

⇒ ⇒ The macOS build is a *toolchain* problem; the Linux one is an *ABI*
problem. They are not the same work, and the second one is not solved by a
build script.

## 3. Three wrappers

Rustc hands an Apple-target linker two `-Wl,` flags:

```
-Wl,-force_load <archive>      the archive is a separate argument
-Wl,-dead_strip
```

Apple's clang understands both. **Zig's driver does not**: it splits a `-Wl,`
list on commas and hands each item to the linker on its own, so `-force_load`
arrives without its parameter, and with two `-Wl,` flags in the line the
second one's `-dead_strip` is taken for a file name.

And the `cc` crate passes the target the way Apple's clang wants it —
`--target=arm64-apple-macosx` — which **zig does not parse** (zig knows
`aarch64-macos`).

| wrapper | fixes |
|---|---|
| the compiler (C and C++) | drops the target the `cc` crate passes, so the generated wrapper's own `-target` applies |
| the linker | rewrites the two flags into `-Xlinker` form |

**The compiler problem is invisible until it is fatal.** On a native build the
`cc` crate passes no target at all (host == target), so the same code compiles
fine. Cross-building, **every C++ file dies with a SIGABRT and no error
message** — which reads like a compiler bug, not like a bad argument.

The wrappers also have to know *which* target they are for: `cargo-zigbuild`
points the environment at one generated wrapper per target, and the linker
inherits `CARGO_TARGET_<triple>_LINKER` — so it can pick its own.

## 4. The framework stubs are ours to write

Zig ships the macOS headers (7.7 MB), `libSystem.tbd` (340 KB) and its own
libc++ — so a Linux machine has everything it needs **except the framework
stubs**. Three frameworks are wanted, and by the **Rust half**, not by the C++
half:

| framework | wanted by | for |
|---|---|---|
| `Security` | `reqwest` → `rustls-native-certs` → `security-framework` | the system trust store |
| `CoreFoundation` | `chrono` → `iana-time-zone` → `core-foundation-sys` | the local time zone |
| `SystemConfiguration` | `tokio-postgres` → `whoami` → `objc2-system-configuration` | the default user name |

**None of them can be dropped.** `object_store` asks for `chrono`'s `clock` and
`reqwest`'s `rustls-tls-native-roots` outright; `tokio-postgres` depends on
`whoami` with no feature to turn it off. Dropping them means losing the
system trust store (enterprise roots) and rewriting the PG client's default
user name — **a change to the product's behaviour**, against a change to a
build script.

**So the stubs are written.** A `.tbd` file is a list of the symbols a library
exports, and what the product imports from those three frameworks is a few
hundred names: 91 from CoreFoundation, 268 from Security, 1 from
SystemConfiguration, and 1 (`_objc_msgSend`) from the Objective-C runtime.

**Read them out of a zig-built binary, not an Apple-built one.** Apple's linker
drops the references of the code it strips; zig's does not ⇒ ⇒ the zig build is
the one that has to be linkable, so the zig build is the one to read.

**Two traps**:

- **Do not copy Apple's stub.** Its `reexported-libraries` points at
  `/usr/lib/libobjc.A.dylib`, which is not there on a Linux builder ⇒ ⇒ the
  linker stops with "unable to resolve dependency".
- **The real CoreFoundation does not export `_objc_msgSend`** (counted against
  the real framework: 0) ⇒ ⇒ so the Objective-C runtime needs a stub of its
  own, and the CoreFoundation stub must not claim the symbol.

**What is in those files is ours**: the format's header, the install-name path
of each library, and the names of the symbols the product imports. Not one byte
of Apple's SDK is copied or redistributed — and copying Apple's `.tbd` files
verbatim is the route that *would* have had a licensing question.

## 5. What it measures like

macOS arm64, the same tree, one binary built by Apple's clang and one by zig:

| | raw | xz |
|---|---|---|
| Apple's clang | 84,321,024 B | 16,762,628 B |
| zig | **81,918,672 B** | **16,345,736 B** |

**2.8% smaller** (2.5% compressed) — zig's libc++ goes in statically, so the
system's `libc++.1.dylib` is not needed, and there is no symbol table.

**The speed** (15 interleaved rounds, the medians):

| | start | work | teardown |
|---|---|---|---|
| Apple's clang | 25.5 ms | 30.8 ms | 12.4 ms |
| zig (built here) | 36.4 ms | 30.4 ms | 13.5 ms |
| zig (built on Linux) | 35.3 ms | 30.3 ms | 13.4 ms |

**The work is the same speed.** The difference is entirely in the start, and it
is about ten milliseconds, once.

**Why.** Zig's linker records the imports of code it has already thrown away;
ld64 does not ⇒ ⇒ the zig binary imports 91 symbols from CoreFoundation and
268 from Security (the whole API surface of the `security-framework` crate),
where the Apple-built one imports 17 and 4 ⇒ ⇒ dyld binds all of them at load.

**Measure the three phases separately.** Merged into one number, this looks
like "the build is 15% slower", and the conclusion drawn from it would be
wrong.

**The build is much faster too**: 4m 32s (arm64) and 3m 38s (x64) from
scratch on a Linux box, against about forty minutes for the native Linux build
on a runner.

## 6. The layouts have to match, and they do

zig's libc++ and Apple's are two implementations of the same thing, and the
extension crosses the boundary. So the types that cross were measured, at
compile time, on both:

| | `string` | `vector<int>` | `pair<string,string>` | its member offsets | `unique_ptr` | `shared_ptr` |
|---|---|---|---|---|---|---|
| zig's libc++ | 24 | 24 | 48 | 0 / 24 | 8 | 16 |
| Apple's libc++ | 24 | 24 | 48 | 0 / 24 | 8 | 16 |

**Identical** ⇒ ⇒ the official extension (built with Apple's libc++) loads into
the zig-built core (with zig's libc++) and works ⇒ ⇒ ⇒ **measured, not
assumed**.

## 7. Verification is on the target, and it is two probes

**The Parquet probe** — `COPY … TO … (FORMAT PARQUET)` is the statement that
dies in a build whose C++ half is wrong (the cold tier seals its shards with
it).

**The extension probe** — install the official extension file and load it.
This one is easy to forget: **Parquet is compiled into the DuckDB core**, so
the Parquet probe does not touch `dlopen` at all ⇒ ⇒ only the extension probe
covers the path where a core and an extension can disagree about the C++
runtime.

**And the end to end**: start the server, log in, take an event, read a report
back — and compare it with the native build. "Identical" means the same
summary, the same page report, the same version, not "it seemed fine".

Both architectures were checked this way, including the x86_64 ones (under
Rosetta), and including the binaries **downloaded from the release page** — the
ones people will actually run.

## 8. The traps

| the trap | what it looks like |
|---|---|
| **`$GITHUB_PATH` takes effect in the *next* step** | "zig: command not found" — right after installing zig |
| **memory** | the C++ dependency compiles with about 2 GB per job; sixteen jobs on a 16 GB machine die with a SIGABRT and **no message** (it looks like a compiler crash; it is the machine running out) |
| **disk** | about 6 GB of object files per target — the runner's disk has to be freed first |
| **the linker and the `cc` crate** | every C++ file, SIGABRT, no message — on a cross build only |
| **the stubs' libobjc** | "unable to resolve dependency" — Apple's stub re-exports a path that does not exist on the builder |
| **a new zig** | the compiler is part of the artefact ⇒ ⇒ measure it, and re-run the whole verification |

## 9. What is still not solved

- **Linux with zig**: the ABI split above ⇒ ⇒ a zig-built Linux binary is not
  shipped. The Linux artefacts are built with gcc, as before.
- **Windows**: it needs Microsoft's SDK ⇒ ⇒ it stays on a Windows runner.
- **A static musl binary** cannot load any extension at all (musl's `dlopen`
  answers "Dynamic loading not supported") ⇒ ⇒ a self-contained single file
  and loadable extensions cannot both be had.
- **The symbols**: the zig artefact has no `.symtab` ⇒ ⇒ a crash report from it
  is unreadable.

## 10. Where it is used

The image: `ghcr.io/sumimi-dev/ruzi` (multi-arch, built by this repository's
workflow). The method: `.x-cmd/skills/rust-zig-dev/SKILL.md`.

## 11. The Rust version is part of the artefact

The base image was `rust:1-bookworm` — a **floating** tag ⇒ ⇒ the toolchain
changes under you, and nothing in the repository says what it was. Zig is
pinned here for the same reason it is pinned in the image: **the compiler is
part of the artefact**. Rust is part of it too, and for a second reason — the
**MSRV of the dependency tree** is a property of the build.

**Pinned: Rust 1.100.1** (the current stable at the time of writing).

**Why the distros' toolchains cannot be used** — measured, in containers:

| | Rust | |
|---|---|---|
| Alpine | 1.91 | ✓ |
| Rocky 8 | 1.97 | ✓ |
| Ubuntu 24.04 | 1.75 | ✗ |
| Debian 12 | 1.63 | ✗ |

The two failures are the same failure twice, and it is not about Rust's own
features:

```
error: failed to download replaced source registry `crates-io`
Caused by: feature `edition2024` is required
  The package requires the Cargo feature called `edition2024`,
  but that feature is not stabilized in this version of Cargo (1.75.0).
```

An **edition 2024** crate (`normalize-path` 0.2.3, in this tree) needs Rust
1.85. Cargo 1.75 refuses it outright ⇒ ⇒ the build never starts.

And before that, the lock file: cargo 1.75 cannot even **read** a lock file
written by a modern cargo —

```
error: failed to parse lock file at: Cargo.lock
Caused by: lock file version 4 requires `-Znext-lockfile-bump`
```

⇒ ⇒ ⇒ **the Rust version is a build input, not a preference.** Two rules
follow:

1. **Pin it** — `rust:1.100.1-bookworm`, and the check in the workflow
   asserts it (`rustc --version | grep '^rustc 1\.100\.'`), so a move is a
   deliberate act rather than an accident.
2. **Do not expect a distro's Rust to do** — if the build has to run on
   Ubuntu or Debian, install the toolchain (rustup) rather than taking the
   package ⇒ ⇒ the same numbers on every machine.

