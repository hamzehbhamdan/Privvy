# Brief u4: people who don't know what the app can do

A personal finance app has a typed Ask box. A small classifier reads what the person types and picks which of 36
question types it is (or "none"). This brief describes one author of training templates (written Dec 16, evening,
after a new dev set showed which kinds of question the classifier misses; no dev question is quoted, only the
patterns in general terms). Templates are `kind<TAB>sentence` lines; the slots are those in `templates/README.md`
(`{store}`, `{category}`, `{bill}`, `{account}`, `{month}`, `{amount}`, `{days}`, `{n}`, `{period}`, `{span}`,
`{window}`, with a `2` suffix for a second value). The type list is `kinds.txt` (this folder). No phrase file.

## Style and patterns

General questions from someone who has never used the app and doesn't know its limits: loose, sometimes chatty,
sometimes with a reason or a half-related thought before the ask ("I think I eat out too much, what did I spend on
dining"), sometimes very plain ("how much am I worth"). The ask inside is still one a type answers. 6 templates for
every one of the 36 types, each a different wording.

Plus 60 "none": rambling or partly off-topic questions, two asks where no single type gives the main one, advice and
feelings about money, other people's money, things to do for them (transfers, reminders, opening accounts), figures
the app doesn't hold (taxes, interest paid, balances on one past day), and questions about the app itself.
