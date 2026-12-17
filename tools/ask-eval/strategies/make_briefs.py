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
    base = os.path.join(scratch, 'set5')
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
