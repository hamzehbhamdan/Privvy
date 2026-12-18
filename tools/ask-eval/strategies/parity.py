#!/usr/bin/env python3
"""Per-question parity of the app's typed path (`ask-eval chat`, typedShown and typedKind) with F1 in overnight.py:
`gated(layered(Ensemble(w8, h8, c8, bertw8), 0.6, 0.7, 'same'), unused_thing)`, over a data folder (grade-all, probs
and Apple's cached checks). Ids, kinds and numbers only, never question text.

    python3 parity.py DATA_DIR SET RUN.jsonl
"""
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from overnight import Data, Ensemble, r_layered, gated, unused_thing, jl  # noqa: E402


def main(d, st, run):
    data = Data(d, st)
    ens = Ensemble(data, {'w8': 1, 'h8': 1, 'c8': 1, 'bertw8': 1})
    f1 = gated(data, r_layered(data, ens, 0.6, 0.7, 'same'), unused_thing)
    app = {l['id']: l for l in jl(run)}
    agree = 0
    diffs = []
    for i in data.ids:
        k, _ = f1(i)
        a = app[i]
        ak = a.get('typedKind') if a.get('typedShown') else None
        if k == ak:
            agree += 1
        else:
            (tk, tp) = ens.r[i][0]
            g = data.G[i]
            diffs.append({'id': i, 'f1': k, 'app': ak, 'appOutcome': a['typed'], 'appKind': a.get('typedKind'), 'top': tk,
                          'p': round(tp, 3), 'stop': g['kinds'][tk]['stop'] if tk in g['kinds'] else None, 'pre': g.get('pre'),
                          'gate': bool(unused_thing(data, i, tk)) if tk != 'none' else None,
                          'checks': {w: data.check(i, tk, w) for w in ('verify', 'answerCheck', 'match')} if tk != 'none' else None})
    n = len(data.ids)
    # Apple calls the app makes, worked out from its rule (it makes no count): none before the gate or when code
    # declines; at 0.7 or more one (the answer check); from 0.6 up to 0.7 the restatement check, then the answer check
    # only when the restatement said "same".
    calls = {'none': 0, 'one': 0, 'two': 0, 'total': 0}
    for i in data.ids:
        tk, tp = ens.r[i][0]
        if data.G[i].get('pre') or tk == 'none' or not data.showable(i, tk) or unused_thing(data, i, tk) or tp < 0.6:
            calls['none'] += 1
            continue
        c = 1 if tp >= 0.7 else 1 + (data.check(i, tk, 'verify') == 'same')
        calls['one' if c == 1 else 'two'] += 1
        calls['total'] += c
    print(f"{st}: Apple calls per question {calls['total'] / n:.3f} (none {calls['none']}, one {calls['one']}, two {calls['two']}, of {n})")
    print(f'{st}: settled {n}, agree {agree} ({100 * agree / n:.1f}%), differ {len(diffs)}')
    for x in diffs:
        print(x)
    return diffs


if __name__ == '__main__':
    main(*sys.argv[1:4])
