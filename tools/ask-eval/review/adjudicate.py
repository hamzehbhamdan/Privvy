#!/usr/bin/env python3
"""An adjudicator for the questions to review: one stronger look at each dispute, so the review starts sorted.

    python3 tools/ask-eval/review/adjudicate.py      # after labelers.py compare; resumable

For every question the page puts in "To review" (a rule flag, or a labeler outside the labels), GPT-5.5 at high
reasoning effort sees the current label (type, other fair types, figures with their values, the note) and all three
labelers' answers and reasons, and gives one verdict:
- fix:  the label is clearly wrong; a full corrected label comes with it.
- fine: the label stands; the doubts were misreadings.
- call: it turns on a rule for what the app should count as right; the rule is a yes/no question, and the label under
        the answer that changes it comes with it.
A last request groups the calls' rules, so each can be decided once. Suggested figure keys are then checked with
`ask-eval expect` on scratch copies, which also gives their values; keys it doesn't know are dropped and counted.
Writes labels/adjudicator/*.json (raw answers) and labels/adjudication.json (what make_page.py embeds).

The labels decide what the blind run grades, so nothing here changes them: the page only shows the verdicts, and
a suggested fix is applied when the reviewer presses "Use this fix". Prints counts only, never a question.
"""
import json, os, re, subprocess, sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import labelers as L  # noqa: E402
import make_page as P  # noqa: E402

NAME, MODEL, BATCH = 'adjudicator', 'gpt-5.5', 25
PRICE_IN, PRICE_OUT = 5.0, 30.0  # $ per million tokens, GPT-5.5 list price (Dec 2026)
OUT = os.path.join(L.OUT, NAME)
EXPECT = os.path.join(L.ROOT, 'tools', 'ask-eval', '.build', 'ask-eval')

KEYS = """total:P  total spending | cat:C:P  spending on category C | store:NAME:P  spending at a store
income:P  income (pay and interest) | incomeType:T:P  income of one type | avgIncome:N  average monthly income, last N full months
acct:NAME  one account's balance | net:P  income minus spending | find:N:P  total of purchases over $N
budget.free|spent|plan|projected:M  budget figures for a month | budget.cat.spent|target:C:M  one category's budget
nw.now  net worth now | nw.delta|start|high|low:R  net worth over a range R (1W 1M 3M 6M 1Y all; low takes 1M 6M 1Y)
bal.checking|savings|investments|owed|cash|cashAndSavings  balances
subs.monthly | subs.yearly | bills.monthly | recurring.monthly  recurring totals
sub:NAME  one recurring bill's typical charge | upcoming:D  bills due in the next D days | upcoming.item:TITLE:D  one upcoming item
paycheck.next  next paycheck | invest.total|change30  investments total and 30-day change | invest.top  the largest single holding
cashflow.in|spent|avgLeft:N  cash flow over N months | cashflow.avgSpent:N  average monthly spending, last N full months
avgCat:C:N | avgStore:NAME:N  average monthly spending on a category or at a store, last N full months
amt:DOLLARS  an amount the question names (for diff/sum, e.g. diff:bal.checking|amt:450)
x12:K  12 times K | diff:A|B  difference | sum:A+B  sum
P is this_month, last_month, this_year, this_week, all, last_N (days) or a month like 2026-08. M is this_month,
last_month or a month like 2026-08. Names, categories and titles are written exactly as in the test data."""

FLAG_WORDS = {
    'noFigures': 'no figures are expected, so only the type is graded',
    'zero': 'a figure is $0.00, so an answer saying "nothing yet" would be graded wrong',
    'lowestMonth': 'a lowest-month question; December has only 10 days of data, so it is the lowest month so far',
    'rentAsSub': 'rent is keyed as a recurring bill (sub:Maple Court Apartments)',
    'balanceAlso': 'a balance question with other fair types',
    'unknownType': 'a type is not one of the 36',
}


