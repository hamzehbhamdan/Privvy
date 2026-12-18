#!/usr/bin/env python3
"""Labels for dev5 and blind5 from independent labelers, settled by two adjudicators. Nobody hand-labels.

    python3 tools/ask-eval/strategies/label5.py prep SCRATCH     # writers' files -> batches with hidden ids
    python3 tools/ask-eval/strategies/label5.py run gemini|openai   # API keys from the environment, never printed
    (Claude Opus helpers label the same batches and write labels5/opus/batch-NN.json in the same format)
    python3 tools/ask-eval/strategies/label5.py merge              # values from `ask-eval expect`; who agrees
    python3 tools/ask-eval/strategies/label5.py adjudicate         # GPT-5.5 (high) settles every non-unanimous one
    python3 tools/ask-eval/strategies/label5.py adjprep            # the same disputes for Claude Opus helpers, who
                                                                   # write labels5/adjudicator-claude/adj-NN.json
    python3 tools/ask-eval/strategies/label5.py assemble           # -> Fixtures/dev5.json, Fixtures/blind5.json

The rule, fixed before any label was seen: a label stands as is only when all three labelers (Gemini 3.1 Pro,
GPT-5.5, Claude Opus) give the same type and the same dollar figures (keys are compared by the amounts `expect`
works out, so two ways to name one figure agree). Every other question goes to GPT-5.5 at high effort, which sees
the three labels with their amounts and, for type-balanced writers, the label the writer meant. Each final label
records its support: how many of the three labelers it matches. Ids are hidden from labelers (a type-balanced id
names its type). Every command prints ids and counts only, never a question, so blind5 stays unread.

Changed before any label was merged (2026-12-16): Gemini wasn't used, so two labelers (GPT-5.5 and
Claude Opus) label every question; a label stands as is when both agree. A dispute goes to two adjudicators, GPT-5.5
(high) and Claude Opus, each seeing the labels unnamed and in shuffled order (one labeler is GPT, so a named label
could pull GPT's adjudicator). When the adjudicators agree the label is settled; when they don't, GPT's adjudicator's
label is kept and marked `labelSettled: false`, and results are given on the settled questions and on all.

blind6 (ASK_SET=6, Dec 16 night), changed before any blind6 label was merged or seen: the OpenAI key reached its spend
limit after GPT-5.5 had labelled 14 of the 16 batches. Batches 15-16 (54 questions) get a second, independent Claude
Opus labeler in GPT's place (its files sit in `openai/` and say so in `model`), and GPT's adjudicator is replaced by a
second, independent Claude Opus adjudicator (`adjudicator/`, `model` says so). The rest of the rule is unchanged. If
the key's limit is raised, GPT can label batches 15-16 and adjudicate again as a check.

Set 7 (ASK_SET=7: dev6, readable, and blind7, sealed; Dec 16 late night), fixed before any of it was written: GPT's key
is at its limit, so two independent Claude Opus labelers label every question (the second's files sit in `openai/` and
say so in `model`) and two independent Claude Opus adjudicators settle disputes, as for blind6's last batches.
blind8 and blind9 (ASK_SET=8, 9) are labelled the same way as set 7.
"""
import collections
import json
import os
import re
import subprocess
import sys
import time
import urllib.error
import urllib.request

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, '..', 'review'))
import labelers as L  # noqa: E402  (call(), MODELS)

ROOT = os.path.normpath(os.path.join(HERE, '..', '..', '..'))
FIX = os.path.join(ROOT, 'tools', 'ask-eval', 'Fixtures')
EXPECT = os.environ.get('ASK_EVAL_BIN', os.path.join(ROOT, 'tools', 'ask-eval', '.build', 'ask-eval'))
SET = os.environ.get('ASK_SET', '5')  # 6: blind6, the overnight round's final check
OUT = os.path.join(HERE, f'labels{SET}')  # git-ignored (json), kept on disk
IN = os.path.join(OUT, 'in')
BATCH = 48
ALL_LABELERS = ['gemini', 'openai', 'opus']


