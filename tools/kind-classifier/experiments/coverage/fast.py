"""Exact app-path scoring without rerunning TypedAsk: every dev question was run once per possible type
(forced/out.TYPE.SET.jsonl), so a classifier's top type gives its app outcome by lookup.

As a module: load(set) -> items, outcome(set, id, label) -> v2 result dict; evaluate(...) as in policy.py.
"""
import json
from collections import defaultdict

S = '/Users/someone/scratch/exp'
_forced = {}
_apple = {}


def forced(st):
    if st not in _forced:
        labels = json.load(open(f'{S}/forced/labels.json'))
        m = {}
        for L in labels:
            for x in open(f'{S}/forced/out.{L}.{st}.jsonl'):
                if x.strip():
                    o = json.loads(x)
                    m[(o['id'], L)] = o['v2']
        _forced[st] = m
    return _forced[st]


def apple_kinds(st):
    """Apple's own kind pick per id, from a full pipeline run with the Apple cache (v6.SET.jsonl)."""
    if st not in _apple:
        _apple[st] = {}
        for x in open(f'{S}/pipe/v6.{st}.jsonl'):
            if x.strip():
                o = json.loads(x)
                _apple[st][o['id']] = o.get('apple')
    return _apple[st]


def preds(path):
    return {json.loads(x)['id']: json.loads(x) for x in open(path) if x.strip()}


def ok(d, t):
    return not d['outside'] and t in [d['kind']] + (d.get('also') or [])


def rows(st, P, conf_field=None):
    """One row per question: (pred line, top label, confidence, app result for that label, apple pick)."""
    F = forced(st)
    A = apple_kinds(st)
    out = []
    for id_, d in P.items():
        top = d['top'][0]
        c = d.get(conf_field, top['p']) if conf_field else top['p']
        out.append((d, top['label'], c, F[(id_, top['label'])], A.get(id_)))
    return out


def evaluate(R, show, k_tap=2):
    sup = [r for r in R if not r[0]['outside']]
    nn = len(R) - len(sup)
    shown = right = shown_sup = none_shown = tap1 = tap2 = 0
    for d, lab, c, v2, ap in R:
        if v2['outcome'] != 'answered':
            continue
        if show(d, lab, c, ap):
            shown += 1
            right += ok(d, lab)
            if d['outside']:
                none_shown += 1
            else:
                shown_sup += 1
        elif not d['outside']:
            top = [t['label'] for t in d['top'] if t['label'] != 'none']
            tap1 += bool(top) and ok(d, top[0])
            tap2 += any(ok(d, t) for t in top[:k_tap])
    Sn = len(sup)
    return dict(n=len(R), cov_all=100 * shown / len(R), cov_sup=100 * shown_sup / Sn, ros=100 * right / shown if shown else 0,
                wrong=shown - right, none_ok=100 * (nn - none_shown) / nn if nn else 0, tap1=100 * tap1 / Sn,
                tap2=100 * tap2 / Sn, after_tap=100 * (right + tap2) / Sn, shown=shown)


def cutoff(c):
    return lambda d, lab, conf, ap: conf >= c


def frontier(R, target):
    """Most supported coverage one cutoff gives with right of shown >= target (in-sample)."""
    cand = sorted((r for r in R if r[3]['outcome'] == 'answered'), key=lambda r: -r[2])
    best = None
    good = 0
    sup_shown = 0
    Sn = sum(1 for r in R if not r[0]['outside'])
    for k, r in enumerate(cand, 1):
        good += ok(r[0], r[1])
        sup_shown += not r[0]['outside']
        if good / k >= target / 100:
            best = (r[2], 100 * sup_shown / Sn, k - good)
    return best


def fmt(name, r):
    return (f"{name:34s} cov_all {r['cov_all']:5.1f}  cov_sup {r['cov_sup']:5.1f}  ros {r['ros']:5.1f}  wrong {r['wrong']:3d}"
            f"  none_ok {r['none_ok']:5.1f}  tap1 {r['tap1']:4.1f}  tap2 {r['tap2']:4.1f}")
