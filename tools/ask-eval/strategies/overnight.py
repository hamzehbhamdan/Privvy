#!/usr/bin/env python3
"""The overnight comparison (Dec 16-17): any combination of the trained models, any showing rule, scored offline.

Inputs, made once per question set by the eval (tools/ask-eval):
- `ask-eval grade-all`: every question under every type, graded by code (no Apple). A combination's outcome is the
  line of the type it shows.
- `ask-eval probs`: one file per model part (or whole folder), every type's confidence, as the app reads it.
- Apple's checks for (question, type) pairs: from `ask-eval strategies` signals and `ask-eval checks` files.

A rule is a function of one question -> the type shown (or None) and the Apple calls it needed. Combinations of
parts are averaged as the app averages them (`AveragedClassifier.geometric`/`arithmetic`).

How a winner is picked: the most supported questions shown with right-of-shown at or above the bar (96%: a point
over the owner's 95%), on settled dev5 without the questions v8's templates near-copied. Because the search looks at
hundreds of settings, the number it finds is optimistic; `nested` gives an honest estimate of a whole search: dev
split in five, the search run on four fifths and its pick scored on the fifth left out, pooled over the five.

    python3 overnight.py DIR            # DIR holds gradeall.dev5.jsonl, probs/*.dev5.jsonl, checks*.jsonl
"""
import collections
import itertools
import json
import math
import os
import random
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
FIX = os.path.join(HERE, '..', 'Fixtures')


def jl(path):
    return [json.loads(x) for x in open(path, encoding='utf-8') if x.strip()]


class Data:
    def __init__(self, d, st='dev5', signals=(), leaked=None):
        self.G = {l['id']: l for l in jl(os.path.join(d, f'gradeall.{st}.jsonl'))}
        self.P = {}
        for f in sorted(os.listdir(os.path.join(d, 'probs'))):
            if f.endswith(f'.{st}.jsonl'):
                name = f[:-len(f'.{st}.jsonl')]
                self.P[name] = {l['id']: l['p'] for l in jl(os.path.join(d, 'probs', f))}
        fx = {q['id']: q for q in json.load(open(os.path.join(FIX, f'{st}.json'), encoding='utf-8'))}
        self.fx = fx
        self.C = {}
        for path in signals:
            for l in jl(path):
                for c in l['cands']:
                    g = c['code']
                    self.C[(l['id'], c['kind'])] = {k: g.get(k) for k in ('verify', 'answerCheck', 'match')}
        for f in sorted(os.listdir(d)):
            if f.startswith(f'checks.{st}') and f.endswith('.jsonl'):
                for c in jl(os.path.join(d, f)):
                    self.C[(c['id'], c['kind'])] = {k: c.get(k) for k in ('verify', 'answerCheck', 'match')}
        leaked = leaked or set()
        self.ids = [i for i in self.G if fx[i].get('labelSettled', True) and i not in leaked]
        self.missing = collections.Counter()

    def right(self, i, k):
        g = self.G[i]
        return bool(g['kinds'][k].get('right')) and not g['outside']

    def showable(self, i, k):
        return self.G[i]['kinds'][k]['stop'] in ('ok', 'askBack')

    def check(self, i, k, which):
        c = self.C.get((i, k))
        if c is None:
            self.missing[(i, k)] += 1
            return None
        v = c.get(which)
        return v['verdict'] if v else None


def combine(dists, weights, geometric=True):
    """`AveragedClassifier`'s average of the parts' confidences, as a dict, plus the order (surest first)."""
    present = [(d, w) for d, w in zip(dists, weights) if d and w > 0]
    total = sum(w for _, w in present)
    if total <= 0:
        return {}
    if not geometric:
        s = collections.defaultdict(float)
        for d, w in present:
            for k, p in d.items():
                s[k] += w * p
        return {k: v / total for k, v in s.items()}
    floor = 1e-9
    ids = set().union(*[d.keys() for d, _ in present])
    logs = dict.fromkeys(ids, 0.0)
    for d, w in present:
        p = {k: max(v, floor) for k, v in d.items()}
        z = sum(p.values())
        for k in ids:
            logs[k] += w * math.log(p.get(k, floor) / z) / total
    top = max(logs.values())
    e = {k: math.exp(v - top) for k, v in logs.items()}
    s = sum(e.values())
    return {k: v / s for k, v in e.items()}


def ranked(dist):
    return sorted(dist.items(), key=lambda kv: (-kv[1], kv[0]))


class Ensemble:
    """A named combination of parts, with each question's ranked confidences worked out once."""

    def __init__(self, data, parts, geometric=True):
        self.parts = parts  # {name: weight}
        self.name = ('geo ' if geometric else 'ari ') + ' '.join(f'{n}:{w:g}' for n, w in parts.items() if w)
        self.r = {}
        for i in data.ids:
            self.r[i] = ranked(combine([data.P[n][i] for n in parts], list(parts.values()), geometric))


