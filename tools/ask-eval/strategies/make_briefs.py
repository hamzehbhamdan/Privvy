#!/usr/bin/env python3
"""Writer folders for dev5 and blind5 (Gemini's three slots went to GPT-5.5 and Claude: its credits ran out on Dec 16): each holds a brief and the files it may read, nothing else.

    python3 tools/ask-eval/strategies/make_briefs.py SCRATCH     # writes SCRATCH/set5/<writer>/ and SCRATCH/set5/out/

The briefs are guided4's (tools/ask-eval/Fixtures/guided4-briefs), with new personas and style leans, new counts and
ids, and the output path. Type-balanced writers ("g") get the 36 types, the figure keys and the owner's labelling rules
and label their own questions (shown to the adjudicator); general writers ("h") get only the world's facts and don't
label. Claude helpers read the folder; GPT-5.5 and Gemini get the same files pasted in (write_api.py).
"""
import os
import re
import shutil
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
G4 = os.path.normpath(os.path.join(HERE, '..', 'Fixtures', 'guided4-briefs'))

# writer: (set, kind of brief, who writes it, per type, unsupported or total, lean or persona)
WRITERS = {
    'd5g1': ('dev5', 'g', 'claude', 3, 20,
             'dictated by voice: run-on sentences with no punctuation, numbers and dates spelled out in words ("four hundred bucks", "december first"), filler words ("um", "like", "so basically"), and the odd word misheard.'),
    'd5g2': ('dev5', 'g', 'openai', 3, 20,
             'someone used to work spreadsheets: abbreviations (acct, txn, YTD, MTD, MoM, avg, bal), questions that pack a period and a comparison together, and plain business wording mixed with personal words.'),
    'd5h1': ('dev5', 'h', 'openai', 0, 80,
             '45, two kids, runs the household budget from this account; asks about family costs, bills, groceries and saving; types on a laptop in full, careful sentences.'),
    'd5h2': ('dev5', 'h', 'claude', 0, 80,
             '22, first full-time job, new to budgeting; asks simple and sometimes muddled questions, uses slang and shorthand, sometimes gets the words for money things wrong.'),
    'b5g1': ('blind5', 'g', 'claude', 3, 24,
             'questions framed around what is going on in life (a trip, a move, a birthday, payday, the holidays): relative dates tied to events ("since we got back", "before payday"), and a mix of casual and careful wording.'),
    'b5g2': ('blind5', 'g', 'openai', 3, 24,
             'keyword searches and terse commands ("dining dec", "rent vs last yr", "checking bal"), mixed with some full questions; abbreviations and missing words.'),
    'b5g3': ('blind5', 'g', 'openai', 3, 24,
             'polite, hedged and wordy ("would you mind telling me roughly..."), indirect phrasing, the odd grammar slip, and questions that explain why they are asking.'),
    'b5h1': ('blind5', 'h', 'claude', 0, 110,
             '60, a few years from retiring; watches the investment and retirement accounts and the fixed bills closely; formal, complete sentences; asks about trends, totals and what is coming up.'),
    'b5h2': ('blind5', 'h', 'openai', 0, 110,
             '31, salaried and paid twice a month, often tight before payday; asks about what is left, what is due before the next paycheck, where money went, and how this month compares; types quickly on the phone.'),
    'b5h3': ('blind5', 'h', 'claude', 0, 110,
             '39, shares this account with a partner; asks about shared bills, subscriptions, who spent what where, and big purchases; casual spoken style, often asks two things at once.'),
}

