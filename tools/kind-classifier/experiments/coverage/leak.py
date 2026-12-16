"""Leak check (as Fixtures/dev-wide/build_items.py): a dev question is leaked when its normalised text equals a training
question's, or it shares >= 70% of its word triples with one. Prints counts only.
    python3 leak.py TRAIN.json ITEMS.json OUT_IDS.json"""
import json, re, sys, collections
def norm(t): return ' '.join(re.sub(r"[^a-z0-9$ ]+", " ", t.lower().replace("'", "")).split())
def grams(ws, n=3): return {' '.join(ws[i:i + n]) for i in range(len(ws) - n + 1)}
train = [x['text'] for x in json.load(open(sys.argv[1]))]
tn = [norm(t) for t in train]
exact = set(tn); g2 = collections.defaultdict(set)
for i, n in enumerate(tn):
    for g in grams(n.split()): g2[g].add(i)
leaked = []
items = json.load(open(sys.argv[2]))
for it in items:
    n = norm(it['text']); ws = n.split(); gs = grams(ws)
    j = 1.0 if n in exact else 0.0
    if j < 1 and len(ws) >= 4 and gs:
        cnt = collections.Counter()
        for g in gs:
            s = g2.get(g)
            if s and len(s) < 20000:
                for i in s: cnt[i] += 1
        if cnt:
            i, c = cnt.most_common(1)[0]
            j = c / len(gs | grams(tn[i].split()))
    if j >= 0.7: leaked.append(it['id'])
json.dump(leaked, open(sys.argv[3], 'w'))
print(sys.argv[2].split('/')[-1], len(items), 'leaked', len(leaked))
