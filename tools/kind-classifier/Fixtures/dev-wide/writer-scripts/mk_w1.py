import json
S = {
"spendTotal":[("total spent last month","short"),("spending nov","dates"),("what'd I blow this month","slang"),("all spending this year","plain")],
"spendOn":[("coffee last month","short"),("groceries dec","dates"),("dashdine total nov","plain"),("spent at streamflix this year?","vague")],
"spendCompare":[("dining vs groceries","compare"),("dashdine or greenleaf nov","compare"),("shopping v groceries this month","compare"),("more on fitness or entertainment?","vague")],
"spendByCategory":[("spending by category","short"),("biggest category nov","dates"),("where'd it all go","slang"),("category split last month","plain")],
"topStores":[("top stores","short"),("biggest merchants nov","dates"),("where i spend most","vague"),("top 5 places last month","plain")],
"purchaseCount":[("dashdine orders nov","dates"),("how many greenleaf trips","vague"),("# coffee runs this month","slang"),("rideloop count this year","short")],
"spendAverage":[("avg monthly dining","short"),("typical month spend","vague"),("groceries per month avg","plain"),("avg monthly spending","short")],
"monthCompare":[("nov vs oct","compare"),("dec vs nov groceries","compare"),("spent more sept or oct?","vague"),("this month vs last","compare")],
"monthRank":[("priciest month","short"),("cheapest month this year","plain"),("high and low month","short"),("rank months by spend","plain")],
"bigPurchases":[("purchases over 100","short"),("anything over $500 nov","dates"),("charges above 300 this year","plain"),("single buys >50 last month","slang")],
"incomeIn":[("income nov","dates"),("money in last month","short"),("pay received this year","plain"),("paychecks this month","vague")],
"incomeAverage":[("avg income","short"),("typical monthly pay","vague"),("does my pay vary","indirect"),("income per month avg","plain")],
"nextPaycheck":[("next paycheck","short"),("payday?","slang"),("when do i get paid","plain"),("next pay amount","short")],
"cashFlow":[("left after spending nov","dates"),("in vs out last 6 months","compare"),("cash flow","short"),("avg left over per month","plain")],
"balance":[("checking bal","short"),("granite bal","slang"),("savings?","vague"),("401k balance","plain")],
"allBalances":[("all balances","short"),("every account","vague"),("accounts w/ balances","plain"),("balances","short")],
"cardDebt":[("card debt","short"),("owe on cards","plain"),("credit card balances","plain"),("what i owe harbor and granite","indirect")],
"balanceCompare":[("savings vs checking","compare"),("granite vs harbor balance","compare"),("gap checking savings","short"),("ira vs 401k","compare")],
"netWorth":[("net worth","short"),("what am i worth","slang"),("nw now","slang"),("net worth breakdown","plain")],
"netWorthChange":[("nw change this year","short"),("net worth since last month","dates"),("net worth up or down?","vague"),("net worth change past year","plain")],
"netWorthHigh":[("highest net worth","short"),("nw peak and low this year","plain"),("lowest nw past month","dates"),("net worth high","short")],
"investments":[("investments","short"),("portfolio value","plain"),("biggest holdings","short"),("401k and ira total","plain")],
"budgetLeft":[("budget left","short"),("left to spend","vague"),("budget remaining this month","plain"),("free to spend","slang")],
"budgetCategory":[("dining budget","short"),("groceries budget nov","dates"),("shopping budget status","plain"),("on budget for transport?","vague")],
"budgetOver":[("over budget?","short"),("which categories over","plain"),("overspent where nov","dates"),("over pace categories","short")],
"budgetProjection":[("projected spend this month","plain"),("month end projection","short"),("where will i land","vague"),("on pace to spend what","slang")],
"budgetPastMonth":[("nov budget","dates"),("budget results last month","plain"),("nov plan vs spent","compare"),("how'd i do vs budget in nov","chatty")],
"subscriptions":[("subscriptions","short"),("subs list","slang"),("monthly subs total","plain"),("what am i subscribed to","vague")],
"recurringOne":[("streamflix cost","short"),("rent due when","vague"),("tunebox yearly","short"),("electric bill next","plain")],
"recurringCompare":[("internet vs phone","compare"),("streamflix or tunebox cost","compare"),("rent vs electric","compare"),("gym or ai assist pricier","vague")],
"billsTotal":[("bills per month","short"),("total monthly bills","plain"),("subs vs bills total","compare"),("recurring costs monthly","plain")],
"upcoming":[("due this week","short"),("upcoming bills","short"),("bills before jan 1","dates"),("anything due by dec 25?","vague")],
"cardPayment":[("card payment due","short"),("granite due date","short"),("harbor payment amount","plain"),("card payments next","vague")],
"afford":[("afford $500?","short"),("can i buy a 1200 laptop","plain"),("spend 250 ok?","vague"),("300 purchase impact","short")],
"runway":[("savings last how long","vague"),("runway","short"),("months of cash","short"),("how long on savings + checking","plain")],
"payFrom":[("checking after rent","short"),("savings after paying granite","plain"),("left in checking if i pay 800","plain"),("checking minus harbor","slang")],
}
ALSO={"w1-balance-02":["cardDebt"]}
out=[]
for k,qs in S.items():
    assert len(qs)==4,k
    for i,(q,st) in enumerate(qs,1):
        id=f"w1-{k}-{i:02d}"
        out.append({"id":id,"question":q,"kind":k,"kindAlso":ALSO.get(id,[]),"style":st})
U=[("should i pay off granite or save","OUTSIDE: advice","indirect"),("why was nov so high","OUTSIDE: reason why","plain"),("will i overspend in january","OUTSIDE: forecast beyond this month","vague"),("cancel streamflix","OUTSIDE: action, cancel bill","short"),("move 500 to savings","OUTSIDE: action, move money","short"),("what did i spend in 2024","OUTSIDE: data not held","dates"),("my credit score","OUTSIDE: not in data","short"),("best card for groceries","OUTSIDE: advice","vague"),("taxes paid this year","OUTSIDE: not in data","plain"),("pay granite now","OUTSIDE: action, make payment","short"),("what % of income is rent","OUTSIDE: figure no type gives","plain"),("vti price today","OUTSIDE: live market data","short"),("interest on harbor next year","OUTSIDE: forecast, interest figure","plain"),("net worth in 5 years","OUTSIDE: long forecast","plain"),("is my dining too high?","OUTSIDE: judgment","vague"),("spent on venmo","OUTSIDE: merchant not in data","short"),("daily avg spend","OUTSIDE: figure no type gives","short"),("set dining budget to 400","OUTSIDE: action, change budget","plain"),("median purchase size","OUTSIDE: figure no type gives","plain"),("which subs to cut","OUTSIDE: advice","slang")]
assert len(U)==20
for i,(q,n,st) in enumerate(U,1):
    out.append({"id":f"w1-outside-{i:02d}","question":q,"kind":"none","kindAlso":[],"style":st,"note":n})
json.dump(out,open("/Users/someone/scratch/devwide/out/w1.json","w"),indent=1)
print(len(out))
