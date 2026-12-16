# Turns writer files into the items format the tools read, and runs the leak check against the v5 training text.
import json, re, sys, glob, collections
D='/Users/someone/scratch/devwide'
TRAIN='/Users/someone/scratch/exp/data/v5-24/train.json'
TRAINDX='/Users/someone/scratch/exp/data/v5-dxnames/train.json'
def norm(t): return ' '.join(re.sub(r"[^a-z0-9$ ]+"," ",t.lower().replace("'","")).split())
def grams(ws,n=3): return {' '.join(ws[i:i+n]) for i in range(len(ws)-n+1)}
def index(texts):
    exact=set(); g2=collections.defaultdict(set)
    for i,t in enumerate(texts):
        n=norm(t); exact.add(n); ws=n.split()
        for g in grams(ws): g2[g].add(i)
    return exact,g2
def near(t, exact, g2, texts_n):
    n=norm(t)
    if n in exact: return 1.0, n
    ws=n.split(); gs=grams(ws)
    if len(ws)<4 or not gs: return 0.0, None
    cnt=collections.Counter()
    for g in gs:
        s=g2.get(g)
        if s and len(s)<20000:
            for i in s: cnt[i]+=1
    if not cnt: return 0.0, None
    i,c=cnt.most_common(1)[0]
    tg=grams(texts_n[i].split())
    jac=c/len(gs|tg)
    return jac, texts_n[i]
sets={'tune':['w1','w2','w3','w4','w5','w6','w7'],'check':['c1','c2','c3']}
train=[x['text'] for x in json.load(open(TRAIN))]
tn=[norm(t) for t in train]; ex,g2=index(train)
report=[]
for name,tags in sets.items():
    items=[]
    for t in tags:
        for x in json.load(open(f'{D}/out/{t}.json')):
            j,m=near(x['question'],ex,g2,tn)
            items.append({'id':x['id'],'text':x['question'],'kind':x['kind'],'also':x.get('kindAlso') or [],
                          'outside':x['kind']=='none','style':x.get('style'),'leak':round(j,3),'leakMatch':m})
    json.dump(items,open(f'{D}/work/{name}.all.json','w'),indent=0)
    clean=[i for i in items if i['leak']<0.7]
    json.dump([{k:i[k] for k in ('id','text','kind','also','outside')} for i in clean],open(f'{D}/work/{name}.items.json','w'))
    hist=collections.Counter('exact' if i['leak']==1.0 else ('>=0.7' if i['leak']>=0.7 else ('0.5-0.7' if i['leak']>=0.5 else '<0.5')) for i in items)
    print(name,len(items),'kept',len(clean),dict(hist))
    for i in sorted(items,key=lambda i:-i['leak'])[:8]: print('  ',i['leak'],'|',i['text'],'||',i['leakMatch'])
