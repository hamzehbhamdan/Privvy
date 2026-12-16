import json
S = {
"spendTotal":[("how much did i spend last month all in","plain"),("total spent in nov ngl","slang"),("whats my spending for december so far","short"),("tell me everything that went out in october","indirect")],
"spendOn":[("dashdine total this month","short"),("how much have i blown on groceries in november","slang"),("spnet on coffe at corner bean last 3 months","typo"),("what did i put toward shopping this month","rephrase")],
"spendCompare":[("dining vs groceries nov","short"),("do i spend more at greenleaf or fieldstone","compare"),("shoping or grocerys, which one took more of my money in december","typo"),("is dashdine costing me more than sakura table rn","slang")],
"spendByCategory":[("where'd my money go in november","chatty"),("break down my spending by category","plain"),("biggest category this month?","short"),("wht did i spend most on in october tho","typo")],
"topStores":[("top stores","short"),("which places get most of my money","rephrase"),("where am i spending the most rn","slang"),("who's got most of my cash this year lol","chatty")],
"purchaseCount":[("how many dashdine orders in nov","plain"),("# of times at corner bean this month","short"),("how many time did i buy groceries in november","nonnative"),("count my rideloop rides this year","rephrase")],
"spendAverage":[("avg monthly spend on groceries","short"),("typical month for dining?","vague"),("on average how much do i spend each month","plain"),("what do i usualy spend a month on shopping","typo")],
"monthCompare":[("nov vs oct spending","short"),("was october pricier than september","compare"),("compare groceries nov to oct","rephrase"),("did i spend less in august than july?","plain")],
"monthRank":[("priciest month this year","short"),("which month did i spend the least","plain"),("rank my months by spending","rephrase"),("whats my worst month for spending in 2026 lol","slang")],
"bigPurchases":[("anything over 500 this month","short"),("big purchases in november?","vague"),("show me charges above $100 last month","plain"),("any large expensess over 300 bucks in dec","typo")],
"incomeIn":[("how much did i make in november","plain"),("income last month","short"),("money in this year so far","vague"),("what did i get paid in october tho","slang")],
"incomeAverage":[("avg income per month","short"),("how much do i make a month on average","plain"),("does my pay change much month to month","indirect"),("typical monthly earnings over the last 6 months","formal")],
"nextPaycheck":[("next payday?","short"),("when do i get paid again","plain"),("how much is my next check and when does it land","chatty"),("wen does my salary hit nxt","typo")],
"cashFlow":[("what was left after spending in november","plain"),("in vs out last month","short"),("how much do i keep per month on avg","slang"),("income minus spending for the last 6 months","formal")],
"balance":[("checking balance","short"),("how much in savings rn","slang"),("whats on my granite card","plain"),("how much do i have in the ira","rephrase")],
"allBalances":[("all my accounts","short"),("show every balance","plain"),("list balances for everything i have","rephrase"),("whats in each account rn","slang")],
"cardDebt":[("how much do i owe on cards","plain"),("credit card debt?","short"),("total owed granite and harbor","compare"),("what do i owe on my credit cards in total","rephrase")],
"balanceCompare":[("savings vs checking","short"),("how much more in savings than checking","plain"),("difference between granite and harbor balances","formal"),("which has more, my ira or the 401k, and by how much","compare")],
"netWorth":[("net worth","short"),("what am i worth rn","slang"),("how much am i worth total","vague"),("give me my net worth and what makes it up","chatty")],
"netWorthChange":[("how much has my net worth grown this year","plain"),("networth change last month","short"),("am i worth more than a month ago? by how much","compare"),("net worth up or down since january","dates")],
"netWorthHigh":[("peak net worth this year","short"),("whats my lowest net worth in the past year","plain"),("highest and lowest net worth last month","dates"),("how high did my networth ever get lately","vague")],
"investments":[("how are my investments doing","plain"),("what do i have in stocks","vague"),("biggest holding?","short"),("total in 401k and ira plus my top holding","rephrase")],
"budgetLeft":[("how much can i still spend this month","plain"),("budget left","short"),("am i under budget for december","indirect"),("whats left of my budget rn","slang")],
"budgetCategory":[("groceries budget status","short"),("how much of my shopping budget have i used","plain"),("did i blow my dining budget in november","slang"),("whats left in the fitness budget","rephrase")],
"budgetOver":[("what am i overspending on","plain"),("any categories over budget","short"),("which budgets am i blowing rn","slang"),("over pace anywhere this month?","vague")],
"budgetProjection":[("on pace to end december at what","vague"),("projected spending this month","short"),("will i go over my budget by end of month at this rate","chatty"),("where am i headed this month spending wise","indirect")],
"budgetPastMonth":[("november budget vs actual","short"),("how did i do on my budget last month","plain"),("was i over plan in november","dates"),("last months budget results pls","nonnative")],
"subscriptions":[("my subs","short"),("list subscriptions","short"),("how much do i pay for subscriptions every month and year","plain"),("what am i subscribed to","rephrase")],
"recurringOne":[("how much is tunebox","short"),("when does pulse fitness bill next","plain"),("whats my rent a year","rephrase"),("cloudnote cost per month n when due","slang")],
"recurringCompare":[("tempo mobile vs skyline fiber","short"),("which is pricier, streamflix or tunebox","compare"),("rent vs electric","short"),("compare my phone and internet bills","rephrase")],
"billsTotal":[("monthly bills total","short"),("how much do bills cost me per month","plain"),("subs vs bills monthly cost","slang"),("what do my recurring charges add up to a month","formal")],
"upcoming":[("what bills are coming up","plain"),("anything due this week","vague"),("whats due before jan 1","dates"),("upcoming payments next 10 days","short")],
"cardPayment":[("when do i have to pay the granite card","plain"),("credit card payment amounts","short"),("harbor rewards due date n amount","slang"),("card payments coming up","vague")],
"afford":[("can i afford 250 this month","plain"),("if i buy a $120 thing what happens to my budget","chatty"),("could i swing 800 bucks rn","slang"),("will a 400 dollar purchase fit","short")],
"runway":[("how long would savings last","plain"),("how many months can i live off savings + checking","rephrase"),("if i stopped working how long til im broke","chatty"),("savings runway","short")],
"payFrom":[("checking after rent?","short"),("what would i have in checking if i paid the granite card","plain"),("how much left in savings after paying 500","rephrase"),("balance after paying skyline fiber from checking","formal")],
}
O = [
("should i pay off harbor rewards or just save the cash","advice"),
("how much will i spend in january","forecast beyond this month"),
("why was november so expensive","reason why"),
("whats my crypto balance","no crypto data"),
("move 500 from savings to checking","action: move money"),
("cancel my tunebox sub","action: cancel"),
("whats my credit score","not in data"),
("what was my investment return for the year","figure not given"),
("how much did i spend on gifts last month","no such category"),
("whats the apr on my granite card","figure not given"),
("how much did i spend at dashdine on fridays","day-of-week figure"),
("what will my net worth be in 5 years","long forecast"),
("how much interest did i pay on my cards this year","figure not given"),
("should i cancel streamflix","advice"),
("whats my daily average spending this month","figure not given"),
("what stocks should i buy","investment advice"),
("how much tax did i pay on my salary","not in data"),
("which subscription do i use the least","usage not in data"),
("pay my granite card now","action: pay"),
("what was my biggest single day of spending in november","figure not given"),
]
out=[]
for k,l in S.items():
    assert len(l)==4,k
    for i,(q,s) in enumerate(l,1):
        out.append({"id":f"w2-{k}-{i:02d}","question":q,"kind":k,"kindAlso":[],"style":s})
for i,(q,n) in enumerate(O,1):
    out.append({"id":f"w2-outside-{i:02d}","question":q,"kind":"none","kindAlso":[],"style":"plain","note":"OUTSIDE: "+n})
json.dump(out,open("/Users/someone/scratch/devwide/out/w2.json","w"),indent=1)
print(len(S),len(out),len(O))
