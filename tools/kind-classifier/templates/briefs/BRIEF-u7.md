# Brief u7: two asks in one message

A personal finance app has a typed Ask box. A small classifier reads what the person types and picks which of 36
question types it is (or "none"). This brief describes one author of training templates (written Dec 16, late night,
for v10, after a dev set of six personas showed which kinds of everyday writing the classifier misses; no dev or blind
question is quoted or paraphrased, only the patterns in general terms). Templates are `kind<TAB>sentence` lines; the
slots are `{store}`, `{category}`, `{bill}`, `{account}`, `{month}`, `{amount}`, `{days}`, `{n}`,
`{period}`, `{span}`, `{window}`, with a `2` suffix for a second value (`{store2}`). The type list, with what
each type's answer gives, is `kinds.txt` (this folder). No phrase file.

Rules:

- Read ONLY this brief and `kinds.txt`. Do NOT open, list, grep or search any other file or folder (no repository,
  git history, question sets, fixtures, templates, results, reports or other scratch folders) and not the web.
- Don't copy or lightly reword the examples in `kinds.txt`. Each template is a different way of asking, not the same
  sentence with a word swapped.
- A template's kind is the one type whose answer gives what's asked; if two types each give part, the one that gives
  the main thing. "none" when no type gives what's asked. Judge from each type's description in `kinds.txt`.
- Use slots for every name, amount, month and period, so the tool can fill them; write everything else out.

## Style
People often ask two things at once: an amount and a count, a balance and a date, a date and an amount, a
figure and a comparison with an earlier one. When one
type's answer gives both parts (read in `kinds.txt` what each answer includes: a total often comes with the count of
purchases, a bill with its amount and next date), that type is the kind. When the parts need two different types,
the kind is the type that gives the main thing (usually the first, or the figure the rest depends on). Join the
asks every way people do: "and", "also", a second sentence, a dash, "plus". Casual and careful.

## Counts
For each of the 36 types, 7 templates of the type. Then 40 "none": two asks where neither part is something
any type gives. 36 x 7 + 40 = 292.

Write `u7.tsv` with a first comment line `# u7: two asks in one message (Dec 16, late night, for v10).`, then `# <type>` headers
and lines. Check every line is `kind<TAB>sentence` with a kind from `kinds.txt` or `none`, and every slot is one of
those above.