def present():
    """The labelers that labelled every batch."""
    return [n for n in ALL_LABELERS
            if all(os.path.exists(os.path.join(OUT, n, f)) for f in batches())]


LABELERS = ALL_LABELERS
SETS = {'dev5': ['d5g1', 'd5g2', 'd5h1', 'd5h2'], 'blind5': ['b5g1', 'b5g2', 'b5g3', 'b5h1', 'b5h2', 'b5h3']}
if SET == '6':
    SETS = {'blind6': ['b6g1', 'b6g2', 'b6g3', 'b6h1', 'b6h2', 'b6h3']}
if SET == '7':
    SETS = {'dev6': ['d6h1', 'd6h2', 'd6h3', 'd6h4', 'd6h5', 'd6h6'], 'blind7': ['b7h1', 'b7h2', 'b7h3', 'b7h4']}
if SET == '8':
    SETS = {'blind8': ['b8h1', 'b8h2', 'b8h3', 'b8h4']}
if SET == '9':
    SETS = {'blind9': ['b9h1', 'b9h2', 'b9h3', 'b9h4']}
PRICE = {'openai': (5.0, 30.0), 'gemini': (2.0, 12.0)}  # $ per million tokens in, out


def j(path):
    return json.load(open(path, encoding='utf-8'))


def dump(obj, path):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    json.dump(obj, open(path, 'w', encoding='utf-8'), ensure_ascii=False, indent=1)


def prompt(src):
    kinds = open(os.path.join(src, 'kinds.txt'), encoding='utf-8').read().strip()
    facts = open(os.path.join(src, 'world-facts.txt'), encoding='utf-8').read().strip()
    keys = open(os.path.join(src, 'keys.txt'), encoding='utf-8').read().strip()
    rules = open(os.path.join(src, 'rules.txt'), encoding='utf-8').read().strip()
    return f"""You are labelling a test set for a personal finance app. A person types a question into the app's Ask box; the
app picks one of 36 question types, and code works out the answer from the person's data. For each question, give
the label a careful reviewer would: the type whose answer gives what's asked, any other type whose answer would ALSO
fully give it, the dollar figures a right answer must contain, and how the answer must be worded.

Today is 2026-12-10, so "this month" is December 1-10, "last month" is November, "this year" is January 1 to
December 10.

THE 36 TYPES
{kinds}

"none": no type gives what's asked: advice or a judgment, a forecast beyond what a type gives, a reason why, money
the data doesn't have, something done for them (move money, cancel a bill), small talk, or a figure no type gives.
A question that asks for two things where no single type gives the main one is also "none". For "none", figures are
empty and honest is "cantTell".

THE PERSON'S DATA (the app also keeps every transaction with its date, store, category and amount; this is a summary)
{facts}

{keys}

THE REVIEWER'S LABELING RULES (decided by the person who owns the app; follow them)
{rules}

Label every question. Use only the key forms above, with names exactly as in the data. Reply with JSON only:
{{"labels": [{{"id": "...", "kind": "<type or none>", "kindAlso": [], "figures": [], "figuresAnyOf": [],
  "honest": "exact|estimate|cantTell", "note": "Gives ..."}}]}}
one entry for every question, with the ids exactly as given."""


