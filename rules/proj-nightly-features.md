# proj-nightly-features

> Use the fleet-approved dated nightly for maintained projects; track feature gates and remove them when the required API stabilizes

## Why It Matters

Nightly can eliminate substantial bespoke code (portable SIMD, typed const computation, local try contexts, specialized low-level APIs). It is not a compatibility layer: unstable semantics, standard-library APIs, and compiler diagnostics can change between builds. Use the same centrally approved compiler for development, production builds, tests and Clippy. A separate stable lane is justified only by a real downstream compatibility contract; a future stabilization recorded in nightly source is not available on an older stable release.

## Current feature guide

Curated against the previously tested Rust 1.102.0-nightly (bdf712ee87, 2026-11-21); language feature inventory refreshed from Rust 1.103.0-nightly (9431e4e32, 2026-12-23; nightly-2026-12-24). Stable baseline: Rust 1.101.0. The dated compiler selected by the repository remains authoritative; this source inventory is not qualification of a new pin.

| Feature gate | When to consider it | Important constraint |
|---|---|---|
| `portable_simd` | Cross-ISA vector kernels | Explicit arithmetic, mask, tail and FP semantics; see [opt-simd-portable](opt-simd-portable.md) |
| `try_blocks` | Expression-local propagation | Homogeneous try context; distinct from heterogeneous try-block experiment |
| `try_trait_v2` | A custom propagation abstraction | Preserve the residual's meaning; ordinary `?` needs no feature gate |
| `likely_unlikely` | Measured branch probabilities | These are hints, not guarantees; stable `cold_path()` is often sufficient |
| `iter_collect_into` | Append an iterator into an existing collection | Does not clear the destination; `Extend::extend` is stable |
| `array_try_from_fn`, `array_try_map` | Fallible fixed-size initialization/transformation | Distinguish early error from partial initialization |
| `generic_const_exprs`, `generic_const_items`, `gca_min_const_items`, `gca_adts`, `function_arg_const_generics` | Generic compile-time computation and richer const parameters | Several overlapping incomplete experiments; do not assume interchangeability or soundness of arbitrary expressions |
| `const_trait_impl` and individual const library gates | Generic compile-time trait calls | Both trait and called operations must support const evaluation |
| `default_field_values`, `type_changing_struct_update` | Less construction boilerplate | Respect invariants and visibility; do not confuse with stable const-generic defaults |
| `return_type_notation`, `async_fn_in_dyn_trait` | Async trait bounds or dynamic dispatch | Experimental, distinct from stable async methods in traits |
| `gen_blocks`, `coroutines` | Lazy generators or suspension-based state machines | Distinct features and contracts; prefer explicit iterators when already simple |
| `must_not_suspend`, `strict_provenance_lints` | Additional compiler diagnostics | Opt-in and scope-specific; the latter unlocks the implicit provenance casts lint; explicitly select the severity |
| `explicit_tail_calls` | Deliberate tail-call control flow | Restricted calling/return conventions; no automatic TCO promise |


## Newly visible library features worth evaluating

These gates appear in the nightly library source but not the 1.100 source inventory. Consult the exact API and tracking issue before adoption.

