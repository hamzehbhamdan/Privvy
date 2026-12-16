import json
D={
"spendTotal":[("What is the total of my spending in November?","dates"),("how much money I spent all together this month","nonnative"),("total spent last month","short"),("Please tell me the whole amount that I have spend in October, for everything","formal")],
"spendOn":[("how much I spend for the groceries in this month","nonnative"),("Greenleaf Market spending in November?","short"),("Can you say me what was the money going to dining during October","indirect"),("my spending on Streamflix this year, how it is","vague")],
"spendCompare":[("what is more, groceries or dining, for last month?","compare"),("Compare my spending of DashDine and Corner Bean Coffee in November","compare"),("I spend more in shopping or in household this month, please check","nonnative"),("Fieldstone Foods vs Greenleaf Market, which one take more of my money in October","compare")],
"spendByCategory":[("spending by categories for November","short"),("In which category goes most of my money this month?","nonnative"),("Show me the break down of my expenses per category in October","rephrase"),("what is my biggest category of spending","vague")],
"topStores":[("which stores I am spending the most money","nonnative"),("top shops last month","short"),("Tell me the places where I leave the most of money in this year, please","chatty"),("List my biggest merchants for November","rephrase")],
"purchaseCount":[("how many time I bought in Fieldstone Foods this month","nonnative"),("number of DashDine orders in November","short"),("How many purchases I made on groceries during October?","plain"),("I want to know the count of my visits to Blue Door Tavern last month","indirect")],
"spendAverage":[("what is the average I spend each month for groceries","nonnative"),("monthly average spending","short"),("In normal month, how much money go out from me on dining?","vague"),("Give me the typical monthly spend at Greenleaf Market over the last months","formal")],
"monthCompare":[("November or October, in which month I spent more?","compare"),("compare my groceries spending of this month with the last month","compare"),("Was spending in September higher than August","plain"),("is last month more expensive than the month before, for dining","vague")],
"monthRank":[("which month of this year was the most expensive for me","nonnative"),("my cheapest month this year","short"),("In what month I have spent the lowest amount from January until now?","dates"),("rank the months of this year by how much I spent","rephrase")],
"bigPurchases":[("any big purchases above 500 dollars in November?","plain"),("show purchases more than 100 dollar this month","nonnative"),("single payments over 300 last month","short"),("I would like to see if there is some expensive thing I bought, higher than 250 dollars, in October","chatty")],
"incomeIn":[("how much money entered to my account in November","nonnative"),("income last month","short"),("What was my total pay and interest received during October?","formal"),("did I get any money this month","vague")],
"incomeAverage":[("what is my income on average per month","nonnative"),("avg monthly income","slang"),("Does my income change from month to month, and how much it is usually?","indirect"),("Tell me the mean of what I earn monthly in the last 6 months","dates")],
"nextPaycheck":[("when I will get the next salary","nonnative"),("next paycheck?","short"),("What day is coming my next pay and how much it will be","rephrase"),("how long until my payday and the amount","vague")],
"cashFlow":[("how much money stay for me after all spending in November","nonnative"),("income vs spending for last month","compare"),("On average per month, how much I keep after the expenses in the last 6 months?","dates"),("am I earning more than I spend? show me the numbers for this year","indirect")],
"balance":[("how much money I have in the checking","nonnative"),("savings balance","short"),("What is the balance on the Granite card?","plain"),("tell me how is the amount inside my Rainy Day Savings now","chatty")],
"allBalances":[("show me all of my accounts with the amounts","nonnative"),("balances of everything","short"),("I want to see how much each account have","indirect"),("list every account and its balance please","formal")],
"cardDebt":[("how much I owe in the credit cards","nonnative"),("card debt","short"),("What is the total of the money I must pay to Granite Card and Harbor Rewards?","formal"),("my cards, how much debt they have each one","vague")],
"balanceCompare":[("difference between my checking and my savings","compare"),("Which have more money, Everyday Checking or Rainy Day Savings, and how much more?","compare"),("savings minus checking","slang"),("compare Granite Card with Harbor Rewards balance, please","nonnative")],
"netWorth":[("what is my net worth now","plain"),("how much I am worth in total, with assets and debts","nonnative"),("net worth","short"),("Could you calculate the all I own minus all I owe?","indirect")],
"netWorthChange":[("how my net worth changed in the last month","nonnative"),("net worth growth this year","short"),("Did my wealth go up or down since January? From how much to how much?","dates"),("tell me the movement of my net worth over the past 12 months","formal")],
"netWorthHigh":[("what was the highest and lowest of my net worth in this year","nonnative"),("peak net worth","short"),("When my net worth was at maximum in the last year?","vague"),("show me the best and the worst net worth value during last month","dates")],
"investments":[("how much money is in my investments","nonnative"),("show my holdings","short"),("What are the biggest things I invest in, like VTI?","chatty"),("how did my investment accounts do since last month","rephrase")],
"budgetLeft":[("how much I can still spend in this month's budget","nonnative"),("budget left","short"),("Please show me the budget plan for December and what remain","formal"),("am I inside the plan this month? how much is free","vague")],
"budgetCategory":[("how is my budget for groceries","nonnative"),("shopping budget vs spent","short"),("What was the dining budget in November, and how much I used?","dates"),("tell me about the entertainment budget, I want to know the target and the spending","chatty")],
"budgetOver":[("which categories are over the budget","nonnative"),("what I overspent this month","slang"),("In November, where I went above the plan?","dates"),("any category that is running too fast against budget?","vague")],
"budgetProjection":[("where will I end this month with the spending","nonnative"),("projected spending december","short"),("if I continue like now, how much I will spend by the end of month versus my plan","indirect"),("Show me the projection of my budget for this month","rephrase")],
"budgetPastMonth":[("how I did with the budget in November","nonnative"),("october budget result","short"),("Did I stay under the plan last month?","plain"),("Compare my spending against the plan for September, please","formal")],
"subscriptions":[("what subscriptions I have","nonnative"),("list my subs","slang"),("How much money I pay every month and year for the subscriptions?","plain"),("show me all the things I am subscribed to","rephrase")],
"recurringOne":[("how much cost Skyline Fiber every month and year?","nonnative"),("when is Tempo Mobile due next","plain"),("Pulse Fitness price","short"),("tell me about my rent, the cost and the next date to pay","chatty")],
"recurringCompare":[("which one is more expensive, Pulse Fitness or Streamflix","compare"),("compare my Skyline Fiber and Tempo Mobile bills","compare"),("the rent against electricity, what is bigger?","vague"),("TuneBox vs CloudNote cost per month","short")],
"billsTotal":[("how much I pay for bills every month","nonnative"),("monthly bills total","short"),("What is the sum of my fixed payments, without the subscriptions?","formal"),("how much go to subscriptions and how much to the other bills per month","nonnative")],
"upcoming":[("what bills I need to pay in the next 7 days","nonnative"),("due this week?","short"),("Is there any payment coming before December 25?","dates"),("show me what I must pay soon","vague")],
"cardPayment":[("when I need to pay the credit card","nonnative"),("Granite Card payment due date","short"),("how much is the next payment for each of my cards","rephrase"),("minimum and due date for Harbor Rewards please","formal")],
"afford":[("can I afford to buy something of 400 dollars this month","nonnative"),("if I buy a 150 dollar thing, what remain in my budget and checking?","indirect"),("afford 1000?","short"),("Is it ok for me to spend 250 dollars now, how it affect the budget","chatty")],
"runway":[("for how many months my savings can live if I spend like now","nonnative"),("savings runway","short"),("If I stop to work, how long the savings plus checking will last me?","indirect"),("how much time can I survive with the money in savings","slang")],
"payFrom":[("how much remain in checking after I pay the rent","nonnative"),("checking after paying Granite Card?","short"),("If I pay 500 dollars from Everyday Checking, what is the balance then","plain"),("What would my savings show if I pay the Harbor Rewards card from there","formal")],
}
also={"spendOn":{},"billsTotal":{}}
# kindAlso tweaks
ka={("spendOn",3):[],("topStores",3):[],("incomeIn",3):[],("allBalances",3):[],("recurringOne",3):[],("budgetLeft",3):[],("netWorthHigh",3):["netWorthChange"],("budgetPastMonth",1):[],("budgetCategory",0):[]}
out=[]
for k,qs in D.items():
    assert len(qs)==4,k
    for i,(q,s) in enumerate(qs,1):
        out.append({"id":f"w4-{k}-{i:02d}","question":q,"kind":k,"kindAlso":[],"style":s})
