# Brief u9: what-ifs and everyday money talk that a type does answer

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
Everyday ways of asking for a figure a type gives, worded around life rather than the app: what-ifs whose
answer is a figure a type already gives (stopping or dropping something, covering a cost from one account, what
an account holds once a payment leaves), money that came in that isn't pay, whether a bill changed, what something
costs over a longer or shorter stretch, a time span named by seasons, holidays or a run of months, and loose money
words (make, take home, burn, blow, bring in, net, stash). Only when a type's description says its answer gives that
figure; otherwise "none".

## Counts
For each of the 36 types, 7 templates of the type (fewer where few such phrasings fit; make up the count with
extra in the types where many do). Then 50 "none": what-ifs and everyday asks no type works out (a raise, a move, a
new loan, a goal date, advice). About 300 in all.

Write `u9.tsv` with a first comment line `# u9: what-ifs and everyday money talk that a type does answer (Dec 16, late night, for v10).`, then `# <type>` headers
and lines. Check every line is `kind<TAB>sentence` with a kind from `kinds.txt` or `none`, and every slot is one of
those above.
