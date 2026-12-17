# Brief u5: just past what a type can do

A personal finance app has a typed Ask box. A small classifier reads what the person types and picks which of 36
question types it is (or "none"). This brief describes one author of training templates (written Dec 16, night, for
v9; no dev or blind question is quoted or paraphrased, only kinds of limit in general terms, worked out from each
type's description). Templates are `kind<TAB>sentence` lines; the slots are those in `templates/README.md`
(`{store}`, `{category}`, `{bill}`, `{account}`, `{month}`, `{amount}`, `{days}`, `{n}`, `{period}`, `{span}`,
`{window}`, with a `2` suffix for a second value). The type list is `kinds.txt` (this folder). No phrase file.

## What the classifier gets wrong

A question that sounds like a supported type but asks for one thing more than that type gives is read as that type,
surely, and the answer leaves out the part that mattered. The fix is "none" examples that sit right next to each type,
and supported examples right at its edge, so the difference is the words that ask for the extra thing.

## Patterns

For each of the 36 types, read its description in `kinds.txt` and write:

- 6 "none" templates that ask the type's question plus something it can't give. Kinds of extra, use the ones that fit
  the type: split by category or by store when the type gives one total; one category or store when the type covers
  all spending (a month ranking or month comparison of one category, say); a month in the future or a date past the
  data; a list of every transaction; why a charge happened or what it is; a goal ("until I have", "by when");
  a rate, limit, minimum or term the app doesn't keep; two different asks joined in one question; a what-if the app
  can't work out (a raise, a move, a new loan).
- 3 supported templates of the type itself, worded like the "none" ones but asking only what the type gives (so the
  extra words, not the topic, decide).

Normal full sentences and short questions, varied openings, some lower case and shorthand. 36 x 9 = 324 templates.
