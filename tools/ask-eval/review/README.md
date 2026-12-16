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
