# Wide dev set (Dec 16), built by the coordinating session

Built from 02:20 to 02:31 by the coordinating session, to give new questions to tune against with more varied
wording. The classifier session copied it here unchanged at 03:05 and froze it. `RESULTS.md` is the coordinating session's own write-up: the leak check and the frozen
setup's first scores.

- Ten fresh Sonnet helpers. Each read only its brief, `../dev-natural/kinds.txt` and `../dev-natural/world-facts.txt`
  (byte-identical copies). Each brief is `../dev-natural/BRIEF-d5.md` with only the style line, the counts, the ids
  and the output path changed.
- **Tuning, w1-w7** (one style each: fragments, texting with typos, long and rambling, non-native English, formal,
  comparisons and relative dates, indirect asks naming stores and bills). 4 per type and 20 "none" each: 1,148
  questions. Used for every decision from here on.
- **Check, c1-c3** (d4's mixed brief). 3 per type and 15 "none" each: 369 questions. Scored once, at the end. (The
  coordinating session already scored the frozen Dec 16 01:12 setup on it, in `RESULTS.md`.)
- `writer-scripts/`: the Python files some writers used only to write their hand-written questions out as JSON.
- **Leak check** (`build_items.py`): a question counts as leaked if its normalized text equals a v5 training question,
  or its word-trigram Jaccard with one is at least 0.7. `tune.items.json` (951) and `check.items.json` (276) are
  leak-free; `*.full.items.json` have everything; `*.all.json` keep each question's leak score and its nearest match.

Frozen (sha256; on Dec 19 the scratch paths in the briefs became `/Users/someone/scratch` and these hashes were updated):

```
1530f5dbdf6deb77cf82889e30b97ee30cce23b24024227f6bd3b2c96733adbb  w1.json
ef5cfc1d3e155b9d38facebf7a27aeb8b0e15f08e9b2adca04129af3c1977681  w2.json
295e03fb1e770090851ac67624f77182e99e75082938dcf9c8f5752d4e027996  w3.json
004407336b3208d335976a54710c09ba06511fc0822546f104ccf34748fabf04  w4.json
e15c571838b38973050b02a5b4e460ad216dace86b214592a6f5924ff4db5eca  w5.json
9301459b23e065500bcb6b0beadbe119f9db0b4e124a3925391db198b6121183  w6.json
11f795985768f2b7a394c0b4aa91ff9617d464dddea57a9adf314fc8b7b0a1a7  w7.json
a29fc053455581682d4e5fea38c1d5037d5d4895a56ae483aac4499a5862655b  c1.json
5bade0ed962169604cded194640f7080c2612ae7e9e00664ba58bccc0d57d661  c2.json
774a60d3285b5f4cb01a92ec4d24a69460ad08d058510951585a02f30f38813c  c3.json
6d75321dba109293bc5f1ba09f9d94cf65b0af4dd5c3a6a50a9e923c7058bf99  tune.items.json
81234fd7e3958938e5b4dbf8e815e5eb29dce6372f93c7c8f153d0062a3c23cd  tune.full.items.json
fdd78dc9427de18a6513b03702e58b5f65c8829a303341fe096337f5044e2d0c  tune.all.json
86a13ab99210cb5b32e2cbdf348193c35aec202ea048979b390526f0f796e3f0  check.items.json
38710477bfe521361279958b93d1e1f145c900699f342195204dd9051bf7d64a  check.full.items.json
36f3e61a1b834e0bdccd6c2da1bdf56623e5aaa9c90f482522de95e490ee5e1d  check.all.json
c6aa94ffdfa52d6cbc7c35b9e375e67ff2237ac6441b567fc5674668e683d138  BRIEF-c1.md
0ec44dc68c29bc7c1bde1b6d7648ae8639894230e2cf39897115db21d2bb57f0  BRIEF-c2.md
0b3df7a09bd6886ed306841aa48c76fb41fbeea4a7e6b470405bd56d6db6be7a  BRIEF-c3.md
2928376d0d820908aa51922d5580d28406072b5645cf5c3bfc933156deebaa09  BRIEF-w1.md
79505696c03f3a06edaeff30369dc2249276291ab5f8ffbfa6d056a9f758e086  BRIEF-w2.md
1dcb284c2620adf77bd37b8a0bc81c913d5689118911a86c3a270657009e5909  BRIEF-w3.md
77ca3dac7dc43e5eba1e69f864c2b0a66b07c50cbf68d3b63505809036b4ae06  BRIEF-w4.md
a01182551e9499a968e4ac37ea053cfae74aa3b2c3fe0549c6575891926d19b7  BRIEF-w5.md
b37506c6df9c8156b2ea94f4e98cdaa72ea88316cf32f60de7639f870791bcd0  BRIEF-w6.md
54c04b9d41d8c7da4d504ac611b92250555546deb98dfe5e61e29e30da90dbf3  BRIEF-w7.md
ff931f627b50d87c223e7c46c7c946188b610b4f3eb9b9f0cca6b78f93b39a8c  build_items.py
07b723bafaaed6997ccdc9000934c7f412de6704fc20772a9c3a57bb67f2f352  RESULTS.md
```
