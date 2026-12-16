"""Design C: a classifier check in place of Apple's. Shown = the frozen average's pick passes the cutoff c and the
pick's own yes/no check says yes with p >= t. (c, t) from template CV (fold 1); the wide tuning set is scored there.
Also app-path numbers: the app run with both patches (version 2 rows), shown only where the check passes."""
import sys, json; sys.path.insert(0,'/Users/someone/scratch/exp'); sys.path.insert(0,'/Users/someone/scratch/exp/two')
from lib import *
from prep import GROUP
TYPES=[t for t in GROUP if t!='none']
def checks(pre, setn): return {t:load(f'{pre}ver-{t}.{setn}') for t in TYPES}
def rows(a, ver, t):
    out=[]
    for k,d in a.items():
        l,v=pick(d)
        if l!='none' and t>0 and ver[l][k]['p'].get('yes',0)<t: v=-1   # the check says no: not shown
        out.append((d,l,v))
    return out
def best(a, ver, target, cs, ts):
    b=(0,None,None)
    for t in ts:
        R=rows(a,ver,t)
        for c in cs:
            st=stats(R,c)
            if st['ros']>=target and st['shown']>b[0]: b=(st['shown'],c,t)
    return b
if __name__=='__main__':
    ids=leakfree_ids(); W='tune.full.items'
    f1a=avg(load('two-f1p-all37.dev'),load('f1h.dev')); wa=avg(load(f'frz-maxent.{W}'),load(f'frz-head.{W}'))
    f1v=checks('two-f1p-','dev'); wv=checks('two-full-',W)
    pipe={json.loads(x)['id']:json.loads(x) for x in open('/Users/someone/scratch/exp/pipe/wide-tune-trust.jsonl')} if len(sys.argv)>1 else {}
    for nm,cs,ts in [('cutoff only (frozen v3)',[0.75],[0]),('check only, no cutoff',[0.0],[i/20 for i in range(1,20)]),
                     ('cutoff + check',[i/100 for i in range(30,100)],[i/20 for i in range(0,20)])]:
        cv,c,t=best(f1a,f1v,0.98,cs,ts) if nm!='cutoff only (frozen v3)' else (cov_at([(d,)+pick(d) for d in f1a.values()],0.98)[0],0.75,0)
        if c is None: print(nm,'no setting reaches 98% on template CV'); continue
        R=rows(wa,wv,t); w=stats(R,c); wl=stats([r for r in R if r[0]['id'] in ids],c)
        line=f"{nm:26s} c={c} t={t}  tdev shown {100*cv:4.1f} | wide raw {100*w['shown']:4.1f}/{100*w['ros']:5.1f}/{w['wrong']:2d} | leakfree {100*wl['shown']:4.1f}/{100*wl['ros']:5.1f}/{wl['wrong']}"
        if pipe:
            n=len(pipe); sh=[r for r in R if r[2]>=c and r[1]!='none' and pipe[r[0]['id']]['v2']['outcome']=='answered']
            ok=sum(1 for d,l,v in sh if right(d,pipe[d['id']]['v2']['type']))
            line+=f" | app path {100*len(sh)/n:4.1f}/{100*ok/max(1,len(sh)):5.1f}/{len(sh)-ok}"
        print(line)
    if pipe:
        for v in ('v1','v4'):
            sh=[p for p in pipe.values() if p.get(v,{}).get('outcome')=='answered']
            ok=sum(1 for p in sh if right(p,p[v]['type'])); print(f"version {v[1]} (Apple) app path {100*len(sh)/len(pipe):4.1f}/{100*ok/max(1,len(sh)):5.1f}/{len(sh)-ok}")
