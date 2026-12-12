#!/usr/bin/env bash
set -euo pipefail
[[ $# == 2 && $1 =~ ^nightly-[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]] || { echo 'usage: build.sh NIGHTLY TARGET_DIR' >&2; exit 2; }
here=$(cd -- "$(dirname -- "$0")" && pwd -P)
cargo "+$1" --config 'build.rustflags=["-Zlocation-detail=none","-Cdebuginfo=0"]' build --locked --release --bin source-policy --target wasm32-wasip1 --manifest-path "$here/Cargo.toml" --target-dir "$2"
