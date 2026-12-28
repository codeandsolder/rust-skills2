## Recommended Cargo.toml Settings

There is no universally optimal Cargo profile. Start from Cargo's defaults and change settings only for a measured goal. `panic = "abort"` changes panic/unwinding semantics, stripping can reduce diagnostic and profiling information, and fat LTO plus `codegen-units = 1` can substantially increase build time.

A conservative starting point for performance-sensitive release builds is:

```toml
[profile.release]
opt-level = 3
```

Then benchmark the relevant tradeoff before adding settings such as `lto = "thin"`/`"fat"` or `codegen-units = 1`. Choose `panic = "abort"` only when abort-on-panic semantics are acceptable, and choose `strip` based on deployment, crash-reporting, and profiling requirements. Keep benchmark symbols when your profiler needs them.

Rust 1.101 supports `build.profile` and `install.profile` defaults in Cargo configuration, plus `trim-paths` in Cargo profiles. Select profiles explicitly for release contracts; test debuggers, profilers and coverage against any path sanitization. See the [stable release guide](stable-rust-1.101.md) for the migration.
