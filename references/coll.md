# 18. Collections (MEDIUM)

- [`coll-binaryheap`](../rules/coll-binaryheap.md) - Use `BinaryHeap` for a priority queue or repeated max-extraction
- [`coll-map-choice`](../rules/coll-map-choice.md) - Pick the map by access pattern: `HashMap` (fast, unordered), `BTreeMap` (sorted / range queries), `IndexMap` (insertion order)
- [`coll-seq-choice`](../rules/coll-seq-choice.md) - Default to `Vec`; use `VecDeque` for queue/deque behaviour; avoid `LinkedList`
- [`coll-set-membership`](../rules/coll-set-membership.md) - Use `HashSet`/`BTreeSet` for membership tests and dedup, not linear `Vec::contains`
- [`coll-trim-prefix-suffix`](../rules/coll-trim-prefix-suffix.md) - Prefer Rust 1.100 `trim_prefix` / `trim_suffix` when optional boundary removal is clearer than manual slicing
- [`coll-vec-from-fn`](../rules/coll-vec-from-fn.md) - Prefer Rust 1.100 `Vec::from_fn` for an indexed, fixed-length vector constructor with no intermediate collection
