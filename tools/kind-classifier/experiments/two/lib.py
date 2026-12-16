"""Raw scoring helpers for the wide-set experiments (stdlib only). A prediction is a dict label -> p."""
import json, os
P='/Users/someone/scratch/exp/preds'
WT='/path/to/Finances/.claude/worktrees/modest-shirley-27a8b0/tools/kind-classifier/Fixtures/dev-wide'
def load(name):
    out={}
    for x in open(f'{P}/{name}.jsonl'):
        d=json.loads(x); d['p']={t['label']:t['p'] for t in d['top']}; out[d['id']]=d
    return out
def avg(*ms, w=None):
    w=w or [1/len(ms)]*len(ms); out={}
    for k,d in ms[0].items():
        p={}
        for wi,m in zip(w,ms):
            for l,v in m[k]['p'].items(): p[l]=p.get(l,0)+wi*v
        e=dict(d); e['p']=p; out[k]=e
    return out
def pick(d):
    l,v=max(d['p'].items(),key=lambda kv:kv[1]); return l,v
def right(d,l): return (not d['outside']) and l in [d['kind']]+(d.get('also') or [])
def leakfree_ids(): return {x['id'] for x in json.load(open(f'{WT}/tune.items.json'))}
def stats(rows, c, decide=None):
    """rows: iterable of (d, label, conf). Shown = label != none and conf >= c."""
    rows=list(rows); s=[r for r in rows if r[1]!='none' and r[2]>=c]
    n=len(rows); ok=sum(right(r[0],r[1]) for r in s)
    return dict(n=n, shown=len(s)/n, ros=(ok/len(s) if s else 1), wrong=len(s)-ok)
def top1(rows):
    sup=[r for r in rows if not r[0]['outside']]; non=[r for r in rows if r[0]['outside']]
    return sum(right(r[0],r[1]) for r in sup)/len(sup), sum(r[1]=='none' for r in non)/max(1,len(non))
def cov_at(rows, target):
    rows=list(rows); best=(0,None)
    for c in [i/100 for i in range(0,100)]:
        st=stats(rows,c)
        if st['ros']>=target and st['shown']>best[0]: best=(st['shown'],c)
    return best
def line(name, rows, cuts=(0.5,0.6,0.75,0.9)):
    rows=list(rows); t,nn=top1(rows)
    parts=[f"{name:28s} top1 {100*t:5.1f} none {100*nn:5.1f}"]
    for c in cuts:
        st=stats(rows,c); parts.append(f"@{c:.2f} {100*st['shown']:4.1f}/{100*st['ros']:5.1f}/{st['wrong']:3d}")
    cv=cov_at(rows,0.98); parts.append(f"cov@98 {100*cv[0]:4.1f}@{cv[1]}")
    return '  '.join(parts)