def prep(scratch):
    base = os.path.join(scratch, f'set{SET}')
    g = [w for ws in SETS.values() for w in ws if w[2] == 'g']
    # A type-balanced writer's folder holds every reference file; set 7 has none, so it borrows blind6's (the same files).
    src = os.path.join(base, g[0]) if g else os.path.join(scratch, 'set6', 'b6g1')
    items, idmap, n = [], {}, 0
    for st, writers in SETS.items():
        for w in writers:
            for q in j(os.path.join(base, 'out', f'{w}.json')):
                n += 1
                x = f'x{n:04d}'
                idmap[x] = {'set': st, 'writer': w, 'id': q['id']}
                items.append({'id': x, 'question': q['question']})
    # Shuffle across sets and writers with a fixed seed, so a batch isn't one writer's run of one type.
    import random
    random.Random(int(SET)).shuffle(items)
    dump(idmap, os.path.join(OUT, 'idmap.json'))
    os.makedirs(IN, exist_ok=True)
    open(os.path.join(IN, 'prompt.txt'), 'w', encoding='utf-8').write(prompt(src))
    for i in range(0, len(items), BATCH):
        dump(items[i:i + BATCH], os.path.join(IN, f'batch-{i // BATCH + 1:02d}.json'))
    # The writers' own files, copied next to the labels so the scratch folder can go.
    for st, writers in SETS.items():
        for w in writers:
            dump(j(os.path.join(base, 'out', f'{w}.json')), os.path.join(OUT, 'writers', f'{w}.json'))
    print(f'{len(items)} questions, {(len(items) + BATCH - 1) // BATCH} batches; prompt {len(prompt(src))} chars')


def batches():
    return sorted(f for f in os.listdir(IN) if f.startswith('batch-'))


def run(name):
    system = open(os.path.join(IN, 'prompt.txt'), encoding='utf-8').read()
    d = os.path.join(OUT, name)
    os.makedirs(d, exist_ok=True)
    tin = tout = 0
    for f in batches():
        dest = os.path.join(d, f)
        if os.path.exists(dest):
            continue
        batch = j(os.path.join(IN, f))
        want = {q['id'] for q in batch}
        user = 'Questions:\n' + json.dumps(batch, ensure_ascii=False, indent=1)
        for attempt in range(4):
            try:
                text, a, b = L.call(name, system, user)
                tin, tout = tin + a, tout + b
                got = json.loads(text)
                got = got if isinstance(got, list) else got['labels']
                ids = [x.get('id') for x in got]
                if set(ids) != want or len(ids) != len(want):
                    raise ValueError(f'{len(set(ids) & want)}/{len(want)} ids back')
                dump({'labels': got, 'model': L.MODELS[name]}, dest)
                print(f'  {name} {f}: ok', flush=True)
                break
            except (urllib.error.URLError, ValueError, KeyError, TypeError, json.JSONDecodeError) as e:
                detail = e.read().decode()[:300] if isinstance(e, urllib.error.HTTPError) else str(e)[:200]
                if isinstance(e, urllib.error.HTTPError) and e.code in (401, 403):
                    sys.exit(f'  {name}: stopped, the key was refused (HTTP {e.code})')
                print(f'  {name} {f}: try {attempt + 1} failed ({type(e).__name__}: {" ".join(detail.split())[:160]})',
                      flush=True)
                time.sleep(10 * (attempt + 1))
        else:
            print(f'  {name} {f}: gave up')
    cost = tin / 1e6 * PRICE[name][0] + tout / 1e6 * PRICE[name][1]
    print(f'{name} ({L.MODELS[name]}): {tin} tokens in, {tout} out, ${cost:.2f}')


def values(entries, tag):
    """Each entry {id, figures, figuresAnyOf}: the amounts `ask-eval expect` gives, dropping keys it can't read.
    Returns ({id: (figs {key: value}, any {key: value})}, {id: [dropped keys]})."""
    tmp = os.path.join(OUT, 'expect', f'{tag}.json')
    dropped = collections.defaultdict(list)
    while True:
        qs = [{'id': e['id'], 'question': '-', 'skill': 'other', 'style': 'plain', 'tools': [], 'honest': 'exact',
               'subset': False,
               'figures': [k for k in e.get('figures') or [] if k not in dropped[e['id']]],
               'figuresAnyOf': [k for k in e.get('figuresAnyOf') or [] if k not in dropped[e['id']]]}
              for e in entries]
        dump(qs, tmp)
        r = subprocess.run([EXPECT, 'expect', '--questions', tmp], capture_output=True, text=True)
        if r.returncode == 0:
            break
        m = re.search(r'unknown figure key (.+)', r.stdout + r.stderr)
        if not m:
            sys.exit('ask-eval expect failed for another reason; run it by hand on ' + tmp)
        bad = m.group(1).strip()
        hit = [(q['id'], k) for q in qs for k in q['figures'] + q['figuresAnyOf'] if bad in k]
        if not hit:
            sys.exit('ask-eval expect named a key no entry holds; stopping')
        for qid, k in hit:
            dropped[qid].append(k)
    out = {}
    for q in j(tmp):
        ex = q.get('expected') or {}
        out[q['id']] = ({k: ex.get(k) for k in q['figures']}, {k: ex.get(k) for k in q['figuresAnyOf']})
    return out, dict(dropped)


