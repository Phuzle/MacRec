#!/bin/bash
# Spike (measure only): builds tinyasr (+ tinylid) and tinytranslate as static libraries for the speaker / language /
# translation benches. Fetches only the sources (src/, include/, Cargo.toml, Cargo.lock, LICENSE) at pinned commits:
# the repos' models/ folders are gigabytes and are never fetched here. Models go wherever you keep bench data, never
# into this repo.
#
#   scripts/vendor-tiny.sh            # fetch + build into Vendor/tiny (git-ignored)
#
# Afterwards `swift build` picks up the CTiny target (Package.swift adds it when Vendor/tiny/lib has both libraries)
# and the benches gain tinyasr / tinylid / tinytranslate. Needs cargo (rustup) for aarch64-apple-darwin.
set -euo pipefail

TINYASR_COMMIT=c2e03f26442ab2e4b9e14c3919a85eede2f86d84        # github.com/dkaraush/tinyasr, 2026-12-29
TINYTRANSLATE_COMMIT=7a5531ca12c0712394664dd7dc9f94d888c9a6c5  # github.com/dkaraush/tinytranslate, 2026-12-29

ROOT=$(cd "$(dirname "$0")/.." && pwd)
V=$ROOT/Vendor/tiny
mkdir -p "$V/src" "$V/lib" "$V/CTiny/include"
command -v cargo >/dev/null || { echo "cargo not found (install rustup first)"; exit 1; }

fetch() { # fetch <name> <commit>: sparse, blobless, only the paths the build needs
  local name=$1 commit=$2 dir=$V/src/$1
  if [ "$(git -C "$dir" rev-parse HEAD 2>/dev/null)" != "$commit" ]; then
    rm -rf "$dir"
    git init -q "$dir"
    git -C "$dir" remote add origin "https://github.com/dkaraush/$name.git"
    git -C "$dir" sparse-checkout set --no-cone /src/ /include/ /Cargo.toml /Cargo.lock /LICENSE
    git -C "$dir" fetch -q --depth 1 --filter=blob:none origin "$commit"
    git -C "$dir" checkout -q FETCH_HEAD
  fi
  echo "$name @ $(git -C "$dir" rev-parse HEAD)"
}

build() { # build <name> <lib>
  local dir=$V/src/$1
  (cd "$dir" && cargo build -q --release --features c-api --target aarch64-apple-darwin)
  cp "$dir/target/aarch64-apple-darwin/release/$2" "$V/lib/"
}

fetch tinyasr "$TINYASR_COMMIT"
fetch tinytranslate "$TINYTRANSLATE_COMMIT"
build tinyasr libtinyasr.a
build tinytranslate libtinytranslate.a

cp "$V/src/tinyasr/include/tinyasr.h" "$V/src/tinyasr/include/tinylid.h" "$V/src/tinytranslate/include/tinytranslate.h" "$V/CTiny/include/"
cp "$V/src/tinyasr/LICENSE" "$V/LICENSE-tinyasr"; cp "$V/src/tinytranslate/LICENSE" "$V/LICENSE-tinytranslate"
cat > "$V/CTiny/include/CTiny.h" <<'EOF'
#include "tinyasr.h"
#include "tinylid.h"
#include "tinytranslate.h"
EOF
# A C target needs one source file; the code is all in the static libraries.
echo '#include "CTiny.h"' > "$V/CTiny/shim.c"
touch "$ROOT/Package.swift"   # SwiftPM caches the manifest; make it look again for Vendor/tiny
ls -l "$V/lib"