| Gate / API | Use and boundary |
|---|---|
| `rename_noreplace` ([#161427](https://github.com/rust-lang/rust/issues/161427)) | `std::fs::rename_noreplace` does not overwrite an existing destination; fallback may link then unlink, so do not promise atomic rename on every filesystem; handle AlreadyExists / Unsupported |
| `get_set_bit` ([#147702](https://github.com/rust-lang/rust/issues/147702)) | Integer `bit` / `set_bit`; the latter returns a new integer; validate or prove index bounds |
| `maybe_uninit_from_ref` ([#165213](https://github.com/rust-lang/rust/issues/165213)) | `MaybeUninit::from_ref` borrows initialized storage without a handwritten reinterpretation |
| `mpsc_channel_len` ([#165247](https://github.com/rust-lang/rust/issues/165247)) | Channel length/emptiness for monitoring; a concurrent snapshot is not a synchronization or admission-control guarantee |
| `float_mul_add_relaxed` ([#151770](https://github.com/rust-lang/rust/issues/151770)) | Allows fused or separate multiply/add; unsuitable when exact rounding or reproducibility is required |
| `fd_view` ([#160402](https://github.com/rust-lang/rust/issues/160402)) | Convert a borrowed descriptor or handle into a supported file-like reference via `to_view`; no ownership transfer, not arbitrary descriptor type validation |
| `discriminant_ord` ([#165438](https://github.com/rust-lang/rust/issues/165438)) | Order enum discriminants; the ordering is not a stable serialization protocol |
| `byte_str`, `byte_str_to_string` | Byte-oriented string APIs; renamed from the `bstr` family, so recheck feature flags and conversions rather than assuming source compatibility |
| `vec_repeat` ([#164215](https://github.com/rust-lang/rust/issues/164215)) | Repeated vector elements including allocator-aware construction; compare with stable `vec![value; n]` |

## Executable library API contracts

Use the actual public APIs, not signatures inferred from feature names.
The fallible array APIs preserve the callback's try context.

<!-- rust-check: nightly(array_try_from_fn,array_try_map); reason=fallible array construction and mapping -->
```rust
#![feature(array_try_from_fn, array_try_map)]

fn main() {
    let values: Option<[usize; 3]> = std::array::try_from_fn(|i| Some(i * 2));
    assert_eq!(values, Some([0, 2, 4]));

    let mut calls = 0;
    let parsed: Result<[u8; 3], _> = ["1", "bad", "3"].try_map(|s| {
        calls += 1;
        s.parse::<u8>()
    });
    assert!(parsed.is_err());
    assert_eq!(calls, 2);
}
```

<!-- rust-check: nightly(get_set_bit,maybe_uninit_from_ref,mpsc_channel_len,float_mul_add_relaxed,discriminant_ord,vec_repeat,byte_str,byte_str_to_string); reason=verify reviewed new library features -->
```rust
#![feature(get_set_bit, maybe_uninit_from_ref, mpsc_channel_len,
    float_mul_add_relaxed, discriminant_ord, vec_repeat, byte_str,
    byte_str_to_string)]

use std::{alloc::System, byte_str::ByteString, mem::{self, MaybeUninit},
    sync::mpsc};

fn main() {
    assert!(0_u8.set_bit(3, true).bit(3));
    assert_eq!(0_u8.set_bit(3, true), 8);

    let value = 42_u32;
    let storage: &MaybeUninit<u32> = MaybeUninit::from_ref(&value);
    assert_eq!(storage.as_ptr(), &raw const value);

    let (tx, rx) = mpsc::channel::<u8>();
    assert!(rx.is_empty());
    assert!(tx.send(7).is_ok());
    assert_eq!(rx.len(), 1);
    assert_eq!(rx.recv(), Ok(7));

    let (a, b, c) = (0.1_f64, 0.1_f64, -0.01_f64);
    let relaxed = a.mul_add_relaxed(b, c);
    assert!(relaxed == a.mul_add(b, c) || relaxed == a * b + c);

    enum Choice { First(u8), Second }
    let first = Choice::First(1);
    let another = Choice::First(2);
    assert!(mem::discriminant(&first).ord() == mem::discriminant(&another).ord());
    assert!(mem::discriminant(&first).ord() != mem::discriminant(&Choice::Second).ord());

    assert_eq!(Vec::repeat(7, 3), [7; 3]);
    assert_eq!(Vec::repeat_in(7, 3, System).as_slice(), &[7; 3]);
    assert_eq!(ByteString(b"hello".to_vec()).to_string().ok().as_deref(), Some("hello"));
    assert!(ByteString(vec![0xff]).to_string().is_err());
}
```

File operations and descriptor views depend on platform and filesystem.
Verify their signatures without moving any external file.

<!-- rust-check: nightly(rename_noreplace,fd_view); reason=compile-only filesystem and Unix descriptor contracts -->
```rust,no_run
#![feature(rename_noreplace, fd_view)]

use std::{fs, io, path::Path};

fn move_without_overwrite(from: &Path, to: &Path) -> io::Result<()> {
    fs::rename_noreplace(from, to)
}

#[cfg(unix)]
fn descriptor_metadata(fd: std::os::fd::BorrowedFd<'_>) -> io::Result<fs::Metadata> {
    fd.to_view::<fs::File>().metadata()
}

fn main() {}
```

## Stable 1.101 and remaining feature gates

See [the stable 1.101 guide](../references/stable-rust-1.101.md) for the release's official API changes. Compare actual stable library attributes, not just anticipated stabilization in nightly source; do not raise a project's compiler baseline merely to silence a diagnostic.

- `Result::into_ok` / `into_err` (`unwrap_infallible`): the reviewed nightly has ungated extraction, but the 1.101.0 tagged core source still marks this experimental. On a stable compiler lacking these methods, use exhaustive destructuring of `Result<T, !>` / `Result<!, E>`, not a panicking unwrap.
- `Vec::try_remove`: checked removal without an indexing panic.
- `Arc::is_unique` / `Rc::is_unique` remain nightly-gated in the reviewed compiler; retain `#![feature(arc_is_unique)]`. The current stable Arc documentation still marks it experimental. The result is not a general proof of uniqueness when concurrent clones or downgrades can occur; prefer `get_mut` for safe exclusive access.
- `[T]::split_once` / `rsplit_once`: split at the first/last matching element.
- Unsigned integer funnel shifts: prefer the native operations when two-word shift semantics match. Counts must be below the bit width for predictable behavior (overflow-checked builds panic on larger counts); unchecked variants require that bound for safety.
- `#[optimize(...)]` (`optimize_attribute`): the language feature is accepted for 1.101 and already ungated on this nightly; verify supported arguments and optimization behavior.
- Stable 1.101 also includes `SyncView`, CStr display, debug-builder closure helpers, pointer checked-alignment and slice casts, String character iteration, and const collection length APIs. Verify individual API versions rather than assuming every gate with a similar name was stabilized.

The following operations compile on the promoted nightly. The uniqueness
checks still require an explicit library feature gate.

<!-- rust-check: nightly; reason=1.101 API contracts plus the still unstable arc_is_unique gate -->
```rust
#![feature(arc_is_unique)]
use std::{rc::Rc, sync::Arc};

#[optimize(size)]
fn shifted(left: u8, right: u8) -> u8 {
    left.funnel_shl(right, 4)
}

fn main() {
    let good: Result<u8, !> = Ok(7);
    let bad: Result<!, u8> = Err(9);
    assert_eq!(good.into_ok(), 7);
    assert_eq!(bad.into_err(), 9);

    let mut values = vec![1, 2, 3];
    assert_eq!(values.try_remove(1), Some(2));
    assert_eq!(values.try_remove(9), None);
    assert_eq!([1, 2, 3].split_once(|&n| n == 2), Some((&[1][..], &[3][..])));

    let arc = Arc::new(1);
    let rc = Rc::new(1);
    assert!(Arc::is_unique(&arc));
    assert!(Rc::is_unique(&rc));
    let weak = Arc::downgrade(&arc);
    assert!(!Arc::is_unique(&arc));
    drop(weak);
    assert!(Arc::is_unique(&arc));
    assert_eq!(shifted(0x12, 0x34), 0x23);
}
```

## December nightly language-gate changes

The exact 9431e4e32 compiler source adds three gate names versus the November 21 inventory: `asm_nonnull_inputs` ([#166132](https://github.com/rust-lang/rust/issues/166132)) for thin NonNull operands in inline assembly, `lint_c_buffer_length` ([#162563](https://github.com/rust-lang/rust/issues/162563)) for pointer/length diagnostic annotations, and the internal `cfg_c_types`. These are not blanket replacements for existing code. Assembly still requires the actual operand, target ABI, register, memory and side-effect contracts; annotations do not prove pointer validity. Internal gates are not project APIs.

## Toolchain and verification

- Pin the centrally approved dated nightly in `rust-toolchain.toml` for maintained projects, even when they do not yet use unstable features. Install the needed targets/components and validate on that exact compiler in CI.
- Enable only the gates the code requires. Do not use `RUSTC_BOOTSTRAP` to pretend a stable toolchain supports them.
- Check new, accepted and removed compiler features at the exact rustc commit; inspect library stability attributes and the actual rustdoc method signature. Gate names in a historical example are not proof of current availability.
- Distinguish examples requiring unstable gates from ordinary examples, but compile and exercise both on the same approved nightly. Promote a replacement only after 72 elapsed hours and successful cohort tests; retain the old pin on failure. Do not use upstream issue labels as a substitute for testing.
- Review the [Unstable Book](https://doc.rust-lang.org/nightly/unstable-book/) and [nightly standard library](https://doc.rust-lang.org/nightly/std/) and their linked tracking issues; internal features are not general-purpose public APIs.

## See Also

- [proj-msrv-declare](proj-msrv-declare.md) — distinguish project baseline and compiler choice
- [const-generics](const-generics.md) — stable const generics
- [err-try-block-experimental](err-try-block-experimental.md) — local try contexts
- [opt-simd-portable](opt-simd-portable.md) — vectorization
- [unsafe-miri-ci](unsafe-miri-ci.md) — nightly Miri for unsafe code
