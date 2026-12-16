#!/usr/bin/env python3
"""Builds typed-ask-paths.html from trace.jsonl (made by `ask-eval trace`) and paths-template.html.

    ./tools/ask-eval/.build/ask-eval trace --questions tools/ask-eval/explain/examples.json \
        --model-dir Money/AI/TypedAskModel --out tools/ask-eval/explain/trace.jsonl
    python3 tools/ask-eval/explain/make_paths_page.py

Everything shown comes from the trace, except NOTES: where an example went wrong, and why, written by hand.
"""
import difflib
import json
import os
import re

HERE = os.path.dirname(os.path.abspath(__file__))

# Where an example went wrong. `steps`: the steps to mark red; `level`: how bad, in a few words.
NOTES = {
    'ex-24': {'steps': ['details', 'answer', 'show'], 'level': 'Shown, but wrong',
              'note': 'Missed “this wk”: no time was read, so it used this month and this year. It read both '
                      'groceries and dining, but the question it answered kept only Groceries. The figures are real, '
                      'just not what was asked. The final run checks every figure to catch this kind of miss.'},
    'ex-11': {'steps': ['classify'], 'level': 'Declined, could have answered',
              'note': 'Code has an answer for a “why” about spending: where the money went, saying it can’t '
                      'tell why. But the models put this wording in none, so it never gets there.'},
    'ex-45': {'steps': ['classify'], 'level': 'Declined, could have asked',
              'note': 'A spending question. As “spending on one thing”, code would have read the category or '
                      'left it as a blank to tap.'},
    'ex-41': {'steps': ['classify'], 'level': 'Declined, for the wrong reason',
              'note': 'Should have been total spending. The before-your-data check would then have said the data '
                      'starts Oct 10, 2025, as it does for “december 2024”. Harmless: no figure either way.'},
    'ex-42': {'steps': ['classify'], 'level': 'Declined, for the wrong reason',
              'note': 'Should have been spending on one thing, then stopped by the before-your-data check with the '
                      'date the data starts. Harmless: no figure either way.'},
    'ex-43': {'steps': ['classify'], 'level': 'Declined, for the wrong reason',
              'note': 'A net worth question from before the data starts. The type was missed, so the reply is the '
                      'general one instead of saying when the data starts. Harmless: no figure either way.'},
    'ex-20': {'steps': ['classify'], 'level': 'Offered the wrong question',
              'note': '“vs before” means an earlier time, so comparing two months fits better than comparing '
                      'two things. Nothing wrong is shown: it offers a sentence to tap, and the blanks can be changed.'},
}


def changes(a, b):
    """Word runs of a that b replaced: [[from, to], ...]."""
    strip = lambda w: w.strip('?!.,')
    x, y = a.split(), b.split()
    out = []
    for op, i1, i2, j1, j2 in difflib.SequenceMatcher(a=[w.lower() for w in x], b=[w.lower() for w in y]).get_opcodes():
        if op == 'replace':
            out.append([strip(' '.join(x[i1:i2])), strip(' '.join(y[j1:j2]))])
    return [c for c in out if c[0].lower() != c[1].lower()]


def main():
    lines = [json.loads(l) for l in open(os.path.join(HERE, 'trace.jsonl'), encoding='utf-8')]
    for t in lines:
        t['fixes'] = changes(t['question'], t['normalized'])
        t['swaps'] = changes(t['question'], t['placeholders'])
        t['pieces'] = [p[1:].replace('9', '·') for p in (t.get('letterPieces') or '').split()][:10]
        if t['id'] in NOTES:
            t['mistake'] = NOTES[t['id']]
    missing = set(NOTES) - {t['id'] for t in lines}
    if missing:
        raise SystemExit(f'notes for examples not in the trace: {sorted(missing)}')
    page = open(os.path.join(HERE, 'paths-template.html'), encoding='utf-8').read()
    data = json.dumps(lines, ensure_ascii=False, separators=(',', ':')).replace('</', '<\\/')
    assert page.count('/*__DATA__*/null') == 1
    out = os.path.join(HERE, 'typed-ask-paths.html')
    open(out, 'w', encoding='utf-8').write(page.replace('/*__DATA__*/null', data))
    print(f'{len(lines)} examples -> {out}')


if __name__ == '__main__':
    main()