def prompt():
    kinds = open(os.path.join(L.NAT, 'kinds.txt'), encoding='utf-8').read().strip()
    facts = open(os.path.join(L.NAT, 'world-facts.txt'), encoding='utf-8').read().strip()
    rules = os.path.join(L.FIX, 'guided4-briefs', 'rules.txt')  # the reviewer's labeling rules, from his guided3 review
    RULES = ('\nTHE REVIEWER\'S LABELING RULES (decided by the person who owns the app; follow them)\n'
             + open(rules, encoding='utf-8').read().strip() + '\n') if os.path.exists(rules) and any(
                 s.startswith(('guided4', 'heldout4')) for s in L.SETS) else ''
    return f"""You are settling disputed labels in a test set for a personal finance app. A person types a question; the app
picks one of 36 question types, and code works out the answer from the person's data. Each test question is labelled
with the type that should be picked (plus other types that would also be fair), the figures a right answer must
contain, and a note on what a right answer gives. These labels decide what a test run grades as right.

Today is 2026-12-10, so "this month" is December 1-10, "last month" is November, "this year" is January 1 to
December 10.

THE 36 TYPES
{kinds}

"none": no type gives what's asked, so the app should say it can't answer that yet.

THE TEST DATA (the app also keeps every transaction with its date, store, category and amount; this is a summary)
{facts}

FIGURE KEYS
{KEYS}
{RULES}
Each question below comes with its current label and what three AI labelers said. Each labeler picked a type from the
question alone, and separately checked whether the figures fit the question; a simple rule may also have flagged it.
The labelers can be wrong: they misread questions, the data and the keys.

For each question give one verdict:
- "fix": the label is clearly wrong, and any careful person would agree. Give the whole corrected label in "fix":
  kind, also, figures (all must appear in the answer), figuresAnyOf (at least one must appear). Use only the key forms
  above, with names exactly as in the test data. Keep what was right.
- "fine": the label is right as it is. Say in "why" what the doubts got wrong.
- "call": whether the label is right turns on a rule for what the app should count as right that the definitions
  don't settle (for example, whether something counts as a subscription, or whether a near-miss type is good enough).
  Write the rule in "rule" as a short yes/no question that would apply to other questions too, not just this one.
  If one answer to the rule would change the label, give that answer in "fixWhen" ("yes" or "no") and the changed
  label in "fix"; otherwise leave both empty.
Prefer "call" to "fix" when reasonable people could disagree. "why" is one or two short sentences.

Reply with JSON only:
{{"verdicts": [{{"id": "...", "verdict": "fix|fine|call", "why": "...", "rule": "", "fixWhen": "",
  "fix": {{"kind": "...", "also": [], "figures": [], "figuresAnyOf": []}} or null}}]}}
one entry for every question, with the ids exactly as given."""


def group_prompt():
    return """Below are yes/no questions about rules for what a personal finance app should count as a right answer,
each written while judging one test question. Many ask the same thing in different words. Group the ones that
ask the same thing, and write one clear yes/no question for each group (short, plain words). Every id goes in
exactly one group; a question unlike any other is a group of one.

Reply with JSON only: {"groups": [{"rule": "...", "ids": ["..."]}]}"""


def to_review():
    """The questions the page puts in "To review", in the order of the sets, with their opaque ids."""
    lab = json.load(open(os.path.join(L.OUT, 'labelers.json'), encoding='utf-8'))
    opaque = {v: k for k, v in json.load(open(os.path.join(L.OUT, 'idmap.json'))).items()}
    known = {k['id'] for k in P.kinds(os.path.join(L.NAT, 'kinds.txt'))} | {'none'}
    out = []
    for s, (_, data) in L.load_sets().items():
        for q in data:
            qid = f'{s}/{q["id"]}'
            r = lab['items'].get(qid, {})
            fl = P.flags(q, known)
            if fl or r.get('typeDisagree') or r.get('figuresDisagree'):
                out.append((opaque[qid], qid, q, fl, r.get('labelers', {})))
    return out


def item_text(oid, q, fl, labs):
    exp = q.get('expected') or {}
    fig = lambda ks: [f'{k}  ({L.explain(k)}) = {exp.get(k, "?")}' for k in ks]
    x = {'id': oid, 'question': q['question'],
         'label': {'kind': q.get('kind') or 'none', 'also': q.get('kindAlso') or [],
                   'figures (all must appear)': fig(q.get('figures') or []),
                   'figuresAnyOf (at least one must appear)': fig(q.get('figuresAnyOf') or []),
                   'a right answer': q.get('note') or ''}}
    if fl:
        x['flagged'] = [FLAG_WORDS.get(f, f) for f in fl]
    said = {}
    for n, e in sorted(labs.items()):
        d = {}
        if 'kind' in e:
            d['type'] = e['kind'] + (f' (also fair: {", ".join(e["also"])})' if e.get('also') else '')
            d['why'] = e.get('reason', '')
        if 'figuresMatch' in e:
            d['figures fit'] = 'yes' if e['figuresMatch'] else 'no: ' + (e.get('problem') or '')
        said[f'labeler {len(said) + 1}'] = d
    x['labelers'] = said
    return x


