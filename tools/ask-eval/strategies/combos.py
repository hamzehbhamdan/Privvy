#!/usr/bin/env python3
"""Every combination of the strategies round, scored from `ask-eval strategies` signal files (PLAN.md).

    python3 tools/ask-eval/strategies/combos.py SIGNALS.jsonl [...] [--best] [--only K0,K4] [--wrong NAME]
        [--fixture F.json [--settled]] [--train DEV.jsonl]

Each combination decides, per question, which candidate (if any) to show; the candidate's grade was worked out by
the harness (strict: figures, honesty and the type). Printed per combination: all questions shown, right of shown
with its 95% range, wrong count, supported questions shown, Apple calls per question and the added seconds.
--best applies PLAN.md's rule: right of shown >= 97%, then the most supported shown, then fewer Apple calls.
"""
import itertools
import json
import math
import sys


def load(paths):
    return [json.loads(x) for p in paths for x in open(p, encoding='utf-8') if x.strip()]


def wilson(k, n, z=1.96):
    if n == 0:
        return 0, 0
    p = k / n
    d = 1 + z * z / n
    c = p + z * z / (2 * n)
    r = z * math.sqrt(p * (1 - p) / n + z * z / (4 * n * n))
    return (c - r) / d, (c + r) / d


def cand(l, via):
    return next((c for c in l['cands'] if via in c['via']), None)


def showable(g):
    return g is not None and g['stop'] in ('ok', 'askBack')


def top_conf(l):
    return l['clf'][0]['confidence'] if l['clf'] else 0.0


def same(g):
    v = g.get('verify') if g else None
    return bool(v) and v['verdict'] == 'same'


def answers(g, partly=False):
    """Apple's answer check: the answer gives what was asked (or, with partly, at least some of it)."""
    v = g.get('answerCheck') if g else None
    return bool(v) and (v['verdict'] == 'yes' or (partly and v['verdict'] == 'partly'))


def match(g):
    """Apple's check of the restated question and the answer together, read by today's date."""
    v = g.get('match') if g else None
    return bool(v) and v['verdict'] == 'same'


CHECKS = {
    'same': same,
    'match': match,
    'matchOrSame': lambda g: match(g) or same(g),
    'answers': lambda g: answers(g),
    'answersPartly': lambda g: answers(g, True),
    'both': lambda g: same(g) and answers(g),
    'either': lambda g: same(g) or answers(g),
}


def nearness(l, which='nearC'):
    hits = l.get(which) or []
    sup = max((h['sim'] for h in hits if h['kind'] != 'none'), default=0.0)
    non = max((h['sim'] for h in hits if h['kind'] == 'none'), default=0.0)
    return sup - non


def none_share(l, which='nearC', k=10):
    hits = (l.get(which) or [])[:k]
    return sum(1 for h in hits if h['kind'] == 'none') / max(len(hits), 1)


# Each combination: a function of one line -> (graded candidate to show, or None; Apple calls it needed).
def k0(cut):
    def f(l):
        c = cand(l, 'clf1')
        if l.get('pre') or not c or top_conf(l) < cut or not showable(c['code']):
            return None, 0
        return c['code'], 0
    return f


def k1(cut, which, margin, share):
    base = k0(cut)
    def f(l):
        g, a = base(l)
        if g is None:
            return None, 0
        if nearness(l, which) < margin or none_share(l, which) > share:
            return None, 0
        return g, 0
    return f


def k2(inner):
    def f(l):
        g, a = inner(l)
        if g is None or g.get('unread'):
            return None, a
        return g, a
    return f


def k3(inner, key, floor):
    def f(l):
        g, a = inner(l)
        if g is None or (g.get(key) or 0) < floor:
            return None, a
        return g, a
    return f


def k4(cut):
    def f(l):
        c = cand(l, 'clf1')
        if l.get('pre') or not c or top_conf(l) < cut or not showable(c['code']):
            return None, 0
        return (c['code'], 1) if same(c['code']) else (None, 1)
    return f


