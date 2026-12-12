#!/usr/bin/env bash
# Reuse the shared provider's exact portable installer, not a second runtime
# version/digest table. The reviewed script and the runtime are both pinned.
set -euo pipefail
revision=340cae526de957da45896ceb09e7478efe50720a
digest=f9b3ceec235ec1868f04257436d3d26d498c841d0fe2ac74ac1c17be8330fda8
directory="${RUNNER_TEMP:-$HOME/tools}/shared-ci-runtime"
mkdir -p "$directory"
directory=$(cd -- "$directory" && pwd -P)
installer="$directory/wasmer-$digest.sh"
hash() {
    if command -v sha256sum >/dev/null; then sha256sum --binary < "$1" | cut -d ' ' -f1
    else shasum -a 256 --binary < "$1" | cut -d ' ' -f1; fi
}
if [[ ! -f $installer ]] || [[ $(hash "$installer") != "$digest" ]]; then
    scratch=$(mktemp "$directory/installer.XXXXXXXX")
    trap 'rm -f -- "$scratch"' EXIT
    curl --fail --location --silent --show-error --retry 3 --connect-timeout 15 --max-time 120 \
        --proto '=https' --proto-redir '=https' --output "$scratch" \
        "https://raw.githubusercontent.com/codeandsolder/ci-workflows/$revision/policy-wasm/wasmer.sh"
    [[ $(hash "$scratch") == "$digest" ]] || { echo 'Shared Wasmer installer digest mismatch' >&2; exit 2; }
    mv -f -- "$scratch" "$installer"
fi
bash "$installer"
