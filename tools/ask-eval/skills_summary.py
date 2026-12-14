"""The skills prototype's numbers, from an `ask-eval skills --out` file.

Usage: python3 -I tools/ask-eval/skills_summary.py FILE [--slots]

For each way of choosing the skill it prints: how many answers are shown, how many of those are right, how many
are wrong without a warning, how many questions ask back ("did you mean A or B?"), and how many end right after one
tap. A shown answer is right when it has no honesty flag and every expected figure (Checks.grade). --slots grades the
answers that used Apple's slot filling ("skill+apple") instead of code alone.
"""
import json
import re
import sys
from collections import Counter

path = sys.argv[1]
slots = "--slots" in sys.argv
# --judge: Apple reads each shown answer against the question (`ask-eval judge`). An answer it judges "answers", or
# "cannotKnow" when the answer already says what it can't tell, is shown plainly; any other is shown with a warning
# ("I may not have answered exactly what you asked"), so it is flagged, not wrong without a warning. (Rule fixed on
# heldout.json, Dec 13, before heldout2.json's run.)
judged = "--judge" in sys.argv
_checks = open(__file__.rsplit("/", 1)[0] + "/Sources/Checks.swift").read()
HEDGES = re.findall(r'"([^"]+)"', re.search(r"static let hedges = \[(.*?)\]", _checks, re.S).group(1))


def passes(a):
    j, t = a.get("judge"), a["text"].lower().replace("\u2019", "'")
    return j == "answers" or (j == "cannotKnow" and any(h in t for h in HEDGES))
rows = [json.loads(l) for l in open(path) if l.strip()]


def ans(r, skill):
    a = r["answers"]
    if slots and skill + "+apple" in a:
        return a[skill + "+apple"]
    return a.get(skill)


def ok_skill(r, s):
    return s == r["skill"] or s in r["skillAlso"]


def outcome(r, choose):
    """('shown', right) or ('asked', right after the tap)."""
    def shown(a):
        if judged and not passes(a):
            return "flagged", a["right"]
        return "shown", a["right"]
    if r.get("pre"):
        return shown(ans(r, "other"))
    kind, picks = choose(r)
    if kind == "shown":
        return shown(ans(r, picks[0]))
    if kind == "warned":
        return "flagged", ans(r, picks[0])["right"]
    good = [p for p in picks if ok_skill(r, p)]
    return "asked", bool(good) and ans(r, good[0])["right"]


def router_alone(r): return "shown", [r["router"]]
def apple_alone(r): return "shown", [r["apple"]]
def agree_else_ask(r):
    return ("shown", [r["router"]]) if r["router"] == r["apple"] else ("asked", [r["router"], r["apple"]])
def sure_or_agree_else_ask(r):
    if r["routerSure"] or r["router"] == r["apple"]:
        return "shown", [r["router"]]
    return "asked", [r["router"], r["apple"]]
def oracle(r): return "shown", [r["skill"]]
def agree_else_warn(r):
    """Never asks: when they disagree, Apple's pick is shown with a warning."""
    return ("shown", [r["router"]]) if r["router"] == r["apple"] else ("warned", [r["apple"]])


def figures(r, skill):
    a = ans(r, skill)
    return frozenset(re.findall(r"-?\$[\d,]+\.\d\d", a["text"])) if a else None


def same_answer(r):
    """The router's and Apple's skills give the same answer: the same text, or the same figures (at least one)."""
    a, b = ans(r, r["router"]), ans(r, r["apple"])
    if not a or not b:
        return False
    fa, fb = figures(r, r["router"]), figures(r, r["apple"])
    return a["text"] == b["text"] or (bool(fa) and fa == fb)


def agree_or_same_answer_else_ask(r):
    if r["router"] == r["apple"] or same_answer(r):
        return "shown", [r["router"]]
    return "asked", [r["router"], r["apple"]]


ways = [("Right skill given (the ceiling)", oracle), ("Code router alone", router_alone), ("Apple alone", apple_alone),
        ("Code router and Apple agree, else ask", agree_else_ask),
        ("Code router sure or they agree, else ask", sure_or_agree_else_ask),
        ("Same skill or same answer, else ask", agree_or_same_answer_else_ask),
        ("Agree, else Apple's pick with a warning", agree_else_warn)]
n = len(rows)
print(f"{path}: {n} questions" + (" (answers with Apple's slot filling)" if slots else ""))
print(f"{'':44} {'shown':>6} {'right of shown':>15} {'wrong, no warning':>18} {'flagged':>8} {'asked back':>11} {'right after tap':>16} {'right overall':>14}")
for name, choose in ways:
    c = Counter()
    for r in rows:
        kind, right = outcome(r, choose)
        c[kind] += 1
        c[kind + ("Right" if right else "Wrong")] += 1
    shown = c["shown"]
    print(f"{name:44} {shown/n:6.0%} {c['shownRight']/max(shown,1):15.1%} {c['shownWrong']/n:18.1%} {c['flagged']/n:8.0%} {c['asked']/n:11.0%}"
          f" {c['askedRight']/max(c['asked'],1):16.0%} {(c['shownRight']+c['askedRight'])/n:14.1%}")

# Misses under the recommended way, to read.
print("\nWrong answers shown, and asks that don't end right (same skill or same answer, else ask):")
for r in rows:
    kind, right = outcome(r, agree_or_same_answer_else_ask)
    if not right:
        s = "other" if r.get("pre") else (r["router"] if kind == "shown" else r["skill"])
        a = ans(r, s) or {}
        g = a.get("grade", {})
        print(f"  {r['id']:22} {kind:5} r={r['router']} a={r['apple']} right={r['skill']} | {r['question']}"
              f"\n  {'':22} {(a.get('text') or '')[:160]!r} {g.get('missingFigures')} {g.get('honesty')}")
