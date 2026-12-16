#!/usr/bin/env python3
"""Independent labelers for a question set, so the label review can start where they disagree.

    python3 tools/ask-eval/review/labelers.py prep                 # label-free inputs + prompts -> labels/in/
    python3 tools/ask-eval/review/labelers.py run gemini|openai    # call the API, batch by batch -> labels/<name>/
    python3 tools/ask-eval/review/labelers.py compare               # against the set's labels -> labels/labelers.json

Two passes, so the figure keys (which give the type away) can't anchor the type:
- types: each question's text only. The labeler picks the type and any other fair types.
- figures: each question's text and its figure keys in words. The labeler says whether they match what's asked.

A labeler never sees the set's own labels. Every command prints ids and counts only, never a question, so whoever
runs it stays blind to the set. API keys come from the environment (OPENAI_API_KEY, GEMINI_API_KEY) and are never
printed. Other labelers (the Opus subagent) write the same files by hand: labels/<name>/types-NN.json and
figures-NN.json, in the formats the prompts ask for.
"""
import hashlib, json, os, random, re, sys, time, urllib.error, urllib.request

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.normpath(os.path.join(HERE, '..', '..', '..'))
FIX = os.path.join(ROOT, 'tools', 'ask-eval', 'Fixtures')
NAT = os.path.join(ROOT, 'tools', 'kind-classifier', 'Fixtures', 'dev-natural')
SETS = ['guided3a', 'guided3b']
OUT = os.path.join(HERE, 'labels')
# For testing on other files: REVIEW_SETS=/path/a.json,/path/b.json REVIEW_OUT=/some/folder
if os.environ.get('REVIEW_SETS'):
    paths = os.environ['REVIEW_SETS'].split(',')
    FIX = os.path.dirname(paths[0])
    SETS = [os.path.splitext(os.path.basename(x))[0] for x in paths]
if os.environ.get('REVIEW_OUT'):
    OUT = os.environ['REVIEW_OUT']
IN = os.path.join(OUT, 'in')
BATCH = int(os.environ.get('REVIEW_BATCH', 48))
MODELS = {'openai': 'gpt-5.5', 'gemini': 'gemini-3.1-pro-preview'}

MONTHS = ['January', 'February', 'March', 'April', 'May', 'June', 'July', 'August', 'September', 'October',
          'November', 'December']


def period(p):
    fixed = {'this_month': 'this month (Dec 1-10)', 'last_month': 'last month (November)',
             'this_year': 'this year (Jan 1 - Dec 10)', 'this_week': 'this week', 'all': 'all time'}
    if p in fixed:
        return fixed[p]
    m = re.match(r'last_(\d+)$', p or '')
    if m:
        return f'the last {m.group(1)} days'
    m = re.match(r'(\d{4})-(\d{2})$', p or '')
    if m:
        return f'{MONTHS[int(m.group(2)) - 1]} {m.group(1)}'
    return p or '?'


RANGE = {'1W': 'a week', '1M': 'a month', '3M': '3 months', '6M': '6 months', '1Y': 'a year', 'all': 'all time'}


