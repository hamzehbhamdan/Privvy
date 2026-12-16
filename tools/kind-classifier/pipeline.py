"""Grades `ask-eval pipeline` output on a dev set, the way the app would behave (type level, no figures).

    python3 pipeline.py OUT.jsonl [--curve] [--at C,C,...] [--name NAME] [--misses v2|v1|v4]

Shown = the version answered (for version 2 with a cutoff, also confidence >= the cutoff; below it the app offers
"did you mean" with no figure). Right = shown, the question is supported, and the shown type is its kind or one it
also allows. Coverage counts all questions. cov@95 / cov@98: the most coverage a cutoff on version 2 gives while
right of shown stays at or above that (in-sample, for comparing).
"""
import json
import sys


def load(p):
    return [json.loads(x) for x in open(p) if x.strip()]


def ok(l, r):
    return not l["outside"] and r.get("type") in [l["kind"]] + (l.get("also") or [])


def stats(lines, version, cutoff=None):
    shown = []
    for l in lines:
        r = l.get(version)
        if not r or r["outcome"] != "answered":
            continue
        if cutoff is not None and (l.get("confidence") or 0) < cutoff:
            continue
        shown.append((l, r))
    right = sum(1 for l, r in shown if ok(l, r))
    sup = sum(1 for l in lines if not l["outside"])
    return len(shown), right, sup


def best(lines, target):
    cand = sorted((l for l in lines if l["v2"]["outcome"] == "answered"), key=lambda l: -(l.get("confidence") or 0))
    k_best, good = 0, 0
    for k, l in enumerate(cand, 1):
        good += ok(l, l["v2"])
        if good / k >= target:
            k_best = k
    return k_best / len(lines)


def line(lines, name, version, cutoff=None):
    n = len(lines)
    s, r, sup = stats(lines, version, cutoff)
    tag = f"{version}" + (f"@{cutoff:.2f}" if cutoff is not None else "")
    return (f"{name} {tag}: coverage {100*s/n:.1f}% right-of-shown {100*r/s if s else 0:.1f}% wrong {s-r}"
            f" supported-answered-right {100*r/sup:.1f}%")


def main():
    args = sys.argv[1:]
    path = args[0]
    name = args[args.index("--name") + 1] if "--name" in args else path.split("/")[-1]
    lines = load(path)
    print(line(lines, name, "v2") + f" | cov@95 {100*best(lines, .95):.1f}% cov@98 {100*best(lines, .98):.1f}%")
    if "--curve" in args:
        cuts = [float(c) for c in args[args.index("--at") + 1].split(",")] if "--at" in args else []
        for c in sorted(set([.5, .6, .7, .8, .85, .9, .95, .97, .98, .99] + cuts)):
            print("   " + line(lines, name, "v2", c))
    if any(l.get("v1") for l in lines):
        print(line(lines, name, "v1"))
        print(line(lines, name, "v4"))
        for c in sorted(set([.5, .8, .9] + (cuts if "--curve" in args else []))):
            # Agree, and the classifier also sure.
            s = [l for l in lines if l.get("v4") and l["v4"]["outcome"] == "answered" and (l.get("confidence") or 0) >= c]
            r = sum(1 for l in s if ok(l, l["v4"]))
            print(f"   {name} v4+cutoff@{c:.2f}: coverage {100*len(s)/len(lines):.1f}% right-of-shown {100*r/len(s) if s else 0:.1f}% wrong {len(s)-r}")
    if "--misses" in args:
        v = args[args.index("--misses") + 1]
        for l in lines:
            r = l.get(v)
            if r and r["outcome"] == "answered" and not ok(l, r):
                print(f"   WRONG {l['id']} {l['kind']} -> {r.get('type')} ({l.get('confidence') or 0:.2f})")


main()