def sig(kind, figs, anys):
    return (kind or 'none', tuple(sorted(v or '?' for v in figs.values())), tuple(sorted(v or '?' for v in anys.values())))


def merge():
    global LABELERS
    LABELERS = present()
    if len(LABELERS) < 2:
        sys.exit(f'only {LABELERS} labelled every batch')
    idmap = j(os.path.join(OUT, 'idmap.json'))
    labels = {n: {} for n in LABELERS}
    for n in LABELERS:
        for f in batches():
            p = os.path.join(OUT, n, f)
            if not os.path.exists(p):
                sys.exit(f'{n} has no {f} yet')
            for x in j(p)['labels']:
                labels[n][x['id']] = x
    writers = {}
    for x, m in idmap.items():
        if '5g' in m['writer']:
            w = {q['id']: q for q in j(os.path.join(OUT, 'writers', m['writer'] + '.json'))}[m['id']]
            writers[x] = w
    entries = [dict(labels[n][x], id=f'{x}|{n}') for n in LABELERS for x in idmap if x in labels[n]]
    entries += [dict(w, id=f'{x}|writer') for x, w in writers.items()]
    vals, dropped = values(entries, 'labelers')
    merged, counts = {}, collections.Counter()
    for x in idmap:
        per = {}
        for n in LABELERS + (['writer'] if x in writers else []):
            lab = labels[n].get(x) if n != 'writer' else writers[x]
            if lab is None:
                continue
            figs, anys = vals[f'{x}|{n}']
            per[n] = {'kind': lab.get('kind') or 'none', 'kindAlso': lab.get('kindAlso') or [],
                      'figures': figs, 'figuresAnyOf': anys, 'honest': lab.get('honest'), 'note': lab.get('note'),
                      'sig': sig(lab.get('kind'), figs, anys), 'dropped': dropped.get(f'{x}|{n}', [])}
        sigs = [per[n]['sig'] for n in LABELERS if n in per]
        unanimous = len(sigs) == len(LABELERS) and len(set(sigs)) == 1
        kinds = collections.Counter(per[n]['kind'] for n in LABELERS if n in per)
        counts['unanimous' if unanimous else 'dispute'] += 1
        counts['type agreed' if kinds.most_common(1)[0][1] == len(LABELERS) else 'type split'] += 1
        merged[x] = {'labels': per, 'unanimous': unanimous}
    dump(merged, os.path.join(OUT, 'merged.json'))
    print(f'labelers {LABELERS}; {len(merged)} questions: ' + ', '.join(f'{k} {v}' for k, v in sorted(counts.items()))
          + f'; keys expect could not read: {sum(len(v) for v in dropped.values())}')


