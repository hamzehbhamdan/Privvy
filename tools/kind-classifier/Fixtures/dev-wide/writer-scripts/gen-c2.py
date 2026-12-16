import json, collections
Q = {
"spendTotal":[("short","total spend november"),("chatty","ok so I was just wondering, across everything I buy, what's the grand total I've gone through so far in December?"),("formal","Please provide my aggregate expenditure for October 2026.")],
"spendOn":[("typo","how mch did i spnd at Corner Bean Coffee in november"),("indirect","I feel like groceries have been eating my money lately, what's the number for this month?"),("short","DashDine spending, last 3 months")],
"spendCompare":[("compare","Greenleaf Market vs Fieldstone Foods, which one got more of my money in November?"),("short","dining or groceries, bigger this month?"),("nonnative","I want see what I pay more, shopping or entertainment, for last month")],
"spendByCategory":[("short","spending breakdown"),("slang","whats eating my cash, what categories are the worst this month"),("formal","Kindly itemize my expenditures by category for October.")],
"topStores":[("short","top merchants"),("indirect","I'd love to know which shops I keep handing the most cash to over the past year"),("dates","biggest places I spent in November, ranked")],
"purchaseCount":[("short","RideLoop trips this month"),("chatty","how many separate times did I order from DashDine in November, I think it was a lot"),("typo","hwo many tiems did i buy groceris in octobr")],
"spendAverage":[("short","avg monthly spend"),("rephrase","On a typical month, what's the usual amount that goes out on groceries?"),("nonnative","How much money I use for dining each month, in average?")],
"monthCompare":[("compare","was October cheaper than September overall"),("typo","did i spend mroe in novmber than octobr on groceries"),("formal","Compare my December spending to November's, please.")],
"monthRank":[("short","priciest month 2026"),("indirect","which month this year did I blow the most money, and which one was my frugal low?"),("slang","what month was my cheapest this year lol")],
"bigPurchases":[("short","anything over $500 lately?"),("rephrase","List the single charges bigger than 100 dollars I made in November."),("vague","any huge one-off buys this month")],
"incomeIn":[("short","income in November"),("rephrase","What did I take home from pay and interest during October?"),("dates","has any money landed in my account so far this December?")],
"incomeAverage":[("short","average pay per month"),("formal","What is my mean monthly income across the recent months, and does it fluctuate?"),("slang","roughly how much do I bring in monthly")],
"nextPaycheck":[("short","next payday"),("chatty","I'm running a bit low so when does my salary hit next and for how much?"),("nonnative","What day I will get my next salary")],
"cashFlow":[("rephrase","What was left over after bills and everything in November?"),("short","money in vs out"),("compare","over the past six months how much do I keep monthly on average, income minus spending")],
"balance":[("short","checking balance"),("typo","how much is in rainy day savigns rn"),("indirect","I'm about to swipe my Granite card, how much do I owe on it at the moment?")],
"allBalances":[("short","all accounts"),("formal","Please display the current balance of each of my accounts."),("chatty","can you just run me through every account I've got and what's sitting in each one")],
"cardDebt":[("short","card debt"),("rephrase","What's the damage on my credit cards right now, Granite and Harbor Rewards?"),("nonnative","how much money I owe to the credit cards total")],
"balanceCompare":[("compare","savings vs checking, how big is the gap"),("short","IRA versus 401k balance"),("rephrase","How much higher is Rainy Day Savings than Everyday Checking?")],
"netWorth":[("short","net worth"),("chatty","just curious what I'm worth altogether if I add up what I have and take away what I owe"),("formal","State my present net worth and its composition.")],
"netWorthChange":[("dates","did my net worth grow since last month?"),("short","net worth this year"),("rephrase","By how much has what I'm worth moved over the last twelve months?")],
"netWorthHigh":[("short","net worth peak"),("indirect","what's the best and the worst my total wealth has looked in the last year"),("typo","hightest netwrth ive had this mnth")],
"investments":[("short","investments"),("rephrase","How's my retirement money doing, what are the main funds I hold?"),("slang","what's my stock stuff worth and what's the biggest holding")],
"budgetLeft":[("short","budget left"),("slang","how much can I still blow this month before I bust my plan"),("formal","What portion of my December budget remains unspent?")],
"budgetCategory":[("short","groceries budget status"),("typo","hows my shoping budgt looking"),("dates","did I stay under my dining budget in November?")],
"budgetOver":[("short","over budget where"),("rephrase","Are there any spending categories that have gone past their limit this month?"),("dates","what blew my budget last month")],
"budgetProjection":[("short","month-end projection"),("indirect","at the rate I'm going, will I end December above my budget plan?"),("nonnative","where I will finish this month with spending if I keep like now")],
"budgetPastMonth":[("dates","how did November go against budget"),("short","last month vs plan"),("formal","Please show October's actual expenditure relative to the budget I had set.")],
"subscriptions":[("short","my subscriptions"),("chatty","I keep forgetting what I'm signed up for, can you list all the monthly services I pay and the yearly cost"),("slang","what recurring subs am I paying for")],
"recurringOne":[("short","Pulse Fitness cost"),("rephrase","What do I pay for TuneBox annually, and when is the next charge?"),("typo","hwo much is my skyline fiber a month")],
"recurringCompare":[("compare","Tempo Mobile vs Skyline Fiber, which costs more?"),("short","Streamflix or TuneBox pricier"),("nonnative","What is more expensive to me, the AI Assist Pro or the CloudNote")],
"billsTotal":[("short","monthly bills total"),("rephrase","Excluding subscriptions, how much do my regular bills run each month?"),("vague","what do my fixed costs add up to every month")],
"upcoming":[("short","bills due soon"),("dates","what payments are coming up before Christmas?"),("chatty","hey what do I have to pay over the next week or so, don't want any surprises")],
"cardPayment":[("short","card payment due"),("formal","On what date are my credit card payments due and in what amounts?"),("slang","when do I gotta pay Harbor Rewards")],
"afford":[("short","can I afford $250?"),("rephrase","If I bought something for 800 dollars right now, what would that do to my budget and my checking?"),("nonnative","I want buy a laptop 1200 dollar, is possible this month, how much remain")],
"runway":[("short","savings runway"),("indirect","if my paychecks stopped tomorrow, how many months could my savings carry me?"),("typo","how long wuld my savigns and chekcing last")],
"payFrom":[("short","checking after rent"),("rephrase","What would my Everyday Checking look like if I paid the Granite card from it?"),("chatty","say I settle the Lakeview Electric bill out of checking, how much would still be there?")],
}
out=[]
for k,v in Q.items():
    assert len(v)==3,k
    for i,(s,q) in enumerate(v,1):
        out.append({"id":f"c2-{k}-{i:02d}","question":q,"kind":k,"kindAlso":[],"style":s})
