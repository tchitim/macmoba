#!/bin/zsh
# Builds mosh-client as a static, self-contained binary and vendors it into
# Vendor/Mosh/bin/mosh-client.
#
# We ship the real mosh C++ core rather than reimplementing SSP: the state
# synchronisation protocol and its AES-OCB crypto are the whole product, and a
# hand-written Swift version would be a new implementation of a security
# protocol with none of the scrutiny the original has had.
#
# Two things drive the awkward parts of this script:
#
#  * protobuf. mosh 1.4.0 uses the pre-Abseil C++ API, so protobuf must be
#    pinned to a 21.x release. Anything from 22 onwards pulls in Abseil and
#    fails to compile against this tree.
#  * Homebrew. The target Mac may not have it, so nothing may link against
#    /opt/homebrew. Everything is built from source into a private prefix.

set -euo pipefail

ROOT="${0:A:h:h}"
VENDOR="$ROOT/Vendor/Mosh"
WORK="${MOSH_BUILD_DIR:-/private/tmp/claude-501/-Users-timo-Downloads-macmoba-swift/24b99f23-0e97-45cc-a8bb-50adde81ccb2/scratchpad/mosh-build}"
PREFIX="$WORK/prefix"

PROTOBUF_VERSION="21.12"   # last series before Abseil became mandatory
MOSH_VERSION="1.4.0"
DEPLOYMENT_TARGET="13.0"

mkdir -p "$WORK" "$PREFIX"

# Everything fetched below ends up compiled into, or compiling, a binary that
# ships inside the app. HTTPS says which server answered, not what it sent, so
# each archive is pinned to the SHA-256 of the release it was first built from
# and nothing is unpacked until it matches. Bumping a version means updating
# its checksum here, on purpose.
CMAKE_SHA256="c3029b29fa47747b69a1e0d3466af62b26af9ff6a5f10608a3bcdcc076810e4c"
PROTOBUF_SHA256="4eab9b524aa5913c6fffb20b2a8abf5ef7f95a80bc0701f3a6dbb4c607f73460"
MOSH_SHA256="872e4b134e5df29c8933dff12350785054d2fd2839b5ae6b5587b14db1465ddd"

# fetch_verified <url> <sha256> <destination file>
fetch_verified() {
  local url="$1" want="$2" dest="$3" got
  curl -fsSL -o "$dest" "$url"
  got="$(shasum -a 256 "$dest" | awk '{print $1}')"
  if [[ "$got" != "$want" ]]; then
    rm -f "$dest"
    echo "error: checksum mismatch for $url" >&2
    echo "  expected $want" >&2
    echo "  got      $got" >&2
    exit 1
  fi
}

# CMake: reuse the standalone copy the FreeRDP script fetches, or fetch one.
CMAKE="$(command -v cmake || true)"
if [[ -z "$CMAKE" ]]; then
  CMAKE_DIR="$WORK/cmake"
  if [[ ! -x "$CMAKE_DIR/CMake.app/Contents/bin/cmake" ]]; then
    echo "Fetching CMake..."
    mkdir -p "$CMAKE_DIR"
    fetch_verified "https://github.com/Kitware/CMake/releases/download/v3.29.6/cmake-3.29.6-macos-universal.tar.gz" \
      "$CMAKE_SHA256" "$WORK/cmake.tar.gz"
    tar xzf "$WORK/cmake.tar.gz" -C "$CMAKE_DIR" --strip-components 1
    rm "$WORK/cmake.tar.gz"
  fi
  CMAKE="$CMAKE_DIR/CMake.app/Contents/bin/cmake"
fi
echo "cmake: $CMAKE"

export MACOSX_DEPLOYMENT_TARGET="$DEPLOYMENT_TARGET"

