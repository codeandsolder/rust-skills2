# 2. Error Handling (CRITICAL)

- [`err-thiserror-lib`](../rules/err-thiserror-lib.md) - Use `thiserror` to derive typed library errors when it removes boilerplate without hiding the API
- [`err-anyhow-app`](../rules/err-anyhow-app.md) - Use `anyhow` at application boundaries when callers need context and reporting more than a stable typed error API
- [`err-result-over-panic`](../rules/err-result-over-panic.md) - Use `Result<T, E>` for fallible operations; encode invariants explicitly and keep deliberate termination at the application boundary
- [`err-context-chain`](../rules/err-context-chain.md) - Add context at abstraction boundaries so an error says what operation failed as well as why
- [`err-no-unwrap-prod`](../rules/err-no-unwrap-prod.md) - Avoid `unwrap()` and `expect()`; preserve failures explicitly and encode invariants in types
- [`err-expect-bugs-only`](../rules/err-expect-bugs-only.md) - Avoid `expect()` even for invariants; encode the invariant, propagate failure, or terminate deliberately at the process boundary
- [`err-question-mark`](../rules/err-question-mark.md) - Use `?` when a fallible operation should short-circuit through the surrounding error context
- [`err-from-impl`](../rules/err-from-impl.md) - Implement specific `From<SourceError>` conversions when the conversion is unconditional, unambiguous, and preserves the information callers need
- [`err-source-chain`](../rules/err-source-chain.md) - Preserve underlying causes in the error source chain
- [`err-lowercase-msg`](../rules/err-lowercase-msg.md) - Keep `Error` display messages concise, usually lowercase, and usually without trailing punctuation so they compose cleanly
- [`err-doc-errors`](../rules/err-doc-errors.md) - Document meaningful `Err` conditions in a `# Errors` section
- [`err-custom-type`](../rules/err-custom-type.md) - Define domain error types when callers benefit from knowing what failed
- [`err-clippy-unwrap-types`](../rules/err-clippy-unwrap-types.md) - Do not use Clippy's `allow-unwrap-types` to punch type-wide holes in a strict no-unwrap/no-expect policy
- [`err-diagnostic-do-not-recommend`](../rules/err-diagnostic-do-not-recommend.md) - Use `#[diagnostic::do_not_recommend]` on trait impls whose appearance in diagnostics would mislead users
- [`err-expect-not-allow`](../rules/err-expect-not-allow.md) - Use narrow, reasoned `#[expect(...)]` for deliberate suppressible-lint exceptions; handwritten `#[allow(...)]`, Cargo lint levels set to `allow`, and `-A` / `--allow` compiler flags are prohibited by the strict policy
- [`err-no-std-error`](../rules/err-no-std-error.md) - Use `core::error::Error` for genuine `no_std` error types; current `thiserror` supports this on Rust 1.81+
- [`err-try-block-experimental`](../rules/err-try-block-experimental.md) - `try {}` blocks remain nightly-only; prefer stable `Result`/`Option` contexts unless the scoped expression is worth the nightly dependency
