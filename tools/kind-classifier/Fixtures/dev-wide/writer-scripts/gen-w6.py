import json
S = {
"spendTotal":[("How much have I spent so far this month?","dates"),("total spend last month","short"),("what did everything add up to in October, all categories","rephrase"),("yo how much did i blow in total in november lol","slang")],
"spendOn":[("How much did I drop at Greenleaf Market last month?","dates"),("groceries so far this month","short"),("What's my dining spend for the month before last?","dates"),("can you tell me the total I've paid DashDine over November","formal")],
"spendCompare":[("Which was higher in November, dining or groceries?","compare"),("DashDine vs Corner Bean Coffee this month","compare"),("Did I put more into shopping or dining last month?","compare"),("groceries compared to Drinks and dining, October","compare")],
"spendByCategory":[("Break down my spending by category for November","plain"),("where's my money going so far this month","dates"),("biggest spending category last month?","short"),("i want to see what each category took out of me in the month before last","indirect")],
"topStores":[("top places I spent money in November","plain"),("Which stores take the most from me?","vague"),("biggest merchants so far this month","dates"),("Rank the shops I've spent the most at over the past year","formal")],
"purchaseCount":[("How many times did I hit Greenleaf Market in November?","plain"),("number of DashDine orders this month","short"),("count my grocery purchases last month","rephrase"),("how often have I stopped at Corner Bean since the start of December","dates")],
"spendAverage":[("What's my average monthly spend on groceries?","plain"),("what do I typically spend per month overall","vague"),("on avg how much goes to dining each month lately","slang"),("Fieldstone Foods monthly average","short")],
"monthCompare":[("Did I spend more in November than in October?","compare"),("December so far vs November, which is higher?","compare"),("groceries this month versus last month","compare"),("Compare the month before last with last month for total spending","dates")],
"monthRank":[("What was my most expensive month this year?","plain"),("cheapest month so far in 2026?","short"),("which month did I spend the most money, and which the least","compare"),("rank my months by how much I spent","rephrase")],
"bigPurchases":[("Any single purchase over $300 this month?","plain"),("show charges above 100 dollars in November","rephrase"),("anything bigger than 50 bucks in the last week","dates"),("were there any big purchases, over 500, since the start of the year","indirect")],
"incomeIn":[("How much did I get paid in November?","plain"),("income so far this month","dates"),("how much came in the month before last","dates"),("money received in October, pay and interest","formal")],
"incomeAverage":[("What's my average monthly income?","plain"),("how steady is my pay from one month to the next","vague"),("what do I bring in per month, on average, lately","rephrase"),("typical take-home each month","short")],
"nextPaycheck":[("When's my next paycheck?","plain"),("next payday?","short"),("how much is my next deposit and when does it land","rephrase"),("how many days till I get paid again","indirect")],
"cashFlow":[("How much did I have left after spending last month?","dates"),("money in vs money out for November","compare"),("on average, how much am I left with each month over the last half year","dates"),("cash flow this month so far","short")],
"balance":[("How much is in my checking?","plain"),("Granite card balance","short"),("what's sitting in Rainy Day Savings right now","rephrase"),("whats the balance on my IRA","typo")],
"allBalances":[("Show every account balance","plain"),("list all my accounts and what's in each one","rephrase"),("balances","short"),("give me a rundown of how much is in all my accounts","chatty")],
"cardDebt":[("How much do I owe on my cards?","plain"),("card debt","short"),("what's outstanding on Granite and Harbor Rewards right now","rephrase"),("total credit card balance I'm carrying","formal")],
"balanceCompare":[("How much more is in savings than checking?","compare"),("checking vs savings balance","compare"),("Granite card compared to Harbor Rewards, which owes more?","compare"),("what's the gap between my IRA and my 401k","rephrase")],
"netWorth":[("What's my net worth?","plain"),("how much am I worth","vague"),("net worth breakdown","short"),("tell me my total net worth and what it's made up of","rephrase")],
"netWorthChange":[("How has my net worth changed this year?","dates"),("is my net worth up or down over the last month","dates"),("did my net worth grow compared to this time last year","compare"),("net worth change since November 10","dates")],
"netWorthHigh":[("What's the highest my net worth has been this year?","plain"),("what were my net worth peak and low over the past month","dates"),("lowest net worth in the last year","short"),("best and worst my net worth got in the past twelve months","compare")],
"investments":[("What are my investments worth?","plain"),("how's my portfolio doing compared to a month ago","compare"),("biggest holdings","short"),("what's the total in my 401k and IRA together","rephrase")],
"budgetLeft":[("How much is left in my budget this month?","plain"),("money left to spend before the month ends","dates"),("budget status","short"),("am I still within plan so far this month","indirect")],
"budgetCategory":[("How's my dining budget doing?","plain"),("groceries budget vs actual last month","compare"),("shopping budget this month, how much have I used","dates"),("did I stay inside my dining budget in November","dates")],
"budgetOver":[("Which categories am I over budget on?","plain"),("what went over budget last month","dates"),("any categories running over pace","rephrase"),("where did I overspend in November compared to plan","compare")],
"budgetProjection":[("Where will my spending end up this month?","plain"),("projected spend for December vs my plan","compare"),("at this pace what will I have spent by month end","rephrase"),("am I on track to blow my budget this month","indirect")],
"budgetPastMonth":[("How did I do against my budget in November?","plain"),("last month's spending vs the plan","compare"),("was November over budget overall","rephrase"),("November budget result","short")],
"subscriptions":[("What subscriptions do I pay for?","plain"),("list my subs with the monthly and yearly total","rephrase"),("what am I subscribed to","short"),("how much do all my subscriptions run me","vague")],
"recurringOne":[("How much is my Streamflix a year?","plain"),("when's Tempo Mobile next due","short"),("what does CloudNote cost me monthly and annually","rephrase"),("how much is the Skyline Fiber bill and when is it coming up","dates")],
"recurringCompare":[("Which costs more, my internet or my phone?","compare"),("Streamflix vs TuneBox","compare"),("compare my gym and AI Assist Pro","compare"),("is Lakeview Electric higher than Skyline Fiber each month","compare")],
"billsTotal":[("How much are my bills each month?","plain"),("monthly cost of subscriptions versus other bills","compare"),("what do my recurring charges add up to","rephrase"),("total fixed bills per month","short")],
"upcoming":[("What's due in the next two weeks?","dates"),("bills coming up before Christmas","dates"),("anything due by Dec 20","dates"),("upcoming payments this week","short")],
"cardPayment":[("When is my credit card payment due?","plain"),("how much do I have to pay on Harbor Rewards on the 25th","rephrase"),("Granite card payment","short"),("what card payments are coming up","vague")],
"afford":[("Could I afford a 300 dollar purchase this month?","plain"),("can I buy a $1,200 laptop right now","rephrase"),("if I spend 450 bucks, what's left in my budget","indirect"),("is an 80 dollar dinner out okay for me this month","chatty")],
"runway":[("How long would my savings last?","plain"),("how many months could I live on savings if income stopped","rephrase"),("savings plus checking, how many months at my average spending","rephrase"),("runway","short")],
"payFrom":[("What would be left in checking after paying rent?","plain"),("balance in checking if I pay 500 toward the Granite card","rephrase"),("if I pay Harbor Rewards out of savings what remains","indirect"),("checking after the Tempo Mobile bill","short")],
}
U=[("Should I pay off the Harbor Rewards card or put the money in savings?","plain","advice"),
("Why was November so much more expensive than October?","plain","reason why"),
("What will my spending be in February?","plain","forecast beyond this month"),
("Cancel my AI Assist Pro subscription","plain","action: cancel a bill"),
("Move $500 from checking to savings","plain","action: move money"),
("How much have I paid in income tax this year?","plain","tax data not in app"),
("What's my credit score?","short","credit score not in data"),
("How much interest have I paid on my cards this year?","plain","figure no type gives"),
("Is Streamflix worth keeping?","vague","judgment"),
("What will my net worth be in five years?","plain","long forecast"),
("Which ETF should I buy with my savings?","plain","investment advice"),
("How much did I spend on dining each week in November?","plain","weekly split no type gives"),
("What's the average price of my DashDine orders?","plain","per-order average not given"),
("Pay my Skyline Fiber bill now","short","action: pay a bill"),
("How much do I spend on weekends compared to weekdays?","compare","weekday split not given"),
("What's my savings rate compared to last year?","compare","rate and last-year data not given"),
("How much is in my Bitcoin wallet?","plain","account not in data"),
("Am I spending too much on groceries?","vague","judgment"),
("Will I go over budget in January?","plain","forecast beyond this month"),
("How much did I spend in 2025 in total?","dates","data lacks full prior year")]
out=[]
for k,l in S.items():
    assert len(l)==4,k
    for i,(q,s) in enumerate(l,1):
        out.append({"id":f"w6-{k}-{i:02d}","question":q,"kind":k,"kindAlso":[],"style":s})
for i,(q,s,n) in enumerate(U,1):
    out.append({"id":f"w6-outside-{i:02d}","question":q,"kind":"none","kindAlso":[],"style":s,"note":"OUTSIDE: "+n})
assert len(S)==36 and len(U)==20
json.dump(out,open("/Users/someone/scratch/devwide/out/w6.json","w"),indent=1)
print(len(out))
