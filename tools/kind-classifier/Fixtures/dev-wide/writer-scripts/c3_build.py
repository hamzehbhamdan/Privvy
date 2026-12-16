import json
D={
"spendTotal":[("total spending last month","short"),("hey how much money did i blow through in november altogether, like everything combined","chatty"),("What is the aggregate amount I have spent so far in December?","formal")],
"spendOn":[("groceries this month","short"),("how much have i given to Corner Bean Coffee since the start of october","dates"),("Wat did i spend at DashDine in novmber","typo")],
"spendCompare":[("Greenleaf Market vs Fieldstone Foods in November, which got more of my cash?","compare"),("dining or groceries - where did more go last month","short"),("I'm curious whether shopping took a bigger bite than entertainment this December, can you tell me both numbers","chatty")],
"spendByCategory":[("break down my spending by category for november","plain"),("biggest category last month?","short"),("i dont know where all my money goes every month, can u show me which categories eat it","slang")],
"topStores":[("top stores last month","short"),("Which merchants have I paid the most in the past year?","formal"),("what places take most of my money","nonnative")],
"purchaseCount":[("how many times did I buy from Fieldstone Foods in November","plain"),("number of DashDine orders this month","short"),("I feel like I order delivery constantly, how many transactions at dining places did I have last month?","indirect")],
"spendAverage":[("avg monthly groceries","short"),("On average, what does a month of spending look like for me?","rephrase"),("typical month for shopping, how much do I usually drop","slang")],
"monthCompare":[("November vs October spending","short"),("was i spending more in september or august on groceries","compare"),("Compare my total outlay for this December against last December... I mean November, so far","dates")],
"monthRank":[("which month this year cost me the most","plain"),("cheapest month of 2026?","short"),("Rank my months by how much I spent, highest to lowest, for this year please","formal")],
"bigPurchases":[("any single charge over 500 bucks this year","plain"),("big purchases above $100 last month","short"),("did i buy anything pricey, like over 300 dollars, in november","indirect")],
"incomeIn":[("what came in last month","plain"),("income november","short"),("How much did I earn in pay and interest between July and September?","dates")],
"incomeAverage":[("avg income per month","short"),("About how much do I make each month, and does it change much?","chatty"),("Please state my mean monthly earnings across the recent months and the fluctuation","formal")],
"nextPaycheck":[("next paycheck","short"),("when do i get paid again and how much","slang"),("Could you tell me the day my next salary deposit is expected?","indirect")],
"cashFlow":[("what was left over after bills and everything in october","plain"),("income minus spending last month","short"),("on average how much do i save each month, like what comes in versus what goes out over the last 6 months","chatty")],
"balance":[("checking balance","short"),("how much is on the Granite card right now","plain"),("whats in my savings acount","typo")],
"allBalances":[("all my accounts","short"),("Can you list the current balance of every account I have?","formal"),("show me everything i got, checking savings cards 401k, the whole lot","chatty")],
"cardDebt":[("credit card debt","short"),("How much do I still owe on Granite and Harbor?","plain"),("what is the total i need to pay back on my credit cards","nonnative")],
"balanceCompare":[("savings vs checking","short"),("how much more do I have in Rainy Day Savings than in Everyday Checking?","compare"),("Which holds more, my IRA or my 401k, and by what gap","rephrase")],
"netWorth":[("net worth","short"),("What am I worth right now overall?","indirect"),("tell me my total net worth, assets minus debts, whatever it is today","chatty")],
"netWorthChange":[("net worth change this year","short"),("have i gotten richer or poorer over the last month","indirect"),("How much did my net worth grow from last December to now?","dates")],
"netWorthHigh":[("peak net worth","short"),("what was my lowest net worth in the past year","plain"),("Tell me the highest and the lowest total worth I reached over the last month.","formal")],
"investments":[("how are my investments doing","plain"),("portfolio value","short"),("what are my biggest holdings in the retirement accounts and how much have they moved since last month","chatty")],
"budgetLeft":[("budget left","short"),("how much can i still spend this month","plain"),("What remains of my December plan after what I've spent so far?","formal")],
"budgetCategory":[("dining budget","short"),("am i on track with my shopping budget this month","plain"),("how did my groceries budget do in november, did I stay within it","dates")],
"budgetOver":[("which categories are over","short"),("Where am I blowing past my budget right now?","slang"),("tell me every category that has gone over plan in november","dates")],
"budgetProjection":[("projected spending this month","short"),("if i keep going like this, where will december end up","plain"),("Will I land above or below my plan by the end of the month at this speed?","formal")],
"budgetPastMonth":[("november vs budget","short"),("did i stick to my plan last month","plain"),("How did the whole of November go compared with what I had planned to spend?","rephrase")],
"subscriptions":[("my subscriptions","short"),("list everything I pay a monthly sub for plus what it adds up to per year","chatty"),("wich subscribtions am i paying","typo")],
"recurringOne":[("Streamflix cost","short"),("how much do I pay Tempo Mobile per month and when is it due next","plain"),("What does Pulse Fitness add up to over a year?","formal")],
"recurringCompare":[("rent vs electric","short"),("which is more expensive, Skyline Fiber or Tempo Mobile every month","compare"),("compare TuneBox and Streamflix for me","plain")],
"billsTotal":[("monthly bills total","short"),("how much do all my recurring things cost me a month, with bills and subscriptions separate","chatty"),("What is the sum of my fixed monthly obligations?","formal")],
"upcoming":[("what bills are coming up","plain"),("due this week?","short"),("is there anything I need to pay before the end of the year","dates")],
"cardPayment":[("credit card due date","short"),("how much do i have to pay on Harbor Rewards and by when","plain"),("What are the next payments owed on my cards?","formal")],
"afford":[("can i afford a 250 dollar jacket","plain"),("afford $1000?","short"),("im thinking of buying a 600 dollar tv, would that wreck my december budget and checking","chatty")],
"runway":[("how many months could my savings cover me","plain"),("runway","short"),("If I lost my job, how long could savings plus checking carry me at my usual spending?","indirect")],
"payFrom":[("checking after rent","short"),("what will I have left in checking if I pay the Granite card","plain"),("if i take 400 out of savings what is it down to","slang")],
}
out=[]
for k,v in D.items():
    assert len(v)==3,k
    for i,(q,s) in enumerate(v,1):
        out.append({"id":f"c3-{k}-{i:02d}","question":q,"kind":k,"kindAlso":[],"style":s})
