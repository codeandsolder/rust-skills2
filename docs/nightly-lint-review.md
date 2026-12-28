# Nightly lint review — 2026-11-22 baseline

**2026-12-28 update:** stable Rust 1.101 now includes the `let_underscore_drop_guard` diagnostic, new ABI and cfg-expression checks, and compatibility warnings for unstable intrinsic imports, `#[no_link]`, and unsafe panic handlers. See the [1.101 release notes](https://doc.rust-lang.org/releases.html#version-11010-2026-12-24). The following measured inventory is historical. A source comparison of the generated Clippy declaration list at November 21 (bdf712ee87), December 23 (9431e4e32), and stable 1.101.0 found identical November/December declaration inventories. Relative to stable 1.101, the December nightly adds `undocumented_may_panic_call` (pedantic), replaces `large_stack_frames` with `large_unopt_stack_frames` (suspicious), and relocates six literal-related lint declarations without renaming them. The rustc builtin declaration file also changes `repr_c_enums_larger_than_int` from warn to deny; inspect the full driver inventory for removed/moved declarations. The existing strict gate already covers suspicious and pedantic and denies warnings. The declaration-list comparison is not a compiled lint-group inventory; review exact `rustc -W help` and `clippy-driver -W help` before changing strict-policy membership.

Sources: [stable Clippy declaration list](https://github.com/rust-lang/rust/blob/1.101.0/src/tools/clippy/clippy_lints/src/declared_lints.rs), [December nightly declaration list](https://github.com/rust-lang/rust/blob/9431e4e32/src/tools/clippy/clippy_lints/src/declared_lints.rs), [nightly compiler lint definitions](https://github.com/rust-lang/rust/blob/9431e4e32/compiler/rustc_lint_defs/src/builtin.rs).

Compared installed rustc/Clippy 1.100.0 (0ef1bc3860, 2026-11-09) with
1.102.0-nightly (bdf712ee87, 2026-11-21) on x86_64 Linux. This is a toolchain
delta, not a claim that each lint was first merged on November 21.

Reproduce using `rustup run 1.100.0 clippy-driver -W help` and
`rustup run nightly clippy-driver -W help`; compare individual lint rows
and group membership separately. For rustc use `rustc +1.100.0 -W help`
and `rustc +nightly -W help`. See [Clippy's index](https://clippy.rust-lang.org/master/)
and [rustc lint documentation](https://doc.rust-lang.org/nightly/rustc/lints/listing/).

## Compiler additions

| Lint | Default | Policy |
|---|---|---|
| `let_underscore_drop_guard` | deny | Already fatal; detects immediate guard destruction |
| `no_link_attributes` | deny | Already fatal |
| `unstable_imports` | deny | Already fatal |
| `partial_stack_protector` | warn | Already fatal |
| `unevaluated_default_field_value` | warn | Already fatal |
| `unmarked_unchecked_type_aliases` | allow | Consider individually for type-alias experiments; not a blanket fleet policy |

## Clippy delta

| Lint | Current group | Policy |
|---|---|---|
| `bufreader_stdin` | pedantic | Already enabled |
| `deprecated_attributes_without_since` | pedantic | Already enabled |
| `ifs_as_logical_ops` | pedantic | Already enabled |
| `undocumented_may_panic_call` | pedantic | Already enabled; inspect false positives before making unsuppressible |
| `large_unopt_stack_frames` | suspicious | Already enabled; replaces former allow-level `large_stack_frames` |
| `new_instead_of_clear` | perf | Already enabled |
| `unnecessary_box_pin` | perf | Already enabled |
| `try_from_instead_of_from_str` | style | Already enabled |
| `unnecessary_as_slice` | complexity | Already enabled |
| `deprecated_attributes_without_note` | restriction | Explicitly denied; requires intentional deprecation guidance |
| `must_use_without_reason` | restriction | Explicitly denied; diagnoses bare function attributes on this nightly, not the tested struct and trait attributes |

The description of `extend_with_drain` also broadens from vectors to collections.

The strict gate denies warnings, correctness, suspicious, perf, style,
complexity, pedantic and nursery. The default relaxed-test mode has a separate
policy. In handwritten production source, correctness/suspicious/perf are
unsuppressible except explicitly documented exceptions. Pedantic/nursery
(including `use_self`) are fatal but permit narrow reasoned expectations.
Both new restriction lints are explicitly denied (including relaxed tests)
and non-suppressible in handwritten source. Existing generated-code
boundaries still apply. Both restriction lints check the supported attribute forms, not the semantic quality of a supplied string. Direct probes found the must-use restriction does not diagnose bare struct or trait attributes and the deprecation-note restriction accepts an empty note. The API rules require meaningful messages regardless. Do not enable the entire restriction group.

For current unstable feature guidance see
[proj-nightly-features](../rules/proj-nightly-features.md).