# Rules. Each returns f(i) -> (type or None, apple calls).

def r_cut(data, ens, cut, margin=0.0):
    def f(i):
        if data.G[i].get('pre'):
            return None, 0
        r = ens.r[i]
        k, p = r[0]
        p2 = r[1][1] if len(r) > 1 else 0.0
        if k == 'none' or p < cut or p - p2 < margin or not data.showable(i, k):
            return None, 0
        return k, 0
    return f


def r_agree(data, ens, other, cut, cut_other=0.0):
    """Shown only when another combination's first type is the same (and at least `cut_other` sure)."""
    def f(i):
        k, calls = r_cut(data, ens, cut)(i)
        if k is None:
            return None, 0
        k2, p2 = other.r[i][0]
        return (k, 0) if k2 == k and p2 >= cut_other else (None, 0)
    return f


STRICT = {
    'match': lambda v: v.get('match') == 'same',
    'same': lambda v: v.get('verify') == 'same',
    'matchOrSame': lambda v: v.get('match') == 'same' or v.get('verify') == 'same',
    'answers': lambda v: v.get('answerCheck') == 'yes',
}


def r_layered(data, ens, lo, hi, strict='same', lenient=True, chooser=0.0):
    """Sure (hi and up): shown unless Apple's answer check says no or partly (when `lenient`). Unsure (lo to hi):
    shown when the strict check passes and the answer check says yes. `chooser`: when the first type fails below hi,
    the second (at `chooser` or more) is tried the same way."""
    ok = STRICT[strict]

    def verdicts(i, k):
        return {w: data.check(i, k, w) for w in ('verify', 'answerCheck', 'match')}

    def f(i):
        if data.G[i].get('pre'):
            return None, 0
        r = ens.r[i]
        (k, p) = r[0]
        calls = 0
        if k != 'none' and p >= hi and data.showable(i, k):
            if not lenient:
                return k, 0
            v = verdicts(i, k)
            return (k, 1) if v['answerCheck'] not in ('no', 'partly') else (None, 1)
        tries = [(k, p)] + ([r[1]] if chooser and len(r) > 1 else [])
        for j, (kk, pp) in enumerate(tries):
            if kk == 'none' or not data.showable(i, kk) or pp < (lo if j == 0 else chooser):
                continue
            v = verdicts(i, kk)
            calls += 2 if strict in ('matchOrSame',) else 1
            calls += 1  # the answer check
            if ok(v) and v['answerCheck'] == 'yes':
                return kk, calls
        return None, calls
    return f


def score(data, f, ids=None):
    ids = data.ids if ids is None else ids
    shown = right = sup_shown = apple = 0
    wrong = []
    for i in ids:
        k, a = f(i)
        apple += a
        if k is None:
            continue
        shown += 1
        ok = data.right(i, k)
        right += ok
        sup_shown += not data.G[i]['outside']
        if not ok:
            wrong.append(i)
    sup = sum(1 for i in ids if not data.G[i]['outside'])
    return {'n': len(ids), 'shown': shown, 'right': right, 'ros': right / shown if shown else 0.0,
            'sup': sup, 'supShownN': sup_shown, 'supShown': sup_shown / sup if sup else 0.0,
            'apple': apple / len(ids) if ids else 0.0, 'wrong': wrong}


def wilson(k, n, z=1.96):
    if n == 0:
        return 0, 0
    p = k / n
    d = 1 + z * z / n
    c = p + z * z / (2 * n)
    r = z * math.sqrt(p * (1 - p) / n + z * z / (4 * n * n))
    return (c - r) / d, (c + r) / d


def pick(data, rules, ids, bar):
    best = None
    for name, f in rules:
        s = score(data, f, ids)
        if s['ros'] >= bar and (best is None or (s['supShown'], -s['apple']) > (best[1]['supShown'], -best[1]['apple'])):
            best = (name, s, f)
    return best


def folds(data, k=5, seed=7):
    """Five folds, each writer's questions spread over all five."""
    by = collections.defaultdict(list)
    for i in data.ids:
        by[data.fx[i].get('writer') or i.split('-')[0]].append(i)
    out = [[] for _ in range(k)]
    rng = random.Random(seed)
    for w in sorted(by):
        xs = sorted(by[w])
        rng.shuffle(xs)
        for j, i in enumerate(xs):
            out[j % k].append(i)
    return out


def nested(data, rules, bar, k=5):
    """The search's honest number: picked on four fifths, scored on the fifth left out, pooled."""
    fs = folds(data, k)
    tot = collections.Counter()
    picks = []
    for j in range(k):
        test = fs[j]
        train = [i for jj, f in enumerate(fs) if jj != j for i in f]
        b = pick(data, rules, train, bar)
        if b is None:
            picks.append('-')
            tot['sup'] += sum(1 for i in test if not data.G[i]['outside'])
            continue
        s = score(data, b[2], test)
        picks.append(b[0])
        for key in ('shown', 'right', 'supShownN', 'sup'):
            tot[key] += s[key]
        tot['apple'] += s['apple'] * len(test)
        tot['n'] += len(test)
    ros = tot['right'] / tot['shown'] if tot['shown'] else 0
    lo, hi = wilson(tot['right'], tot['shown'])
    return {'ros': ros, 'lo': lo, 'hi': hi, 'supShown': tot['supShownN'] / tot['sup'] if tot['sup'] else 0,
            'wrong': tot['shown'] - tot['right'], 'apple': tot['apple'] / max(tot['n'], 1), 'picks': picks}