# blind6, the overnight round's final check (Dec 16 night): six new writers, new leans and personas, the same counts
# as blind5. Picked by `ASK_SET=6`.
WRITERS6 = {
    'b6g1': ('blind6', 'g', 'claude', 3, 24,
             'follow-up style: questions that start with "and", "also", "what about", "ok so", but still make sense on their own; exact dates ("on the 3rd", "12/1") and amounts with cents mixed in.'),
    'b6g2': ('blind6', 'g', 'openai', 3, 24,
             'English as a second language: careful but unusual word order and word choice ("how much money I spent for food in last month"), articles dropped or added, British spellings.'),
    'b6g3': ('blind6', 'g', 'claude', 3, 24,
             'very precise: exact date ranges ("from Nov 3 to Nov 17"), accounts, cards, stores and bills named exactly, sometimes asking for a breakdown, a ranking or a count.'),
    'b6h1': ('blind6', 'h', 'openai', 0, 110,
             '27, works shifts and is paid every two weeks; checks spending after long shifts, asks about takeout, rides, forgotten subscriptions and whether the bills are covered; types tersely on the phone, with typos.'),
    'b6h2': ('blind6', 'h', 'claude', 0, 110,
             '50, owns a home and saves carefully; asks about net worth, savings, the investment accounts, the big fixed bills and how this year compares with last; writes like an email, sometimes in several sentences.'),
    'b6h3': ('blind6', 'h', 'openai', 0, 110,
             '35, just moved cities and is still learning what the app can do; asks what it can tell, mixes in questions it cannot answer, and names stores and bills loosely or slightly wrong.'),
}
# Set 7 (Dec 16, late night, after blind6 showed personas are the gap): dev6, a readable dev set of six varied
# personas, and blind7, a sealed check by four other personas. All written by Claude helpers (GPT's key is at its
# spend limit). Picked by `ASK_SET=7`.
WRITERS7 = {
    'd6h1': ('dev6', 'h', 'claude', 0, 80,
             '19, a college student with a first account of their own; short lowercase texts, slang and shorthand; asks basic things and sometimes things no money app can answer.'),
    'd6h2': ('dev6', 'h', 'claude', 0, 80,
             '42, a freelancer whose income comes in unevenly; asks what came in and when, whether the bills are covered, cash flow and spending by month; mixes in business words.'),
    'd6h3': ('dev6', 'h', 'claude', 0, 80,
             '55, anxious about money; long worried questions with background and reassurance-seeking, several sentences, sometimes asks the same thing two ways in one message.'),
    'd6h4': ('dev6', 'h', 'claude', 0, 80,
             '33, dictates to a voice assistant: no punctuation, numbers and dates spoken in words, filler words, and the odd store or bill name misheard.'),
    'd6h5': ('dev6', 'h', 'claude', 0, 80,
             '47, a careful planner; forward-looking questions (what is due, budget pace, how long savings last), month-to-month comparisons, wants exact figures and exact periods.'),
    'd6h6': ('dev6', 'h', 'claude', 0, 80,
             '28, English is a second language; simple words, literal phrasing from another language, mixed tenses, articles dropped or added.'),
    'b7h1': ('blind7', 'h', 'claude', 0, 80,
             '72, retired; polite and formal, writes like a letter; asks about the bills, savings, the investment accounts and what is coming up.'),
    'b7h2': ('blind7', 'h', 'claude', 0, 80,
             '24, does gig work; terse phone typing with typos and abbreviations; asks about rides, food delivery, what is left this month and whether rent is covered.'),
    'b7h3': ('blind7', 'h', 'claude', 0, 80,
             '38, a busy parent of three; often asks two things at once; family costs, groceries, kids things, subscriptions, how this month compares.'),
    'b7h4': ('blind7', 'h', 'claude', 0, 80,
             '45, runs a small business on the side from this personal account; money in and out, big purchases, card balances, comparisons with last month; uses accounting words loosely.'),
}
# blind8 (Dec 17 evening, the owner chose "Pick, guards, new set"): four new personas, blind7's shape, written by
# Claude helpers before any guard is built and sealed (ids and counts only). Picked by `ASK_SET=8`.
WRITERS8 = {
    'b8h1': ('blind8', 'h', 'claude', 0, 80,
             '30, a nurse on night shifts who checks the app half-awake on breaks; short questions with missing words and the odd wrong store name; asks what is left until payday, late-night takeout and rides, and whether a charge went through.'),
    'b8h2': ('blind8', 'h', 'claude', 0, 80,
             '66, recently widowed and newly in charge of the household money; careful plain questions, sometimes the wrong word for a money thing; asks what bills are coming, what is in savings and the retirement accounts, and whether spending is normal.'),
    'b8h3': ('blind8', 'h', 'claude', 0, 80,
             '29, a data-minded engineer; compact precise questions asking for breakdowns, rankings, averages, exact date ranges and year-to-date numbers, sometimes with symbols like >, % and vs.'),
    'b8h4': ('blind8', 'h', 'claude', 0, 80,
             '36, saving for a house with a partner while planning a wedding; chatty, upbeat questions, sometimes two at once; asks about progress on saving, big purchases, wedding costs so far, and what to cut back on.'),
}
# blind9 (Dec 18, the owner: "Build a fresh set"): four new personas, blind8's shape, to measure how Ask reads time
# periods (commit 526a5a97) against main before it. Two personas think in stretches of time; two are general. Written
# by Claude helpers after the period change was committed, blind to the code, and sealed (ids and counts only) until
# it is scored once. Picked by `ASK_SET=9`.
WRITERS9 = {
    'b9h1': ('blind9', 'h', 'claude', 0, 80,
             '51, a middle-school teacher who budgets by the school year and the seasons; thinks in stretches of time and compares one stretch with another; writes complete, slightly old-fashioned sentences.'),
    'b9h2': ('blind9', 'h', 'claude', 0, 80,
             '34, a self-employed contractor paid unevenly who plans weeks and months ahead; asks what is coming due, what came in and went out over different stretches, and how months compare; abbreviates a lot on the phone.'),
    'b9h3': ('blind9', 'h', 'claude', 0, 80,
             '26, a grad student living on a stipend; casual lowercase questions with slang and the odd typo; asks whether money will last until the next payment, what subscriptions cost, and where the money is going.'),
    'b9h4': ('blind9', 'h', 'claude', 0, 80,
             '58, keeps the household books for herself and her husband; organized and direct; asks for totals, checks one period against another, bills and card payments, and how savings and investments are doing.'),
}
SET = os.environ.get('ASK_SET', '5')
if SET == '9':
    WRITERS = WRITERS9