def explain(k):
    """A figure key in words (the same reading as the review page's)."""
    if k.startswith('x12:'):
        return f'12 × ({explain(k[4:])})'
    if k.startswith('diff:'):
        a, b = k[5:].split('|', 1)
        return f'difference between ({explain(a)}) and ({explain(b)})'
    if k.startswith('sum:'):
        return ' + '.join(explain(x) for x in k[4:].split('+'))
    p = k.split(':') + ['', '', '']
    t = {
        'total': f'Total spending, {period(p[1])}', 'cat': f'Spending on category "{p[1]}", {period(p[2])}',
        'store': f'Spending at {p[1]}, {period(p[2])}', 'income': f'Income (pay and interest), {period(p[1])}',
        'incomeType': f'Income of type "{p[1]}", {period(p[2])}',
        'avgIncome': f'Average monthly income over the last {p[1]} full months', 'acct': f'Balance of {p[1]}',
        'upcoming.item': f'{p[1]}, due in the next {p[2]} days', 'paycheck.next': 'Next paycheck amount',
        'find': f'Total of purchases over ${p[1]}, {period(p[2])}', 'net': f'Income minus spending, {period(p[1])}',
        'budget.free': f'Budget: free to spend, {period(p[1])}', 'budget.spent': f'Budget: spent so far, {period(p[1])}',
        'budget.plan': f'Budget: planned total, {period(p[1])}',
        'budget.projected': f'Budget: projected total, {period(p[1])}',
        'budget.cat.spent': f'Budget: spent on "{p[1]}", {period(p[2])}',
        'budget.cat.target': f'Budget: plan for "{p[1]}", {period(p[2])}', 'nw.now': 'Net worth now',
        'nw.delta': f'Net worth change over {RANGE.get(p[1], p[1])}',
        'nw.start': f'Net worth at the start of {RANGE.get(p[1], p[1])}',
        'nw.high': f'Highest net worth over {RANGE.get(p[1], p[1])}', 'bal.checking': 'Checking balance',
        'bal.savings': 'Savings balance', 'bal.investments': 'Investments, all accounts',
        'bal.owed': 'Owed on credit cards', 'bal.cash': 'Cash and other manual assets',
        'bal.cashAndSavings': 'Checking plus savings', 'subs.monthly': 'Subscriptions per month',
        'bills.monthly': 'Bills (not subscriptions) per month', 'recurring.monthly': 'Bills and subscriptions per month',
        'subs.yearly': 'Subscriptions per year', 'sub': f'Typical charge of the recurring bill "{p[1]}"',
        'upcoming': f'Bills due in the next {p[1]} days', 'invest.total': 'Investments total',
        'invest.top': 'Largest single holding (one fund or stock), not an account', 'invest.change30': 'Investment change over 30 days',
        'nw.low': f'Lowest net worth over {RANGE.get(p[1], p[1])}',
        'cashflow.avgSpent': f'Average monthly spending over the last {p[1]} full months (this month left out)',
        'avgCat': f'Average monthly spending on category "{p[1]}" over the last {p[2]} full months',
        'avgStore': f'Average monthly spending at {p[1]} over the last {p[2]} full months',
        'amt': f'The amount ${p[1]} named in the question',
        'cashflow.in': f'Income over the last {p[1]} months', 'cashflow.spent': f'Spending over the last {p[1]} months',
        'cashflow.avgLeft': f'Average left over per month, last {p[1]} months',
    }
    return t.get(p[0], 'unknown key')


def load_sets():
    out = {}
    for s in SETS:
        raw = open(os.path.join(FIX, s + '.json'), 'rb').read()
        out[s] = (hashlib.sha256(raw).hexdigest(), json.loads(raw))
    return out


def types_prompt():
    kinds = open(os.path.join(NAT, 'kinds.txt'), encoding='utf-8').read().strip()
    facts = open(os.path.join(NAT, 'world-facts.txt'), encoding='utf-8').read().strip()
    return f"""You are labelling test questions for a personal finance app. A person types a question; the app picks one of
36 question types, and code then works out the answer from the person's data. For each test question, decide which
type's answer gives what the question asks for.

Today is 2026-12-10 (so "this month" is December 1-10 and "last month" is November).

THE 36 TYPES
{kinds}

"none": no type gives what's asked, so the app should say it can't answer that yet. Use "none" when the question asks
for something the types don't cover, or something the data below doesn't record, even if a type is related.

THE TEST DATA THE APP HAS (for judging what can be answered)
The app keeps every transaction with its date, store, category and amount, and every account, bill and budget. The
summary below shows monthly totals and lists for brevity; it isn't everything the app can see.
{facts}

For each question, give:
- "kind": the one type whose answer best gives what's asked, or "none".
- "also": other types whose answer would ALSO fully give what's asked (often none). Leave out types that give only
  part of it or something near it.
- "reason": one short sentence.

Reply with JSON only: {{"labels": [{{"id": "...", "kind": "...", "also": ["..."], "reason": "..."}}]}}, one entry for
every question, with the ids exactly as given."""


def figures_prompt():
    facts = open(os.path.join(NAT, 'world-facts.txt'), encoding='utf-8').read().strip()
    return f"""You are checking test questions for a personal finance app. Each question below comes with the figures a
right answer must contain, written as keys and spelled out in words. Check whether those figures are what the question
asks for: the right quantity, the right period, the right category, store or account.

Today is 2026-12-10, so "this month" is December 1-10, "last month" is November, "this year" is January 1 to
December 10. "All of these" means every figure must appear; "at least one of these" means any one is enough.

THE TEST DATA (for names of accounts, categories, stores and bills)
{facts}

For each question, give "match": true if the figures fit what's asked, false if any is wrong or one that's asked
for is missing, and "problem": one short sentence when match is false (empty otherwise).

Reply with JSON only: {{"checks": [{{"id": "...", "match": true, "problem": ""}}]}}, one entry for every question,
with the ids exactly as given."""


