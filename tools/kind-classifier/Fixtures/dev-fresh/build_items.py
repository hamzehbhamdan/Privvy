# Turns the fresh writers' files (f1-f4) into the items format the tools read, and runs the leak check against the
# final model's training text. Prints counts only: the questions stay unread until they're scored, once.
#   python3 build_items.py TRAIN.json OUT_DIR
import json, re, sys, collections, os
HERE = os.path.dirname(os.path.abspath(__file__))
TRAIN, OUT = sys.argv[1], sys.argv[2]
def norm(t): return ' '.join(re.sub(r"[^a-z0-9$ ]+", " ", t.lower().replace("'", "")).split())
def grams(ws, n=3): return {' '.join(ws[i:i + n]) for i in range(len(ws) - n + 1)}
train = [norm(x['text']) for x in json.load(open(TRAIN))]
exact = set(train); g2 = collections.defaultdict(set)
for i, n in enumerate(train):
    for g in grams(n.split()): g2[g].add(i)
def leak(t):
    n = norm(t)
    if n in exact: return 1.0
    ws = n.split(); gs = grams(ws)
    if len(ws) < 4 or not gs: return 0.0
    cnt = collections.Counter()
    for g in gs:
        s = g2.get(g)
        if s and len(s) < 20000:
            for i in s: cnt[i] += 1
    if not cnt: return 0.0
    i, c = cnt.most_common(1)[0]
    return c / len(gs | grams(train[i].split()))
items, leaks = [], []
for tag in ['f1', 'f2', 'f3', 'f4']:
    for x in json.load(open(f'{HERE}/{tag}.json')):
        items.append({'id': x['id'], 'text': x['question'], 'kind': x['kind'], 'also': x.get('kindAlso') or [],
                      'outside': x['kind'] == 'none'})
        if leak(x['question']) >= 0.7: leaks.append(x['id'])
os.makedirs(OUT, exist_ok=True)
json.dump(items, open(f'{OUT}/fresh.json', 'w'))
json.dump(leaks, open(f'{OUT}/fresh.leaks.json', 'w'))
print(len(items), 'items,', sum(i['outside'] for i in items), '"none";', len(leaks), 'leak (>= 0.7 to a training question)')
