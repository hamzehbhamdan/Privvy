# Coverage experiments (Dec 16 afternoon, session B)

The scripts behind ledger entries B0-B7, as they ran from the session's scratchpad (`S` in each is that folder; the
data they read wasn't kept in the repo: predictions, the forced lookup and Apple's cached picks are rebuilt by the
commands below). Dev sets only: `items/tune.json` is the wide tuning set w1-w7, `nat.json` d1-d5, `chk.json` c1-c3,
`fresh.json` f1-f4 (built by `Fixtures/dev-fresh/build_items.py`).

- **The forced lookup** (`fast.py`): every dev question run through the app's `TypedAsk` once per type. For each of the
  37 labels, a predictions file giving that label at confidence 1 for every item, then
  `ask-eval pipeline --items ITEMS --preds forced/LABEL.SET.jsonl --out forced/out.LABEL.SET.jsonl --apple-cache-only`.
  Any classifier's app outcome is then its top label's line. It matched `ask-eval pipeline` on all 2,132 dev questions.
- `ev.py NAME arith|geo m1:w,m2:w,... [--cuts ...] [--apple] [--exclude LEAKS] [--write]`: combines models' top-40
  predictions (`kind-classifier score|head ... --top 40`) and prints app-path scores, frontiers and Apple rescue.
- `score_pipeline.py OUT.jsonl CUTOFF [--exclude LEAKS.json] [--by-prefix]`: the same measures from a real
  `ask-eval pipeline --model-dir` run (used for the parity checks and the fresh set).
- `chars.py`: the char-piece transform in Python, checked equal to MoneyCore's `KindCharGrams` on every dev question.
- `leak.py`: dev questions equal to, or sharing 70% of their word triples with, a training question.
- `policy.py`, `combo.py`, `rawcal.py`, `rawcal3.py`: the earlier policy, margin, agreement and calibration sweeps (B1).
