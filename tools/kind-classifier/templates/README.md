# Templates for the type classifier

Thirty-seven authors (`t1` to `t20`, `h1`, `h2`, `n1` to `n5`, `u1` to `u10`): fresh Claude helpers, which the owner cleared on Dec 15. Each was told to read only its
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
- `t12.tsv` to `t15.tsv` (Dec 16, after the wide dev set): 15 per type and 30 "none" each, from the styles the owner
  listed. t12 leans to a bookkeeper's register, t13 to English as a second language, t14 to indirect asks that still
  want the type's figure, t15 to relative dates and comparisons.
- `n4.tsv` (Dec 16): 150 "none" templates that look answerable: what the data doesn't record about a tracked thing,
  holdings the app doesn't track, a slice, scope or comparison no type gives, one bill's details. (Its brief was
  written after the wide set's "none" misses were read; see the ledger.)
- `t16.tsv` to `t20.tsv` (Dec 16 afternoon, for coverage): 15 per type and 30 "none" each, in the five styles the
  wide dev set's classifier was least sure of: t16 rambling, t17 polite and formal, t18 keyword fragments, t19
  texting, t20 dictation. Their briefs describe the style only; no dev question was shown.
- `n5.tsv` (Dec 16 afternoon): 150 "none" templates in those same five styles.
- `phrases-t1.tsv` to `phrases-t20.tsv`: each author's period, span, window, opener and sign-off wording (h1, h2 and
  n1 to n5 use the others').
- `briefs/`: exactly what each author was given (`BRIEF-t1.md` to `BRIEF-t20.md`, `BRIEF-h1.md`, `BRIEF-h2.md`, `BRIEF-n1.md` to `BRIEF-n5.md`, and `kinds.txt`).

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

- `u1.tsv` to `u4.tsv` (Dec 16 evening, for v8; written from general descriptions of the patterns v7 missed on a new
  dev set, none of its questions): u1 checks, yes/no and judgments a type answers (165, 60 "none"), u2 spreadsheet and
  banker shorthand (8 per type, 40 "none"), u3 close pairs (12 per type for 11 types, 30 "none"), u4 people who don't
  know what the app can do (6 per type, 60 "none"). No phrase files. Briefs: `briefs/BRIEF-u1.md` to `BRIEF-u4.md`.
- `u5.tsv` (Dec 16 night, for v9): just past what a type can do: per type, 6 "none" that ask one thing more, then 3
  of the type (324, 216 "none"). Brief: `briefs/BRIEF-u5.md`. v10 leaves it out (v9, which had it, did no better).
- `u6.tsv` to `u9.tsv` (written Dec 17, for v10; from general descriptions of the
  patterns the persona dev set dev6 missed, none of its questions or typos): u6 long messages with feelings and
  background (328, 40 "none"), u7 two asks in one message (292, 40 "none"), u8 typing on the go and dictation (328,
  40 "none"), u9 what-ifs and everyday money talk a type does answer (312, 50 "none"). Briefs: `briefs/BRIEF-u6.md`
  to `BRIEF-u9.md`.
- Dec 17: three templates that asked a 401k's balance were "none" (n4 "what's in my 401k", n5 "401k balance" and "hw
  much is my 401k rn"), as if the app didn't track a 401k. It does (an investment account), so they are `balance`
  now; with no such account, code finds none and the type isn't shown. v10 was trained before this change.
- `u10.tsv` (Dec 17, after the owner decided that interest an account earned, and what dropping a bill, subscription
  or store would save, count as answerable even when the answer is close rather than exact): 40 `incomeIn` (interest
  earned), 60 what dropping something saves (`recurringOne`, `recurringCompare`, `subscriptions`, `spendAverage`), 40
  close-but-"none" (rates, future interest, card interest, what to cut, a cheaper plan). Brief: `briefs/BRIEF-u10.md`.
  With it, four older "none" templates about interest already earned are `incomeIn` now (n1 two, n3 one, t18 one);
  interest rates, interest to come and interest charged stay "none".
