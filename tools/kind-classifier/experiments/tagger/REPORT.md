# Word tagger (Dec 16)

Data: `kind-classifier tagger --templates templates --per 3 --seed 1 --dev-share 0.2` (same train/dev template split for both algorithms).
7,446 dev sentences (70,825 tokens) from the held-out templates; 29,819 train sentences (BERT reports 26,838 samples after its own filtering). Tokens: `NLTokenizer(unit: .word)`,
labels from the outermost slot (PERIOD, MONTH, DAYS, COUNT, AMOUNT, STORE, CATEGORY, BILL, ACCOUNT, else O).
Noise per token: lowercase half the time, one typo about 15%. Inference: `NLModel(contentsOf: compiled).predictedLabels(forTokens:)`.

| algorithm | train time | token acc | exact-sentence | notes |
|---|---|---|---|---|
| crf | 49 s | 97.2% | 87.7% | F1: ACCOUNT .913 AMOUNT .996 BILL .938 CATEGORY .942 COUNT .720 DAYS .933 MONTH .898 PERIOD .890 STORE .937 |
| bert (transfer learning) | 1362 s | 92.1% | 64.0% | F1: ACCOUNT .851 AMOUNT .988 BILL .675 CATEGORY .761 COUNT .739 DAYS .718 MONTH .573 PERIOD .757 STORE .777 |

`tagger-v1.mlmodel` = the CRF. Many CRF misses are template ambiguity (words like "this month" or "my checking" written
literally in a template are labelled O, but look like details). Full reports: `crf/dev-report-crf.txt`, `bert/dev-report-bert.txt`;
misses in `dev-misses-*.tsv`. Train/dev JSON are git-ignored.