def row(name, s):
    lo, hi = wilson(s['right'], s['shown'])
    return (f"{name:72} sup {100 * s['supShown']:5.1f}%  right {100 * s['ros']:5.1f}% ({100 * lo:.1f}-{100 * hi:.1f})"
            f"  wrong {len(s['wrong']):3}  apple/q {s['apple']:.2f}")


CUTS = (0.5, 0.6, 0.65, 0.7, 0.75, 0.8, 0.85, 0.9, 0.95)
MARGINS = (0.0, 0.2, 0.4)


def cut_rules(data, ensembles, cuts=CUTS, margins=MARGINS):
    return [(f'{e.name} cut={c} margin={m}', r_cut(data, e, c, m)) for e in ensembles for c in cuts for m in margins]


def layered_rules(data, ensembles, los=(0.3, 0.5, 0.6), his=(0.7, 0.8, 0.9, 0.95), stricts=('same', 'match', 'matchOrSame'),
                  choosers=(0.0, 0.2)):
    out = []
    for e in ensembles:
        for lo, hi, st, ch in itertools.product(los, his, stricts, choosers):
            if hi > lo:
                out.append((f'{e.name} layered lo={lo} hi={hi} strict={st} chooser={ch}', r_layered(data, e, lo, hi, st, True, ch)))
    return out


def weight_grid(names, values=(0, 0.5, 1, 2)):
    for ws in itertools.product(values, repeat=len(names)):
        if any(ws):
            yield dict(zip(names, ws))


def votes(data, i, k, voters):
    """How many single parts put type `k` first."""
    return sum(1 for v in voters if ranked(data.P[v][i])[0][0] == k)


def r_vote(data, ens, voters, need, cut, sure_cut=1.01):
    """Shown when at least `need` of the voters put the combination's first type first and it's at `cut` or more
    (or at `sure_cut` or more with any vote)."""
    def f(i):
        if data.G[i].get('pre'):
            return None, 0
        k, p = ens.r[i][0]
        if k == 'none' or not data.showable(i, k):
            return None, 0
        if p >= sure_cut or (p >= cut and votes(data, i, k, voters) >= need):
            return k, 0
        return None, 0
    return f


def r_vote_layered(data, ens, voters, need, cut, lo, strict='same', lenient=True):
    """Sure when `need` voters agree at `cut` or more (then only the answer check can stop it); otherwise from `lo`
    Apple's strict check and answer check must both pass."""
    ok = STRICT[strict]

    def f(i):
        if data.G[i].get('pre'):
            return None, 0
        k, p = ens.r[i][0]
        if k == 'none' or not data.showable(i, k):
            return None, 0
        v = {w: data.check(i, k, w) for w in ('verify', 'answerCheck', 'match')}
        if p >= cut and votes(data, i, k, voters) >= need:
            if not lenient:
                return k, 0
            return (k, 1) if v['answerCheck'] not in ('no', 'partly') else (None, 1)
        if p < lo:
            return None, 0
        calls = 3 if strict == 'matchOrSame' else 2
        return (k, calls) if ok(v) and v['answerCheck'] == 'yes' else (None, calls)
    return f


def details(data, i, k, key):
    return [d.split('=', 1)[1] for d in data.G[i]['kinds'][k].get('details', []) if d.split('=')[0] == key]


def unused_thing(data, i, k):
    """The question names a category or store (as the spending reader finds it) and the shown type reads none: the
    answer would leave out part of what was asked. Code only (no Apple, no tagger)."""
    return bool(details(data, i, 'spendOn', 'things')) and not (
        details(data, i, k, 'things') + details(data, i, k, 'streams') + details(data, i, k, 'accounts'))


def gated(data, f, gate):
    def g(i):
        k, calls = f(i)
        if k is not None and gate(data, i, k):
            return None, calls
        return k, calls
    return g


def missing_pairs(data, ensembles, path, top=2, floor=0.2):
    """(question, type) pairs some ensemble might show that have no Apple check yet, for `ask-eval checks`."""
    need = set()
    for e in ensembles:
        for i in e.r:
            for k, p in e.r[i][:top]:
                if k != 'none' and p >= floor and data.showable(i, k) and (i, k) not in data.C:
                    need.add((i, k))
    with open(path, 'w') as fh:
        for i, k in sorted(need):
            fh.write(json.dumps({'id': i, 'kind': k}) + '\n')
    return len(need)
