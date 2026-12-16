"""Design C: one yes/no check per type, "is this question type T?". Yes: T's questions. No: its group's other types,
the types template CV (fold 1) confuses it with most, and "none". Writes <out>/ver-<T>/train.json."""
import json, sys, collections, random
sys.path.insert(0,'/Users/someone/scratch/exp'); sys.path.insert(0,'/Users/someone/scratch/exp/two')
from lib import *
from prep import G, GROUP
a=avg(load('two-f1p-all37.dev'),load('f1h.dev'))
conf=collections.defaultdict(collections.Counter)
for d in a.values():
    l,_=pick(d)
    if l!=d['kind']:
        conf[d['kind']][l]+=1; conf[l][d['kind']]+=1   # both directions: what T is mistaken for and what is mistaken for T
nb={}
for t in GROUP:
    if t=='none': continue
    near={l for l,_ in conf[t].most_common(4) if l!='none'}
    nb[t]=sorted((near|{x for x in GROUP if GROUP[x]==GROUP[t]})-{t})
json.dump(nb,open('/Users/someone/scratch/exp/two/neighbours.json','w'),indent=1)
for src,out in [(sys.argv[1],sys.argv[2]),(sys.argv[3],sys.argv[4])]:
    L=json.load(open(src)); by=collections.defaultdict(list)
    for x in L: by[x['kind']].append(x)
    rng=random.Random(1)
    for t,ns in nb.items():
        pos=[dict(x,kind='yes') for x in by[t]]
        neg=[dict(x,kind='no') for n in ns+['none'] for x in by[n]]
        rng.shuffle(neg); neg=neg[:4*len(pos)]
        import os; os.makedirs(f'{out}/ver-{t}',exist_ok=True); json.dump(pos+neg,open(f'{out}/ver-{t}/train.json','w'))
print({t:len(n) for t,n in nb.items()})
