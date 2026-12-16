# Templates for the type classifier

No templates yet. Who writes them waits on the owner (see `docs/superpowers/specs/2026-12-15-ask-kind-classifier-design.md`).

- One `.tsv` file per author. Each line is `kind<TAB>sentence`, where kind is a `QuestionKind.id` or `none`.
  `#` starts a comment.
- Slots the tool fills from the synthetic world and the app's own words: `{store}`, `{category}`, `{bill}`,
  `{account}`, `{month}`, `{amount}`, `{days}`, `{n}`. A `2` suffix (`{store2}`) gives a second, different value.
- `phrases.tsv` holds `slot<TAB>phrase` lines for the wording-only slots: `period`, `span`, `window`, `prefix`,
  `suffix`, and extra forms of any other slot. A phrase may contain one level of slots ("in {month}",
  "the last {days} days").
- Authors never read the eval's question sets (`tools/ask-eval/Fixtures`), results or reports.
- The tool holds out whole templates as dev, so write each one as a different way of asking, not the same sentence
  with a word swapped.
