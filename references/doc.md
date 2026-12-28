# 21. Documentation (MEDIUM)

- [`doc-all-public`](../rules/doc-all-public.md) - Document the public API with rustdoc comments
- [`doc-module-inner`](../rules/doc-module-inner.md) - Use inner doc comments (`//!`) to document a crate or module as a whole
- [`doc-examples-section`](../rules/doc-examples-section.md) - Add focused `# Examples` sections when an example materially clarifies how to use the API
- [`doc-errors-section`](../rules/doc-errors-section.md) - Document meaningful failure conditions in a `# Errors` section
- [`doc-panics-section`](../rules/doc-panics-section.md) - Include `# Panics` section for functions that can panic
- [`doc-safety-section`](../rules/doc-safety-section.md) - Document caller obligations with `# Safety`; justify local unsafe operations with `// SAFETY:` proofs
- [`doc-question-mark`](../rules/doc-question-mark.md) - Give doctests a `Result`-returning context when demonstrating fallible operations; do not hide setup failure with unwrap/expect
- [`doc-hidden-setup`](../rules/doc-hidden-setup.md) - Hide incidental doctest setup with `# ` while leaving the behavior users need to understand visible
- [`doc-intra-links`](../rules/doc-intra-links.md) - Use intra-doc links for important relationships that rustdoc should resolve and validate
- [`doc-link-types`](../rules/doc-link-types.md) - Cross-link related public types and operations when the links help readers navigate the API
- [`doc-cargo-metadata`](../rules/doc-cargo-metadata.md) - Fill `Cargo.toml` metadata for published crates
- [`doc-crate-readme`](../rules/doc-crate-readme.md) - Unify the README and crate root docs with `#![doc = include_str!("../README.md")]`
- [`doc-cfg-patterns`](../rules/doc-cfg-patterns.md) - Use real `#[cfg(...)]` attributes for availability; when nightly rustdoc's `doc_cfg` is enabled, let `doc(auto_cfg)` surface those conditions and use `doc(cfg)` only when you need to override the displayed condition
- [`doc-hidden-public`](../rules/doc-hidden-public.md) - Use `#[doc(hidden)]` only when a public item must remain callable but should be omitted from normal generated documentation
- [`doc-include-str`](../rules/doc-include-str.md) - Use `#[doc = include_str!("...")]` when an external text file is intentionally part of an item's generated documentation
- [`doc-test-edition-2024`](../rules/doc-test-edition-2024.md) - Account for Edition 2024 rustdoc doctest merging, `standalone_crate`, and source-relative nested includes
- [`doc-current-contract`](../rules/doc-current-contract.md) - Document current observable behavior, prerequisites, invariants, and non-obvious reasons; keep obsolete implementation history out of authoritative guidance
