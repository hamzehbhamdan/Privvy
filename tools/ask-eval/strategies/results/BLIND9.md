# blind9: the period change (526a5a97) against main before it (d7f469c9), scored once (Dec 18)

Set: 320 new questions in four new personas (two who think in stretches of time, two general), written after the
change was committed and blind to the code. Labels: two independent Claude labelers (280 unanimous), two Claude
adjudicators on the 40 disputes. Settled 312: 241 a type can answer, 71 none can. Plan fixed in blind9-scored-at.txt.

## Strict (the typed path, as typed_summary.py counts it)

|        | shown of supported | right of shown | right | wrong shown |
|--------|--------------------|----------------|-------|-------------|
| before | 68.0% (164/241)    | 86.8%          | 145   | 22          |
| after  | 68.5% (165/241)    | 87.5%          | 147   | 21          |

Gained right: b9h2-017, b9h2-025. Lost right: none. Wrong answers added: none. Of 168 shown answers, the two versions'
answer texts differ on 4 (b9h1-001 and b9h4-031 were right in both).

## Five tiers (as the blind8 regrade: chat path, top-3 offers with a right one count as tier 1)

Every shown answer the strict grade marked wrong, from both versions, was regraded by three blind Sonnet graders
who didn't know which version wrote it (19 distinct answers; all three agreed on 18, two of three on 1).

|        | answers given | 1 perfect | 2 assumed | 3 close | 4 right type, wrong details | 5 wrong question | outside answered | right (1-3) | answered of 241 |
|--------|---------------|-----------|-----------|---------|-----------------------------|------------------|------------------|-------------|-----------------|
| before | 201           | 92.0%     | 1.0%      | 1.0%    | 4.0%                        | 0.5%             | 1.5%             | 94.0%       | 82.2%           |
| after  | 202           | 92.6%     | 1.0%      | 0.5%    | 4.0%                        | 0.5%             | 1.5%             | 94.1%       | 82.6%           |

Changed: one question went from no answer to perfect, one from close (tier 3) to perfect.

## What it says

The period change is a small, clean gain on unseen questions: two more right answers, none lost, no new wrong ones.
It isn't the big lever blind8's wrong answers suggested; on this set, wrong period readings were rare. What holds
the numbers back is the type pick: 42 of the 241 answerable questions get no answer (most of them a "did you mean"
offer without the right type), and 8 shown answers have the right type but the wrong details.
