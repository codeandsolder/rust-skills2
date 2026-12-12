#!/usr/bin/env bash
set -euo pipefail
[[ $# == 2 && $1 =~ ^nightly-[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]] || { echo 'usage: build-host.sh NIGHTLY TARGET_DIR' >&2; exit 2; }
here=$(cd -- "$(dirname -- "$0")" && pwd -P)
cargo "+$1" --config 'build.rustflags=["-Zlocation-detail=none","-Cdebuginfo=0"]' build --locked --release --features host --bin source-policy-host --target x86_64-unknown-linux-musl --manifest-path "$here/Cargo.toml" --target-dir "$2"
