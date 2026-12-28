# Rust Skills

![rules](https://img.shields.io/badge/rules-353-blue)
![categories](https://img.shields.io/badge/categories-26-blue)
![Rust](https://img.shields.io/badge/Rust-1.101%20%2F%202024%20edition-orange)
![license](https://img.shields.io/badge/license-MIT-green)

353 Rust rules your AI coding agent can use to write better code. Current for Rust 1.101 (2024 edition).

Works with Claude Code, Cursor, Windsurf, Copilot, Codex, Aider, Zed, Amp, Cline, and pretty much any other agent that supports skills.

## Why

Out of the box, coding agents write *average* Rust — they clone to dodge the borrow checker, `.unwrap()` everything, and reach for `Box<dyn Trait>` when `impl Trait` would do. These rules encode what expert Rust actually looks like: idiomatic, fast, and safe. Each rule is small and focused, so the agent pulls in only what's relevant to the code in front of it.

## Install

```bash
npx add-skill codeandsolder/rust-skills2
```

That's it. The CLI figures out which agents you have and installs the skill to the right place.

## Enforce it in CI

For AI-maintained Rust, normal builds, tests, Clippy and rustfmt share the fleet-approved dated nightly in the repository's native toolchain manifest. The repository also provides a strict nightly Rust gate. Import it as one GitHub Actions job:

```yaml
jobs:
  strict-rust:
    uses: codeandsolder/rust-skills2/.github/workflows/strict-rust.yml@<full-commit-sha> # main
```

It runs `rustfmt --check` plus the centrally maintained Clippy policy with warnings fatal, pedantic + nursery
enabled, and unsuppressible high-signal rules for unwrap/expect, explicit
panic placeholders, unsafe documentation, lock-across-await, unexpected cfgs,
and stale lint expectations. Checked-in generated Rust can opt into an exact-file
lint boundary via package metadata; the generated file still runs through strict
Clippy. See [docs/strict-ci.md](./docs/strict-ci.md) for the policy and
customization points.
For parallel implementation or lint-debt work, see [campaign coordination](./docs/lint-campaign.md).

The reusable gate also publishes a **mandatory dependency-consolidation check** and advisory RustSec and unused-dependency reports using the shared `cargo-deny`, `cargo-machete` and checksum-pinned prebuilt `cargo-anoint` scanners, without a second compilation pass. Set `dependency-quality: false` on redundant target-matrix legs to avoid duplicate scanning.

The blocking release-license check is separate from that informational report. It
rejects unavoidable GPL or AGPL licenses in the normal Cargo dependency graph
for the selected workspace packages, features, and target. Build, development
and proc-macro edges are excluded; SPDX alternatives such as `MIT OR GPL-2.0-only`
are evaluated as alternatives, not substring matches. LGPL and undeclared
licenses are reported for review; GPL exceptions are not implicitly approved.
This is a Rust dependency check, not a native binary, vendored-source, or
non-Rust license certification. It does not police the root project's own license.


Migrating a codebase? Start with [Rust 1.100 → 1.101](./references/stable-rust-1.101.md) for the current stable upgrade. Earlier guides: [1.99 → 1.100](./docs/migration-rust-1.99-to-1.100.md) and [1.88 → 1.99](./docs/migration-rust-1.88-to-1.99.md).

For nightly development, see the [nightly feature guide](./rules/proj-nightly-features.md) and [current lint review](./docs/nightly-lint-review.md).

## How to use it

After installing, just ask your agent:

```
/rust-skills review this function
```

```
/rust-skills is my error handling idiomatic?
```

```
/rust-skills check for memory issues
```

```
/rust-skills is this unsafe block sound?
```

The agent loads the relevant rules and applies them to your code.

## See it in action

Ask the agent to review a function like this:

```rust
// before
fn first_word(s: &String) -> String {
    s.clone().split_whitespace().next().unwrap().to_string()
}
```

With these rules loaded, it knows to take `&str` instead of `&String`, drop the
needless `clone()` and allocation, and return an `Option` instead of panicking:

```rust
// after — applies own-slice-over-vec, own-borrow-over-clone, anti-unwrap-abuse
fn first_word(s: &str) -> Option<&str> {
    s.split_whitespace().next()
}
```

## What's in here

353 rules split into 26 categories:

The [category index](./SKILL.md#rule-categories-by-priority) contains the authoritative category counts and links to the detailed summaries.

Each rule has:
- Why it matters
- A bad code example
- A good code example
- Links to related rules and sources

## How it works

The design is built for low token cost and easy auditing:

- **[`SKILL.md`](./SKILL.md)** maps tasks to categories. Each category links to a short index in [`references/`](./references) with summaries and links to the full rules.
- **[`rules/`](./rules)** holds one Markdown file per rule (`<prefix>-<name>.md`). The agent opens only the handful relevant to your code instead of loading the entire library — progressive disclosure keeps context small.
- **Prefixes** (`own-`, `err-`, `unsafe-`, `async-`, …) map directly to categories, so an agent reviewing async code can pull just `async-`, `conc-`, and `own-` rules.

`CLAUDE.md` and `AGENTS.md` are symlinks to `SKILL.md`, so the same content works across agent conventions.

## Manual install

Clone the entire skill, not only `SKILL.md`: its relative links require `references/` and `rules/` to be installed alongside it.

```bash
# Codex (project-local)
git clone https://github.com/codeandsolder/rust-skills2.git .codex/skills/rust-skills

# Claude Code (global; choose this instead for Claude)
git clone https://github.com/codeandsolder/rust-skills2.git ~/.claude/skills/rust-skills
```

For other agents, clone it into their skill/rule directory, or point the project's agent instructions at the cloned `SKILL.md`. Keep the full directory structure. Do not copy the entrypoint alone or replace unrelated project instructions.

## All rules

See [SKILL.md](./SKILL.md) for the category index, then open the linked category summaries and individual rules.

## Sources & attribution

These rules are an independent synthesis of official Rust guidance, well-known books, and patterns drawn from widely-used open-source crates. They are not affiliated with or endorsed by the Rust project or any crate author. The text and code examples are original summaries — no substantial content is copied from the sources below.

**Official Rust documentation**
- [The Rust Reference](https://doc.rust-lang.org/reference/)
- [Rust API Guidelines](https://rust-lang.github.io/api-guidelines/)
- [The Rustonomicon](https://doc.rust-lang.org/nomicon/) (unsafe code)
- [Rust 2024 Edition Guide](https://doc.rust-lang.org/edition-guide/rust-2024/)
- [The Cargo Book](https://doc.rust-lang.org/cargo/)
- [Standard library docs](https://doc.rust-lang.org/std/) and [release notes](https://doc.rust-lang.org/releases.html)

**Books & guides**
- [The Rust Performance Book](https://nnethercote.github.io/perf-book/) — Nicholas Nethercote
- [Rust Design Patterns](https://rust-unofficial.github.io/patterns/) — rust-unofficial
- [Rust Atomics and Locks](https://marabos.nl/atomics/) — Mara Bos
- [Effective Rust](https://effective-rust.com/) — David Drysdale

**Tooling**
- [Clippy lint documentation](https://rust-lang.github.io/rust-clippy/)
- [Miri](https://github.com/rust-lang/miri)

**Real-world codebases studied for idioms**
- ripgrep, tokio, serde, clap, polars, axum, cargo, hyper, bevy, rayon, and dtolnay's crates (thiserror, anyhow, syn)

This project is MIT-licensed. Referenced upstream materials remain under their own licenses — the official Rust documentation and API Guidelines are dual [MIT](https://github.com/rust-lang/rust/blob/master/LICENSE-MIT) / [Apache-2.0](https://github.com/rust-lang/rust/blob/master/LICENSE-APACHE).

## Contributing

PRs welcome. To add or change a rule:

1. Create `rules/<prefix>-<name>.md` using a `kebab-case` id with an existing category prefix (`own-`, `err-`, `mem-`, …).
2. Follow the format of existing rules: a `>` one-line summary, then `## Why It Matters`, `## Bad`, `## Good`, and `## See Also` (with links that resolve).
3. Make sure code examples compile on current stable Rust, or explicitly mark/document examples that are intentionally fragments, compile-fail cases, or require nightly.
4. Run `cargo run --locked --manifest-path checks/ci-tool/Cargo.toml -- . index` after changing rule summaries so `SKILL.md` stays in sync.

````markdown
# prefix-rule-name

> One-line imperative summary.

## Why It Matters

Two to four sentences.

## Bad

```rust
// the anti-pattern
```

## Good

```rust
// the recommended pattern
```

## See Also

- [other-rule](other-rule.md) - why it's related
````

## License

MIT
