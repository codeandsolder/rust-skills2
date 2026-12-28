---
name: rust-skills
description: >
  Comprehensive Rust coding guidelines with 353 rules across 26 categories.
  Use when writing, reviewing, or refactoring Rust code. Covers ownership,
  error handling, async patterns, concurrency, unsafe code, API design, memory
  optimization, performance, numeric safety, conversions, serde, pattern
  matching, macros, closures, observability, testing, and common anti-patterns.
  Modernized for Rust 1.101 (2024 edition).
license: MIT
metadata:
  author: leonardomso
  version: "2.2.0"
  sources:
    - Rust API Guidelines
    - Rust Performance Book
    - Rust 2024 Edition Guide
    - The Rustonomicon
    - ripgrep, tokio, serde, polars, axum, cargo codebases
    - This Week in Rust 2024-2026
    - blog.rust-lang.org release posts 1.85-1.101
---

# Rust Best Practices

Comprehensive guide for writing high-quality, idiomatic, and highly optimized Rust code. Contains 353 rules across 26 categories, prioritized by impact to guide LLMs in code generation and refactoring. Current for Rust 1.101 (2024 edition).

## How to Use

For current stable releases, read [Rust 1.101 migration and API guidance](references/stable-rust-1.101.md). For maintained nightly projects, consult [nightly feature guidance](rules/proj-nightly-features.md) and use the exact fleet-approved pin, not the floating nightly channel.

Choose relevant prefixes by task. Follow their links in the priority table to read only the category summaries you need. Open the linked rule files before applying advice because summaries omit conditions and tradeoffs.

1. **Establish the contract.** Read repository instructions, manifests, toolchain pins, CI, and the affected callers/tests. Identify input limits, error semantics, supported targets/features, and any actual compatibility requirements. Do not invent a compatibility obligation or raise an MSRV accidentally.
2. **Trace behavior before style.** Follow affected data and ownership across boundaries. Check empty, boundary, malformed, overflow, partial-I/O, cancellation, shutdown, and concurrent paths where relevant. For unsafe code, state the safety invariant and check every safe entry point that can invalidate it.
3. **Choose applicable rules.** Read the categories below plus cross-cutting error, numeric, testing, and unsafe rules as needed. Treat priority as review order, not permission to ignore lower-priority correctness issues. Apply conditional advice only when its preconditions hold; do not box, clone, add locks, or generalize APIs just to match an example.
4. **Make the change and prove the behavior.** Add focused regression tests for concrete failure modes. Run the repository's format, lint, and test commands under its configured compiler/cache setup. Check relevant feature/target combinations; an all-features pass does not prove no-default-features or mutually exclusive configurations. Measure representative workloads before claiming a performance improvement.
5. **Report evidence and limits.** Give actionable findings with location, triggering conditions, and consequence. Distinguish fixed defects, measured improvements, and unverified hypotheses. Report which checks actually ran and any blocked checks; compiling examples or passing Clippy does not establish runtime correctness or unsafe-code soundness.

### Rule Application by Task

| Task | Primary Categories |
|------|-------------------|
| New function | `own-`, `err-`, `name-`, `pat-` |
| New struct/API | `api-`, `type-`, `conv-`, `doc-` |
| Async code | `async-`, `own-` |
| Concurrency / parallelism | `conc-`, `async-`, `own-` |
| Unsafe code | `unsafe-`, `type-`, `test-` |
| Error handling | `err-`, `api-`, `pat-` |
| Type conversions | `conv-`, `api-` |
| Serialization (serde) | `serde-`, `type-`, `api-` |
| Numeric / arithmetic | `num-`, `type-` |
| Macros / code generation | `macro-`, `anti-` |
| Closures / callbacks | `closure-`, `type-` |
| Logging / observability | `obs-`, `err-` |
| Memory optimization | `mem-`, `own-`, `perf-` |
| Performance tuning | `opt-`, `mem-`, `perf-` |
| Code review | `anti-`, `lint-` |

---

## Rule Categories by Priority

| Priority | Category | Impact | Prefix | Rules |
|----------|----------|--------|--------|-------|
| 1 | Ownership & Borrowing | CRITICAL | [`own-`](references/own.md) | 16 |
| 2 | Error Handling | CRITICAL | [`err-`](references/err.md) | 17 |
| 3 | Memory Optimization | CRITICAL | [`mem-`](references/mem.md) | 25 |
| 4 | Unsafe Code | CRITICAL | [`unsafe-`](references/unsafe.md) | 13 |
| 5 | API Design | HIGH | [`api-`](references/api.md) | 21 |
| 6 | Async/Await | HIGH | [`async-`](references/async.md) | 23 |
| 7 | Concurrency | HIGH | [`conc-`](references/conc.md) | 4 |
| 8 | Compiler Optimization | HIGH | [`opt-`](references/opt.md) | 15 |
| 9 | Numeric & Arithmetic Safety | HIGH | [`num-`](references/num.md) | 5 |
| 10 | Type Safety | MEDIUM | [`type-`](references/type.md) | 17 |
| 11 | Trait & Generics Design | MEDIUM | [`trait-`](references/trait.md) | 7 |
| 12 | Conversions | MEDIUM | [`conv-`](references/conv.md) | 3 |
| 13 | Const & Compile-Time | MEDIUM | [`const-`](references/const.md) | 4 |
| 14 | Serde | MEDIUM | [`serde-`](references/serde.md) | 8 |
| 15 | Pattern Matching | MEDIUM | [`pat-`](references/pat.md) | 5 |
| 16 | Macros | MEDIUM | [`macro-`](references/macro.md) | 8 |
| 17 | Closures | MEDIUM | [`closure-`](references/closure.md) | 6 |
| 18 | Collections | MEDIUM | [`coll-`](references/coll.md) | 6 |
| 19 | Naming Conventions | MEDIUM | [`name-`](references/name.md) | 18 |
| 20 | Testing | MEDIUM | [`test-`](references/test.md) | 23 |
| 21 | Documentation | MEDIUM | [`doc-`](references/doc.md) | 17 |
| 22 | Observability | MEDIUM | [`obs-`](references/obs.md) | 8 |
| 23 | Performance Patterns | MEDIUM | [`perf-`](references/perf.md) | 19 |
| 24 | Project Structure | LOW | [`proj-`](references/proj.md) | 24 |
| 25 | Clippy & Linting | LOW | [`lint-`](references/lint.md) | 20 |
| 26 | Anti-patterns | REFERENCE | [`anti-`](references/anti.md) | 21 |

<!-- end categories -->

For manifest changes, consult [Cargo settings](references/cargo.md). See [sources and attribution](references/sources.md) for provenance.
