# 19. Naming Conventions (MEDIUM)

- [`name-types-camel`](../rules/name-types-camel.md) - Use `UpperCamelCase` for structs, enums, traits, type aliases, and other type-level names
- [`name-variants-camel`](../rules/name-variants-camel.md) - Use `UpperCamelCase` for enum variants
- [`name-funcs-snake`](../rules/name-funcs-snake.md) - Use `snake_case` for functions, methods, variables, and modules
- [`name-consts-screaming`](../rules/name-consts-screaming.md) - Use `SCREAMING_SNAKE_CASE` for constants and statics
- [`name-lifetime-short`](../rules/name-lifetime-short.md) - Keep lifetime parameter names short and lowercase; use `'a` by default and descriptive names such as `'src` when they add real meaning
- [`name-type-param-single`](../rules/name-type-param-single.md) - Use concise `UpperCamelCase` type-parameter names—often `T`, `E`, `K`, `V`, but descriptive names are appropriate when they improve clarity
- [`name-as-free`](../rules/name-as-free.md) - Use `as_` for free borrowed conversions
- [`name-to-expensive`](../rules/name-to-expensive.md) - Use `to_` for ad-hoc conversions that do nontrivial work without consuming a non-Copy receiver
- [`name-into-ownership`](../rules/name-into-ownership.md) - Use `into_` for ad-hoc conversions that consume an owned value and produce another owned representation
- [`name-no-get-prefix`](../rules/name-no-get-prefix.md) - Omit `get_` for ordinary named getters; reserve `get` for APIs where “get the one obvious value” or validated/indexed access is the established operation
- [`name-is-has-bool`](../rules/name-is-has-bool.md) - Name boolean methods as clear predicates; use `is_`, `has_`, `can_`, and similar prefixes when they match the question being answered
- [`name-iter-convention`](../rules/name-iter-convention.md) - For collection-wide traversal, use the conventional `iter`, `iter_mut`, and `IntoIterator` ownership shapes
- [`name-iter-method`](../rules/name-iter-method.md) - Implement `IntoIterator` delegation for `for` loop support
- [`name-iter-type-match`](../rules/name-iter-type-match.md) - Name public iterator types after the methods or functions that produce them
- [`name-acronym-word`](../rules/name-acronym-word.md) - In `UpperCamelCase`, treat acronyms as ordinary words: `HttpServer`, `Uuid`, `TcpStream`
- [`name-crate-no-rs`](../rules/name-crate-no-rs.md) - Avoid `-rs`, `-rust`, `rust-`, and similar language-only affixes in crate/package names
- [`name-feature`](../rules/name-feature.md) - Name Cargo features without placeholder words like `abc`, `use-abc`, or `with-abc`
- [`name-word-order`](../rules/name-word-order.md) - Keep compound names in a consistent, idiomatic word order
