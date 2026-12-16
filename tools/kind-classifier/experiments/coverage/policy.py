"""Routing policies over `ask-eval pipeline` output (type level), for the coverage work (session B).

    python3 policy.py PIPE.jsonl PREDS.jsonl [--name N] [--cuts 0.5,0.6,...] [--writers] [--apple] [--frontier]
                      [--conf FIELD]

Per question the pipeline line has what code does with the classifier's top pick (v2: answered, didYouMean for a
detail code can't read, cantAnswer, reply), the classifier's confidence, and Apple's own pick (`apple`, cached).
PREDS gives the classifier's ranked types (for the tap choices).

Outcomes under a policy:
  shown    answered with the figure (v2 answered and the policy says show)
  ask      v2 answered but held back: the app asks back with the top-k types as tap choices
  detail   v2 didYouMean: a detail code can't read, offered with a blank to tap
  declined cantAnswer or reply

Reported: cov_all = shown / all; cov_sup = shown supported / supported; ros = right of shown; wrong; none_ok = "none"
questions not shown; tap1/tap2 = supported questions held back whose type is the top one / in the top two (answered
after one tap); after_tap = supported answered right directly or after one tap (k=2), of supported.
"""
import json
import sys
from collections import defaultdict


def load(p):
    return [json.loads(x) for x in open(p) if x.strip()]


def ok(l, t):
    return not l["outside"] and t in [l["kind"]] + (l.get("also") or [])


def evaluate(lines, preds, show, k_tap=2):
    n = len(lines)
    sup = [l for l in lines if not l["outside"]]
    none = [l for l in lines if l["outside"]]
    shown = right = 0
    shown_sup = 0
    none_shown = 0
    tap1 = tap2 = 0
    for l in lines:
        v2 = l["v2"]
        if v2["outcome"] != "answered":
            continue
        if show(l):
            shown += 1
            if ok(l, v2["type"]):
                right += 1
            if l["outside"]:
                none_shown += 1
            else:
                shown_sup += 1
        elif not l["outside"]:
            top = [t["label"] for t in preds[l["id"]]["top"] if t["label"] != "none"]
            if top and ok(l, top[0]):
                tap1 += 1
            if any(ok(l, t) for t in top[:k_tap]):
                tap2 += 1
    S = len(sup)
    return dict(n=n, cov_all=100 * shown / n, cov_sup=100 * shown_sup / S, ros=100 * right / shown if shown else 0,
                wrong=shown - right, none_ok=100 * (len(none) - none_shown) / len(none) if none else 0,
                tap1=100 * tap1 / S, tap2=100 * tap2 / S, after_tap=100 * (right + tap2) / S, shown=shown)


def fmt(name, r):
    return (f"{name:28s} cov_all {r['cov_all']:5.1f}  cov_sup {r['cov_sup']:5.1f}  ros {r['ros']:5.1f}  wrong {r['wrong']:3d}"
            f"  none_ok {r['none_ok']:5.1f}  tap1 {r['tap1']:4.1f}  tap2 {r['tap2']:4.1f}  after_tap {r['after_tap']:5.1f}")


def frontier(lines, preds, conf, targets=(97.5, 98.0, 98.5, 99.0)):
    """Most coverage of supported a single cutoff gives at each accuracy (in-sample)."""
    cuts = sorted({round(conf(l), 4) for l in lines if l["v2"]["outcome"] == "answered"})
    out = {}
    for t in targets:
        best = None
        for c in cuts:
            r = evaluate(lines, preds, lambda l, c=c: conf(l) >= c)
            if r["shown"] and r["ros"] >= t and (best is None or r["cov_sup"] > best[1]["cov_sup"]):
                best = (c, r)
        out[t] = best
    return out


def main():
    a = sys.argv[1:]
    pipe, predp = a[0], a[1]
    val = lambda f, d=None: a[a.index(f) + 1] if f in a else d
    name = val("--name", pipe.split("/")[-1])
    lines = load(pipe)
    preds = {d["id"]: d for d in load(predp)}
    field = val("--conf")
    if field:
        # Another confidence for the same top pick (e.g. a stacked one): PREDS line's FIELD.
        conf = lambda l: preds[l["id"]].get(field, 0)
    else:
        conf = lambda l: l.get("confidence") or 0
    cuts = [float(x) for x in val("--cuts", "0.45,0.5,0.55,0.6,0.65,0.7,0.75").split(",")]
    for c in cuts:
        print(fmt(f"{name} @{c:.2f}", evaluate(lines, preds, lambda l, c=c: conf(l) >= c)))
    if "--frontier" in a:
        for t, b in frontier(lines, preds, conf).items():
            if b:
                print(f"   best at ros>={t}: cutoff {b[0]:.3f} " + fmt("", b[1]))
    if "--apple" in a:
        # Apple as a rescue vote: below the cutoff, show when Apple's own pick is the classifier's top pick.
        for c in [float(x) for x in val("--apple-cuts", "0.75,0.85,0.9").split(",")]:
            for f in [float(x) for x in val("--floors", "0.0,0.3,0.4,0.5").split(",")]:
                show = lambda l, c=c, f=f: conf(l) >= c or (conf(l) >= f and l.get("apple") == l["v2"]["type"])
                print(fmt(f"{name} apple c{c:.2f} f{f:.2f}", evaluate(lines, preds, show)))
    if "--writers" in a:
        c = float(val("--wcut", "0.75"))
        by = defaultdict(list)
        for l in lines:
            by[l["id"].split("-")[0]].append(l)
        for w, ls in sorted(by.items()):
            print(fmt(f"  {w} @{c:.2f}", evaluate(ls, preds, lambda l: conf(l) >= c)))


main()
