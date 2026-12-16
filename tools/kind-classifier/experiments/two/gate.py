"""Design A: an answerable gate before the type classifier. Cutoffs (gate g, type c) are picked on template CV
(fold 1), then the wide tuning set is scored at those cutoffs."""
import sys, itertools; sys.path.insert(0,'/Users/someone/scratch/exp')
from lib import *
def decide(a, gates, g, c, renorm=False):
    rows=[]
    for k,d in a.items():
        pok=sum(G[k]['p'].get('ok',0) for G in gates)/len(gates) if gates else 1-d['p'].get('none',0)
        sup={l:v for l,v in d['p'].items() if l!='none'}
        l,v=max(sup.items(),key=lambda kv:kv[1])
        if renorm: v=v/max(1e-9,sum(sup.values()))
        rows.append((d, 'none' if pok<g else l, v))
    return rows
def best(a, gates, target, renorm=False, gs=None, cs=None):
    gs=gs or [i/20 for i in range(0,20)]; cs=cs or [i/100 for i in range(30,100,1)]
    out=(0,None,None,None)
    for g in gs:
        rows=decide(a,gates,g,0,renorm)
        for c in cs:
            st=stats(rows,c)
            if st['ros']>=target and st['shown']>out[0]: out=(st['shown'],g,c,st)
    return out
if __name__=='__main__':
    f1={'a':avg(load('two-f1p-all37.dev'),load('f1h.dev'))}
    wt={'a':avg(load('frz-maxent.tune.full.items'),load('frz-head.tune.full.items'))}
    ids=leakfree_ids()
    for nm in ['gate','gatebal']:
        f1[nm+'-m']=load(f'two-f1p-{nm}.dev'); f1[nm+'-h']=load(f'twoh-f1-{nm}.dev')
        wt[nm+'-m']=load(f'two-full-{nm}.tune.full.items'); wt[nm+'-h']=load(f'twoh-full-{nm}.tune.full.items')
    designs={'baseline (avg37 none)':[], 'gate maxent':['gate-m'], 'gate head':['gate-h'], 'gate both':['gate-m','gate-h'],
             'gatebal maxent':['gatebal-m'], 'gatebal head':['gatebal-h'], 'gatebal both':['gatebal-m','gatebal-h']}
    for target in (0.98,):
        for nm,gk in designs.items():
            for rn in (False,True):
                cv,g,c,st=best(f1['a'],[f1[x] for x in gk],target,rn,gs=[0] if not gk else None)
                if not gk: g=0.5  # baseline: argmax over all 37 incl. none
                rows=decide(wt['a'],[wt[x] for x in gk],g,c,rn) if gk else [(d,)+pick(d) for d in wt['a'].values()]
                if not gk:
                    f1rows=[(d,)+pick(d) for d in f1['a'].values()]; cvb=cov_at(f1rows,target); c=cvb[1]; cv=cvb[0]
                w=stats(rows,c); wl=stats([r for r in rows if r[0]['id'] in ids],c); t,nn=top1(rows)
                print(f"{nm:22s} renorm={int(rn)} g={g} c={c}  tdev shown {100*cv:4.1f}  | wide: none {100*nn:4.1f} shown {100*w['shown']:4.1f} ros {100*w['ros']:5.1f} wrong {w['wrong']:2d} | leakfree {100*wl['shown']:4.1f}/{100*wl['ros']:5.1f}/{wl['wrong']}")
                if not gk: break
