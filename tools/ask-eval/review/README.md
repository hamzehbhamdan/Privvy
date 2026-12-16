# Label review for a question set

A page for checking each question's labels before a blind run: its type (`kind`), the other fair types (`kindAlso`)
and its figure keys. Built for guided3 (384 questions); works for any set with those fields.

```
python3 tools/ask-eval/review/make_page.py        # writes tools/ask-eval/review/guided3-review.html
open tools/ask-eval/review/guided3-review.html    # any browser; nothing leaves the Mac
```

On the page (the first visit opens a walkthrough of four made-up example questions; it's under "Walkthrough" after):

- Go type by type (left). Each type shows its definition, then its questions.
- For each question: is the type right, or "none" if no type answers it? Are the other fair types right? Do the figures
  match what the question asks (period, store, account)? The amounts themselves are worked out by code from the test
  data, so only the keys need a look. "Test data & keys" opens the test data and what each key means.
- Fix on the card: change the type, add or remove fair types, or "Edit figure keys" (new keys get their figures when
  applied). Or tick "Figures look wrong" and say why. Then "Looks right"; a change marks the card checked by itself.
- "Worth a look" lists questions flagged by simple rules (no figures, $0.00 expected, lowest-month questions, rent keyed
  as a bill, balance questions with other fair types). The flags are reminders, not errors.
- Work is kept in the browser as you go (per set version). When done, "Download corrections".

Then apply them:

```
python3 tools/ask-eval/review/apply.py ~/Downloads/guided3-corrections.json --dry-run
python3 tools/ask-eval/review/apply.py ~/Downloads/guided3-corrections.json
```

`apply.py` checks the files are the ones the page was made from, writes the label changes, re-saves the files with
`ask-eval expect` (new figures, same format), and keeps a copy of the corrections here as `guided3-corrections.json`.
It's all or nothing: an unknown key puts every file back. Notes can't be applied by a script; it lists their ids.
Commit the corrected fixtures and the corrections copy before the run.

Both scripts print ids and counts only, never a question or a label, so the person running them stays blind to the
set. Tested on a stand-in made from the seen round-4 set (guided2a/b with made-up types), not on guided3.

## AI labelers first (optional)

Before the review, independent AI labelers can label the set, so the review starts where they disagree:

```
python3 tools/ask-eval/review/labelers.py prep            # label-free inputs: question text only, then text + keys
python3 tools/ask-eval/review/labelers.py run gemini      # GEMINI_API_KEY; model in MODELS at the top
python3 tools/ask-eval/review/labelers.py run openai      # OPENAI_API_KEY
# Claude Opus labels the same inputs as a subagent, writing labels/opus/ in the same format
python3 tools/ask-eval/review/labelers.py compare         # -> labels/labelers.json
python3 tools/ask-eval/review/make_page.py                # the page picks it up
```

Labelers get opaque ids (q001…) in shuffled order, since the sets' own ids name the type each question was written
for and the files run in blocks of one type; `labels/idmap.json` turns them back and is never sent. (A first run
that sent the real ids is set aside, uncommitted, in `labels-run1-ids-showed-type/`.)

Two passes: the type pass sees only the question (no labels, no figure keys, since keys give the type away); the
figure pass sees the question and its keys in words and says whether they fit. A question goes to "To review" when any
labeler's type isn't the label's type or one of its fair types, when any labeler says a figure doesn't fit, or when a
rule flags it. Each card shows every labeler's pick and reason. Errors all the labelers share won't surface; the
non-Claude labelers matter because Claude helpers wrote both the questions and the labels. Our own classifier and Apple
are never labelers: reviewing only where they disagree would pull the labels toward the versions being tested.

The set is sent to the labelers' providers (made-up test data, no real finances); every command prints ids and
counts only.

## An adjudicator last (optional)

```
python3 tools/ask-eval/review/adjudicate.py      # OPENAI_API_KEY; GPT-5.5 at high reasoning; resumable
python3 tools/ask-eval/review/make_page.py
```

For each question the labelers or the rules put up for review, GPT-5.5 sees the current label (with figure values)
and the three labelers' answers and reasons, and says: fix (the label is clearly wrong; a corrected label comes
with it), fine (the doubts were misreadings), or your call (it turns on a rule for what counts as right; the rule
is a yes/no question, grouped across questions so each is decided once). Suggested keys are checked with
`ask-eval expect` on scratch copies, which gives their values; unknown ones are dropped. The page then opens on
fixes and calls, plus the "fine" ones every labeler disagreed with (the adjudicator sees the labels, so it leans
toward keeping them), with "Use this fix" on each suggestion; nothing changes until the reviewer presses it.
guided3, Dec 16: 125 questions, $2.04; fix 14, call 12 (9 rules), fine 99, of which 12 had all three labelers
against the label, so 38 to review.

## Notes drafted into labels

When the reviewer writes notes instead of editing (guided3, Dec 16: 38 notes), an agent drafts each note into a
whole label in `labels/from-notes.json` (verdict, why, the label, and what the note asks that can't be graded), and
`adjudicate.py --values labels/from-notes.json` fills in the figure values. The page then opens on "From your notes":
each card shows the note and the draft, with "Use this change" (and "Use all" at the top). A draft may also change
the `honest` rule and the `note`, which apply.py now writes too.