PERIOD_SLOTS = {'period', 'monthPair', 'span', 'window', 'month'}
PERIOD_KINDS = {'spendAverage', 'incomeAverage', 'cashFlow', 'monthRank'}


def fields_ok(l, c):
    """No field Apple read that code reads differently, among the fields this candidate's type uses."""
    fc = l.get('fieldCheck') or {}
    slots = set(c.get('slots') or [])
    uses = {'period': bool(slots & PERIOD_SLOTS) or c['kind'] in PERIOD_KINDS,
            'place': bool(slots & {'thing', 'things2', 'stream', 'streams2'}),
            'account': bool(slots & {'account', 'accounts2'})}
    return not any(fc.get(f) == 'disagree' and uses[f] for f in uses)


def kf(cut):
    """K0, and Apple's details don't disagree with code's (one Apple call)."""
    def f(l):
        c = cand(l, 'clf1')
        if l.get('pre') or not c or top_conf(l) < cut or not showable(c['code']):
            return None, 1
        return (c['code'], 1) if fields_ok(l, c) else (None, 1)
    return f


def k4band(lo, hi, check='same'):
    """Shown without Apple at `hi` and up; between `lo` and `hi` only if Apple's check passes."""
    ok = CHECKS[check]
    n = 2 if check in ('both', 'either', 'matchOrSame') else 1
    def f(l):
        c = cand(l, 'clf1')
        conf = top_conf(l)
        if l.get('pre') or not c or conf < lo or not showable(c['code']):
            return None, 0
        if conf >= hi:
            return c['code'], 0
        return (c['code'], n) if ok(c['code']) else (None, n)
    return f


def k5(cut, floor, within3, rewrite, use_fields):
    """A sure classifier pick checked by Apple; below the cutoff (down to `floor`), Apple's pick among the candidates
    (R's examples in hand), checked too. `rewrite`: where code couldn't read a detail Apple found, the reading with
    Apple's words in their place. `use_fields`: Apple's details mustn't disagree with code's."""
    def choose(l, c):
        g = c['code']
        r = c.get('rewritten')
        if use_fields and not fields_ok(l, c):
            return None
        if rewrite and r and showable(r) and same(r):
            return r
        return g if showable(g) and same(g) else None
    def f(l):
        if l.get('pre'):
            return None, 0
        calls = 1 if (rewrite or use_fields) else 0
        c1 = cand(l, 'clf1')
        if c1 and top_conf(l) >= cut:
            g = choose(l, c1)
            return (g, calls + 1) if g is not None else (None, calls + 1)
        if top_conf(l) < floor:
            return None, calls
        calls += 1  # the pick
        p = cand(l, 'apple')
        if p is None:
            return None, calls
        if within3 and not any(v in p['via'] for v in ('clf1', 'clf2', 'clf3')):
            return None, calls
        g = choose(l, p)
        return (g, calls + 1) if g is not None else (None, calls + 1)
    return f


def k8(lo, hi, upper, band, which=None, margin=None):
    """Layered: at `hi` and up, shown unless the lenient check (`upper`) fails; between `lo` and `hi`, shown only if
    the strict check (`band`) passes. Optionally R's nearness guard first (no Apple)."""
    up, mid = CHECKS[upper], CHECKS[band]
    n_mid = 2 if band in ('both', 'either', 'matchOrSame') else 1
    def f(l):
        c = cand(l, 'clf1')
        conf = top_conf(l)
        if l.get('pre') or not c or conf < lo or not showable(c['code']):
            return None, 0
        if which and nearness(l, which) < margin:
            return None, 0
        g = c['code']
        if conf >= hi:
            return (g, 1) if up(g) else (None, 1)
        return (g, n_mid + 1) if (mid(g) and (band == 'both' or up(g))) else (None, n_mid + 1)
    return f


