# Source lint policy (Rust/WASI)

The checker is a portable Rust `wasm32-wasip1` command. Its native Rust host
captures Cargo metadata, the exact nightly's Clippy group table, effective
compiler flags and canonical repository-owned paths. The guest sees only its
`/workspace` preopen and makes lint, package-selection and release-license
decisions. Native processes, paths and transport remain on the host.

Production strict Linux x86_64 gates use the checked-in digest-verified native
host and guest. Wasmer is installed from the exact immutable shared CI provider
installer, itself verified by SHA-256; no second runtime version table exists.
MacOS and Windows acceptance builds the native host for that platform and
exercises the same bundled guest.

## Local invocation

From a consuming Rust workspace with the selected nightly and Clippy installed:

```sh
bash /path/to/rust-skills2/policy-wasm/host.sh check nightly-2026-11-19
bash /path/to/rust-skills2/policy-wasm/host.sh licenses nightly-2026-11-19 --locked --workspace
```

## Updating and verifying the bundle

Use the repository's dated nightly and mandatory sccache configuration, with
build output outside the checkout:

```sh
rustup target add --toolchain nightly-2026-11-19 wasm32-wasip1 x86_64-unknown-linux-musl
bash policy-wasm/build.sh nightly-2026-11-19 /path/to/build
bash policy-wasm/build-host.sh nightly-2026-11-19 /path/to/build
bash policy-wasm/package.sh pack guest /path/to/build/wasm32-wasip1/release/source-policy.wasm nightly-2026-11-19
bash policy-wasm/package.sh pack host /path/to/build/x86_64-unknown-linux-musl/release/source-policy-host nightly-2026-11-19
bash policy-wasm/acceptance.test.sh nightly-2026-11-19 /path/to/build
bash checks/compare_workspace_policy.sh nightly-2026-11-19 /path/to/build/debug/source-policy-host /path/to/build/wasm32-wasip1/release/source-policy.wasm policy-wasm/module.json
```

The source and artifact digests bind the guest and host separately; CI verifies
both against fresh builds, requiring exact byte identity when compiler and source
match. Both the rebuilt and bundled guests must pass the same workspace-policy
regressions. The acceptance suite runs all 28 independently frozen source
fixtures with the actual Wasmer guest, preserving exit statuses, counts and
ordered diagnostics; it also exercises the 213 token fixtures, Gitlink
isolation and nested Git roots. Workspace selection uses 21 reviewed frozen
decisions and independent Cargo unit-graph evidence. See [the acceptance
corpus](tests/golden/README.md).

## Visibility policy

The selected Cargo package scope determines which of two mutually exclusive
visibility policies is enforced. If any selected package enables the compiler's
`unreachable_pub` lint in its effective local or inherited workspace lint table,
the strict invocation denies unreachable public declarations and omits only
Clippy's opposing `redundant_pub_crate` preference. Otherwise it keeps the
ordinary strict Clippy groups. The guest resolves this from the same package
selection used for test-panic policy; split compile plans preserve the decision.
No source or caller-specific suppression is needed. The managed compiler
regression in `checks/test_visibility_policy.sh` exercises both policies,
including mixed scopes and an actual unreachable public item.

## Native intrinsic policy

Handwritten Rust must use portable SIMD (`core::simd`/`std::simd`) or ordinary
Rust rather than target-specific vector intrinsics. The same source gate checks
inactive cfg branches, qualified paths, grouped imports and explicit aliases.
Architecture-specific module and wildcard imports are rejected because they
hide the specific operations being used. Feature detection and assembly macros
are not SIMD operations and remain available.

The centrally reviewed, exact-name exception set in
`src/native_intrinsics.rs` initially includes SHA and AES hardware operations,
CRC instructions and their native
register boundary types. These operations have no direct portable SIMD API;
prefer portable Rust when it lowers to equivalent instructions. Use portable
SIMD for loads, stores, lane shuffles, arithmetic, bit operations, masks and
other ordinary vector operations, including surrounding crypto glue. New
exceptions require a central policy change documenting why portable Rust
cannot produce a suitable operation; there is no per-project override.

Carry-less multiplication is deliberately not exempt: Rust integer
`carryless_mul` and `widening_carryless_mul` lower to hardware CLMUL with
the appropriate target feature. See zlib-rs-fast commit
`8343c6e31013b438ac2bf92c09e139e71021c4ac` for the narrow and wide
vector implementations. Imports from external crates are not restricted,
and the existing first-party inventory excludes Cargo registry/git
dependencies, vendor directories and registered Git submodules.

The additional exact-name exception table separates architecture-specific
machine operations (CPU identification, counters, entropy, explicit
cache/barrier and processor-state management, hardware transactions, memory
tagging, privileged operations, and WebAssembly memory/wait operations)
from specialized cryptography (SHA-512, SM3/SM4, RISC-V AES/SM4, Intel Key
Locker) and stateful AMX tile operations. Use standard timing, RNG, atomics
and spin hints for ordinary software requirements. Architecture-specific
system intrinsics are appropriate only when their actual hardware semantics
are required. There is no general escape for native arithmetic.

GFNI, PEXT/PDEP, ordinary VNNI dot products, vector compress/expand and
approximate reciprocal/rsqrt remain prohibited pending portable codegen
evidence. PEXT/PDEP have nightly integer methods, even though equivalent
instruction lowering for arbitrary masks is not yet verified.
