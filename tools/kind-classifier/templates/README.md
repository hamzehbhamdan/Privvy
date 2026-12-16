# Templates for the type classifier

Sixteen authors (`t1` to `t11`, `h1`, `h2`, `n1` to `n3`): fresh Claude helpers, which the owner cleared on Dec 15. Each was told to read only its
brief and a list of the 36 types (each type's description and one example sentence, the app's own), and never any
other file: no question set, result, report or another author's files. They were separate from the helpers who wrote
the blind set.

- `t1.tsv`, `t2.tsv`: 12 templates per type and 30 "none" each. t1 leans to phone typing, t2 to full, chatty
  sentences.
- `t3.tsv`, `t4.tsv`: 15 per type and 30 "none" each, added after the first dev score. t3 leans to varied
  vocabulary, t4 to spoken asks that start with the detail. Neither was told what dev missed.
- `h1.tsv`, `h2.tsv` (overnight run, Dec 15): 8 per type and 40 "none" each, written for the neighbour groups the
  template dev confused (net worth change vs high, the budget types, income vs spending, recurring vs subscriptions,
  month rank vs top stores, investments vs categories). Their brief names the groups, from the type descriptions and
  template-dev confusions only.
- `t5.tsv` to `t7.tsv` (overnight run): 15 per type and 30 "none" each. t5 leans to everyday words with no finance
  terms, t6 to the shortest fragments, t7 to a reason or situation around the question.
- `n1.tsv` (overnight run): 150 "none" templates close to the supported types (another unit or slice, a forecast
  past this month, why, advice, an action, data the app doesn't have, a figure no type gives).
- `t8.tsv` to `t10.tsv` (overnight run): 15 per type and 30 "none" each. t8 leans to shorthand (acct, bal, txns),
  t9 to requests ("show me", "pull up"), t10 to formal or second-language phrasing.
- `n2.tsv` (overnight run): 150 "none" templates: general money knowledge, the app itself, times the data can't
  cover, other people's money, two asks in one, one transaction's details, feelings about money.
- `t11.tsv` (overnight run): 15 per type and 30 "none", from a writer who never uses money terms.
- `n3.tsv` (overnight run): 150 "none" templates for another figure only (another unit, a time no type covers,
  another calculation, data the app doesn't hold, one transaction, "when will"), none of the advice or actions code
  already declines.
- `phrases-t1.tsv` to `phrases-t11.tsv`: each author's period, span, window, opener and sign-off wording (h1, h2 and
  n1 to n3 use the others').
- `briefs/`: exactly what each author was given (`BRIEF-t1.md` to `BRIEF-t11.md`, `BRIEF-h1.md`, `BRIEF-h2.md`, `BRIEF-n1.md` to `BRIEF-n3.md`, and `kinds.txt`).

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
