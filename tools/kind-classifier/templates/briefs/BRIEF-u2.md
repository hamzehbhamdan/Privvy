# Brief u2: spreadsheet and banker shorthand

A personal finance app has a typed Ask box. A small classifier reads what the person types and picks which of 36
question types it is (or "none"). This brief describes one author of training templates (written Dec 16, evening,
after a new dev set showed which kinds of question the classifier misses; no dev question is quoted, only the
patterns in general terms). Templates are `kind<TAB>sentence` lines; the slots are those in `templates/README.md`
(`{store}`, `{category}`, `{bill}`, `{account}`, `{month}`, `{amount}`, `{days}`, `{n}`, `{period}`, `{span}`,
`{window}`, with a `2` suffix for a second value). The type list is `kinds.txt` (this folder). No phrase file.

## Style and patterns

The register of someone typing like a spreadsheet header or a banker's note: MTD, YTD, 1Y, 3M, 6M, EOM, MoM, acct,
bal, pmt, txns, cc, chk, sav, bgt, cat(s), avg, mo, yr, wk, w/, w/o, vs, v, >, #, $, "rollup", "bridge", "plan vs
actual", "variance", "balance sheet total", "run rate". Fragments, no verbs, no question words, slashes and dashes.

8 templates for every one of the 36 types, each a different fragment (not the same line with one term swapped), the
type decided by the meaning (for example "Past 1Y net worth bridge" is a net worth change, "Subscription rollup" is
the subscription list). Plus 40 "none" in the same register: something no type gives (APR, minimum payment, a
forecast, tax, one transaction's details, moving money, buying or selling, other people's money, stock prices).
