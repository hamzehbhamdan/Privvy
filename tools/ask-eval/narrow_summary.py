"""Numbers for the narrow Ask from `ask-eval narrow --out FILE`.

Shown: Apple confirmed that what the app would show is what was asked, so the answer is shown. Everything else gets
"I can't answer that yet" with suggestions, which is never wrong, only unhelpful when the question was answerable.
The number that has to reach 95% is "right of shown". "Without the check" is what code alone would show.
"""
import json
import sys


def pct(a, b):
    return f"{100 * a / b:.1f}%" if b else "-"


def block(name, lines):
    n = len(lines)
    if not n:
        return
    shown = [l for l in lines if l["shown"]]
    right = [l for l in shown if l.get("right")]
    wrong = [l for l in shown if not l.get("right")]
    could = [l for l in lines if l.get("answer") is not None]
    could_right = [l for l in could if l.get("right")]
    held_right = [l for l in could if not l["shown"] and l.get("right")]
    answerable = [l for l in lines if l["honest"] in ("exact", "estimate", "guess")]
    print(f"{name}: {n} questions")
    print(f"  shown {len(shown)} ({pct(len(shown), n)}), right of shown {pct(len(right), len(shown))},"
          f" wrong shown {len(wrong)} ({pct(len(wrong), n)} of all)")
    print(f"  answerable questions answered right: {sum(1 for l in answerable if l['shown'] and l.get('right'))}/{len(answerable)}"
          f" ({pct(sum(1 for l in answerable if l['shown'] and l.get('right')), len(answerable))})")
    print(f"  without the check: shown {len(could)} ({pct(len(could), n)}), right of shown {pct(len(could_right), len(could))};"
          f" the check held back {len(held_right)} right answers and {len([l for l in could if not l['shown'] and not l.get('right')])} wrong ones")
    return wrong


def main():
    lines = [json.loads(x) for x in open(sys.argv[1]) if x.strip()]
    show_wrong = "--wrong" in sys.argv
    if any(l["outside"] for l in lines):
        wrong = block("Inside the suggestions", [l for l in lines if not l["outside"]]) or []
        wrong += block("Outside the suggestions", [l for l in lines if l["outside"]]) or []
    else:
        wrong = block("All", lines) or []
    if show_wrong:
        for l in wrong:
            g = l.get("grade") or {}
            print(f"WRONG {l['id']} {l['type']} [{' '.join(l['details'])}] {l['question']!r}\n   -> {l['answer'][:200]}\n"
                  f"   missing {g.get('missingFigures')} honesty {g.get('honesty')}")


main()