def prep():
    sets = load_sets()
    os.makedirs(IN, exist_ok=True)
    # The sets' own ids name the type they were written for, and the files run in blocks of one type: labelers get
    # opaque ids in shuffled order instead, and idmap.json (never sent) turns them back.
    every = [(s, q) for s, (_, data) in sets.items() for q in data]
    random.Random(20261216).shuffle(every)
    idmap = {f'q{n + 1:03d}': f'{s}/{q["id"]}' for n, (s, q) in enumerate(every)}
    qs, fs = [], []
    for n, (s, q) in enumerate(every):
        qid = f'q{n + 1:03d}'
        qs.append({'id': qid, 'question': q['question']})
        keys, any_of = q.get('figures') or [], q.get('figuresAnyOf') or []
        if keys or any_of:
            f = {'id': qid, 'question': q['question']}
            if keys:
                f['all of these'] = [f'{k}: {explain(k)}' for k in keys]
            if any_of:
                f['at least one of these'] = [f'{k}: {explain(k)}' for k in any_of]
            fs.append(f)
    open(os.path.join(IN, 'types-prompt.txt'), 'w', encoding='utf-8').write(types_prompt())
    open(os.path.join(IN, 'figures-prompt.txt'), 'w', encoding='utf-8').write(figures_prompt())
    nt = nf = 0
    for i in range(0, len(qs), BATCH):
        json.dump(qs[i:i + BATCH], open(os.path.join(IN, f'types-{i // BATCH:02d}.json'), 'w', encoding='utf-8'),
                  ensure_ascii=False, indent=1); nt += 1
    for i in range(0, len(fs), BATCH):
        json.dump(fs[i:i + BATCH], open(os.path.join(IN, f'figures-{i // BATCH:02d}.json'), 'w', encoding='utf-8'),
                  ensure_ascii=False, indent=1); nf += 1
    json.dump({s: sha for s, (sha, _) in sets.items()}, open(os.path.join(IN, 'sets.json'), 'w'), indent=1)
    json.dump(idmap, open(os.path.join(OUT, 'idmap.json'), 'w'), indent=0)
    print(f'{len(qs)} questions in {nt} type batches; {len(fs)} with figures in {nf} figure batches -> {os.path.relpath(IN, ROOT)}')


def call(name, system, user):
    if name == 'gemini':
        url = f'https://generativelanguage.googleapis.com/v1beta/models/{MODELS[name]}:generateContent'
        body = {'systemInstruction': {'parts': [{'text': system}]},
                'contents': [{'role': 'user', 'parts': [{'text': user}]}],
                'generationConfig': {'responseMimeType': 'application/json'}}
        headers = {'x-goog-api-key': os.environ['GEMINI_API_KEY'], 'Content-Type': 'application/json'}
    else:
        url = 'https://api.openai.com/v1/chat/completions'
        body = {'model': MODELS[name], 'response_format': {'type': 'json_object'},
                'messages': [{'role': 'developer', 'content': system}, {'role': 'user', 'content': user}]}
        headers = {'Authorization': 'Bearer ' + os.environ['OPENAI_API_KEY'], 'Content-Type': 'application/json'}
    req = urllib.request.Request(url, data=json.dumps(body).encode(), headers=headers)
    with urllib.request.urlopen(req, timeout=600) as r:
        out = json.load(r)
    if name == 'gemini':
        text = ''.join(p.get('text', '') for p in out['candidates'][0]['content']['parts'])
        usage = out.get('usageMetadata', {})
        return text, usage.get('promptTokenCount', 0), usage.get('candidatesTokenCount', 0) + usage.get('thoughtsTokenCount', 0)
    usage = out.get('usage', {})
    return out['choices'][0]['message']['content'], usage.get('prompt_tokens', 0), usage.get('completion_tokens', 0)


def run(name):
    d = os.path.join(OUT, name)
    os.makedirs(d, exist_ok=True)
    tin = tout = 0
    passes = [x for x in (('types', 'labels'), ('figures', 'checks')) if os.environ.get('REVIEW_PASS', x[0]) == x[0]]
    for kind, field in passes:
        system = open(os.path.join(IN, f'{kind}-prompt.txt'), encoding='utf-8').read()
        for f in sorted(x for x in os.listdir(IN) if x.startswith(kind + '-') and x.endswith('.json')):
            dest = os.path.join(d, f)
            if os.path.exists(dest):
                continue
            batch = json.load(open(os.path.join(IN, f), encoding='utf-8'))
            want = {q['id'] for q in batch}
            user = 'Questions:\n' + json.dumps(batch, ensure_ascii=False, indent=1)
            for attempt in range(4):
                try:
                    text, a, b = call(name, system, user)
                    tin, tout = tin + a, tout + b
                    got = json.loads(text)
                    got = got if isinstance(got, list) else got[field]  # Gemini now and then sends the bare list
                    ids = [x.get('id') for x in got]
                    if set(ids) != want or len(ids) != len(want):
                        raise ValueError(f'{len(set(ids) & want)}/{len(want)} ids back')
                    json.dump({field: got, 'model': MODELS[name]}, open(dest, 'w', encoding='utf-8'),
                              ensure_ascii=False, indent=1)
                    print(f'  {name} {f}: {len(got)} ok', flush=True)
                    break
                except (urllib.error.URLError, ValueError, KeyError, TypeError, json.JSONDecodeError) as e:
                    detail = e.read().decode()[:300] if isinstance(e, urllib.error.HTTPError) else str(e)[:200]
                    if isinstance(e, urllib.error.HTTPError) and e.code in (401, 403):
                        sys.exit(f'  {name}: stopped, the key was refused (HTTP {e.code}): ' + ' '.join(detail.split())[:160])
                    quota = 'insufficient_quota' in detail or 'no credits' in detail
                    print(f'  {name} {f}: try {attempt + 1} failed ({type(e).__name__}: {" ".join(detail.split())[:160]})', flush=True)
                    # Billing can report "no credits" for a short while: wait longer then.
                    time.sleep((60 if quota else 5) * (attempt + 1))
            else:
                print(f'  {name} {f}: gave up')
    print(f'{name} ({MODELS[name]}): {tin} tokens in, {tout} out')


