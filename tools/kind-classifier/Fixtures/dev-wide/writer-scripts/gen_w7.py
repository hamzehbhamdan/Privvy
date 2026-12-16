import json
D = {
"spendTotal":[("did I blow through a ton of money in November","indirect"),("total spending last month","short"),("Add up everything I've spent so far this December","rephrase"),("ok so how much have I burned through this whole year across everything, like all my accounts together","chatty")],
"spendOn":[("what did Greenleaf Market cost me last month","rephrase"),("how much has DashDine gotten out of me lately","slang"),("what's the damage on dining this month so far","indirect"),("Streamflix spend this year","short")],
"spendCompare":[("Fieldstone Foods or Greenleaf Market, which one gets more of my money this year","compare"),("groceries vs dining in November","short"),("am I putting more into Corner Bean Coffee or Sakura Table lately, side by side for last month","indirect"),("Compare what I spent on transport and entertainment in October","formal")],
"spendByCategory":[("what's eating most of my money","vague"),("category breakdown for November","short"),("which category is my biggest this month","plain"),("could you split up my October spending by type so I can see where it went","chatty")],
"topStores":[("who am I giving the most money to","indirect"),("top 5 merchants last month","short"),("biggest places I spend money over the past year","plain"),("where does most of my cash end up store-wise, say for this whole year","rephrase")],
"purchaseCount":[("how often did I order from DashDine in November","plain"),("number of Greenleaf Market trips this month","short"),("how many times have I grabbed coffee at Corner Bean this year","chatty"),("count of RideLoop rides last month","rephrase")],
"spendAverage":[("what do I usually spend on groceries per month","plain"),("avg monthly spending","short"),("in a normal month how much goes to DashDine","indirect"),("on a typical month over the last several months, what's my overall spending","formal")],
"monthCompare":[("was November pricier than October","plain"),("groceries, November against October","compare"),("did I spend less this month than last month so far","indirect"),("October vs September total spending","short")],
"monthRank":[("which month was the worst for my wallet this year","indirect"),("cheapest month so far in 2026","short"),("rank my months by spending","plain"),("when did I spend the least and the most this year, which months","dates")],
"bigPurchases":[("anything over $300 in the past month","short"),("show me big one-time charges above 500 this year","plain"),("any single charge over a hundred bucks in December","dates"),("did I make any large purchases in November, like over 200 dollars","chatty")],
"incomeIn":[("how much did I get paid in November","plain"),("money coming in last month","vague"),("income this year so far","short"),("what did my paychecks and interest add up to in October","rephrase")],
"incomeAverage":[("average monthly income","short"),("does my pay change much month to month","indirect"),("on average how much lands in my account each month","plain"),("typical monthly earnings over the last six months and how much they swing","formal")],
"nextPaycheck":[("when do I get paid next","plain"),("is payday coming up soon","indirect"),("next paycheck amount and date","short"),("how long until my salary hits","rephrase")],
"cashFlow":[("how much did I keep after expenses in October","indirect"),("am I saving money each month on average","vague"),("income vs spending, last 6 months","compare"),("what was left over once everything was paid last month","chatty")],
"balance":[("how much in my checking","short"),("what's sitting in Rainy Day Savings","plain"),("Granite card balance","short"),("hey how much do I have in the 401k right now","chatty")],
"allBalances":[("show me every account","short"),("list all my accounts and what's in each one","plain"),("balances","short"),("what do I have across all of my banks and cards","vague")],
"cardDebt":[("how much do I owe on the Granite card and Harbor Rewards","plain"),("total credit card debt","short"),("am I carrying much on my cards","indirect"),("what do the credit cards come to altogether","rephrase")],
"balanceCompare":[("checking vs savings, what's the gap","compare"),("which is bigger, my IRA or the 401k, and by how much","compare"),("Rainy Day Savings minus Everyday Checking","short"),("compare my Granite card to my Harbor Rewards balance","formal")],
"netWorth":[("what am I worth right now","indirect"),("net worth","short"),("if I added up everything I own and took away what I owe, what would I have","chatty"),("what's my total net worth made of","rephrase")],
"netWorthChange":[("am I richer than a month ago","indirect"),("how much has my net worth grown since last December","dates"),("net worth change over the past month","short"),("has my wealth gone up or down this year","plain")],
"netWorthHigh":[("what's my peak net worth lately","vague"),("lowest my net worth got this year","plain"),("net worth high and low over the past month","short"),("what was the best my net worth ever looked in the last year","chatty")],
"investments":[("how are my investments doing","vague"),("what's in my portfolio","indirect"),("biggest holding I have","short"),("how much do I have invested across the IRA and 401k","plain")],
"budgetLeft":[("how much can I still spend this month","plain"),("is there any room left in my December budget","indirect"),("am I still within budget for December","vague"),("budget remaining","short")],
"budgetCategory":[("am I doing ok on groceries","indirect"),("how's my shopping budget looking","plain"),("dining budget for November, did I stay under it","dates"),("how much of the household budget have I used up","rephrase")],
"budgetOver":[("what am I overspending on","indirect"),("which budget categories are in the red","slang"),("anything over budget in November","dates"),("where am I running hot this month","vague")],
"budgetProjection":[("at this rate where will I land by the end of December","plain"),("will I go over budget this month","indirect"),("projected spending end of month","short"),("am I on pace to bust my plan this month","slang")],
"budgetPastMonth":[("how did I do in November compared to my plan","compare"),("was I under budget in October","plain"),("last month's budget results","short"),("did I stick to my budget back in September","dates")],
"subscriptions":[("what am I subscribed to","plain"),("list my subs and what they cost","slang"),("how much do all my subscriptions run me a year","indirect"),("anything I pay for every month that I might've forgotten about","chatty")],
"recurringOne":[("when's Skyline Fiber next due","plain"),("what does Pulse Fitness cost me per year","rephrase"),("AI Assist Pro cost","short"),("is rent coming up soon","indirect")],
"recurringCompare":[("Streamflix vs TuneBox, which costs more","compare"),("rent versus electric","short"),("compare my phone bill and my internet","formal"),("is Pulse Fitness more expensive than AI Assist Pro","plain")],
"billsTotal":[("what do my bills add up to monthly","plain"),("how much goes to subscriptions each month versus regular bills","compare"),("total recurring costs","short"),("what are my fixed monthly costs","rephrase")],
"upcoming":[("anything due before Christmas","dates"),("what bills are coming up this week","plain"),("upcoming payments through the end of the month","formal"),("do I have anything to pay soon","vague")],
"cardPayment":[("when's the Granite card payment due","plain"),("how much do I need to pay on Harbor Rewards","indirect"),("credit card due dates","short"),("what's my next card payment","rephrase")],
"afford":[("can I swing a new couch for $1,200","slang"),("could I afford 400 on a weekend trip","plain"),("would a $250 jacket break my budget","indirect"),("can I buy a 2000 dollar laptop right now","chatty")],
"runway":[("how many months could I live off my savings","plain"),("if my income stopped, how long would I last","indirect"),("savings runway","short"),("how long would Rainy Day Savings plus checking cover me","rephrase")],
"payFrom":[("what's left in checking after I pay Maple Court","plain"),("if I pay off the Harbor Rewards card from checking what do I have left","indirect"),("checking balance after a $500 payment","short"),("after Skyline Fiber goes out, how much will my checking show","chatty")],
}
ALSO = {("spendTotal",0):[], }
O = [
("Should I pay off my Harbor Rewards card before putting more into savings?","indirect","advice, not a figure"),
("Why was November so much more expensive than October?","plain","asks for a reason"),
("How much will I have in savings by next June?","plain","forecast beyond this month"),
("Cancel my AI Assist Pro subscription","short","action: cancel a bill"),
("Move $500 from checking to savings","short","action: move money"),
("What's my credit score?","short","money the data doesn't have"),
("Is my rent too high for what I make?","indirect","judgment"),
("What's the APR on the Harbor Rewards card?","plain","figure no type gives"),
("How much interest will I pay on the Granite card this year?","plain","forecast and figure no type gives"),
("How much did I spend on Streamflix back in 2024?","dates","data doesn't go back that far"),
("Which stock should I buy with my extra money?","vague","investment advice"),
("What will my spending look like in March?","plain","forecast beyond this month"),
("Pay my Tempo Mobile bill now","short","action: pay a bill"),
("What percent of my income am I saving each month?","plain","percentage figure no type gives"),
("How much did I spend on weekends compared to weekdays?","compare","figure no type gives"),
("What's my average purchase size at DashDine?","plain","figure no type gives"),
("What's in my Venmo balance?","short","account not in the data"),
("How much of my 401k growth this year came from market returns?","plain","figure no type gives"),
("Why am I over pace on shopping this month?","indirect","asks for a reason"),
("When will my Granite card be paid off if I keep paying like this?","chatty","forecast beyond this month"),
]
out=[]
for k,qs in D.items():
    assert len(qs)==4,k
    for i,(q,s) in enumerate(qs,1):
        out.append({"id":f"w7-{k}-{i:02d}","question":q,"kind":k,"kindAlso":[],"style":s})
assert len(D)==36 and len(O)==20
for i,(q,s,n) in enumerate(O,1):
    out.append({"id":f"w7-outside-{i:02d}","question":q,"kind":"none","kindAlso":[],"style":s,"note":"OUTSIDE: "+n})
# a few kindAlso
m={o["id"]:o for o in out}
m["w7-spendTotal-02"]["kindAlso"]=[]
m["w7-budgetCategory-04"]["kindAlso"]=[]
m["w7-budgetLeft-03"]["kindAlso"]=["budgetProjection"] if False else []
m["w7-balance-04"]["kindAlso"]=["investments"] if False else []
json.dump(out,open("/Users/someone/scratch/devwide/out/w7.json","w"),indent=1)
import collections
j=json.load(open("/Users/someone/scratch/devwide/out/w7.json"))
c=collections.Counter(x["kind"] for x in j)
print(len(j),len(c),set(c.values()),c["none"])