def call(system, user):
    import urllib.request
    body = {'model': MODEL, 'reasoning_effort': 'high', 'response_format': {'type': 'json_object'},
            'messages': [{'role': 'developer', 'content': system}, {'role': 'user', 'content': user}]}
    req = urllib.request.Request('https://api.openai.com/v1/chat/completions', data=json.dumps(body).encode(),
                                 headers={'Authorization': 'Bearer ' + os.environ['OPENAI_API_KEY'],
                                          'Content-Type': 'application/json'})
    with urllib.request.urlopen(req, timeout=900) as r:
        out = json.load(r)
    u = out.get('usage', {})
    return out['choices'][0]['message']['content'], u.get('prompt_tokens', 0), u.get('completion_tokens', 0)


def ask(system, user, field, want, dest, label, tally):
    """One request with retries; the answer must hold every wanted id once."""
    import time, urllib.error
    if os.path.exists(dest):
        return json.load(open(dest, encoding='utf-8'))[field]
    for attempt in range(4):
        try:
            text, a, b = call(system, user)
            tally[0] += a; tally[1] += b
            got = json.loads(text)[field]
            ids = [i for g in got for i in g['ids']] if field == 'groups' else [g.get('id') for g in got]
            if sorted(ids) != sorted(want):
                raise ValueError(f'{len(set(ids) & set(want))}/{len(want)} ids back, {len(ids)} entries')
            json.dump({field: got, 'model': MODEL + ' (reasoning: high)'}, open(dest, 'w', encoding='utf-8'),
                      ensure_ascii=False, indent=1)
            print(f'  {label}: {len(got)} ok', flush=True)
            return got
        except (urllib.error.URLError, ValueError, KeyError, json.JSONDecodeError) as e:
            detail = e.read().decode()[:300] if isinstance(e, urllib.error.HTTPError) else str(e)[:200]
            quota = 'insufficient_quota' in detail or 'no credits' in detail
            print(f'  {label}: try {attempt + 1} failed ({type(e).__name__}: {" ".join(detail.split())[:160]})', flush=True)
            time.sleep((60 if quota else 5) * (attempt + 1))
    sys.exit(f'  {label}: gave up')


def resolve(fixes):
    """Check suggested keys with ask-eval expect on scratch copies; returns ({qid: {key: value}}, {qid: [bad keys]})."""
    sets = {s: data for s, (_, data) in L.load_sets().items()}
    bad = {}
    tmp = os.path.join(OUT, 'expect-check')  # scratch copies of the sets, rewritten each run (git-ignored)
    os.makedirs(tmp, exist_ok=True)
    while True:
        paths = {}
        for s, data in sets.items():
            copy = json.loads(json.dumps(data))
            for q in copy:
                f = fixes.get(f'{s}/{q["id"]}')
                if f:
                    q['figures'] = [k for k in f['figures'] if k not in bad.get(f'{s}/{q["id"]}', [])]
                    q['figuresAnyOf'] = [k for k in f['figuresAnyOf'] if k not in bad.get(f'{s}/{q["id"]}', [])]
            paths[s] = os.path.join(tmp, s + '.json')
            json.dump(copy, open(paths[s], 'w', encoding='utf-8'), indent=2, sort_keys=True, ensure_ascii=False)
        failed = None
        for s, p in paths.items():
            r = subprocess.run([EXPECT, 'expect', '--questions', p], capture_output=True, text=True)
            if r.returncode != 0:
                m = re.search(r'unknown figure key (.+)', r.stdout + r.stderr)
                if not m:
                    sys.exit('ask-eval expect failed for another reason; run it by hand on a scratch copy to see')
                failed = m.group(1).strip()
                break
        if failed is None:
            break
        # The key named may be part of a diff:/sum:/x12: key: drop every suggested key that holds it.
        hit = [(qid, k) for qid, f in fixes.items() for k in f['figures'] + f['figuresAnyOf']
               if failed in k and k not in bad.get(qid, [])]
        if not hit:
            sys.exit('ask-eval expect named a key no suggestion holds; stopping')
        for qid, k in hit:
            bad.setdefault(qid, []).append(k)
    values = {}
    for s, p in paths.items():
        for q in json.load(open(p, encoding='utf-8')):
            qid = f'{s}/{q["id"]}'
            if qid in fixes:
                values[qid] = {k: v for k, v in (q.get('expected') or {}).items()
                               if k in fixes[qid]['figures'] + fixes[qid]['figuresAnyOf']}
    return values, bad


