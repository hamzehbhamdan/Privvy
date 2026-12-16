"""Scores prediction files from `kind-classifier score` / `head` (one JSON line per question: id, kind, also, outside,
top=[{label, p}...]).

    python3 analyze.py P.jsonl [P2.jsonl ...] [--avg | --agree] [--weights 1,1] [--margin] [--curve] [--confusions N]
                       [--name NAME] [--group] [--write OUT.jsonl]

One file: that model. Several files with --avg: probabilities averaged (weighted) per question. With --agree: shown only
when every model's top label is the same; confidence is the average of their top probabilities.

A question is "shown" when the top label isn't "none" and its confidence clears the cutoff; it's right when the
label is the question's kind or one it also allows. Questions labelled "none" are right only when not shown, so any
shown answer to one is wrong. coverage = shown / all; ros = right of shown. cov@95 and cov@98: the most coverage
any cutoff on this set gives while right of shown stays at or above 95% or 98% (an optimistic, in-sample figure, for
comparing models only).
"""
import json
import sys
from collections import Counter, defaultdict

GROUPS = {
    "spending": "spendTotal spendOn spendCompare spendByCategory topStores purchaseCount spendAverage monthCompare monthRank bigPurchases",
    "income": "incomeIn incomeAverage nextPaycheck cashFlow",
    "accounts": "balance allBalances cardDebt balanceCompare",
    "netWorth": "netWorth netWorthChange netWorthHigh investments",
    "budget": "budgetLeft budgetCategory budgetOver budgetProjection budgetPastMonth",
    "bills": "subscriptions recurringOne recurringCompare billsTotal upcoming cardPayment",
    "planning": "afford runway payFrom",
}
GROUP_OF = {k: g for g, ks in GROUPS.items() for k in ks.split()}


def load(path):
    return {d["id"]: d for d in (json.loads(x) for x in open(path) if x.strip())}


def combine(files, mode, weights):
    sets = [load(f) for f in files]
    ids = [i for i in sets[0] if all(i in s for s in sets)]
    out = []
    for i in ids:
        base = sets[0][i]
        if mode == "agree":
            tops = [s[i]["top"][0] for s in sets]
            same = all(t["label"] == tops[0]["label"] for t in tops)
            label = tops[0]["label"] if same else "none"
            p = sum(t["p"] for t in tops) / len(tops) if same else 0.0
            out.append({**base, "top": [{"label": label, "p": p}, {"label": "-", "p": 0}]})
        else:
            acc = defaultdict(float)
            for w, s in zip(weights, sets):
                for t in s[i]["top"]:
                    acc[t["label"]] += w * t["p"]
            tot = sum(weights)
            ranked = sorted(acc.items(), key=lambda kv: -kv[1])
            out.append({**base, "top": [{"label": l, "p": p / tot} for l, p in ranked[:5]]})
    return out


def is_none(d):
    return d["outside"] or d["kind"] == "none"


def right(d, label):
    return not is_none(d) and (label == d["kind"] or label in (d.get("also") or []))


def conf(d, margin):
    t = d["top"]
    if margin:
        return t[0]["p"] - (t[1]["p"] if len(t) > 1 else 0)
    return t[0]["p"]


def best_coverage(rows, target):
    """Largest share of all questions shown, over cutoffs, with right of shown >= target."""
    cand = sorted((r for r in rows if r[1] != "none"), key=lambda r: -r[0])
    best, ok = 0, 0
    for k, r in enumerate(cand, 1):
        ok += r[2]
        if ok / k >= target:
            best = k
    return best / len(rows) if rows else 0


def summary(preds, name, margin=False, curve=False, confusions=0, group=False):
    rows = [(conf(d, margin), d["top"][0]["label"], right(d, d["top"][0]["label"]), d) for d in preds]
    sup = [r for r in rows if not is_none(r[3])]
    out = [r for r in rows if is_none(r[3])]
    top1 = sum(1 for r in sup if r[2]) / len(sup) if sup else 0
    none_ok = sum(1 for r in out if r[1] == "none") / len(out) if out else 0
    shown = [r for r in rows if r[1] != "none"]
    ros = sum(1 for r in shown if r[2]) / len(shown) if shown else 0
    line = (f"{name}: n={len(rows)} top1={100*top1:.1f}% none-right={100*none_ok:.0f}% "
            f"ros@0={100*ros:.1f}% cov@95={100*best_coverage(rows, .95):.1f}% cov@98={100*best_coverage(rows, .98):.1f}%")
    if group:
        g_ok = sum(1 for r in sup if GROUP_OF.get(r[1]) == GROUP_OF.get(r[3]["kind"])) / len(sup) if sup else 0
        line += f" group-right={100*g_ok:.1f}%"
    print(line)
    if curve:
        for c in [0, .3, .5, .6, .7, .8, .85, .9, .95, .97, .98, .99]:
            s = [r for r in rows if r[1] != "none" and r[0] >= c]
            ok = sum(1 for r in s if r[2])
            print(f"   >= {c:.2f}: coverage {100*len(s)/len(rows):5.1f}%  right of shown {100*ok/len(s) if s else 0:5.1f}%"
                  f"  wrong shown {len(s)-ok}")
    if confusions:
        c = Counter((r[3]["kind"], r[1]) for r in rows if not r[2] and not (is_none(r[3]) and r[1] == "none"))
        for (a, b), n in c.most_common(confusions):
            print(f"   {n:3d}  {a} -> {b}")


def main():
    args = sys.argv[1:]
    flags = {a for a in args if a.startswith("--")}
    def val(f, d=None):
        return args[args.index(f) + 1] if f in args else d
    skip = set()
    for f in ("--weights", "--confusions", "--name", "--write"):
        if f in args:
            skip.add(args.index(f) + 1)
    files = [a for i, a in enumerate(args) if not a.startswith("--") and i not in skip]
    conf_n = int(val("--confusions", "0"))
    if "--avg" in flags or "--agree" in flags:
        w = [float(x) for x in val("--weights", ",".join("1" * len(files))).split(",")]
        preds = combine(files, "agree" if "--agree" in flags else "avg", w)
        if val("--write"):
            # The combined predictions, in the same format, for `ask-eval pipeline`.
            with open(val("--write"), "w") as out:
                for d in preds:
                    out.write(json.dumps(d, sort_keys=True) + "\n")
        summary(preds, val("--name", "+".join(f.split("/")[-1] for f in files)), "--margin" in flags, "--curve" in flags, conf_n, "--group" in flags)
    else:
        for f in files:
            summary(list(load(f).values()), val("--name", f.split("/")[-1]) if len(files) == 1 else f.split("/")[-1],
                    "--margin" in flags, "--curve" in flags, conf_n, "--group" in flags)


main()
