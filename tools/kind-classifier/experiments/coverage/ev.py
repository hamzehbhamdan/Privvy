"""App-path scores for a combination of models: python3 ev.py NAME mode m1:w,m2:w,... [--cuts ...] [--apple] [--sets ...]"""
import json, math, sys
sys.path.insert(0, '/Users/someone/scratch/exp')
import fast
S = fast.S
def load(p): return {json.loads(x)['id']: json.loads(x) for x in open(p) if x.strip()}
def combine(models, mode):
    W = sum(w for _, w in models); ids = list(models[0][0].keys()); out = {}
    for i in ids:
        acc = {}
        labels = set()
        for d, w in models: labels |= {x['label'] for x in d[i]['top']}
        for d, w in models:
            ps = {x['label']: max(x['p'], 1e-9) for x in d[i]['top']}; z = sum(ps.values())
            for k in labels:
                v = ps.get(k, 1e-9) / z
                acc[k] = acc.get(k, 0) + (w * v / W if mode == 'arith' else w * math.log(v) / W)
        if mode == 'geo':
            mx = max(acc.values()); e = {k: math.exp(v - mx) for k, v in acc.items()}; z = sum(e.values()); acc = {k: v / z for k, v in e.items()}
        r = sorted(acc.items(), key=lambda kv: (-kv[1], kv[0]))
        b = models[0][0][i]
        out[i] = {**{k: b[k] for k in ('id', 'kind', 'also', 'outside')}, 'top': [{'label': l, 'p': p} for l, p in r]}
    return out
if __name__ == '__main__':
    a = sys.argv[1:]
    name, mode, spec = a[0], a[1], a[2]
    val = lambda f, d=None: a[a.index(f) + 1] if f in a else d
    sets = val('--sets', 'tune,nat,chk').split(',')
    cuts = [float(x) for x in val('--cuts', '0.6,0.7,0.75,0.8').split(',')]
    for st in sets:
        models = [(load(f'{S}/preds/{m.split(":")[0]}.{st}.jsonl'), float(m.split(':')[1]) if ':' in m else 1.0) for m in spec.split(',')]
        P = combine(models, mode)
        if val('--exclude'):
            drop = set(json.load(open(f'{S}/items/{val("--exclude")}.{st}.json')))
            P = {k: v for k, v in P.items() if k not in drop}
        if '--write' in a:
            with open(f'{S}/preds/{name}.{st}.jsonl', 'w') as f:
                for d in P.values(): f.write(json.dumps(d) + '\n')
        R = fast.rows(st, P)
        for c in cuts:
            print(fast.fmt(f'{name}.{st} @{c:.2f}', fast.evaluate(R, fast.cutoff(c))))
        for t in (98.5, 99.0, 99.5):
            b = fast.frontier(R, t)
            print(f'   {name}.{st} frontier ros>={t}: cov_sup {b[1]:.1f} at cutoff {b[0]:.3f} ({b[2]} wrong)' if b else '   none')
        if '--apple' in a:
            for c in [float(x) for x in val('--apple-cuts', '0.75,0.8').split(',')]:
                for f in [float(x) for x in val('--floors', '0.3,0.5').split(',')]:
                    show = lambda d, lab, conf, ap, c=c, f=f: conf >= c or (conf >= f and ap == lab)
                    print(fast.fmt(f'{name}.{st} apple c{c:.2f} f{f:.2f}', fast.evaluate(R, show)))
