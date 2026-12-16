import json, math, itertools, sys
S='/Users/someone/scratch/exp'
def load(p): return {json.loads(x)['id']: json.loads(x) for x in open(p) if x.strip()}
def comb(models, mode='arith'):
    ids=list(models[0][0].keys()); out={}
    for i in ids:
        acc={}
        W=sum(w for _,w,_ in models)
        for d,w,t in models:
            ps={x['label']:max(x['p'],1e-9)**(1/t) for x in d[i]['top']}; z=sum(ps.values())
            for k,v in ps.items():
                if mode=='arith': acc[k]=acc.get(k,0)+w*v/z/W
                else: acc[k]=acc.get(k,0)+w*math.log(v/z)/W
        if mode=='geo':
            mx=max(acc.values()); e={k:math.exp(v-mx) for k,v in acc.items()}; z=sum(e.values()); acc={k:v/z for k,v in e.items()}
        r=sorted(acc.items(),key=lambda kv:-kv[1])
        out[i]=(models[0][0][i], r)
    return out
def front(C, targets=(98.5,99.0)):
    rows=[]
    for i,(d,r) in C.items():
        lab,p=r[0]; none=d['outside']
        right=(not none) and (lab==d['kind'] or lab in (d.get('also') or []))
        rows.append((p,lab,right,none))
    Sn=sum(1 for x in rows if not x[3])
    cand=sorted([x for x in rows if x[1]!='none'],key=lambda x:-x[0])
    res=[]
    for t in targets:
        good=0;ss=0;best=(0,0)
        for k,x in enumerate(cand,1):
            good+=x[2]; ss+= not x[3]
            if good/k>=t/100: best=(x[0],100*ss/Sn)
        res.append(best)
    top1=sum(x[2] for x in rows if not x[3])/Sn
    return top1,res
sets=['tune','nat']
M={st:load(f'{S}/preds/v6m.{st}.jsonl') for st in sets}; H={st:load(f'{S}/preds/v6h.{st}.jsonl') for st in sets}
print('raw frontier: cov_sup at ros>=98.5 / 99.0 (cutoff), tune | nat')
for mode in ['arith','geo']:
  for tm,th,w in itertools.product([0.5,1,2,3],[0.5,0.7,1,1.5],[0.35,0.5,0.65]):
    line=[]
    for st in sets:
        C=comb([(M[st],1-w,tm),(H[st],w,th)],mode)
        top1,res=front(C)
        line.append(f"{100*top1:5.1f} {res[0][1]:5.1f}({res[0][0]:.2f}) {res[1][1]:5.1f}({res[1][0]:.2f})")
    print(f"{mode} tm{tm} th{th} wh{w}: "+' | '.join(line))
