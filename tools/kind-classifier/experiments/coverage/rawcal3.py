import json, math, itertools, sys
S='/Users/someone/scratch/exp'
def load(p): return {json.loads(x)['id']: json.loads(x) for x in open(p) if x.strip()}
def comb(models, mode):
    ids=list(models[0][0].keys()); out={}
    W=sum(w for _,w in models)
    for i in ids:
        acc={}
        for d,w in models:
            ps={x['label']:max(x['p'],1e-9) for x in d[i]['top']}; z=sum(ps.values())
            for k,v in ps.items():
                acc[k]=acc.get(k,0)+(w*v/z/W if mode=='arith' else w*math.log(v/z)/W)
        if mode=='geo':
            mx=max(acc.values()); e={k:math.exp(v-mx) for k,v in acc.items()}; z=sum(e.values()); acc={k:v/z for k,v in e.items()}
        r=sorted(acc.items(),key=lambda kv:-kv[1]); out[i]=(models[0][0][i], r)
    return out
def front(C, targets=(98.5,99.0)):
    rows=[]
    for i,(d,r) in C.items():
        lab,p=r[0]; none=d['outside']
        rows.append((p,lab,(not none) and (lab==d['kind'] or lab in (d.get('also') or [])),none))
    Sn=sum(1 for x in rows if not x[3]); nn=len(rows)-Sn
    cand=sorted([x for x in rows if x[1]!='none'],key=lambda x:-x[0]); res=[]
    for t in targets:
        good=0;ss=0;best=(0,0)
        for k,x in enumerate(cand,1):
            good+=x[2]; ss+= not x[3]
            if good/k>=t/100: best=(x[0],100*ss/Sn)
        res.append(best)
    return 100*sum(x[2] for x in rows if not x[3])/Sn, 100*sum(1 for x in rows if x[3] and x[1]=='none')/nn, res
sets=['tune','nat','chk']
names=sys.argv[1].split(',')
P={n:{st:load(f'{S}/preds/{n}.{st}.jsonl') for st in sets} for n in names}
grids=[[float(x) for x in g.split('/')] for g in sys.argv[2:]] if len(sys.argv)>2 else None
print('top1 none | cov_sup@98.5(cut) cov_sup@99(cut)   per set tune | nat | chk')
combos=[]
for mode in ['arith','geo']:
    for k in range(1,len(names)+1):
        for sub in itertools.combinations(names,k):
            for ws in (itertools.product(*[[1]]+[[0.5,1,1.5]]*(k-1)) if k>1 else [(1,)]):
                combos.append((mode,sub,ws))
for mode,sub,ws in combos:
    if len(sub)==1 and mode=='geo': continue
    line=[]
    for st in sets:
        C=comb([(P[n][st],w) for n,w in zip(sub,ws)],mode)
        t1,nn,res=front(C)
        line.append(f"{t1:5.1f} {nn:4.0f} {res[0][1]:5.1f}({res[0][0]:.2f}) {res[1][1]:5.1f}({res[1][0]:.2f})")
    print(f"{mode:5s} {'+'.join(sub):14s} w{','.join(str(w) for w in ws):12s}: "+' | '.join(line))
