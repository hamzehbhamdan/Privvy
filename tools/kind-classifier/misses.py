"""Lists a prediction file's misses with the question text: python3 misses.py PREDS.jsonl ITEMS.json [--writer]"""
import json
import sys
from collections import Counter

preds = [json.loads(x) for x in open(sys.argv[1]) if x.strip()]
text = {i["id"]: i["text"] for i in json.load(open(sys.argv[2]))}
by_writer = Counter()
tot_writer = Counter()
for d in preds:
    w = d["id"].split("-")[0]
    tot_writer[w] += 1
    top = d["top"][0]
    none = d["outside"] or d["kind"] == "none"
    ok = (top["label"] == "none") if none else (top["label"] == d["kind"] or top["label"] in d.get("also", []))
    if not ok:
        by_writer[w] += 1
        second = d["top"][1]["label"] if len(d["top"]) > 1 else "-"
        print(f"{d['kind']:>16} -> {top['label']:<16} {top['p']:.2f} (2nd {second}) | {text[d['id']]}")
if "--writer" in sys.argv:
    for w in sorted(tot_writer):
        print(f"{w}: {by_writer[w]} wrong of {tot_writer[w]}")
