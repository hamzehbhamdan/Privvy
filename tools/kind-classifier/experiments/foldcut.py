"""98% crossing of the averaged model per fold (template dev; "none" counts as not shown).

    PREDS=DIR python3 foldcut.py 1 2 3 4 5   # after `head --fold k/5 ... --name v5f<k>-ctx --also-maxent`
"""
import json, sys, os
P=os.environ.get('PREDS', 'preds')  # the head command's --out-dir
def load(f): return {json.loads(x)['id']:json.loads(x) for x in open(f)}
def avg(h,m):
    out=[]
    for k,d in h.items():
        p={}
        for t in d['top']: p[t['label']]=p.get(t['label'],0)+0.5*t['p']
        for t in m[k]['top']: p[t['label']]=p.get(t['label'],0)+0.5*t['p']
        l,pp=max(p.items(),key=lambda kv:kv[1]); out.append((d,l,pp))
    return out
def right(d,l): return (not d['outside']) and l in [d['kind']]+(d.get('also') or [])
pool=[]
for k in sys.argv[1:]:
    h=load(f'{P}/v5f{k}-ctx.tdev.jsonl'); m=load(f'{P}/v5f{k}-ctx-maxent.tdev.jsonl')
    rows=avg(h,m); pool+=rows
    def at(c,rows=rows):
        s=[r for r in rows if r[1]!='none' and r[2]>=c]; return len(s)/len(rows), sum(right(r[0],r[1]) for r in s)/len(s)
    cross=next((c/100 for c in range(30,100) if at(c/100)[1]>=0.98),None)
    t1=sum(1 for d,l,p in rows if (l=='none' if d['outside'] else right(d,l)))/len(rows)
    print(f"fold {k}: n={len(rows)} top1={100*t1:.1f}% 98% at {cross}  at 0.75: shown {100*at(.75)[0]:.1f}% right {100*at(.75)[1]:.2f}%")
s=[r for r in pool if r[1]!='none' and r[2]>=.75]
cross=next((c/100 for c in range(30,100) if (lambda s: sum(right(r[0],r[1]) for r in s)/len(s))([r for r in pool if r[1]!='none' and r[2]>=c/100])>=0.98),None)
print(f"pooled: n={len(pool)} 98% at {cross}  at 0.75: shown {100*len(s)/len(pool):.1f}% right {100*sum(right(r[0],r[1]) for r in s)/len(s):.2f}%")
