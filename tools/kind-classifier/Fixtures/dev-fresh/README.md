# Fresh dev check set (Dec 16, afternoon), frozen before any scoring

Written for session B (classifier coverage) because the wide check set c1-c3 has been scored once and is now seen. It is
scored **once**, on the finalists, after the winning setup is frozen. Until then nobody reads its questions: the
classifier session copied the writers' files here and checked only counts and ids.

- Four fresh Sonnet helpers (f1-f4). Each read only its brief, `kinds.txt` and `world-facts.txt` (byte-identical copies
  of `../dev-natural/`). Each brief is `../dev-wide/BRIEF-c1.md` with only the output path and the ids changed: every
  style mixed, 3 per type and 15 "none" each. 492 questions (432 supported, 60 "none").
- The helpers' replies named a few of their own questions while listing doubts (about ten, mostly "none" ones they
  thought borderline). That's the only part of the set the classifier session has seen.
- Items for the tools and the leak check (a question matching a training question after normalising, or sharing 70% of
  its word triples with one) are built at scoring time against the final model's training text.

Frozen (sha256; on Dec 19 the scratch paths in the briefs became `/Users/someone/scratch` and these hashes were updated):

```
2285f5696750d2cf0da6d65e42a1adef0ccb2705ac4d8b8bfbd77ef5353380f4  f1.json
f851e1878b79aef20959bfd3918bf7edea03c9457208266124cdece851544be0  f2.json
347d91094ccc393fd2d5dd26841f107251103898fe758519cfa319ba9e06eed6  f3.json
88287bd8be42c3acff4962caab3e81dc0ffebdff55bb6b68d8c55a26aa309848  f4.json
73e5cc38550004fda0cf68acb41607d1609583d5961e18ca5b3c9824994e2676  BRIEF-f1.md
ab23e6442f0824c0b1a1e90d4b6aafaacb25b5c2be14fc02f950e816d39365d1  BRIEF-f2.md
f16b8f2a036c4ef39c99834d9dd142754a9f4f71bf5237d90362fe05f2992e8b  BRIEF-f3.md
07ecf66a7efd7c8be9dd1777b4bd7119fd4db767b49114f4204315a50539ae83  BRIEF-f4.md
```
