# Brief u6: long messages with feelings and background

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
Someone anxious or chatty writes several sentences: some background first (what happened, what they're
planning, what a relative or a friend said), a feeling about it, then the ask, sometimes in the middle, sometimes
asked twice in two wordings, sometimes followed by a judgment the app can't give. The judgment doesn't change the
type: the figure asked for decides it. Mix lengths from two sentences to five, careful and messy, with and without
punctuation.

## Counts
For each of the 36 types, 8 templates of the type. Then 40 "none": long messages whose only ask is a judgment,
advice, a reason, or a figure no type gives. 36 x 8 + 40 = 328.

Write `u6.tsv` with a first comment line `# u6: long messages with feelings and background (Dec 16, late night, for v10).`, then `# <type>` headers
and lines. Check every line is `kind<TAB>sentence` with a kind from `kinds.txt` or `none`, and every slot is one of
those above.