if SET == '6':
    WRITERS = WRITERS6
if SET == '7':
    WRITERS = WRITERS7
if SET == '8':
    WRITERS = WRITERS8


def brief(wid):
    st, kind, _, per, n, lean = WRITERS[wid]
    out = f'OUT/{wid}.json'
    if kind == 'g':
        src = open(os.path.join(G4, 'BRIEF-g4a.md'), encoding='utf-8').read()
        old_lean = next(l for l in src.splitlines() if 'Your style lean:' in l)
        src = src.replace(old_lean, f'   **Your style lean:** {lean}')
        src = src.replace('(g4a)', f'({wid})').replace('g4a-', f'{wid}-')
        src = src.replace('write 5 questions', f'write {per} questions').replace('(01-05)', f'(01-0{per})')
        src = src.replace('Write 30 that sound', f'Write {n} that sound').replace('(01-30)', f'(01-{n})')
        src = src.replace('5 questions per type and 30 unsupported', f'{per} questions per type and {n} unsupported')
    else:
        src = open(os.path.join(G4, 'BRIEF-h4a.md'), encoding='utf-8').read()
        old_who = next(l for l in src.splitlines() if l.startswith('**Who you are:**'))
        src = src.replace(old_who, f'**Who you are:** {lean}')
        src = src.replace('(h4a)', f'({wid})').replace('h4a-', f'{wid}-')
        src = src.replace('110 questions', f'{n} questions').replace('110 items', f'{n} items')
        src = src.replace(f'{wid}-110', f'{wid}-{n:03d}')
    # Point the output at this run's folder; guided4's path must not survive.
    src = re.sub(r'/private/tmp/[^`]*?/guided4/out/[^`]*', out, src)
    assert 'guided4' not in src and 'g4a' not in src and 'h4a' not in src, wid
    return src


def main():
    scratch = sys.argv[1]
    base = os.path.join(scratch, f'set{SET}')
    os.makedirs(os.path.join(base, 'out'), exist_ok=True)
    src = os.path.join(scratch, 'guided4', 'briefs-src')
    for wid, (st, kind, who, per, n, lean) in WRITERS.items():
        d = os.path.join(base, wid)
        os.makedirs(d, exist_ok=True)
        files = ['kinds.txt', 'world-facts.txt', 'keys.txt', 'rules.txt'] if kind == 'g' else ['world-facts.txt']
        for f in files:
            shutil.copy(os.path.join(src, kind, f), os.path.join(d, f))
        text = brief(wid).replace('OUT/', os.path.join(base, 'out') + '/')
        open(os.path.join(d, 'BRIEF.md'), 'w', encoding='utf-8').write(text)
        print(wid, st, kind, who, 'files:', ', '.join(files))


if __name__ == '__main__':
    main()
