#!/usr/bin/env python3
"""The overnight finalists, fixed on dev before blind6 was labelled, and the one scoring of blind6.

    python3 overnight_final.py pairs DIR SET      # the (question, type) pairs Apple must check -> DIR/pairs.SET.jsonl
    python3 overnight_final.py score DIR SET      # every finalist on SET: settled and all, by writer group

DIR holds gradeall.SET.jsonl, probs/PART.SET.jsonl for every part a finalist uses, and checks.SET*.jsonl. Prints
counts and rates only, never a question (blind6 stays unread).
"""
import collections
import json
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from overnight import (Data, Ensemble, gated, jl, r_cut, r_layered, ranked, row, score,  # noqa: E402
                       unused_thing)

# name: (parts, rule, args, gate). Fixed from dev (OVERNIGHT.md) before blind6 was scored; the first is the pick.
V8 = {'w8': 1, 'h8': 1, 'c8': 1}
FINALISTS = {
    'PICK letter pieces (c8) alone, Apple layered 0.5/0.7, gate': ({'c8': 1}, 'layered', (0.5, 0.7, 'same'), True),
    'letter-piece bag (c8 + two on v9 templates, seeds 2, 3), Apple layered 0.5/0.7, gate': ({'c8': 1, 'cs2': 1, 'cs3': 1}, 'layered',
                                                                         (0.5, 0.7, 'same'), True),
    'v8, Apple layered 0.6/0.7, gate': (V8, 'layered', (0.6, 0.7, 'same'), True),
    'v8, Apple layered 0.5/0.95, gate (high precision)': (V8, 'layered', (0.5, 0.95, 'same'), True),
    'v8, cutoff 0.80, gate (no Apple)': (V8, 'cut', (0.8,), True),
    'v8, cutoff 0.80 (round 2 as is)': (V8, 'cut', (0.8,), False),
    'v9 (u5 added), Apple layered 0.6/0.7, gate': ({'w9': 1, 'h9': 1, 'c9': 1}, 'layered', (0.6, 0.7, 'same'), True),
    'v9 (u5 added), cutoff 0.80, gate (no Apple)': ({'w9': 1, 'h9': 1, 'c9': 1}, 'cut', (0.8,), True),
}


def build(data):
    out = {}
    for name, (parts, rule, args, gate) in FINALISTS.items():
        e = Ensemble(data, parts)
        f = r_cut(data, e, *args) if rule == 'cut' else r_layered(data, e, *args)
        out[name] = (e, gated(data, f, unused_thing) if gate else f, rule, args)
    return out


def pairs(d, st):
    data = Data(d, st)
    want = set()
    for name, (e, f, rule, args) in build(data).items():
        if rule != 'layered':
            continue
        lo = args[0]
        for i in data.ids:
            for k, p in e.r[i][:2]:
                if k != 'none' and p >= min(lo, 0.2) and data.showable(i, k):
                    want.add((i, k))
    path = os.path.join(d, f'pairs.{st}.jsonl')
    with open(path, 'w') as fh:
        for i, k in sorted(want):
            fh.write(json.dumps({'id': i, 'kind': k}) + '\n')
    print(f'{len(want)} pairs -> {path}')


def report(d, st):
    for settled in (True, False):
        data = Data(d, st)
        if not settled:
            data.ids = list(data.G)
        print(f"\n{st}, {'settled labels' if settled else 'all labels'}: {len(data.ids)} questions")
        groups = collections.defaultdict(list)
        for i in data.ids:
            groups[data.fx[i].get('writer', i.split('-')[0])[2]].append(i)  # g (type-balanced) or h (persona)
        for name, (e, f, rule, args) in build(data).items():
            print(row(name, score(data, f)))
            for g in sorted(groups):
                print(row(f'    writers {g}', score(data, f, groups[g])))
        if data.missing:
            print(f'  ({len(data.missing)} pairs had no Apple check: shown when sure, declined when unsure)')


if __name__ == '__main__':
    cmd, d, st = sys.argv[1], sys.argv[2], sys.argv[3]
    pairs(d, st) if cmd == 'pairs' else report(d, st)
