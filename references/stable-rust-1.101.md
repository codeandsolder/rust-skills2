# Rust 1.100 to 1.101: current stable guidance

Rust 1.101.0 was released on 2026-12-24. This is the stable baseline for new stable-targeted advice, not a reason to change a project's documented MSRV or fleet-approved nightly. Earlier features retain their individual stabilization versions. Consult the [release announcement](https://blog.rust-lang.org/2026/12/24/Rust-1.101.0/) and [complete release notes](https://doc.rust-lang.org/releases.html#version-11010-2026-12-24).

## Prefer the new APIs when they match the contract

| Change | Practical guidance |
|---|---|
| `SyncView<T>` | Expose a shared outer value without sharing a non-Sync inner field. Access to non-Sync T requires unique access to the wrapper. It is not a mutex, and it does not make non-Send data transferable. See [scoped threads](../rules/conc-scoped-threads.md). |
| `Vec::try_remove` | Use when removal at an out-of-range index should return None rather than panic. Ordered removal still shifts the tail. |
| Slice `split_once` / `rsplit_once` | Prefer to manually locating and splitting around the first/last matching element; handle the no-match case. |
| `String::into_chars` | Consume a string when an owned character iterator is needed; Unicode scalar values are not grapheme clusters. |
| `Vec::into_boxed_slice` | Guaranteed in-place conversion when length equals capacity; do not assume allocation reuse when excess capacity remains. |
| Unsigned `funnel_shl` / `funnel_shr` | Express two-word shifts; establish count < bit width. Only use unchecked variants with that proven invariant. |
| Raw pointer `try_cast_aligned` / `cast_slice` | Check alignment or construct raw slice metadata without inventing allocation bounds, lifetime, or validity guarantees. A successful alignment check does not justify dereference. |
| NonZero conversions | Use the new reference/array/slice conversions to express the nonzero invariant, with fallible conversion for raw values. |
| Collection const operations | Several collection length and emptiness methods are now const; use them rather than handwritten alternatives where applicable. |

## Compilation and Cargo

- `#[optimize(size)]`, `#[optimize(speed)]`, and `#[optimize(none)]` are stable per-function optimization hints. They affect optimized builds, not opt-level 0; they do not guarantee size, speed, or machine code. Benchmark representative workloads.
- `#[inline(always)]` can now coexist with `#[target_feature]`; runtime dispatch and the CPU feature safety contract still apply. Inlining attributes on async functions affect the generated poll method.
- WebAssembly `wide-arithmetic` is a stable target feature, not a promise that every deployed engine supports it.
- Cargo's `build.profile` and `install.profile` settings select default build/install profiles. Use explicit profile selection when a CI or release contract requires it.
- Cargo's stable `trim-paths` profile setting can remove absolute build paths from artifacts. Test debugger, profiler and coverage tooling for the selected scope; do not change cache keys by silently ignoring compiler inputs.
- Cargo uses the git executable by default when available for fetching Git dependencies. Review SSH/authentication and offline behavior; do not plan around the old libgit fallback.
- `-Cembed-metadata` is stable for controlling embedded library metadata. Treat changes as compiler configuration; use Cargo's artifact metadata, not internal directory layouts.

## Migration hazards

- Do not construct a `DropGuard` in a wildcard statement such as `let _ = DropGuard::new(...)`: the temporary is immediately dropped and executes cleanup. Rust 1.101 diagnoses this with `let_underscore_drop_guard`. Bind the guard to `_guard` or another real local variable for the intended lifetime.
- Safe function pointers with non-Rust ABIs implement the Fn traits. This does not make arbitrary foreign calls safe. C and C-unwind function signatures have an ABI compatibility guarantee, but unwind and foreign ownership contracts remain distinct.
- Review zero-sized C ABI types: Rust no longer assumes all ZSTs are ABI-compatible. Test real foreign calls. Windows GNU targets now use native TLS.
- Fix cfg attributes on expressions that would yield invalid syntax when removed, and code mutating matched places in guards or indexed slices during index evaluation. Use valid syntax/data ownership, not diagnostic suppressions.
- `OUT_DIR` is a build-script/compile-time contract, not a runtime configuration variable inherited by `cargo run`. Use embedded generated data or explicit runtime paths.
- Do not use deprecated `std::vec::from_elem`; use the public `vec![value; n]` macro.

## Verification

Run the project's existing format/check/test/doc/Clippy commands under its actual compiler and sccache configuration, exercise the supported target and feature combinations, and update stable MSRV only if the public contract intentionally changes. See [nightly feature guidance](../rules/proj-nightly-features.md) for unstable APIs and dated-fleet policy. A nightly source annotation for a future release is not proof of stabilization; consult exact stable rustdoc or tagged source.
