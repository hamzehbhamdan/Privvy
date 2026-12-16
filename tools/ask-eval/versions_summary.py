"""Numbers for the four typed Ask versions from `ask-eval versions --out FILE`.

v1 Apple alone, v2 the classifier alone, v3 the classifier with the cutoff fixed on dev, v4 both must agree
(tools/kind-classifier/models/README.md). "Shown" is an answer with a figure. Everything
else is a "did you mean" sentence with no figure, "I can't answer that yet", or the app's fixed reply, none of which
is ever wrong. The number that has to reach 95% is "right of shown", graded strictly: the type is the question's own
(or one it also allows), every expected figure is there, and no honesty flag is raised. "Figures only" is how rounds 1
to 4 graded, to compare with round 4's 91.5%.

    python3 tools/ask-eval/versions_summary.py FILE [FILE...] [--wrong v1,v2,...] [--cutoffs]

--cutoffs prints other cutoffs for version 2's answers. For information only: the cutoff used was fixed on dev
before this run and is never chosen from this table.
"""
import json
import math
import sys
from collections import Counter

VERSIONS = [("v1", "Apple alone"), ("v2", "classifier alone"), ("v3", "classifier + cutoff"), ("v4", "both agree"),
            ("v5", "classifier + cutoff, Apple rescues below it")]


def pct(a, b):
    return f"{100 * a / b:.1f}%" if b else "-"


def wilson(k, n, z=1.96):
    """The usual 95% range for a share k of n."""
    if not n:
        return "-"
    p = k / n
    d = 1 + z * z / n
    mid = (p + z * z / (2 * n)) / d
    half = z * math.sqrt(p * (1 - p) / n + z * z / (4 * n * n)) / d
    return f"{100 * (mid - half):.1f}-{100 * (mid + half):.1f}%"


def allowed(l):
    return [l["kind"]] + (l.get("kindAlso") or []) if l.get("kind") else []


def version_block(v, name, lines):
    rs = [(l, l.get(v)) for l in lines if l.get(v) is not None or l.get("pre")]
    if not rs:
        return
    n = len(rs)
    shown = [(l, r) for l, r in rs if r and r["shown"]]
    right = [x for x in shown if x[1].get("right")]
    right_fig = [x for x in shown if x[1].get("rightFigures")]
    outs = Counter("reply" if r is None else r["outcome"] for _, r in rs)
    print(f"  {v} {name}: shown {len(shown)} of {n} ({pct(len(shown), n)})")
    print(f"      right of shown {len(right)}/{len(shown)} = {pct(len(right), len(shown))} (range {wilson(len(right), len(shown))});"
          f" figures only {len(right_fig)}/{len(shown)} = {pct(len(right_fig), len(shown))};"
          f" wrong shown {len(shown) - len(right)}")
    held = [r for _, r in rs if r and r["outcome"] == "didYouMean" and r.get("heldRight") is not None]
    held_right = sum(1 for r in held if r["heldRight"])
    print(f"      did you mean {outs['didYouMean']}, can't answer {outs['cantAnswer']}, fixed reply {outs['reply']};"
          f" held back {held_right} right and {len(held) - held_right} wrong answers")


def block(title, lines, versions):
    if not lines:
        return
    print(f"{title}: {len(lines)} questions")
    for v, name in versions:
        version_block(v, name, lines)


def main():
    args = sys.argv[1:]
    if "--wrong" in args:
        del args[args.index("--wrong"):args.index("--wrong") + 2]
    paths = [a for a in args if not a.startswith("--")]
    lines = [json.loads(x) for p in paths for x in open(p) if x.strip()]
    present = [(v, n) for v, n in VERSIONS if any(l.get(v) is not None for l in lines)]
    inside = [l for l in lines if not l["outside"]]
    outside = [l for l in lines if l["outside"]]
    block("Supported (inside the suggestions)", inside, present)
    block("Outside the suggestions", outside, present)
    block("All", lines, present)

    # How each picker did on the type alone, over the labelled supported questions that reached it (sets before
    # guided3 have no type labels, so they get the figures-only grade and no type numbers).
    print()
    asked = [l for l in inside if not l.get("pre") and l.get("kind")]
    clf = sum(1 for l in asked if l.get("guess") in allowed(l))
    print(f"Classifier top type right on supported: {clf}/{len(asked)} ({pct(clf, len(asked))})")
    if any(l.get("cutoffGuess") for l in lines):
        c3 = sum(1 for l in asked if l.get("cutoffGuess") in allowed(l))
        print(f"Version 3's classifier top type right on supported: {c3}/{len(asked)} ({pct(c3, len(asked))})")
    if any(l.get("apple") for l in lines):
        ap = sum(1 for l in asked if l.get("apple") in allowed(l))
        print(f"Apple's raw type pick right on supported: {ap}/{len(asked)} ({pct(ap, len(asked))})")
        both = sum(1 for l in asked if l.get("guess") and l.get("apple") and l["guess"] == l["apple"])
        print(f"Same raw pick from both: {both}/{len(asked)} ({pct(both, len(asked))})")
    oa = [l for l in outside if not l.get("pre")]
    if oa:
        none = sum(1 for l in oa if l.get("guess") == "none")
        print(f"Classifier said 'none' on outside questions: {none}/{len(oa)} ({pct(none, len(oa))})")
    confused = Counter((l.get("kind"), l.get("guess")) for l in asked if l.get("guess") not in allowed(l))
    if confused:
        print("Classifier's most common wrong types (labelled -> picked):")
        for (a, b), c in confused.most_common(10):
            print(f"  {c:3d}  {a} -> {b}")

    if "--cutoffs" in sys.argv:
        # Version 3's answers, shown or held back, against its own classifier's confidence.
        print("\nOther cutoffs for version 3, all questions (information only; the cutoff used was fixed on dev):")
        graded = []
        for l in lines:
            r = l.get("v3")
            if not r:
                continue
            ok = r.get("right") if r["shown"] else r.get("heldRight")
            if ok is None:
                continue
            conf = l.get("cutoffConfidence") if l.get("cutoffGuess") is not None else l.get("confidence")
            graded.append((conf or 0, ok))
        for c in [0, 0.5, 0.6, 0.7, 0.8, 0.85, 0.9, 0.95, 0.98, 0.99]:
            sel = [ok for conf, ok in graded if conf >= c]
            print(f"  >= {c:.2f}: shown {len(sel):3d}, right of shown {pct(sum(sel), len(sel))}")

    if "--wrong" in sys.argv:
        want = sys.argv[sys.argv.index("--wrong") + 1].split(",")
        for v in want:
            for l in lines:
                r = l.get(v)
                if r and r["shown"] and not r.get("right"):
                    print(f"{v} WRONG {l['id']} labelled {l.get('kind')} shown {r['type']} [{' '.join(r['details'])}]"
                          f" figures {'ok' if r.get('rightFigures') else 'off'} {l['question']!r}\n   -> {(r.get('answer') or '')[:200]}")


main()
