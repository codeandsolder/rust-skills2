# 9. Numeric & Arithmetic Safety (HIGH)

- [`num-overflow-explicit`](../rules/num-overflow-explicit.md) - Handle integer overflow explicitly: `checked_`/`saturating_`/`wrapping_`/`overflowing_`
- [`num-cast-try-from`](../rules/num-cast-try-from.md) - Avoid `as` for narrowing casts; use `From` for widening and `TryFrom` for narrowing
- [`num-float-compare`](../rules/num-float-compare.md) - Use approximate comparison when you mean numerical closeness; use exact equality for exact semantics and `total_cmp` for total ordering
- [`num-saturating-clamp`](../rules/num-saturating-clamp.md) - Bound values with `clamp` and saturating arithmetic
- [`num-nonzero`](../rules/num-nonzero.md) - Use `NonZero*` types to forbid zero and unlock the niche optimization
