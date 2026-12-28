# 10. Type Safety (MEDIUM)

- [`type-newtype-ids`](../rules/type-newtype-ids.md) - Wrap semantically distinct IDs in distinct types, and encode additional invariants such as non-zero values at construction
- [`type-newtype-validated`](../rules/type-newtype-validated.md) - Put durable domain invariants behind checked constructors so downstream code can rely on the type instead of re-validating primitives
- [`type-enum-states`](../rules/type-enum-states.md) - Use enums when a value is in exactly one of several mutually exclusive states
- [`type-option-nullable`](../rules/type-option-nullable.md) - Use `Option<T>` when absence is an ordinary state; use `Result<T, E>` when callers need failure information
- [`type-result-fallible`](../rules/type-result-fallible.md) - Use `Result<T, E>` when an operation can fail with useful error information
- [`type-phantom-marker`](../rules/type-phantom-marker.md) - Use PhantomData to express actual ownership, borrowing, variance and auto-trait relationships without storing a value; use PhantomPinned for deliberate pinning invariants
- [`type-never-diverge`](../rules/type-never-diverge.md) - Use `!` as the return type of functions that never return normally
- [`type-generic-bounds`](../rules/type-generic-bounds.md) - Put each trait bound on the API surface that actually requires it
- [`type-no-stringly`](../rules/type-no-stringly.md) - Replace durable stringly-typed states and identifiers with enums or domain types, while keeping text parsing at system boundaries
- [`type-repr-transparent`](../rules/type-repr-transparent.md) - Use `#[repr(transparent)]` when a wrapper intentionally needs the wrapped field's layout and ABI
- [`type-deref-coercion`](../rules/type-deref-coercion.md) - Implement `Deref`/`DerefMut` only for smart-pointer and transparent wrapper types
- [`type-display-vs-debug`](../rules/type-display-vs-debug.md) - Use `Display` for user-facing output and `Debug` for diagnostics; never swap them
- [`type-numeric-fmt`](../rules/type-numeric-fmt.md) - Implement `LowerHex`, `UpperHex`, `Octal`, and `Binary` for numeric newtypes
- [`type-derive-more-boilerplate`](../rules/type-derive-more-boilerplate.md) - Use `derive_more` to remove mechanical trait boilerplate when the generated trait semantics are actually part of your API
- [`type-nonzero-intrinsics`](../rules/type-nonzero-intrinsics.md) - Use `NonZero<T>` when zero is invalid, and use only operations whose result semantics preserve that invariant
- [`type-nutype-validated`](../rules/type-nutype-validated.md) - Use validated newtypes to make invalid states unrepresentable; `nutype` is useful when generated constructors and invariant-preserving trait impls justify a proc macro
- [`type-named-fields`](../rules/type-named-fields.md) - Name domain-record fields and distinct semantic values; use tuples for small local structural groupings or genuine newtypes