U=[
("should I cancel Streamflix to save money?","advice"),
("Will I be over the budget in January?","forecast beyond this month"),
("why did I spend so much on groceries in November","reason why"),
("how much I spend in Amazon this month","store not in data"),
("move 500 dollars from savings to checking please","action: move money"),
("cancel my TuneBox subscription","action: cancel bill"),
("what is the spending of my husband on dining","not the person's data"),
("how much will I have in savings by next June","forecast beyond this month"),
("Is my rent too high for my income?","judgment"),
("what is my credit score","money data doesn't have"),
("how much interest I will pay on the Granite card this year","figure not given"),
("pay the Harbor Rewards card now from my checking","action: make payment"),
("what is the best card to use for the groceries","advice"),
("how much tax I paid this year","data doesn't have"),
("how much I spent on gas in Chicago last weekend","weekly/place detail not given"),
("which of my subscriptions I use the least","judgment, usage not in data"),
("how much I should save every month to retire","advice/forecast"),
("what was my spending on the Tuesday last week","single-day figure not given"),
("how is the stock price of VTI today","market data not in data"),
("what is my spending per day on average this month","per-day figure not given"),
]
for i,(q,n) in enumerate(U,1):
    out.append({"id":f"w4-outside-{i:02d}","question":q,"kind":"none","kindAlso":[],"style":"nonnative","note":"OUTSIDE: "+n})
ka={"w4-netWorthHigh-04":["netWorthChange"],"w4-allBalances-03":["balance"]}
for o in out:
    if o["id"] in ka: o["kindAlso"]=ka[o["id"]]
json.dump(out,open("/Users/someone/scratch/devwide/out/w4.json","w"),indent=1)
from collections import Counter
c=Counter(o["kind"] for o in out);print(len(c),set(c.values()),c["none"],len(out))