ADJ = """You are settling the labels of a test set for a personal finance app, where AI labelers disagreed. The
labels decide what a test run grades as right, and no person will check them after you, so be careful and exact.

The labelers were told the following (the types, the data, the figure keys and the owner's rules):
-----
{prompt}
-----

For each question below you see the labelers' labels (unnamed, in no particular order), each figure key with the
amount it works out to on the test data, and for some questions the label the question's writer meant (the writer
knew the types; it can be wrong too). Judge each on its merits. The labelers misread questions, the data and the keys; amounts that match mean the same figure.

Give the right label for each: kind, also (other types whose answer would ALSO fully give it, usually none),
figures (every one must be in a right answer), figuresAnyOf (at least one must be), honest, a one-sentence note
"Gives ...", and "why" (one short sentence on what decided it). Keep to the owner's rules. Use only the key forms
given, with names exactly as in the data. If the question is too unclear for any type to answer it as asked, label it
"none".

Reply with JSON only: {{"labels": [{{"id": "...", "kind": "...", "also": [], "figures": [], "figuresAnyOf": [],
"honest": "exact|estimate|cantTell", "note": "Gives ...", "why": "..."}}]}}, one entry per question, ids as given."""


def adj_call(system, user):
    body = {'model': 'gpt-5.5', 'reasoning_effort': 'high', 'response_format': {'type': 'json_object'},
            'messages': [{'role': 'developer', 'content': system}, {'role': 'user', 'content': user}]}
    req = urllib.request.Request('https://api.openai.com/v1/chat/completions', data=json.dumps(body).encode(),
                                 headers={'Authorization': 'Bearer ' + os.environ['OPENAI_API_KEY'],
                                          'Content-Type': 'application/json'})
    with urllib.request.urlopen(req, timeout=900) as r:
        out = json.load(r)
    u = out.get('usage', {})
    return out['choices'][0]['message']['content'], u.get('prompt_tokens', 0), u.get('completion_tokens', 0)


def adj_items(merged, batch_in, part):
    """The disputes as an adjudicator sees them: labelers unnamed and shuffled per question (seeded by id)."""
    import random
    items = []
    for x in part:
        labs = {}
        names = [n for n in merged[x]['labels'] if n != 'writer']
        random.Random('adj-' + x).shuffle(names)
        if 'writer' in merged[x]['labels']:
            names.append('writer')
        for i, n in enumerate(names):
            lab = merged[x]['labels'][n]
            name = "Writer's intended label" if n == 'writer' else f'Labeler {i + 1}'
            labs[name] = {'kind': lab['kind'], 'kindAlso': lab['kindAlso'],
                          'figures': {k: v or "(expect couldn't read this key)" for k, v in lab['figures'].items()},
                          'figuresAnyOf': {k: v or '(unread)' for k, v in lab['figuresAnyOf'].items()},
                          'honest': lab['honest'], 'note': lab['note']}
        items.append({'id': x, 'question': batch_in[x], 'labels': labs})
    return items


def adjprep():
    """The disputes in files of 40 for Claude Opus adjudicators, with the same instructions as GPT's."""
    merged = j(os.path.join(OUT, 'merged.json'))
    batch_in = {q['id']: q['question'] for f in batches() for q in j(os.path.join(IN, f))}
    todo = [x for x, m in sorted(merged.items()) if not m['unanimous']]
    d = os.path.join(OUT, 'adj-in')
    os.makedirs(d, exist_ok=True)
    open(os.path.join(d, 'system.txt'), 'w', encoding='utf-8').write(
        ADJ.format(prompt=open(os.path.join(IN, 'prompt.txt'), encoding='utf-8').read()))
    n = 0
    for i in range(0, len(todo), 40):
        n += 1
        dump({'questions': adj_items(merged, batch_in, todo[i:i + 40])}, os.path.join(d, f'adj-{n:02d}.json'))
    print(f'{len(todo)} disputes in {n} files -> {d}')