def k9(lo, hi, upper, band, lo2, none_hi):
    """K8 plus a chooser for close calls. At `hi` and up the classifier's pick is shown unless the lenient check fails.
    Below it (down to `lo`), or when its top is "none" at under `none_hi`, the first two types are each checked
    (strict `band`, plus `upper`) and the first that passes is shown; the second needs `lo2` or more. Apple calls:
    the checks run on each candidate looked at."""
    up, mid = CHECKS[upper], CHECKS[band]
    n_mid = 2 if band in ('both', 'either', 'matchOrSame') else 1
    def passes(g):
        return showable(g) and mid(g) and (band == 'both' or up(g))
    def f(l):
        if l.get('pre') or not l['clf']:
            return None, 0
        first = l['clf'][0]
        second = l['clf'][1] if len(l['clf']) > 1 else None
        c1, c2 = cand(l, 'clf1'), cand(l, 'clf2')
        calls = 0
        if first['id'] == 'none':
            if first['confidence'] >= none_hi or not second or second['confidence'] < lo2 or not c2:
                return None, 0
            return ((c2['code'], n_mid + 1) if passes(c2['code']) else (None, n_mid + 1))
        conf = first['confidence']
        if conf >= hi and c1 and showable(c1['code']):
            return (c1['code'], 1) if up(c1['code']) else (None, 1)
        if conf < lo:
            return None, 0
        if c1 and showable(c1['code']):
            calls += n_mid + 1
            if passes(c1['code']):
                return c1['code'], calls
        if second and second['id'] != 'none' and second['confidence'] >= lo2 and c2 and showable(c2['code']):
            calls += n_mid + 1
            if passes(c2['code']):
                return c2['code'], calls
        return None, calls
    return f


COMBOS = {}
for cut in (0.7, 0.75, 0.8, 0.85, 0.9, 0.95):
    COMBOS[f'K0 cut={cut}'] = k0(cut)
    for which in ('nearC', 'nearS'):
        for margin in (-0.05, 0.0, 0.02, 0.05):
            for share in (0.3, 0.5, 1.0):
                COMBOS[f'K1 cut={cut} {which} margin={margin} noneShare<={share}'] = k1(cut, which, margin, share)
    COMBOS[f'K2 cut={cut}'] = k2(k0(cut))
    for key in ('simC', 'simS'):
        for floor in (0.6, 0.7, 0.8, 0.85, 0.9):
            COMBOS[f'K3 cut={cut} {key}>={floor}'] = k3(k0(cut), key, floor)
    COMBOS[f'K4 cut={cut}'] = k4(cut)
    COMBOS[f'KF cut={cut}'] = kf(cut)
    for floor in (0.0, 0.3, 0.5):
        for within3 in (True, False):
            for rw in (False, True):
                for uf in (False, True):
                    name = ('K6' if rw else 'K5') + ('F' if uf else '')
                    COMBOS[f'{name} cut={cut} floor={floor} within3={within3}'] = k5(cut, floor, within3, rw, uf)
for lo in (0.3, 0.5, 0.7):
    for hi in (0.75, 0.8, 0.85, 0.9, 0.95, 0.98):
        if hi <= lo:
            continue
        for upper in ('answers', 'answersPartly', 'match'):
            for band in ('same', 'both', 'match', 'matchOrSame'):
                COMBOS[f'K8 lo={lo} hi={hi} upper={upper} band={band}'] = k8(lo, hi, upper, band)
                for which, margin in (('nearS', -0.05), ('nearS', 0.0), ('nearC', 0.0)):
                    COMBOS[f'K8 lo={lo} hi={hi} upper={upper} band={band} {which}>={margin}'] = \
                        k8(lo, hi, upper, band, which, margin)
for lo in (0.3, 0.5):
    for hi in (0.9, 0.95, 0.98):
        for upper in ('answers', 'answersPartly', 'match'):
            for band in ('same', 'both', 'match', 'matchOrSame'):
                for lo2 in (0.1, 0.2, 0.3):
                    for none_hi in (0.0, 0.6, 0.8, 1.01):
                        COMBOS[f'K9 lo={lo} hi={hi} upper={upper} band={band} lo2={lo2} noneBelow={none_hi}'] = \
                            k9(lo, hi, upper, band, lo2, none_hi)
