# 4. Unsafe Code (CRITICAL)

- [`unsafe-safety-comment`](../rules/unsafe-safety-comment.md) - Write a `// SAFETY:` comment above every `unsafe` block and a `# Safety` section in every `unsafe fn`.
- [`unsafe-minimize-scope`](../rules/unsafe-minimize-scope.md) - Keep unsafe operations local, but make the safe boundary enforce every precondition; small unsafe blocks alone do not establish soundness
- [`unsafe-miri-ci`](../rules/unsafe-miri-ci.md) - Exercise unsafe abstractions and their safe callers with Miri; combine dynamic checks with invariant review and native integration tests
- [`unsafe-maybeuninit`](../rules/unsafe-maybeuninit.md) - Use `MaybeUninit<T>` for uninitialized memory; never use `mem::uninitialized()` or `mem::zeroed()` for types with validity invariants.
- [`unsafe-extern-block`](../rules/unsafe-extern-block.md) - In Rust 2024, use `unsafe extern { }` blocks and mark an item `safe` only when every safe Rust caller can satisfy its contract.
- [`unsafe-send-sync-manual`](../rules/unsafe-send-sync-manual.md) - Justify manual `Send`/`Sync` from invariants enforced by the type and its dependencies, not from hoped-for caller behavior
- [`unsafe-no-mangle-unsafe`](../rules/unsafe-no-mangle-unsafe.md) - Make symbol identity, ABI and linker-section preconditions explicit when using unsafe attributes; use Edition 2024 attribute syntax
- [`unsafe-strict-provenance`](../rules/unsafe-strict-provenance.md) - Prefer strict provenance APIs (`ptr.addr()`, `ptr.map_addr()`, `ptr.with_addr()`) over integer-pointer round-tripping (`as usize` / `as *const T`); prefer raw borrow syntax (`&raw const x` / `&raw mut x`) over `addr_of!` / `addr_of_mut!`.
- [`unsafe-cell-access`](../rules/unsafe-cell-access.md) - Treat Rust 1.100 `UnsafeCell` accessors as explicit aliasing contracts, not as permission to manufacture simultaneous references
- [`unsafe-conjure-zst`](../rules/unsafe-conjure-zst.md) - Use Rust 1.100 `mem::conjure_zst` only when constructing an inhabited zero-sized value is proven sound
- [`unsafe-ffi-boundary`](../rules/unsafe-ffi-boundary.md) - Keep foreign ABI conversion and ownership contracts at a narrow adapter boundary; expose normal Rust domain types behind it
- [`unsafe-untrusted-safe-code`](../rules/unsafe-untrusted-safe-code.md) - Never make memory safety depend on the correctness of a safe trait implementation, callback, or other caller-controlled safe behavior
- [`unsafe-unwind-safety`](../rules/unsafe-unwind-safety.md) - Preserve memory safety and ownership invariants at every unwind, early return, cancellation and safe-leak boundary
