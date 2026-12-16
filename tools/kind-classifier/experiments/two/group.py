"""Design B: group, then type within the group: p(type) = p(group) * p(type | group). Compared with the flat models,
overall and on the confused pairs (wrong answers that stay inside one group)."""
import sys, collections; sys.path.insert(0,'/Users/someone/scratch/exp'); sys.path.insert(0,'/Users/someone/scratch/exp/two')
from lib import *
from prep import G, GROUP
def twostage(group, within):
    out={}
    for k,d in group.items():
        p={'none':d['p'].get('none',0)}
        for g in G:
            pg=d['p'].get(g,0)
            for l,v in within[g][k]['p'].items(): p[l]=p.get(l,0)+pg*v
        e=dict(d); e['p']=p; out[k]=e
    return out
def ingroup_wrong(rows,c):
    n=0
    for d,l,v in rows:
        if l!='none' and v>=c and not right(d,l) and not d['outside'] and GROUP.get(d['kind'])==GROUP.get(l): n+=1
    return n
def report(name, f1m, wm, ids):
    f1rows=[(d,)+pick(d) for d in f1m.values()]; cv,c=cov_at(f1rows,0.98)
    rows=[(d,)+pick(d) for d in wm.values()]; t,nn=top1(rows); w=stats(rows,c); wl=stats([r for r in rows if r[0]['id'] in ids],c)
    sup=[r for r in rows if not r[0]['outside']]
    inmiss=sum(1 for d,l,v in sup if not right(d,l) and GROUP.get(d['kind'])==GROUP.get(l))
    print(f"{name:30s} tdev top1 {100*top1(f1rows)[0]:4.1f} cov@98 {100*cv:4.1f} c={c} | wide top1 {100*t:4.1f} none {100*nn:4.1f} in-group misses {inmiss:2d} | at c: {100*w['shown']:4.1f}/{100*w['ros']:5.1f}/{w['wrong']:2d} (in-group {ingroup_wrong(rows,c)}) | leakfree {100*wl['shown']:4.1f}/{100*wl['ros']:5.1f}/{wl['wrong']}")
if __name__=='__main__':
    ids=leakfree_ids(); W='tune.full.items'
    f1={}; wt={}
    for kind,pre_f1,pre_w in [('m','two-f1p-','two-full-'),('h','twoh-f1-','twoh-full-')]:
        f1[kind]=twostage(load(f'{pre_f1}group.dev'),{g:load(f'{pre_f1}in-{g}.dev') for g in G})
        wt[kind]=twostage(load(f'{pre_w}group.{W}'),{g:load(f'{pre_w}in-{g}.{W}') for g in G})
    flat_f1={'m':load('two-f1p-all37.dev'),'h':load('f1h.dev')}; flat_w={'m':load(f'frz-maxent.{W}'),'h':load(f'frz-head.{W}')}
    report('flat maxent',flat_f1['m'],flat_w['m'],ids)
    report('two-stage maxent',f1['m'],wt['m'],ids)
    report('flat head',flat_f1['h'],flat_w['h'],ids)
    report('two-stage head',f1['h'],wt['h'],ids)
    report('flat avg (frozen)',avg(flat_f1['m'],flat_f1['h']),avg(flat_w['m'],flat_w['h']),ids)
    report('two-stage avg',avg(f1['m'],f1['h']),avg(wt['m'],wt['h']),ids)
    report('flat avg + two-stage avg',avg(flat_f1['m'],flat_f1['h'],f1['m'],f1['h']),avg(flat_w['m'],flat_w['h'],wt['m'],wt['h']),ids)