for check in CHECKS:
    for lo in (0.3, 0.5, 0.6, 0.7, 0.8):
        for hi in (0.9, 0.95, 0.98, 0.99, 1.01):
            name = 'K4band' if check == 'same' else f'K4band[{check}]'
            COMBOS[f'{name} lo={lo} hi={hi}'] = k4band(lo, hi, check)



# K7: a learned gate. A small logistic model over the signals says how likely the classifier's pick, as read, is
# right; shown above a threshold. Without --train, each dev question's chance comes from a model fit on the other
# four fifths (5-fold), so no question is scored by a model that saw it; with --train DEV.jsonl the model is fit on
# all of dev and applied to the set scored (blind5). A dozen weights: shippable as is.

def feats(l, c, apple):
    g = c['code']
    conf = top_conf(l)
    second = l['clf'][1]['confidence'] if len(l['clf']) > 1 else 0.0
    near = l.get('nearC') or []
    same_kind = sum(1 for h in near[:10] if h['kind'] == c['kind']) / max(len(near[:10]), 1)
    x = [1.0, conf, conf - second, nearness(l, 'nearC'), nearness(l, 'nearS'), none_share(l, 'nearC'),
         none_share(l, 'nearS'), same_kind, g.get('simC') or 0.0, g.get('simS') or 0.0,
         1.0 if g['stop'] == 'askBack' else 0.0, 1.0 if g.get('unread') else 0.0]
    if apple:
        v = g.get('verify') or {}
        fc = l.get('fieldCheck') or {}
        x += [1.0 if v.get('verdict') == 'same' else 0.0, 1.0 if v.get('verdict') == 'different' else 0.0,
              1.0 if (l.get('pick') or {}).get('kind') == c['kind'] else 0.0,
              1.0 if fc.get('period') == 'disagree' else 0.0, 1.0 if fc.get('place') == 'disagree' else 0.0,
              0.0 if fields_ok(l, c) else 1.0,
              1.0 if answers(g) else 0.0, 1.0 if (g.get('answerCheck') or {}).get('verdict') == 'partly' else 0.0]
    return x


def fit(X, y, l2=0.05, steps=3000, lr=0.5):
    """Plain logistic regression by gradient descent, features standardized on the training rows."""
    d = len(X[0])
    mu = [sum(r[j] for r in X) / len(X) for j in range(d)]
    sd = [max((sum((r[j] - mu[j]) ** 2 for r in X) / len(X)) ** 0.5, 1e-6) for j in range(d)]
    mu[0], sd[0] = 0.0, 1.0
    Z = [[(r[j] - mu[j]) / sd[j] for j in range(d)] for r in X]
    w = [0.0] * d
    for _ in range(steps):
        grad = [0.0] * d
        for z, t in zip(Z, y):
            p = 1 / (1 + math.exp(-max(min(sum(a * b for a, b in zip(w, z)), 30), -30)))
            for j in range(d):
                grad[j] += (p - t) * z[j]
        for j in range(d):
            w[j] -= lr * (grad[j] / len(Z) + (l2 * w[j] if j else 0.0))
    def prob(r):
        z = [(r[j] - mu[j]) / sd[j] for j in range(d)]
        return 1 / (1 + math.exp(-max(min(sum(a * b for a, b in zip(w, z)), 30), -30)))
    return prob


def gate_rows(lines, apple):
    rows = []
    for l in lines:
        c = cand(l, 'clf1')
        if l.get('pre') or not c or not showable(c['code']):
            rows.append(None)
            continue
        rows.append((feats(l, c, apple), 1.0 if (c['code'].get('right') and not l['outside']) else 0.0, c))
    return rows


