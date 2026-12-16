# Templates for the type classifier

Four authors, `t1` to `t4`: fresh Claude helpers, which the owner cleared on Dec 15. Each was told to read only its
brief and a list of the 36 types (each type's description and one example sentence, the app's own), and never any
other file: no question set, result, report or another author's files. They were separate from the helpers who wrote
the blind set.

- `t1.tsv`, `t2.tsv`: 12 templates per type and 30 "none" each. t1 leans to phone typing, t2 to full, chatty
  sentences.
- `t3.tsv`, `t4.tsv`: 15 per type and 30 "none" each, added after the first dev score. t3 leans to varied
  vocabulary, t4 to spoken asks that start with the detail. Neither was told what dev missed.
- `phrases-t1.tsv` to `phrases-t4.tsv`: each author's period, span, window, opener and sign-off wording.
- `briefs/`: exactly what each author was given (`BRIEF-t1.md` to `BRIEF-t4.md`, and `kinds.txt`).

- One `.tsv` file per author. Each line is `kind<TAB>sentence`, where kind is a `QuestionKind.id` or `none`.
  `#` starts a comment.
- Slots the tool fills from the synthetic world and the app's own words: `{store}`, `{category}`, `{bill}`,
  `{account}`, `{month}`, `{amount}`, `{days}`, `{n}`. A `2` suffix (`{store2}`) gives a second, different value.
- `phrases*.tsv` files hold `slot<TAB>phrase` lines for the wording-only slots: `period`, `span`, `window`, `prefix`,
  `suffix`, and extra forms of any other slot. A phrase may contain one level of slots ("in {month}",
  "the last {days} days").
- Authors never read the eval's question sets (`tools/ask-eval/Fixtures`), results or reports.
- The tool holds out whole templates as dev, so write each one as a different way of asking, not the same sentence
  with a word swapped.
