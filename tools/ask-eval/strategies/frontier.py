"""The trade-off frontier of every combination: python3 frontier.py STRATEGIES_DIR SIGNALS.jsonl FIXTURE.json [--settled]."""
import json, sys
sys.path.insert(0, sys.argv[1])
import combos as C
lines = C.load([sys.argv[2]])
fx = {q['id']: q for q in json.load(open(sys.argv[3]))}
settled = '--settled' in sys.argv
if settled:
    lines = [l for l in lines if fx[l['id']].get('labelSettled') is not False]
combos = dict(C.COMBOS)
for apple in (False, True):
    probs = dict(zip((l['id'] for l in lines), C.gate_probs(lines, apple)))
    for thr in (0.5, 0.6, 0.7, 0.75, 0.8, 0.85, 0.9, 0.93, 0.95, 0.97):
        combos[f"{'K7A' if apple else 'K7'} thr={thr}"] = C.k7(probs, thr, apple)
res = [(n, C.score(lines, f)) for n, f in combos.items()]
print(len(lines), 'questions,', sum(l['outside'] for l in lines), 'unsupported', '(settled only)' if settled else '(all)')
for fam in ('noapple', 'apple'):
    pool = [(n, s) for n, s in res if (s['apple'] == 0) == (fam == 'noapple')]
    pool.sort(key=lambda x: (-x[1]['supShown'], -x[1]['ros']))
    best = -1
    print('Frontier', fam)
    for n, s in pool:
        if s['ros'] > best + 1e-9:
            best = s['ros']
            if s['supShown'] >= 0.55:
                print(f"  {n:46} sup shown {100*s['supShown']:5.1f}%  right {100*s['ros']:5.1f}% ({100*s['lo']:.1f}-{100*s['hi']:.1f})  wrong {len(s['wrong']):2}  apple/q {s['apple']:.2f}")
