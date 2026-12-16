#!/usr/bin/env python3
"""Build the label-review page for a question set (guided3 by default).

    python3 tools/ask-eval/review/make_page.py                      # guided3a + guided3b -> guided3-review.html
    python3 tools/ask-eval/review/make_page.py --sets A.json B.json --out page.html

The page is one self-contained HTML file: open it in a browser, check each question's labels, and download the
corrections (see README.md). This script prints counts only, never a question or a label, so whoever runs it stays
blind to the set.
"""
import argparse, hashlib, json, os, re, sys

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.normpath(os.path.join(HERE, '..', '..', '..'))
FIX = os.path.join(ROOT, 'tools', 'ask-eval', 'Fixtures')
NAT = os.path.join(ROOT, 'tools', 'kind-classifier', 'Fixtures', 'dev-natural')

BALANCE_TYPES = {'balance', 'allBalances', 'netWorth'}
LOW_WORDS = re.compile(r'\b(low|lowest|cheap|cheapest|least|smallest|frugal|leanest|best)\b', re.I)


def kinds(path):
    """kinds.txt: '1. spendTotal (spending): Definition. Example: "..."'"""
    out = []
    for line in open(path, encoding='utf-8'):
        m = re.match(r'\s*(\d+)\.\s+(\w+)\s+\((\w+)\):\s+(.*)$', line.rstrip('\n'))
        if not m:
            continue
        text = m.group(4)
        ex = ''
        if 'Example:' in text:
            text, ex = text.split('Example:', 1)
            ex = ex.strip().strip('"')
        out.append({'id': m.group(2), 'topic': m.group(3), 'text': text.strip(), 'example': ex})
    return out


def flags(q, known):
    f = []
    kind = q.get('kind') or ''
    also = q.get('kindAlso') or []
    keys = (q.get('figures') or []) + (q.get('figuresAnyOf') or [])
    expected = q.get('expected') or {}
    if kind != 'none' and not keys:
        f.append('noFigures')
    if any(v in ('$0.00', '$0') for v in expected.values()):
        f.append('zero')
    if (kind == 'monthRank' or 'monthRank' in also) and LOW_WORDS.search(q.get('question', '')):
        f.append('lowestMonth')
    if any('Maple Court' in k for k in keys):
        f.append('rentAsSub')
    if kind in BALANCE_TYPES and also:
        f.append('balanceAlso')
    if kind not in known or any(a not in known for a in also):
        f.append('unknownType')
    return f


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--sets', nargs='+', default=[os.path.join(FIX, 'guided3a.json'), os.path.join(FIX, 'guided3b.json')])
    ap.add_argument('--kinds', default=os.path.join(NAT, 'kinds.txt'))
    ap.add_argument('--facts', default=os.path.join(NAT, 'world-facts.txt'))
    ap.add_argument('--template', default=os.path.join(HERE, 'page.html'))
    ap.add_argument('--title', default='guided3')
    ap.add_argument('--out', default=os.path.join(HERE, 'guided3-review.html'))
    ap.add_argument('--labelers', default=os.path.join(HERE, 'labels', 'labelers.json'),
                    help="labelers.py compare's output; skipped if the file isn't there")
    ap.add_argument('--adjudication', default=os.path.join(HERE, 'labels', 'adjudication.json'),
                    help="adjudicate.py's output; skipped if the file isn't there")
    ap.add_argument('--drafts', default=os.path.join(HERE, 'labels', 'from-notes.json'),
                    help="labels drafted from the reviewer's notes; skipped if the file isn't there")
    ap.add_argument('--notes', default=os.path.join(HERE, 'guided3-review-notes.json'),
                    help="the reviewer's exported notes, shown beside the drafts")
    a = ap.parse_args()

    types = kinds(a.kinds)
    known = {t['id'] for t in types} | {'none'}
    files, items, counts = {}, [], {}
    for path in a.sets:
        name = os.path.splitext(os.path.basename(path))[0]
        raw = open(path, 'rb').read()
        files[name] = hashlib.sha256(raw).hexdigest()
        for q in json.loads(raw):
            item = {k: q.get(k) for k in ('id', 'question', 'kind', 'kindAlso', 'figures', 'figuresAnyOf',
                                         'expected', 'note', 'honest', 'style')}
            item['file'] = name
            item['flags'] = flags(q, known)
            for fl in item['flags']:
                counts[fl] = counts.get(fl, 0) + 1
            items.append(item)

    lab = json.load(open(a.labelers, encoding='utf-8')) if a.labelers and os.path.exists(a.labelers) else None
    if lab:
        for it in items:
            r = lab['items'].get(f"{it['file']}/{it['id']}")
            if r:
                it['lab'] = r
                for k in ('typeDisagree', 'figuresDisagree'):
                    if r[k]:
                        counts[k] = counts.get(k, 0) + 1
    adj = json.load(open(a.adjudication, encoding='utf-8')) if a.adjudication and os.path.exists(a.adjudication) else None
    if adj:
        for it in items:
            r = adj['items'].get(f"{it['file']}/{it['id']}")
            if r:
                it['adj'] = r
                counts['adj ' + r['verdict']] = counts.get('adj ' + r['verdict'], 0) + 1
    drafts = json.load(open(a.drafts, encoding='utf-8')) if a.drafts and os.path.exists(a.drafts) else None
    if drafts:
        mine = {}
        if a.notes and os.path.exists(a.notes):
            mine = {f"{n['file']}/{n['id']}": n['note'] for n in json.load(open(a.notes, encoding='utf-8'))['notes']}
        for it in items:
            r = drafts['items'].get(f"{it['file']}/{it['id']}")
            if r:
                it['draft'] = dict(r, note=mine.get(f"{it['file']}/{it['id']}", ''))
                counts['draft ' + r['verdict']] = counts.get('draft ' + r['verdict'], 0) + 1
    data = {'title': a.title, 'files': files, 'types': types, 'facts': open(a.facts, encoding='utf-8').read(),
            'items': items, 'labelerModels': lab['models'] if lab else None,
            'adjModel': adj['model'] if adj else None, 'adjGroups': adj['groups'] if adj else None}
    blob = json.dumps(data, ensure_ascii=False).replace('<', '\\u003c').replace('>', '\\u003e').replace('&', '\\u0026')
    page = open(a.template, encoding='utf-8').read()
    assert '/*DATA*/null' in page
    open(a.out, 'w', encoding='utf-8').write(page.replace('/*DATA*/null', blob, 1))

    print(f'wrote {a.out}')
    print(f'{len(items)} questions from {len(files)} files; {len(types)} types; labelers: '
          + (', '.join(lab['models']) if lab else 'none'))
    review = sum(1 for i in items if i['flags'] or (i.get('lab') and (i['lab']['typeDisagree'] or i['lab']['figuresDisagree'])))
    print(f'flagged or a labeler disagrees: {review}')
    if drafts:
        print(f"drafted from notes: fix {counts.get('draft fix', 0)}, fine {counts.get('draft fine', 0)}")
    if adj:
        print(f"adjudicator: fix {counts.get('adj fix', 0)}, your call {counts.get('adj call', 0)} "
              f"in {len(adj['groups'])} rules, probably fine {counts.get('adj fine', 0)}")
    dup = len(items) - len({(i["file"], i["id"]) for i in items})
    print('duplicate ids:', dup)
    for k in ('noFigures', 'zero', 'lowestMonth', 'rentAsSub', 'balanceAlso', 'unknownType', 'typeDisagree', 'figuresDisagree'):
        print(f'  flag {k}: {counts.get(k, 0)}')


if __name__ == '__main__':
    sys.exit(main())
