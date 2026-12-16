#!/usr/bin/env python3
"""Apply the corrections downloaded from the label-review page to the question files.

    python3 tools/ask-eval/review/apply.py ~/Downloads/guided3-corrections.json
    python3 tools/ask-eval/review/apply.py CORRECTIONS.json --dry-run

- Checks each file's sha256 is the one the page was made from, and that each label still reads what the page showed
  ("from"), so nothing is applied over a file that changed since.
- Writes the new `kind`, `kindAlso`, `figures`, `figuresAnyOf`, `honest` and `note`, then re-saves each changed file with
  `ask-eval expect`, which works out the figures for new keys and keeps the file's own format. If a key is unknown,
  the file is put back as it was and nothing is changed in it.
- Keeps a copy of the corrections next to this script (`<review>-corrections.json`), for the record.
- Notes ("figures look wrong", free text) can't be applied by a script: their ids are listed for a decision.

Prints ids and counts only, so whoever runs it stays blind to the questions.
"""
import argparse, hashlib, json, os, shutil, subprocess, sys

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.normpath(os.path.join(HERE, '..', '..', '..'))
FIX = os.path.join(ROOT, 'tools', 'ask-eval', 'Fixtures')
EVAL = os.path.join(ROOT, 'tools', 'ask-eval', '.build', 'ask-eval')


def set_list(q, key, value):
    if value:
        q[key] = value
    else:
        q.pop(key, None)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('corrections')
    ap.add_argument('--set-dir', default=FIX, help='folder holding <file>.json for each file the page names')
    ap.add_argument('--dry-run', action='store_true')
    ap.add_argument('--record', help='where to keep a copy (default: next to this script)')
    a = ap.parse_args()

    c = json.load(open(a.corrections, encoding='utf-8'))
    print(f"{c.get('review')}: {c.get('checked')} of {c.get('total')} checked; "
          f"{len(c.get('changes', []))} changes, {len(c.get('notes', []))} notes")
    if c.get('checked') != c.get('total'):
        print(f"  note: {c.get('total', 0) - c.get('checked', 0)} questions weren't marked checked")

    paths, raw, data = {}, {}, {}
    for name, sha in c['files'].items():
        p = os.path.join(a.set_dir, name + '.json')
        b = open(p, 'rb').read()
        if hashlib.sha256(b).hexdigest() != sha:
            sys.exit(f'stop: {p} changed since the page was made (sha256 differs); nothing applied')
        paths[name], raw[name], data[name] = p, b, json.loads(b)

    touched, problems = {}, []
    for ch in c.get('changes', []):
        qs = [q for q in data[ch['file']] if q['id'] == ch['id']]
        if len(qs) != 1:
            problems.append(f"{ch['file']}/{ch['id']}: not found once"); continue
        q = qs[0]
        for key in ('kind', 'kindAlso', 'figures', 'figuresAnyOf', 'honest', 'note'):
            if key not in ch:
                continue
            if key in ('honest', 'note'):  # plain text fields
                if (q.get(key) or '') != (ch[key]['from'] or ''):
                    problems.append(f"{ch['file']}/{ch['id']}: {key} isn't what the page showed"); continue
                q[key] = ch[key]['to']
                touched.setdefault(ch['file'], set()).add(ch['id'])
                continue
            now = q.get(key) if key == 'kind' else (q.get(key) or [])
            was = ch[key]['from']
            if (sorted(now) if key == 'kindAlso' else now) != (sorted(was) if key == 'kindAlso' else was):
                problems.append(f"{ch['file']}/{ch['id']}: {key} isn't what the page showed"); continue
            if key == 'kind':
                q['kind'] = ch[key]['to']
            else:
                set_list(q, key, ch[key]['to'])
            touched.setdefault(ch['file'], set()).add(ch['id'])
    if problems:
        print('stop: nothing applied')
        for p in problems:
            print('  ' + p)
        sys.exit(1)

    for name, ids in sorted(touched.items()):
        print(f'  {name}: {len(ids)} questions changed: {", ".join(sorted(ids))}')
    if a.dry_run:
        print('dry run: nothing written'); return

    written = []
    for name in sorted(touched):
        p = paths[name]
        written.append(name)
        open(p, 'w', encoding='utf-8').write(json.dumps(data[name], indent=2, sort_keys=True, ensure_ascii=False))
        r = subprocess.run([EVAL, 'expect', '--questions', p], capture_output=True, text=True)
        if r.returncode != 0:
            for n in written:  # all or nothing
                open(paths[n], 'wb').write(raw[n])
            msg = (r.stderr or r.stdout).strip().splitlines()[-1:] or ['(no message)']
            sys.exit(f'stop: ask-eval expect failed on {name} ({msg[0]}); every file put back as it was')
        print(f'  {name}: written and re-saved by ask-eval expect')

    rec = a.record or os.path.join(HERE, f"{c.get('review', 'review')}-corrections.json")
    if os.path.abspath(rec) != os.path.abspath(a.corrections):
        shutil.copyfile(a.corrections, rec)
    print(f'kept a copy: {os.path.relpath(rec, ROOT)}')
    for n in c.get('notes', []):
        print(f"  note to decide: {n['file']}/{n['id']}" + (' (figures look wrong)' if n.get('figuresLookWrong') else ''))


if __name__ == '__main__':
    main()
