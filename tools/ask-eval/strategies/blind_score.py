#!/usr/bin/env python3
"""The finalists fixed in results/DEV.md, scored once on blind5. Prints numbers, ids and counts only, never a
question, so blind5 stays unread.

    python3 tools/ask-eval/strategies/blind_score.py SIGNALS.jsonl FIXTURE.json [--round 2]

Round 1's finalists score the round-1 run (v7, round-1 reading); round 2's (fixed from dev5r2, PLAN.md "Round 2")
score the round-2 run (v8, new reading, the date-aware check).
"""
import collections
import json
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import combos as C  # noqa: E402

FINALISTS = [
    ('K8 lo=0.3 hi=0.98 upper=answers band=same', 'winner with Apple (the rule)'),
    ('K8 lo=0.3 hi=0.9 upper=answers band=same', 'same design at the goal coverage'),
    ('K1 cut=0.95 nearC margin=0.05 noneShare<=0.5', 'best no-Apple at 95%+ on dev'),
    ('K3 cut=0.7 simS>=0.6', "the rule's no-Apple pick"),
    ('K0 cut=0.8', 'today (v3), baseline'),
]

# Fixed from settled dev5r2 without the 10 questions v8's templates near-copied (results/dev5-v8-leaked.txt),
# before blind5's round-2 run was scored.
FINALISTS2 = [
    ('K8 lo=0.5 hi=0.95 upper=answers band=same', "PLAN.md's rule (97%+ on dev): 81.6% shown at 97.2%"),
    ('K8 lo=0.5 hi=0.8 upper=answers band=same', 'best at 96%+ on dev: 88.9% shown at 96.2%'),
    ('K4band[answersPartly] lo=0.6 hi=0.98', 'best at 95%+ on dev: 95.0% shown at 95.3%'),
    ('K1 cut=0.85 nearS margin=-0.05 noneShare<=0.5', 'best no-Apple at 96%+ on dev: 86.2% at 96.1%'),
    ('K0 cut=0.8', 'v8 with the cutoff alone'),
]


def apple_seconds(l, a):
    c = C.cand(l, 'clf1')
    if not a or not c:
        return 0.0
    s = (c['code'].get('answerCheck') or {}).get('seconds', 0.0)
    if a > 1:
        s += (c['code'].get('verify') or {}).get('seconds', 0.0)
    return s


def cause(l, q, g, kind):
    if l['outside']:
        return 'unsupported answered'
    if kind not in [q['kind']] + (q.get('kindAlso') or []):
        return 'wrong type'
    if not g.get('rightFigures'):
        return 'figures (a detail misread)'
    return 'wording or honesty'


def main():
    finalists = FINALISTS2 if '--round' in sys.argv and sys.argv[sys.argv.index('--round') + 1] == '2' else FINALISTS
    lines = C.load([sys.argv[1]])
    fx = {q['id']: q for q in json.load(open(sys.argv[2], encoding='utf-8'))}
    general = {'b5h1', 'b5h2', 'b5h3', 'd5h1', 'd5h2'}
    for subset in ('settled', 'all', 'settled, general writers', 'settled, type-balanced writers'):
        ls = lines
        if subset.startswith('settled'):
            ls = [l for l in ls if fx[l['id']].get('labelSettled') is not False]
        if 'general' in subset:
            ls = [l for l in ls if fx[l['id']].get('writer') in general]
        if 'type-balanced' in subset:
            ls = [l for l in ls if fx[l['id']].get('writer') not in general]
        print(f"\n== {subset}: {len(ls)} questions, {sum(l['outside'] for l in ls)} unsupported")
        for name, why in finalists:
            f = C.COMBOS[name]
            s = C.score(ls, f)
            print(f"{name:46} right {100 * s['ros']:5.1f}% ({100 * s['lo']:.1f}-{100 * s['hi']:.1f})  shown {100 * s['cov']:5.1f}%"
                  f"  supported shown {100 * s['supShown']:5.1f}%  wrong {len(s['wrong']):3}  apple/q {s['apple']:.2f}   [{why}]")
            if subset in ('settled', 'all'):
                causes = collections.Counter()
                secs = []
                for l in ls:
                    g, a = f(l)
                    secs.append(apple_seconds(l, a))
                    if g is not None and l['id'] in s['wrong']:
                        c = next(c for c in l['cands'] if c['code'] is g or c.get('rewritten') is g)
                        causes[cause(l, fx[l['id']], g, c['kind'])] += 1
                secs.sort()
                print(f"{'':46} wrong by cause: {dict(causes)}; Apple s/question median {secs[len(secs) // 2]:.2f},"
                      f" p90 {secs[int(len(secs) * 0.9)]:.2f}, max {secs[-1]:.2f}")
                if subset == 'settled':
                    print(f"{'':46} wrong ids: {', '.join(sorted(s['wrong']))}")


if __name__ == '__main__':
    main()