def main():
    if not os.path.exists(EXPECT):
        sys.exit('build ask-eval first: tools/ask-eval/build.sh')
    os.makedirs(OUT, exist_ok=True)
    items = to_review()
    system = prompt()
    tally = [0, 0]
    verdicts = {}
    for i in range(0, len(items), BATCH):
        part = items[i:i + BATCH]
        user = 'Questions:\n' + json.dumps([item_text(o, q, fl, labs) for o, _, q, fl, labs in part],
                                           ensure_ascii=False, indent=1)
        got = ask(system, user, 'verdicts', [o for o, *_ in part], os.path.join(OUT, f'verdicts-{i // BATCH:02d}.json'),
                  f'verdicts {i // BATCH:02d}', tally)
        verdicts.update({v['id']: v for v in got})
    calls = {o: v['rule'] for o, v in verdicts.items() if v.get('verdict') == 'call' and v.get('rule')}
    groups = []
    if calls:
        groups = ask(group_prompt(), json.dumps([{'id': o, 'rule': r} for o, r in calls.items()], ensure_ascii=False,
                                                indent=1), 'groups', list(calls), os.path.join(OUT, 'groups.json'),
                     'groups', tally)
    group_of = {o: n for n, g in enumerate(groups) for o in g['ids']}

    known = {k['id'] for k in P.kinds(os.path.join(L.NAT, 'kinds.txt'))} | {'none'}
    by_qid, fixes, odd = {}, {}, 0
    for o, qid, q, fl, labs in items:
        v = verdicts[o]
        verdict = v.get('verdict') if v.get('verdict') in ('fix', 'fine', 'call') else 'call'
        f = v.get('fix') if isinstance(v.get('fix'), dict) and v.get('fix').get('kind') else None
        if f:
            f = {'kind': f['kind'], 'kindAlso': [a for a in f.get('also') or [] if a != f['kind']],
                 'figures': list(f.get('figures') or []), 'figuresAnyOf': list(f.get('figuresAnyOf') or [])}
            if f['kind'] not in known or any(a not in known for a in f['kindAlso']):
                odd += 1; f = None
        if verdict == 'fix' and not f:
            verdict = 'call'
        e = {'verdict': verdict, 'why': v.get('why', '')}
        if verdict == 'call':
            e.update(rule=v.get('rule', ''), group=group_of.get(o), fixWhen=v.get('fixWhen', '') if f else '')
        if f and verdict != 'fine':
            e['fix'] = f; fixes[qid] = f
        by_qid[qid] = e
    values, bad = resolve(fixes)
    for qid, e in by_qid.items():
        if 'fix' in e:
            e['values'] = values.get(qid, {})
            if bad.get(qid):
                e['droppedKeys'] = bad[qid]
                e['fix']['figures'] = [k for k in e['fix']['figures'] if k not in bad[qid]]
                e['fix']['figuresAnyOf'] = [k for k in e['fix']['figuresAnyOf'] if k not in bad[qid]]
    json.dump({'model': MODEL + ' (reasoning: high)', 'items': by_qid,
               'groups': [{'rule': g['rule'], 'n': len(g['ids'])} for g in groups]},
              open(os.path.join(L.OUT, 'adjudication.json'), 'w', encoding='utf-8'), ensure_ascii=False, indent=1)

    n = lambda w: sum(1 for e in by_qid.values() if e['verdict'] == w)
    print(f'{len(by_qid)} questions: fix {n("fix")}, fine {n("fine")}, your call {n("call")} '
          f'(in {len(groups)} rules; {sum(1 for e in by_qid.values() if e.get("fix") and e["verdict"] == "call")} with a fix for one answer)')
    print(f'suggested keys ask-eval does not know, dropped: {sum(len(b) for b in bad.values())} on {len(bad)} questions; '
          f'suggestions with an unknown type, dropped: {odd}')
    if tally[0]:
        print(f'this run: {tally[0]} tokens in, {tally[1]} out, about ${tally[0] / 1e6 * PRICE_IN + tally[1] / 1e6 * PRICE_OUT:.2f}')


def values(path):
    """Fill in figure values for another file of suggested labels (e.g. labels/from-notes.json), in place."""
    d = json.load(open(path, encoding='utf-8'))
    fixes = {qid: e['fix'] for qid, e in d['items'].items() if e.get('fix')}
    vals, bad = resolve(fixes)
    for qid, e in d['items'].items():
        if e.get('fix'):
            e['values'] = vals.get(qid, {})
            if bad.get(qid):
                e['droppedKeys'] = bad[qid]
                e['fix']['figures'] = [k for k in e['fix']['figures'] if k not in bad[qid]]
                e['fix']['figuresAnyOf'] = [k for k in e['fix']['figuresAnyOf'] if k not in bad[qid]]
    json.dump(d, open(path, 'w', encoding='utf-8'), ensure_ascii=False, indent=1)
    print(f'{len(fixes)} suggested labels; keys ask-eval does not know, dropped: {sum(len(b) for b in bad.values())}')


if __name__ == '__main__':
    if len(sys.argv) == 3 and sys.argv[1] == '--values':
        values(sys.argv[2])
    else:
        main()
