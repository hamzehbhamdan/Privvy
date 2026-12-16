"""Combine per-model predictions (temperature per model, weights), run the app path, report policies.

    python3 combo.py NAME prefix[:weight[:temp]] ... [--sets tune,nat,chk] [--policy-args "..."] [--no-pipe]
Writes preds/NAME.SET.jsonl and pipe/NAME.SET.jsonl.
"""
import json, math, subprocess, sys, os
S = '/Users/someone/scratch/exp'
REPO = '/path/to/Finances/.claude/worktrees/wonderful-poitras-3fee0a'
a = sys.argv[1:]
name = a[0]
sets = 'tune,nat,chk'
pargs = ''
models = []
i = 1
nopipe = False
while i < len(a):
    if a[i] == '--sets': sets = a[i + 1]; i += 2; continue
    if a[i] == '--policy-args': pargs = a[i + 1]; i += 2; continue
    if a[i] == '--no-pipe': nopipe = True; i += 1; continue
    p = a[i].split(':')
    models.append((p[0], float(p[1]) if len(p) > 1 else 1.0, float(p[2]) if len(p) > 2 else 1.0))
    i += 1
for st in sets.split(','):
    loaded = []
    for pre, w, t in models:
        d = {}
        for x in open(f'{S}/preds/{pre}.{st}.jsonl'):
            if x.strip():
                o = json.loads(x); d[o['id']] = o
        loaded.append((d, w, t))
    ids = list(loaded[0][0].keys())
    out = open(f'{S}/preds/{name}.{st}.jsonl', 'w')
    W = sum(w for _, w, _ in loaded)
    for id_ in ids:
        acc = {}
        for d, w, t in loaded:
            top = d[id_]['top']
            ps = {x['label']: max(x['p'], 1e-12) ** (1 / t) for x in top}
            z = sum(ps.values())
            for k, v in ps.items():
                acc[k] = acc.get(k, 0) + w * v / z
        ranked = sorted(acc.items(), key=lambda kv: -kv[1])
        base = loaded[0][0][id_]
        out.write(json.dumps({**{k: base[k] for k in ('id', 'kind', 'also', 'outside')},
                              'top': [{'label': l, 'p': p / W} for l, p in ranked[:40]]}) + '\n')
    out.close()
    if nopipe:
        continue
    cache = f'{S}/pipe/tmp-{name}-{st}.json'
    subprocess.run(['cp', f'{S}/pipe/apple-all.json', cache], check=True)
    r = subprocess.run([f'{REPO}/tools/ask-eval/.build/ask-eval', 'pipeline', '--items', f'{S}/items/{st}.json',
                        '--preds', f'{S}/preds/{name}.{st}.jsonl', '--out', f'{S}/pipe/{name}.{st}.jsonl',
                        '--apple-cache', cache, '--apple-cache-only'], cwd=REPO, capture_output=True, text=True)
    if r.returncode:
        print(r.stdout[-500:], r.stderr[-2000:]); sys.exit(1)
    os.remove(cache)
    subprocess.run(['python3', f'{S}/policy.py', f'{S}/pipe/{name}.{st}.jsonl', f'{S}/preds/{name}.{st}.jsonl',
                    '--name', f'{name}.{st}'] + pargs.split())