def compare():
    sets = load_sets()
    known = {m.group(1) for m in re.finditer(r'^\s*\d+\.\s+(\w+)', open(os.path.join(NAT, 'kinds.txt')).read(), re.M)} | {'none'}
    idmap = json.load(open(os.path.join(OUT, 'idmap.json')))
    names = sorted(n for n in os.listdir(OUT) if n != 'in' and os.path.isdir(os.path.join(OUT, n))
                   and any(f.endswith('.json') for f in os.listdir(os.path.join(OUT, n))))
    got = {n: {'types': {}, 'figures': {}} for n in names}
    for n in names:
        for f in os.listdir(os.path.join(OUT, n)):
            if not f.endswith('.json'):
                continue
            j = json.load(open(os.path.join(OUT, n, f), encoding='utf-8'))
            if f.startswith('types-'):
                for x in j['labels']:
                    got[n]['types'][idmap[x['id']]] = x
            elif f.startswith('figures-'):
                for x in j['checks']:
                    got[n]['figures'][idmap[x['id']]] = x
    result, counts = {}, {'questions': 0, 'type': 0, 'figures': 0, 'any': 0, 'missing': 0, 'unknown': 0}
    per = {n: {'typeDiffers': 0, 'figuresWrong': 0} for n in names}
    for s, (_, data) in sets.items():
        for q in data:
            qid = f'{s}/{q["id"]}'
            ok = {q.get('kind') or 'none'} | set(q.get('kindAlso') or [])
            has_figs = bool(q.get('figures') or q.get('figuresAnyOf'))
            entry, type_off, figs_off = {}, False, False
            for n in names:
                t, f = got[n]['types'].get(qid), got[n]['figures'].get(qid)
                if t is None or (has_figs and f is None):
                    counts['missing'] += 1
                e = {}
                if t:
                    k = t.get('kind') or 'none'
                    if k not in known:
                        counts['unknown'] += 1
                    e.update(kind=k, also=[a for a in t.get('also') or [] if a != k], reason=t.get('reason', ''))
                    if k not in ok:
                        type_off = True; per[n]['typeDiffers'] += 1
                if f:
                    e.update(figuresMatch=bool(f.get('match')), problem=f.get('problem', ''))
                    if not f.get('match'):
                        figs_off = True; per[n]['figuresWrong'] += 1
                entry[n] = e
            counts['questions'] += 1
            counts['type'] += type_off
            counts['figures'] += figs_off
            counts['any'] += type_off or figs_off
            result[qid] = {'labelers': entry, 'typeDisagree': type_off, 'figuresDisagree': figs_off}
    json.dump({'models': {n: (MODELS.get(n) or n) for n in names}, 'items': result},
              open(os.path.join(OUT, 'labelers.json'), 'w', encoding='utf-8'), ensure_ascii=False, indent=1)
    print(f'labelers: {", ".join(names)}')
    print(f'{counts["questions"]} questions: a labeler picks a type outside the labels on {counts["type"]}; '
          f'says a figure is wrong on {counts["figures"]}; either: {counts["any"]}')
    for n in names:
        print(f'  {n}: type outside the labels {per[n]["typeDiffers"]}, figures wrong {per[n]["figuresWrong"]}')
    print(f'missing answers: {counts["missing"]}; unknown types: {counts["unknown"]}')


if __name__ == '__main__':
    cmd = sys.argv[1] if len(sys.argv) > 1 else ''
    if cmd == 'prep':
        prep()
    elif cmd == 'run' and len(sys.argv) > 2 and sys.argv[2] in MODELS:
        run(sys.argv[2])
    elif cmd == 'compare':
        compare()
    else:
        sys.exit(__doc__)
