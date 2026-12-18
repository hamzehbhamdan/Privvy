#!/usr/bin/env python3
"""The typed path's numbers from an `ask-eval chat` run, over settled questions (ids and counts only, never text).

    python3 typed_summary.py RUN.jsonl FIXTURE.json [BEFORE.jsonl]

Prints shown, right, wrong; shown of supported (a question the fixture marks OUTSIDE is not supported, and showing an
answer to it counts as wrong, as `overnight.py` scores it) and right of shown; typed seconds, median and 90th
percentile. With BEFORE (another run over the same fixture) it also prints the ids that gained right, lost right,
had a wrong answer removed, and had a wrong answer added. Guard tasks use it.
"""
import json
import sys


def jl(path):
    return [json.loads(x) for x in open(path, encoding='utf-8') if x.strip()]


def load(run, fixture):
    fx = {q['id']: q for q in json.load(open(fixture, encoding='utf-8'))}
    rows = {}
    for l in jl(run):
        q = fx.get(l['id'])
        if q is None or not q.get('labelSettled', True):
            continue
        shown = bool(l.get('typedShown'))
        outside = (q.get('note') or '').startswith('OUTSIDE')
        rows[l['id']] = {'shown': shown, 'right': shown and l.get('typedRight') is True and not outside,
                         'outside': outside, 'secs': l.get('typedSeconds', 0.0), 'kind': l.get('typedKind')}
    return rows


def percentile(xs, p):
    if not xs:
        return 0.0
    s = sorted(xs)
    return s[min(len(s) - 1, int(round(p * (len(s) - 1))))]


def summary(rows):
    n = len(rows)
    shown = [r for r in rows.values() if r['shown']]
    right = sum(r['right'] for r in shown)
    sup = sum(not r['outside'] for r in rows.values())
    sup_shown = sum(not r['outside'] for r in shown)
    secs = [r['secs'] for r in rows.values()]
    return {'n': n, 'shown': len(shown), 'right': right, 'wrong': len(shown) - right, 'sup': sup, 'supShown': sup_shown,
            'supShownPct': 100 * sup_shown / sup if sup else 0.0, 'rightOfShownPct': 100 * right / len(shown) if shown else 0.0,
            'median': percentile(secs, 0.5), 'p90': percentile(secs, 0.9)}


def main(argv):
    if len(argv) < 3:
        sys.exit(__doc__)
    rows = load(argv[1], argv[2])
    s = summary(rows)
    print(f"settled {s['n']}: shown {s['shown']}, right {s['right']}, wrong {s['wrong']}")
    print(f"shown of supported {s['supShownPct']:.1f}% ({s['supShown']}/{s['sup']}), right of shown {s['rightOfShownPct']:.1f}% ({s['right']}/{s['shown']})")
    print(f"typed seconds: median {s['median']:.2f}, p90 {s['p90']:.2f}")
    if len(argv) > 3:
        before = load(argv[3], argv[2])
        ids = sorted(set(rows) & set(before))
        gained = [i for i in ids if rows[i]['right'] and not before[i]['right']]
        lost = [i for i in ids if before[i]['right'] and not rows[i]['right']]
        wrong = lambda r: r['shown'] and not r['right']
        removed = [i for i in ids if wrong(before[i]) and not wrong(rows[i])]
        added = [i for i in ids if wrong(rows[i]) and not wrong(before[i])]
        for name, xs in (('gained right', gained), ('lost right', lost), ('wrong removed', removed), ('wrong added', added)):
            print(f"{name}: {len(xs)} {' '.join(xs)}")


if __name__ == '__main__':
    main(sys.argv)
