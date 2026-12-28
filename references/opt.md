# 8. Compiler Optimization (HIGH)

- [`opt-inline-small`](../rules/opt-inline-small.md) - Use `#[inline]` selectively, especially when a small non-generic public function benefits from cross-crate inlining.
- [`opt-inline-always-rare`](../rules/opt-inline-always-rare.md) - Treat `#[inline(always)]` as a strong optimization hint, not a command; use it only when measurement justifies it.
- [`opt-inline-never-cold`](../rules/opt-inline-never-cold.md) - Use cold-path and inlining annotations as measured optimization hints, not source-level guarantees
- [`opt-cold-unlikely`](../rules/opt-cold-unlikely.md) - Use `#[cold]` or `core::hint::cold_path()` only when an unlikely path is known or measured to matter.
- [`opt-likely-hint`](../rules/opt-likely-hint.md) - Use measured branch-probability hints when ordinary code and profiles do not already convey the useful information
- [`opt-lto-release`](../rules/opt-lto-release.md) - Evaluate ThinLTO and fat LTO for the actual release artifact; choose based on measured optimization benefit and build cost
- [`opt-codegen-units`](../rules/opt-codegen-units.md) - Choose release codegen-unit count by measuring runtime, binary size, compilation cost and memory together
- [`opt-pgo-profile`](../rules/opt-pgo-profile.md) - Use representative profile-guided optimization when measured end-to-end gains justify its training and build costs
- [`opt-target-cpu`](../rules/opt-target-cpu.md) - Tune `target-cpu` only for deployment CPUs you actually control, and use explicit runtime dispatch for portable binaries
- [`opt-bounds-check`](../rules/opt-bounds-check.md) - Structure hot loops so bounds are easy to prove; verify optimized code before using unchecked indexing
- [`opt-simd-portable`](../rules/opt-simd-portable.md) - Treat portable SIMD as a semantic abstraction, not a speed guarantee: preserve scalar behavior, use safe vector memory operations, dispatch CPU-specific kernels correctly, and verify code generation and measured performance.
- [`opt-cache-friendly`](../rules/opt-cache-friendly.md) - Shape data around measured access patterns and working sets; do not assume one layout is universally cache-friendly
- [`opt-cold-path`](../rules/opt-cold-path.md) - Use `core::hint::cold_path()` to describe a measured unlikely path without extracting a function just to attach an attribute (Rust 1.95+)
- [`opt-select-unpredictable`](../rules/opt-select-unpredictable.md) - Consider `core::hint::select_unpredictable` for measured, hard-to-predict value selections; neither branchless lowering nor constant-time execution is guaranteed (Rust 1.88+)
- [`opt-sample-profile`](../rules/opt-sample-profile.md) - Use stable Rust 1.100 `-Cprofile-sample-use` for measured sample-based PGO when the profiler and target match the build
