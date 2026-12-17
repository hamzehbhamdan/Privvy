"""Pieces: when the whole message reads as "none" (or under `lo`), each sentence, and each second ask cut off
(", and how many …"), is classified alone, and the surest piece's types stand in for the message's. Code still reads
the whole message, and Apple's checks see the whole message. Pieces come from `pieces_of` below, which the app
would mirror; their confidences from `ask-eval probs` on a file of pieces (ids like d6h1-004#2)."""
import json, os, re
from overnight import combine, ranked, jl

ASK = r"(how|what|whats|what's|which|when|where|is|are|was|were|did|do|does|can|could|will|would|should|am)"


def pieces_of(q):
    out = []
    for s in re.split(r'(?<=[.?!])\s+', q.strip()):
        parts = re.split(r',?\s+(?:and|also|plus|or)\s+(?=' + ASK + r'\b)', s, flags=re.I)
        out += [p for p in parts if p and not re.fullmatch(ASK, p, flags=re.I)]
    out = [p.strip() for p in out if len(p.split()) >= 3]
    return out if len(out) >= 2 else []


def write_pieces(fixture, dest):
    rows = []
    for q in json.load(open(fixture, encoding='utf-8')):
        for n, p in enumerate(pieces_of(q['question']), 1):
            r = dict(q); r['id'] = f"{q['id']}#{n}"; r['question'] = p; rows.append(r)
    json.dump(rows, open(dest, 'w', encoding='utf-8'), indent=1)
    return len(rows)


class Pieces:
    """An ensemble whose ranking falls back to the surest piece. `.r` as `Ensemble`; `.used` the ids that fell back."""

    def __init__(self, data, ens, probs_dir, st, lo=0.5, geometric=True):
        P = {}
        for n in ens.parts:
            path = os.path.join(probs_dir, f'{n}.{st}.jsonl')
            P[n] = {l['id']: l['p'] for l in jl(path)}
        by = {}
        for pid in P[next(iter(ens.parts))]:
            by.setdefault(pid.split('#')[0], []).append(pid)
        self.parts, self.name = ens.parts, ens.name + ' +pieces'
        self.r, self.used = {}, set()
        for i, r in ens.r.items():
            self.r[i] = r
            k, p = r[0]
            if (k != 'none' and p >= lo) or i not in by:
                continue
            best = None
            for pid in by[i]:
                rr = ranked(combine([P[n][pid] for n in ens.parts], list(ens.parts.values()), geometric))
                top = next(((kk, pp) for kk, pp in rr if kk != 'none'), None)
                if top and (best is None or top[1] > best[0][1]):
                    best = (top, rr)
            if best and best[0][1] > (p if k != 'none' else 0):
                # The piece's ranking with "none" set aside: the piece asks something, the rest is background.
                self.r[i] = [x for x in best[1] if x[0] != 'none'] + [('none', 0.0)]
                self.used.add(i)