O=[
("Should I pay off the Harbor Rewards card first or the Granite card?","formal","advice on strategy"),
("why was november so expensive","plain","reason why"),
("what will my net worth be in 5 years","plain","forecast beyond this month"),
("move 500 from savings to checking","short","action: move money"),
("cancel my Streamflix","short","action: cancel subscription"),
("how much did I spend on gas last month","plain","no such category/data in world"),
("What's my credit score?","short","data not available"),
("is my spending too high compared to other people my age","indirect","judgment/benchmark"),
("how much will I spend next month on groceries","plain","forecast beyond this month"),
("which subscription should I cut to save money","chatty","advice"),
("what is my interest rate on the Granite card and how much interest did I pay this year","plain","interest paid total not given"),
("how much did I spend on Streamflix each month over the last year, month by month","dates","per-month series for one store not given"),
("how much have I paid in taxes this year","plain","taxes not in data"),
("pay my rent now","short","action: pay a bill"),
("what was my spending on weekends vs weekdays last month","compare","day-of-week split not given"),
]
for i,(q,s,n) in enumerate(O,1):
    out.append({"id":f"c3-outside-{i:02d}","question":q,"kind":"none","kindAlso":[],"style":s,"note":"OUTSIDE: "+n})
json.dump(out,open("/Users/someone/scratch/devwide/out/c3.json","w"),indent=1)
from collections import Counter
c=Counter(x["kind"] for x in out);print(len(out),len(c),set(c.values()),c["none"])
print(Counter(x["style"] for x in out))
