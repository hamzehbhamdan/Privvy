"""Relabelled training sets for the two-classifier designs: an answerable gate, a group model, and one type model per
group. Reads a delexed train.json ([Example]) and writes <out>/<name>/train.json for `kind-classifier train`."""
import json, os, sys, random
G={'spending':'spendTotal spendOn spendCompare spendByCategory topStores purchaseCount spendAverage monthCompare monthRank bigPurchases',
   'income':'incomeIn incomeAverage nextPaycheck cashFlow',
   'accounts':'balance allBalances cardDebt balanceCompare',
   'netWorth':'netWorth netWorthChange netWorthHigh investments',
   'budget':'budgetLeft budgetCategory budgetOver budgetProjection budgetPastMonth',
   'bills':'subscriptions recurringOne recurringCompare billsTotal upcoming cardPayment',
   'planning':'afford runway payFrom'}
GROUP={k:g for g,ks in G.items() for k in ks.split()}; GROUP['none']='none'
def write(out,name,rows):
    os.makedirs(f'{out}/{name}',exist_ok=True); json.dump(rows,open(f'{out}/{name}/train.json','w'))
    print(name,len(rows))
if __name__=='__main__':
    src,out=sys.argv[1],sys.argv[2]
    L=json.load(open(src))
    write(out,'all37',L)
    write(out,'gate',[dict(x,kind='none' if x['kind']=='none' else 'ok') for x in L])
    nn=[dict(x,kind='none') for x in L if x['kind']=='none']
    write(out,'gatebal',[dict(x,kind='ok') for x in L if x['kind']!='none']+nn*4)
    write(out,'group',[dict(x,kind=GROUP[x['kind']]) for x in L])
    for g in G: write(out,'in-'+g,[x for x in L if GROUP[x['kind']]==g])