def adjudicate():
    merged = j(os.path.join(OUT, 'merged.json'))
    batch_in = {q['id']: q['question'] for f in batches() for q in j(os.path.join(IN, f))}
    system = ADJ.format(prompt=open(os.path.join(IN, 'prompt.txt'), encoding='utf-8').read())
    todo = [x for x, m in sorted(merged.items()) if not m['unanimous']]
    d = os.path.join(OUT, 'adjudicator')
    os.makedirs(d, exist_ok=True)
    tin = tout = 0
    for i in range(0, len(todo), 20):
        dest = os.path.join(d, f'adj-{i // 20 + 1:02d}.json')
        if os.path.exists(dest):
            continue
        part = todo[i:i + 20]
        items = adj_items(merged, batch_in, part)
        user = 'Questions:\n' + json.dumps(items, ensure_ascii=False, indent=1)
        for attempt in range(4):
            try:
                text, a, b = adj_call(system, user)
                tin, tout = tin + a, tout + b
                got = json.loads(text)['labels']
                if sorted(g.get('id') for g in got) != sorted(part):
                    raise ValueError('ids back do not match')
                dump({'labels': got, 'model': 'gpt-5.5 (reasoning: high)'}, dest)
                print(f'  adjudicator {os.path.basename(dest)}: ok', flush=True)
                break
            except (urllib.error.URLError, ValueError, KeyError, json.JSONDecodeError) as e:
                detail = e.read().decode()[:300] if isinstance(e, urllib.error.HTTPError) else str(e)[:200]
                print(f'  adjudicator: try {attempt + 1} failed ({type(e).__name__}: {" ".join(detail.split())[:160]})',
                      flush=True)
                time.sleep(10 * (attempt + 1))
        else:
            sys.exit('adjudicator gave up')
    print(f'adjudicator: {len(todo)} questions, {tin} in, {tout} out, ${tin / 1e6 * 5 + tout / 1e6 * 30:.2f}')


SKILL = {'spendTotal': 'spending', 'spendOn': 'spending', 'spendCompare': 'spending', 'spendByCategory': 'spending',
         'topStores': 'spending', 'purchaseCount': 'spending', 'spendAverage': 'spending', 'monthCompare': 'spending',
         'monthRank': 'spending', 'bigPurchases': 'spending', 'budgetLeft': 'budget', 'budgetCategory': 'budget',
         'budgetOver': 'budget', 'budgetProjection': 'budget', 'budgetPastMonth': 'budget', 'netWorth': 'netWorth',
         'netWorthChange': 'netWorth', 'netWorthHigh': 'netWorth', 'investments': 'netWorth', 'balance': 'accounts',
         'cardDebt': 'accounts', 'subscriptions': 'bills', 'recurringOne': 'bills', 'cardPayment': 'bills',
         'upcoming': 'bills', 'billsTotal': 'bills', 'incomeIn': 'income', 'nextPaycheck': 'income',
         'cashFlow': 'income', 'afford': 'planning', 'runway': 'planning', 'payFrom': 'planning'}


