#!/usr/bin/env python3
"""The GPT-5.5 and Gemini writers of dev5 and blind5: each gets its brief and the same files a Claude helper reads.

    zsh -c 'source ~/.zshrc >/dev/null 2>&1; python3 tools/ask-eval/strategies/write_api.py SCRATCH [writer ...]'

Writes SCRATCH/set5/out/<writer>.json (skips a writer whose file is there) and prints counts, tokens and cost
only, never a question: the blind writers' questions stay unread until the blind run.
"""
import json
import os
import re
import sys
import time
import urllib.error

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), '..', 'review'))
import labelers as L  # noqa: E402  (its call() and MODELS)
from make_briefs import SET, WRITERS  # noqa: E402

PRICE = {'openai': (5.0, 30.0), 'gemini': (2.0, 12.0)}  # $ per million tokens in, out (list prices, Dec 2026)


def expected_ids(wid):
    st, kind, _, per, n, _ = WRITERS[wid]
    if kind == 'h':
        return {f'{wid}-{i:03d}' for i in range(1, n + 1)}
    kinds = re.findall(r'^\d+\. (\w+) \(', open(os.path.join(SCR, f'set{SET}', wid, 'kinds.txt'), encoding='utf-8').read(), re.M)
    assert len(kinds) == 36, len(kinds)
    ids = {f'{wid}-{k}-{i:02d}' for k in kinds for i in range(1, per + 1)}
    return ids | {f'{wid}-outside-{i:02d}' for i in range(1, n + 1)}


def write(wid):
    st, kind, who, per, n, _ = WRITERS[wid]
    d = os.path.join(SCR, f'set{SET}', wid)
    dest = os.path.join(SCR, f'set{SET}', 'out', f'{wid}.json')
    if os.path.exists(dest):
        print(wid, 'already written')
        return 0.0
    files = sorted(f for f in os.listdir(d) if f != 'BRIEF.md')
    system = open(os.path.join(d, 'BRIEF.md'), encoding='utf-8').read() + (
        '\n\n## How to hand it in here\n\nThe files of your folder are pasted below instead of being on disk. '
        'Instead of writing a file, reply with only a JSON object {"items": [...]}, the array the brief describes. '
        'Write every item; do not stop early.')
    user = '\n\n'.join(f'=== {f} ===\n' + open(os.path.join(d, f), encoding='utf-8').read() for f in files)
    want = expected_ids(wid)
    for attempt in range(4):
        try:
            t0 = time.time()
            text, a, b = L.call(who, system, user)
            got = json.loads(text)
            items = got if isinstance(got, list) else got['items']
            ids = [x.get('id') for x in items]
            missing, extra = want - set(ids), set(ids) - want
            if missing or len(ids) != len(set(ids)) or any(not x.get('question') for x in items):
                raise ValueError(f'{len(set(ids) & want)}/{len(want)} ids, {len(extra)} unexpected, '
                                 f'{len(ids) - len(set(ids))} repeated')
            items = [x for x in items if x['id'] in want]
            json.dump(items, open(dest, 'w', encoding='utf-8'), ensure_ascii=False, indent=1)
            cost = a / 1e6 * PRICE[who][0] + b / 1e6 * PRICE[who][1]
            print(f'{wid} ({L.MODELS[who]}): {len(items)} items, {a} in, {b} out, ${cost:.2f}, {time.time() - t0:.0f}s',
                  flush=True)
            return cost
        except (urllib.error.URLError, ValueError, KeyError, TypeError, json.JSONDecodeError) as e:
            detail = e.read().decode()[:300] if isinstance(e, urllib.error.HTTPError) else str(e)[:200]
            if isinstance(e, urllib.error.HTTPError) and e.code in (401, 403):
                sys.exit(f'{wid}: stopped, the key was refused (HTTP {e.code})')
            print(f'{wid}: try {attempt + 1} failed ({type(e).__name__}: {" ".join(detail.split())[:160]})', flush=True)
            time.sleep(10 * (attempt + 1))
    print(f'{wid}: gave up')
    return 0.0


if __name__ == '__main__':
    SCR = sys.argv[1]
    only = sys.argv[2:] or [w for w, v in WRITERS.items() if v[2] in ('openai', 'gemini')]
    total = sum(write(w) for w in only)
    print(f'writers done, ${total:.2f}')
