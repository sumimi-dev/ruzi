#!/bin/sh
# Build a macOS target from this machine, inside the build image.
#
#   scripts/build-macos.sh aarch64-apple-darwin
#   scripts/build-macos.sh x86_64-apple-darwin
#
# **The image is a toolchain, not a build** ⇒ ⇒ — the source is mounted, and
# the build runs on the mounted copy ⇒ ⇒ ⇒ ⇒ so the artefacts land in the
# project's own `target/` directory ⇒ ⇒ ⇒ ⇒ ⇒ ⇒ ⇒.
#
# **The project's own script wins** ⇒ ⇒ — if the project has
# `scripts/macos-cross-build.sh` (that is where the wrappers and the stub
# search paths live), it is what runs ⇒ ⇒ ⇒ ⇒ ⇒ ⇒ ⇒.
set -eu

TARGET="${1:?usage: build-macos.sh <apple target>}"
IMAGE="${RUZI_IMAGE:-ruzi}"
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
PROJECT="$(CDPATH= cd -- "${RUZI_PROJECT:-$PWD}" && pwd)"

case "$TARGET" in
  aarch64-apple-darwin | x86_64-apple-darwin) ;;
  *) echo "not an Apple target: $TARGET" >&2; exit 1 ;;
esac

# **The image** — the local one if it is there, the published one otherwise.
if ! docker image inspect "$IMAGE" >/dev/null 2>&1; then
  if [ "$IMAGE" = "ruzi" ] && [ -f "$ROOT/Dockerfile" ]; then
    echo "==> building the image ($ROOT/Dockerfile)"
    docker build -t "$IMAGE" "$ROOT"
  else
    echo "==> pulling $IMAGE"
    docker pull "$IMAGE"
  fi
fi

echo "==> building $TARGET in $IMAGE"

# **The proxy** ⇒ ⇒ — some networks need one, and the build runs inside the
# container ⇒ ⇒ ⇒ ⇒ so it is passed in ⇒ ⇒ ⇒ ⇒ ⇒ ⇒ ⇒.
PROXY=""
for name in HTTP_PROXY HTTPS_PROXY http_proxy https_proxy; do
  value="$(eval "printf '%s' \"\${$name:-}\"")"
  if [ -n "$value" ]; then
    PROXY="$PROXY -e $name=$value"
  fi
done

# **The cargo cache** ⇒ ⇒ — a named volume, not a directory in the project ⇒ ⇒
# ⇒ ⇒ (the crates are fetched once and kept) ⇒ ⇒ ⇒ ⇒ ⇒ ⇒ ⇒.
exec docker run --rm \
  -v "${PROJECT}:/src" \
  -v "${RUZI_CARGO_VOLUME:-ruzi-cargo}:/cargo" \
  -w /src \
  -e CARGO_HOME=/cargo \
  $PROXY \
  "$IMAGE" \
  sh -c "if [ -f scripts/macos-cross-build.sh ]; then
           sh scripts/macos-cross-build.sh '$TARGET';
         else
           cargo zigbuild --release --target '$TARGET';
         fi"