O=[
("Should I pay off my Harbor Rewards card before saving more?","indirect","advice, a judgment"),
("how much will I spend in total in March 2027","dates","forecast beyond this month"),
("Why was November so much more expensive than October?","compare","asks for a reason why"),
("move $500 from savings to checking","short","does an action, moves money"),
("cancel my Streamflix","short","does an action, cancels a bill"),
("What's my credit score?","short","data not in the app"),
("Am I spending too much on dining?","vague","judgment"),
("How much did I spend on dining in 2025?","dates","period beyond data shown"),
("what will my net worth be in five years","chatty","long forecast"),
("What's my interest rate on the Granite card and how much interest did I pay last year?","formal","APR history not given by any type"),
("How much have I spent on groceries each week this month?","rephrase","weekly split not offered"),
("Which of my subscriptions should I cut?","indirect","advice"),
("What's the median size of my purchases at Fieldstone Foods?","nonnative","figure none gives"),
("how much tax will I owe on my salary this year","slang","money data doesn't have"),
("Pay the Skyline Fiber bill from checking now","formal","does an action, pays a bill"),
]
for i,(q,s,n) in enumerate(O,1):
    out.append({"id":f"c2-outside-{i:02d}","question":q,"kind":"none","kindAlso":[],"style":s,"note":"OUTSIDE: "+n})
json.dump(out,open("/Users/someone/scratch/devwide/out/c2.json","w"),indent=1)
d=json.load(open("/Users/someone/scratch/devwide/out/c2.json"))
c=collections.Counter(x["kind"] for x in d)
print(len(d),len(c),set(c.values()),c["none"])
print(collections.Counter(x["style"] for x in d))