def gate_probs(lines, apple, train=None):
    rows = gate_rows(lines, apple)
    probs = [None] * len(lines)
    if train is not None:
        tr = [r for r in gate_rows(train, apple) if r]
        prob = fit([r[0] for r in tr], [r[1] for r in tr])
        return [prob(r[0]) if r else None for r in rows]
    idx = [i for i, r in enumerate(rows) if r]
    for k in range(5):
        test = [i for n, i in enumerate(idx) if n % 5 == k]
        tr = [rows[i] for n, i in enumerate(idx) if n % 5 != k]
        prob = fit([r[0] for r in tr], [r[1] for r in tr])
        for i in test:
            probs[i] = prob(rows[i][0])
    return probs


def k7(probs_by_id, thr, apple):
    def f(l):
        c = cand(l, 'clf1')
        p = probs_by_id.get(l['id'])
        if p is None:
            return None, 0
        calls = 4 if apple else 0
        return (c['code'], calls) if p >= thr else (None, calls)
    return f


def score(lines, f):
    shown = right = sup_shown = apple = 0
    secs = 0.0
    wrong = []
    for l in lines:
        g, a = f(l)
        apple += a
        if g is None:
            continue
        shown += 1
        ok = bool(g.get('right')) and not l['outside']
        right += ok
        sup_shown += not l['outside']
        if not ok:
            wrong.append(l['id'])
    n = len(lines)
    sup = sum(1 for l in lines if not l['outside'])
    lo, hi = wilson(right, shown)
    return {'n': n, 'shown': shown, 'right': right, 'ros': right / shown if shown else 0, 'lo': lo, 'hi': hi,
            'wrong': wrong, 'supShown': sup_shown / sup if sup else 0, 'cov': shown / n if n else 0,
            'apple': apple / n if n else 0}


def main():
    args = sys.argv[1:]
    def opt(name):
        return args[args.index(name) + 1] if name in args else None
    skip = {opt('--train'), opt('--fixture')}
    paths = [a for a in args if a.endswith('.jsonl') and a not in skip]
    lines = load(paths)
    if opt('--fixture'):
        settled = {q['id']: q.get('labelSettled', True) for q in json.load(open(opt('--fixture'), encoding='utf-8'))}
        if '--settled' in args:
            lines = [l for l in lines if settled.get(l['id'], True)]
    train = load([opt('--train')]) if opt('--train') else None
    only = opt('--only').split(',') if opt('--only') else None
    combos = dict(COMBOS)
    if not only or any(o.startswith('K7') for o in only):
        for apple in (False, True):
            probs = dict(zip((l['id'] for l in lines), gate_probs(lines, apple, train)))
            for thr in (0.5, 0.6, 0.7, 0.75, 0.8, 0.85, 0.9, 0.93, 0.95):
                combos[f"{'K7A' if apple else 'K7'} thr={thr}"] = k7(probs, thr, apple)
    results = []
    for name, f in combos.items():
        if only and not any(name.startswith(o + ' ') for o in only):
            continue
        results.append((name, score(lines, f)))
    print(f'{len(lines)} questions, {sum(1 for l in lines if l["outside"])} unsupported')
    def row(name, s):
        return (f"{name:58} shown {100 * s['cov']:5.1f}%  right {100 * s['ros']:5.1f}% ({100 * s['lo']:.1f}-{100 * s['hi']:.1f})"
                f"  wrong {len(s['wrong']):3}  supported shown {100 * s['supShown']:5.1f}%  apple/q {s['apple']:.2f}")
    if '--best' in args:
        for family in ('no Apple', 'with Apple'):
            pool = [(n, s) for n, s in results if ((s['apple'] == 0) == (family == 'no Apple'))]
            ok = [(n, s) for n, s in pool if s['ros'] >= 0.97]
            ok.sort(key=lambda x: (-x[1]['supShown'], x[1]['apple']))
            print(f'Best {family} (right of shown >= 97%, most supported shown):')
            for n, s in ok[:8]:
                print('  ' + row(n, s))
    else:
        for n, s in results:
            print(row(n, s))
    if opt('--wrong'):
        s = dict(results).get(opt('--wrong'))
        if s:
            print(f"{opt('--wrong')}: wrong ids: " + ', '.join(s['wrong']))


if __name__ == '__main__':
    main()
