# The narrow Ask, round 3 (Dec 13)

The owner said "Do one more round": fix the general bugs the last run found, have a helper write a bigger frozen set from
the suggestions (enough for about 150 shown answers), and run it once.

## What was done

1. Two helpers who never saw the code or any results wrote 250 new questions from the 36 suggestions, frozen in
   a47d3a2 before any code change: 210 ask for a supported kind in people's own words (about 6 per kind), 40 sound
   close but ask for something no kind gives.
2. General fixes, tuned only on the five sets already seen (e231974): a pick keeps moving until the details settle it
   (one bill under a comparison, a named 401k, two balances with "than" or "minus", an amount taken from an account,
   no category under a category budget); averages use the span asked; all balances add totals by kind; card payments
   paid from checking use the payments due; two net worth spans are both shown; a period before the data starts says
   so; look-ahead types decline questions about the past; status questions aren't declined as judgments; when Apple's
   safety filter stops the check, it's asked once more as plain text.
3. One run on the new set.

## Results

| Set | Questions | Answered | Right of answered | Wrong, no warning |
|---|---|---|---|---|
| Seen sets, after tuning (not a test) | 623 | 43% | 96.6% | 1.4% |
| **New set, supported questions** | 210 | 67% | **91.5%** (129 of 141; likely range 86 to 95%) | 5.7% |
| New set, close but unsupported | 40 | 15% (34 declined) | 1 of 6 | 12.5% |
| New set, all 250 | 250 | 59% | 88.4% (130 of 147) | 6.8% |

The seen-set row is the code after it was fixed on those same questions, so it only shows the fixes didn't break
what worked. Held-out 3 was the general new set last round (84.4%); after tuning on it, it reads 97.4%.

Without Apple's check, the supported questions would show 90% of the time and be right 84.7% of the time. The check
held back 17 of 29 wrong answers and 32 of 161 right ones.

Speed: 2.1 s per question at the median.

By group (supported questions; questions, answered, right): spending 60, 46, 43; income 24, 18, 17; accounts 21, 15,
15; net worth 24, 12, 11; budget 30, 19, 16; bills 36, 23, 19; planning 15, 8, 8.

## What went wrong (17 shown and wrong)

Supported questions (12):
- Three bill comparisons ("tunebox or streamflix, which one is pricier") that Apple picked as a store comparison, so
  they showed this month's spending ($0 at one) instead of the bills' prices.
- Periods code doesn't read: "since January" read as January, "since March" ignored for an average, "between January
  and June" ignored for the priciest month.
- Budget questions answered as something else: "am I blowing the entertainment budget" as the categories over budget,
  "how'd September go budget wise" as September against August, "how big will this month's spending be when it's all
  said and done" as the monthly average.
- "getting around each month" (transport) answered as all spending; "what all my accounts come to once the credit
  cards are subtracted" as the card balances; "how much goes to my credit cards on the 25th" as the whole card debt.

Unsupported questions (5): dining in January (a forecast) shown as the dining average; vet bills shown as a guessed
Health category; side hustle income shown as all income; which account the paycheck lands in; net worth in euros.

## What this says

- On questions worded like the suggestions, the narrow Ask is right about 91 to 92% of the time it answers (likely
  range 86 to 95%), and answers about two thirds of them. That's below 95%, and with 141 answers it's clear it isn't
  a sampling accident: the last round's 93.8% on 32 answers was the same thing measured less precisely.
- Each new set brings new wording that slips past both the code and Apple's check, and the misses are spread thin
  (no one fix covers more than 3 of the 17). Rounds 1 to 3 on fresh questions: 84% (general), 94% (32 answers),
  91.5% (141 answers). Another round would fix these 17 and likely meet a similar number of new ones.
- So by the 95% rule, Apple AI mode stays off.