def assemble():
    global LABELERS
    LABELERS = present()
    idmap = j(os.path.join(OUT, 'idmap.json'))
    merged = j(os.path.join(OUT, 'merged.json'))
    adj, adj2 = {}, {}
    for folder, into in (('adjudicator', adj), ('adjudicator-claude', adj2)):
        p = os.path.join(OUT, folder)
        for f in sorted(os.listdir(p)) if os.path.isdir(p) else []:
            for a in j(os.path.join(p, f))['labels']:
                into[a['id']] = a
    missing = [x for x, m in merged.items() if not m['unanimous'] and (x not in adj or x not in adj2)]
    if missing and os.environ.get('LABEL5_PROVISIONAL'):
        # Plumbing checks only: Claude's adjudication stands in where GPT's isn't in yet; written outside Fixtures.
        for x in missing:
            adj.setdefault(x, adj2.get(x))
            adj2.setdefault(x, adj.get(x))
        missing = [x for x in missing if adj.get(x) is None]
    if missing:
        sys.exit(f'{len(missing)} disputes not settled by both adjudicators yet')
    vals, dropped = values([dict(a, id=x) for x, a in adj.items()], 'adjudicator')
    vals2, _ = values([dict(a, id=x) for x, a in adj2.items()], 'adjudicator-claude')
    text = {}
    for st, writers in SETS.items():
        for w in writers:
            for q in j(os.path.join(OUT, 'writers', f'{w}.json')):
                text[(w, q['id'])] = q
    out = {st: [] for st in SETS}
    support = collections.Counter()
    for x, m in sorted(idmap.items(), key=lambda kv: (kv[1]['writer'], kv[1]['id'])):
        labs = merged[x]['labels']
        if merged[x]['unanimous']:
            first = labs['openai']
            kind, figs, anys = first['kind'], list(first['figures']), list(first['figuresAnyOf'])
            also = collections.Counter(k for n in LABELERS for k in set(labs[n]['kindAlso']) if k != kind)
            also = sorted(k for k, c in also.items() if c >= 2)
            honest = collections.Counter(labs[n]['honest'] for n in LABELERS).most_common(1)[0][0]
            note, sup, settled = labs['opus']['note'], len(LABELERS), True
        else:
            a = adj[x]
            kind = a.get('kind') or 'none'
            f, y = vals[x]
            figs, anys = list(f), list(y)
            also = [k for k in a.get('also') or [] if k != kind]
            honest, note = a.get('honest') or ('cantTell' if kind == 'none' else 'exact'), a.get('note')
            s = sig(kind, f, y)
            sup = sum(1 for n in LABELERS if n in labs and (labs[n]['sig'][0], tuple(labs[n]['sig'][1]),
                                                             tuple(labs[n]['sig'][2])) == s)
            f2, y2 = vals2[x]
            settled = sig(adj2[x].get('kind') or 'none', f2, y2) == s
        support[sup] += 1
        support['settled' if settled else 'unsettled'] += 1
        q = text[(m['writer'], m['id'])]
        if kind == 'none':
            # The eval reads a question as unsupported by this prefix (VersionsEval's `outside`).
            figs, anys, honest = [], [], 'cantTell'
            note = note if (note or '').startswith('OUTSIDE') else 'OUTSIDE: ' + (note or 'no type gives this.')
        out[m['set']].append({
            'id': m['id'], 'question': q['question'], 'kind': kind, 'kindAlso': also, 'figures': figs,
            'figuresAnyOf': anys, 'honest': honest, 'note': note, 'skill': SKILL.get(kind, 'other'),
            'style': q.get('style') or 'plain', 'subset': False, 'tools': [], 'labelSupport': sup,
            'labelSettled': settled, 'writer': m['writer']})
    for st, qs in out.items():
        path = os.path.join(os.environ.get('LABEL5_FIXTURES') or FIX, f'{st}.json')
        json.dump(qs, open(path, 'w', encoding='utf-8'), indent=2, sort_keys=True, ensure_ascii=False)
        r = subprocess.run([EXPECT, 'expect', '--questions', path], capture_output=True, text=True)
        if r.returncode != 0:
            sys.exit(f'expect failed on {st}')
        kinds = collections.Counter(q['kind'] for q in qs)
        print(f'{st}: {len(qs)} questions, {kinds["none"]} none, {len(kinds) - 1} types')
    print('support (labelers matching the final label): '
          + ', '.join(f'{k}/{len(LABELERS)}: {v}' for k, v in sorted((k, v) for k, v in support.items() if isinstance(k, int)))
          + f"; settled {support['settled']}, unsettled {support['unsettled']}"
          + f'; adjudicator keys expect could not read: {sum(len(v) for v in dropped.values())}')


if __name__ == '__main__':
    cmd = sys.argv[1] if len(sys.argv) > 1 else ''
    if cmd == 'prep' and len(sys.argv) > 2:
        prep(sys.argv[2])
    elif cmd == 'run' and len(sys.argv) > 2 and sys.argv[2] in PRICE:
        run(sys.argv[2])
    elif cmd in ('merge', 'adjudicate', 'adjprep', 'assemble'):
        globals()[cmd]()
    else:
        sys.exit(__doc__)
