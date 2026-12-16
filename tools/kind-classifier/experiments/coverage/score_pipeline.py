"""Scores `ask-eval pipeline` output (classifier version, v2) at a cutoff, type level, the app's path.
   python3 score_pipeline.py OUT.jsonl CUTOFF [--exclude LEAKS.json] [--by-prefix]"""
import json, sys
a = sys.argv[1:]
path, cut = a[0], float(a[1])
drop = set(json.load(open(a[a.index('--exclude') + 1]))) if '--exclude' in a else set()
rows = [json.loads(x) for x in open(path) if x.strip()]
rows = [r for r in rows if r['id'] not in drop]
def ok(r, t): return not r['outside'] and t in [r['kind']] + (r.get('also') or [])
def score(rs):
    sup = [r for r in rs if not r['outside']]; nn = len(rs) - len(sup)
    shown = right = shown_sup = none_shown = tap1 = 0
    for r in rs:
        v = r['v2']
        if v['outcome'] != 'answered':
            continue
        if (r.get('confidence') or 0) >= cut:
            shown += 1; right += ok(r, v['type'])
            if r['outside']: none_shown += 1
            else: shown_sup += 1
        elif not r['outside'] and ok(r, v['type']):
            tap1 += 1
    S = len(sup)
    return (f"n {len(rs):4d}  cov_sup {100*shown_sup/S:5.1f}  cov_all {100*shown/len(rs):5.1f}  "
            f"ros {100*right/shown if shown else 0:5.1f}  wrong {shown-right:3d}  "
            f"none_ok {100*(nn-none_shown)/nn if nn else 0:5.1f} ({nn-none_shown}/{nn})  tap1 {100*tap1/S:4.1f}")
print(f'{path.split("/")[-1]} @{cut}{" leak-free" if drop else ""}: {score(rows)}')
if '--by-prefix' in a:
    for p in sorted({r['id'].split('-')[0] for r in rows}):
        print(f'   {p}: {score([r for r in rows if r["id"].startswith(p + "-")])}')
