# The two-classifier designs and v6 (Dec 16, 03:00-04:45)

The scripts behind the ledger's "On the wide tuning set" sections, kept as run. They read predictions from the
overnight scratch folder (paths at the top of `lib.py` and in the queues), so they're a record of what was done
rather than something to rerun as is; the `kind-classifier` commands they call (`generate`, `train`, `score`,
`head`, `headscore`) are in `../../Sources/Main.swift`.

- `lib.py`: loading predictions, averaging, shown / right of shown / wrong, coverage at 98%.
- `prep.py`: relabelled training sets: the answerable gate (none / ok), the 7 groups, one type set per group.
- `gate.py` (design A), `group.py` (design B), `prepver.py` + `ver.py` + `neighbours.json` (design C, a yes/no check
  per type in place of Apple's).
- `queue6.sh`-`queue13.sh`: the background runs, in order: the fold-1 head, the maxent pieces, the heads, v6, the
  per-type checks, v6's fold 1, the older finalists through the app path, and the check set (once).
