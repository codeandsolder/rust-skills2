# 22. Observability (MEDIUM)

- [`obs-tracing-over-log`](../rules/obs-tracing-over-log.md) - Use `tracing` for structured, span-aware diagnostics instead of `println!` or bare `log`
- [`obs-library-facade`](../rules/obs-library-facade.md) - Reusable libraries should emit observability data without surprising callers by installing process-global logging or tracing state
- [`obs-structured-fields`](../rules/obs-structured-fields.md) - Record structured key-value fields, not values interpolated into the message string
- [`obs-instrument-spans`](../rules/obs-instrument-spans.md) - Use `#[tracing::instrument]` and spans to attach context to async tasks and requests
- [`obs-levels-filter`](../rules/obs-levels-filter.md) - Use log levels meaningfully and filter with `EnvFilter` / `RUST_LOG`
- [`obs-error-chain`](../rules/obs-error-chain.md) - Log errors with their full source chain, and log each error exactly once
- [`obs-no-sensitive-data`](../rules/obs-no-sensitive-data.md) - Never log secrets or PII; redact or skip them
- [`obs-hotpath-overhead`](../rules/obs-hotpath-overhead.md) - Measure both enabled and disabled telemetry costs; aggregate bounded, high-rate observations without hiding necessary diagnostic or audit information
