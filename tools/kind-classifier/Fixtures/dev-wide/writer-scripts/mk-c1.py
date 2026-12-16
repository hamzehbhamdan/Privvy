import json
S={
"spendTotal":[("total spent in November","dates"),("hey so what's the damage been overall this month, like everything I've spent so far","chatty"),("How much money have I spent altogether this year?","plain")],
"spendOn":[("Greenleaf Market spend this month","short"),("how much have i put towards dining out in november","rephrase"),("What did I shell out at DashDine over the past three months?","slang")],
"spendCompare":[("groceries vs dining last month","compare"),("Am I spending more at Fieldstone Foods or Greenleaf Market this year?","compare"),("Between shopping and entertainment which one took more of my money in October, and by how much?","formal")],
"spendByCategory":[("spending breakdown november","short"),("What category do I spend the most in?","vague"),("can u show me wich categories my money went to in october","typo")],
"topStores":[("top merchants","short"),("Which stores have I spent the most money at over the last year?","plain"),("who gets most of my money, like which shops, in november","indirect")],
"purchaseCount":[("how many DashDine orders in november","short"),("Number of grocery trips I made this month","formal"),("How often did I buy from Corner Bean Coffee over the last 3 months, like how many times?","chatty")],
"spendAverage":[("avg monthly spend on groceries","short"),("On average, what do I spend each month overall?","plain"),("how much do i normally blow on shopping per month","slang")],
"monthCompare":[("November vs October spending","compare"),("Was dining higher in November than it was in September?","compare"),("compare what I spent so far this month to all of last month","dates")],
"monthRank":[("highest spending month","short"),("Which month this year did I spend the least?","plain"),("What's been my priciest month in 2026 and my cheapest one?","rephrase")],
"bigPurchases":[("purchases over $500 in november","short"),("any big charges this month, say above 300 bucks?","slang"),("Show me every single transaction larger than 100 dollars since October","dates")],
"incomeIn":[("income in November","short"),("how much did I get paid last month","plain"),("What was the total of money deposited into my accounts as salary and interest in October?","formal")],
"incomeAverage":[("avg monthly income","short"),("Roughly how much do I bring in per month, and does it change a lot?","vague"),("what is typical pay per month over the last 6 months","dates")],
"nextPaycheck":[("next paycheck?","short"),("when do i get paid again and how much will it be","chatty"),("Could you tell me the date my next salary deposit is expected?","formal")],
"cashFlow":[("money in vs money out last month","compare"),("On average how much do I have left over each month after spending?","rephrase"),("did i save anything in november or did i overspend","indirect")],
"balance":[("checking balance","short"),("how much cash is sitting in Rainy Day Savings right now","chatty"),("How much is in my Summit 401(k)?","plain")],
"allBalances":[("all my accounts","short"),("Give me a list of every account I have with what's in each one","rephrase"),("whats the balance on everything i got","typo")],
"cardDebt":[("credit card debt","short"),("How much do I owe on the Granite and Harbor cards right now?","plain"),("what's the damage on my credit cards","slang")],
"balanceCompare":[("savings vs checking","compare"),("Difference between my checking and savings balance?","compare"),("which has more money, Everyday Checking or the Rainy Day Savings, and by how much","chatty")],
"netWorth":[("net worth","short"),("what am I worth right now overall","vague"),("Could you give me my total net worth and what it consists of?","formal")],
"netWorthChange":[("net worth change this year","short"),("Did my net worth go up or down over the past month?","dates"),("how much richer am i than a year ago","indirect")],
"netWorthHigh":[("peak net worth","short"),("What was the lowest point my net worth hit in the last year?","plain"),("highest and lowest net worth this past month","dates")],
"investments":[("investments","short"),("how are my investments doing, what are the biggest holdings","chatty"),("What is the total in my IRA and 401k together?","rephrase")],
"budgetLeft":[("budget left","short"),("how much can I still spend this month","rephrase"),("Where do I stand with my monthly budget so far?","vague")],
"budgetCategory":[("dining budget","short"),("am I within my shopping budget this month?","plain"),("How much of the groceries allowance did I use up in November?","dates")],
"budgetOver":[("over budget categories","short"),("which categories blew past budget in november","slang"),("Is any category running ahead of pace this month?","formal")],
"budgetProjection":[("projected spending","short"),("At this rate how much will I have spent by the end of December?","dates"),("will i go over my plan this month if i keep going like this","indirect")],
"budgetPastMonth":[("november budget results","short"),("did I stick to my plan last month","vague"),("How did my total spending in November measure up against what I had planned for it?","formal")],
"subscriptions":[("subscriptions","short"),("list all the things I'm subscribed to and what they cost per year","chatty"),("what recurring memberships am i paying for","rephrase")],
"recurringOne":[("Tempo Mobile cost","short"),("When is my Skyline Fiber next due and how much is it?","plain"),("how much is pulse fitnes per year","typo")],
"recurringCompare":[("Streamflix vs TuneBox","compare"),("Which is pricier, Skyline Fiber or Tempo Mobile?","compare"),("compare my gym and my AI Assist Pro subscription","rephrase")],
"billsTotal":[("monthly bills total","short"),("How much do my subscriptions and my regular bills add up to every month?","plain"),("what do i pay in bills each month, not counting subscriptions","rephrase")],
"upcoming":[("bills due this week","short"),("What payments are coming up before Christmas?","dates"),("anything i need to pay in the next 10 days","vague")],
"cardPayment":[("card payment due date","short"),("How much do I need to pay on the Harbor Rewards card and by when?","plain"),("when are my credit cards due","vague")],
"afford":[("can I afford $150?","short"),("I'm thinking about buying a laptop for 1200, would that fit this month?","chatty"),("if i spend 400 on a new jacket how much would be left in checking and in my budget","indirect")],
"runway":[("savings runway","short"),("If I stopped working, how many months could I live off my savings and checking?","indirect"),("how long til my savings run out at my normal spending","slang")],
"payFrom":[("checking after rent","short"),("What would my checking balance be if I paid off the Harbor Rewards card from it?","plain"),("If I pay 500 out of savings, what's left?","vague")],
}
O=[
("Should I pay off the Harbor Rewards card before the Granite card?","advice or judgment"),
("What will my spending be in February?","forecast beyond this month"),
("Why was my grocery spending so high in November?","asks for a reason"),
("How much is in my crypto wallet?","no such account in data"),
("Cancel my TuneBox subscription","action: cancel a bill"),
("Move 500 dollars from savings to checking","action: move money"),
("Is Streamflix worth keeping?","judgment"),
("How much interest will I pay on the Granite card this year?","figure no type gives"),
("What's my credit score?","money data not held"),
("What will my net worth be in five years?","long forecast"),
("How much tax was withheld from my paychecks this year?","data doesn't have it"),
("Which store costs me the most per visit on average?","figure no type gives"),
("Is my budget realistic for next year?","forecast and judgment"),
("Pay my Skyline Fiber bill now","action: pay a bill"),
("How does my savings rate compare to other people my age?","outside data, comparison to others"),
]
out=[]
for k,v in S.items():
    assert len(v)==3,k
    for i,(q,s) in enumerate(v,1):
        out.append({"id":f"c1-{k}-{i:02d}","question":q,"kind":k,"kindAlso":[],"style":s})
for i,(q,n) in enumerate(O,1):
    out.append({"id":f"c1-outside-{i:02d}","question":q,"kind":"none","kindAlso":[],"style":"plain","note":"OUTSIDE: "+n})
assert len(S)==36 and len(O)==15
json.dump(out,open("/Users/someone/scratch/devwide/out/c1.json","w"),indent=1)
print(len(out))
