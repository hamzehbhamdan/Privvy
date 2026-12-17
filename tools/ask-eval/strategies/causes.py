#!/usr/bin/env python3
"""Why supported questions aren't shown, or are shown wrong, under one setup (Dec 16 night, after blind6).

    python3 causes.py DIR SET PARTS [--rule layered|cut] [--show CAUSE[,CAUSE]]

DIR is the overnight scratch folder (gradeall/probs/checks files), SET a fixture name, PARTS comma-separated probs
names (e.g. w8,h8,c8). Counts only, by writer; `--show` lists the questions of the named causes and is refused for
sealed sets (blind*), whose questions stay unread.
"""
import collections
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from overnight import Data, Ensemble, gated, r_cut, r_layered, unused_thing  # noqa: E402

NOT_SHOWN = ('pre', 'says none', 'reading', 'wrong type', 'under cutoff', 'Apple check', 'gate')
WRONG = ('figures', 'wrong type', 'unsupported answered')


def labelled(fx):
    return [fx.get('kind') or 'none'] + list(fx.get('kindAlso') or [])


def cause(d, ens, rule, i):
    """One supported question's cause, or None when it's shown right."""
    g, fx = d.G[i], d.fx[i]
    k, _ = rule(i)
    if k is not None:
        if d.right(i, k):
            return None
        return 'figures' if k in labelled(fx) else 'wrong type'
    if g.get('pre'):
        return 'pre'
    if not any(d.right(i, kk) for kk in labelled(fx) if kk in g['kinds']):
        return 'reading'
    top, p = ens.r[i][0]
    if top == 'none':
        return 'says none'
    if not d.right(i, top):
        return 'wrong type'
    base, _ = BASE(i)
    if base is None:
        return 'under cutoff' if p < LO else 'Apple check'
    return 'gate'


def main():
    args = sys.argv[1:]
    show = []
    if '--show' in args:
        j = args.index('--show')
        show = args[j + 1].split(',')
        del args[j:j + 2]
    kind = 'layered'
    if '--rule' in args:
        j = args.index('--rule')
        kind = args[j + 1]
        del args[j:j + 2]
    d_, st, parts = args[0], args[1], args[2].split(',')
    if show and st.startswith('blind'):
        sys.exit('blind sets stay unread: counts only')
    d = Data(d_, st)
    d.ids = list(d.G)
    ens = Ensemble(d, {p: 1 for p in parts})
    global BASE, LO
    if kind == 'cut':
        LO = 0.8
        BASE = r_cut(d, ens, 0.8)
        rule = BASE
    else:
        LO = 0.6
        BASE = r_layered(d, ens, 0.6, 0.7, 'same')
        rule = gated(d, BASE, unused_thing)
    by = collections.defaultdict(collections.Counter)
    items = collections.defaultdict(list)
    for i in d.ids:
        fx = d.fx[i]
        w = fx.get('writer') or i.split('-')[0]
        if d.G[i]['outside']:
            k, _ = rule(i)
            if k is not None:
                by[w]['unsupported answered'] += 1
                by['all']['unsupported answered'] += 1
                items['unsupported answered'].append((i, k))
            by[w]['unsupported'] += 1
            by['all']['unsupported'] += 1
            continue
        by[w]['supported'] += 1
        by['all']['supported'] += 1
        c = cause(d, ens, rule, i)
        if c is None:
            by[w]['shown right'] += 1
            by['all']['shown right'] += 1
            continue
        shown = rule(i)[0] is not None
        key = ('wrong: ' if shown else 'not shown: ') + c
        by[w][key] += 1
        by['all'][key] += 1
        items[c if not shown else 'wrong ' + c].append((i, rule(i)[0]))
    keys = ['supported', 'shown right'] + ['not shown: ' + c for c in NOT_SHOWN] + \
           ['wrong: ' + c for c in WRONG[:2]] + ['unsupported', 'unsupported answered']
    ws = sorted(w for w in by if w != 'all') + ['all']
    print(f'{st} {",".join(parts)} {kind}:')
    print(f'{"":26}' + ''.join(f'{w:>7}' for w in ws))
    for k in keys:
        print(f'{k:26}' + ''.join(f'{by[w][k]:7d}' for w in ws))
    for c in show:
        print(f'\n## {c} ({len(items[c])})')
        for i, k in items[c]:
            fx, g = d.fx[i], d.G[i]
            r = ens.r[i][:3]
            print(f'- {i}: {fx["question"]!r}')
            print(f'    label {"/".join(labelled(fx))} figures {fx.get("figures")} any {fx.get("figuresAnyOf")}')
            print('    top ' + ', '.join(f'{kk} {pp:.2f}' for kk, pp in r) + (f'; shown {k}' if k else ''))
            for kk in dict.fromkeys(labelled(fx) + [r[0][0]] + ([k] if k else [])):
                if kk in g['kinds']:
                    x = g['kinds'][kk]
                    print(f'    {kk}: stop {x.get("stop")} {x.get("details")} -> {(x.get("answer") or "")[:220]!r}')


if __name__ == '__main__':
    main()