# ---------------------------------------------------------------- protobuf
if [[ ! -f "$PREFIX/lib/libprotobuf.a" ]]; then
  echo "Building protobuf $PROTOBUF_VERSION..."
  PB_SRC="$WORK/protobuf-$PROTOBUF_VERSION"
  if [[ ! -d "$PB_SRC" ]]; then
    fetch_verified "https://github.com/protocolbuffers/protobuf/releases/download/v$PROTOBUF_VERSION/protobuf-cpp-3.$PROTOBUF_VERSION.tar.gz" \
      "$PROTOBUF_SHA256" "$WORK/protobuf.tar.gz"
    tar xzf "$WORK/protobuf.tar.gz" -C "$WORK"
    rm "$WORK/protobuf.tar.gz"
    mv "$WORK/protobuf-3.$PROTOBUF_VERSION" "$PB_SRC"
  fi
  "$CMAKE" -S "$PB_SRC" -B "$PB_SRC/build" \
    -DCMAKE_BUILD_TYPE=Release \
    -DCMAKE_INSTALL_PREFIX="$PREFIX" \
    -DCMAKE_OSX_DEPLOYMENT_TARGET="$DEPLOYMENT_TARGET" \
    -DCMAKE_POSITION_INDEPENDENT_CODE=ON \
    -Dprotobuf_BUILD_TESTS=OFF \
    -Dprotobuf_BUILD_SHARED_LIBS=OFF \
    -Dprotobuf_ABSL_PROVIDER=package
  "$CMAKE" --build "$PB_SRC/build" --parallel "$(sysctl -n hw.ncpu)"
  "$CMAKE" --install "$PB_SRC/build"
fi
echo "protobuf: $PREFIX/lib/libprotobuf.a"

# -------------------------------------------------------------------- mosh
MOSH_SRC="$WORK/mosh-$MOSH_VERSION"
if [[ ! -d "$MOSH_SRC" ]]; then
  echo "Fetching mosh $MOSH_VERSION..."
  # The release tarball ships a generated ./configure, which is why this does
  # not need autoconf/automake on the build machine.
  fetch_verified "https://github.com/mobile-shell/mosh/releases/download/mosh-$MOSH_VERSION/mosh-$MOSH_VERSION.tar.gz" \
    "$MOSH_SHA256" "$WORK/mosh.tar.gz"
  tar xzf "$WORK/mosh.tar.gz" -C "$WORK"
  rm "$WORK/mosh.tar.gz"
fi

if [[ ! -x "$MOSH_SRC/src/frontend/mosh-client" ]]; then
  echo "Configuring mosh..."
  OPENSSL_ROOT="${OPENSSL_ROOT:-/opt/homebrew/opt/openssl@3}"
  cd "$MOSH_SRC"
  # Static where it matters: protobuf comes from our prefix, and the system
  # libraries used (curses, resolv, System) are present on every macOS.
  # protobuf_CFLAGS/LIBS instead of pkg-config: mosh's configure offers this
  # exact escape hatch, and it means the build machine does not need
  # pkg-config installed just to locate a library we built ourselves.
  # -lz is required because protobuf's static archive uses zlib.
  PROTOC="$PREFIX/bin/protoc" \
  protobuf_CFLAGS="-I$PREFIX/include" \
  protobuf_LIBS="-L$PREFIX/lib -lprotobuf -lz" \
  CPPFLAGS="-I$PREFIX/include -I$OPENSSL_ROOT/include" \
  LDFLAGS="-L$PREFIX/lib -L$OPENSSL_ROOT/lib" \
  ./configure \
    --prefix="$PREFIX" \
    --disable-silent-rules \
    --without-utempter \
    --disable-server \
    --enable-client
  echo "Building mosh-client..."
  make -j"$(sysctl -n hw.ncpu)" -C src/frontend mosh-client || make -j"$(sysctl -n hw.ncpu)"
fi

mkdir -p "$VENDOR/bin"
cp "$MOSH_SRC/src/frontend/mosh-client" "$VENDOR/bin/mosh-client"
strip -x "$VENDOR/bin/mosh-client" || true

echo
echo "Vendored: $VENDOR/bin/mosh-client"
echo "Linkage (must not mention /opt/homebrew):"
otool -L "$VENDOR/bin/mosh-client"
