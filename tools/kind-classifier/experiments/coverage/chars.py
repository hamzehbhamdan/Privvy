"""Character n-gram text for a third maxent: each word becomes its 3- and 4-letter pieces (9 marks the word's edges).
Placeholders (xstore, xmonth...) stay whole. Input text already has placeholders."""
import re, json, sys
PH = {'xstore','xbill','xcard','xinvest','xaccount','xmonth','xamount','xnum'}
def chars(text, ns=(3, 4)):
    toks = []
    for w in re.findall(r"[a-z0-9]+", text.lower()):
        if w in PH:
            toks.append(w); continue
        b = '9' + w + '9'
        for n in ns:
            for i in range(len(b) - n + 1):
                toks.append('g' + b[i:i + n])
    return ' '.join(toks)
if __name__ == '__main__':
    mode = sys.argv[1]
    ns = tuple(int(x) for x in (sys.argv[4] if len(sys.argv) > 4 else '3,4').split(','))
    if mode == 'train':   # examples json -> examples json
        d = json.load(open(sys.argv[2]))
        for e in d: e['text'] = chars(e['text'], ns)
        json.dump(d, open(sys.argv[3], 'w'))
    else:                 # items json + delexed lines -> items json
        items = json.load(open(sys.argv[2])); lines = open(sys.argv[2].replace('.json', '.dx.txt')).read().split('\n')
        for it, l in zip(items, lines): it['text'] = chars(l, ns)
        json.dump(items, open(sys.argv[3], 'w'))
