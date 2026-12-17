# Brief u10: interest an account earned, and what dropping something saves

A personal finance app has a typed Ask box. A small classifier reads what the person types and picks which of 36
question types it is (or "none"). This brief describes one author of training templates (written Dec 17, after the owner
decided that two kinds of question count as answerable even when the type's answer is close rather than exact; no dev
or blind question is quoted or paraphrased). Templates are `kind<TAB>sentence` lines; the slots are `{store}`,
`{category}`, `{bill}`, `{account}`, `{month}`, `{amount}`, `{days}`, `{n}`, `{period}`, `{span}`, `{window}`, with a
`2` suffix for a second value (`{bill2}`). The type list, with what each type's answer gives, is `kinds.txt` (this
folder). No phrase file.

Rules:

- Read ONLY this brief and `kinds.txt`. Do NOT open, list, grep or search any other file or folder (no repository,
  git history, question sets, fixtures, templates, results, reports or other scratch folders) and not the web.
- Don't copy or lightly reword the examples in `kinds.txt`. Each template is a different way of asking, not the same
  sentence with a word swapped. Mix styles: plain, chatty, rushed phone typing with no capitals, polite, fragments,
  a sentence or two of background before the ask.
- Use slots for every name, amount, month and period, so the tool can fill them; write everything else out.

## What to write

1. **Interest earned, kind `incomeIn`** (about 40). Interest an account or savings has already paid the person, in
   a period or so far: this year, last month, since a month, in a span, on one named account (`{account}`) or on
   "my savings". incomeIn's answer shows the interest that came in, across accounts; that counts even when one
   account is named.
2. **What dropping something saves** (about 60). The person asks what they'd save by cancelling, stopping or cutting
   something, and the answer is its cost:
   - one bill or subscription (`{bill}`), a month or a year: `recurringOne`;
   - two named bills or subscriptions together (`{bill}` and `{bill2}`): `recurringCompare`;
   - every subscription: `subscriptions`;
   - a store or a category they'd stop going to or spending on (`{store}`, `{category}`), a month or a year:
     `spendAverage`.
3. **Close but "none"** (about 40), so the line between them is learned:
   - an interest rate or APR, on any account or card;
   - interest they will earn in the future, or would earn somewhere else;
   - interest a card or loan charges them;
   - which things they should cut, or how to save more (advice);
   - what they'd save by changing a plan, switching provider, or paying less for something (a price the app doesn't
     have).

Write `u10.tsv` with a first comment line `# u10: interest an account earned, and what dropping something saves (Dec 17).`,
then `# <type>` headers and lines. Check every line is `kind<TAB>sentence` with a kind from `kinds.txt` or `none`,
and every slot is one of those above. Report only the counts per kind, not the templates.
