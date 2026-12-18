#!/bin/zsh
# Makes a copy of this repo's main branch whose whole history is rewritten to leave out private values, ready to
# publish. This repo is never changed. Usage: tools/make_public_copy.sh <new folder> [branch, main by default]
#
# What gets replaced is listed in Config/Local.scrub.txt (git-ignored), in `git filter-repo --replace-text` form: one
# `old==>new` or `regex:pattern==>new` per line, no comments; literals apply first, then regexes, each in file order.
# The same list rewrites commit messages. Config/Local.mailmap (git-ignored, optional) renames commit authors.
#
# The copy keeps that one branch, as main, without tags, and has no remote. The same main and the same lists always give the same
# commits, so a later copy publishes as a fast-forward of an earlier one. After rewriting, the copy is checked: no
# replaced value may be left in any file, file name, commit message or author line of any commit, and its newest
# commit must hold the same files as main apart from the replacements.
set -euo pipefail
src=$(git rev-parse --show-toplevel)
rules=$src/Config/Local.scrub.txt
mailmap=$src/Config/Local.mailmap
dst=${1:?usage: tools/make_public_copy.sh <new folder> [branch]}
branch=${2:-main}
[[ -f $rules ]] || { echo "No $rules: nothing says what to replace."; exit 1; }
[[ ! -e $dst ]] || { echo "$dst already exists: give a new folder."; exit 1; }
command -v git-filter-repo >/dev/null || { echo "git-filter-repo isn't installed."; exit 1; }

git clone --quiet --no-local --single-branch --branch "$branch" --no-tags "$src" "$dst"
cd "$dst"
git remote remove origin  # also drops its branches, which filter-repo would otherwise turn into local ones
[[ $branch == main ]] || git branch --quiet -m "$branch" main
args=(--force --replace-text "$rules" --replace-message "$rules")
[[ -f $mailmap ]] && grep -q '^[^#[:space:]]' "$mailmap" && args+=(--mailmap "$mailmap")
git filter-repo --quiet "${args[@]}"

python3 - "$rules" "$src" "$branch" <<'EOF'
import re, subprocess, sys
rules_path, src, branch = sys.argv[1], sys.argv[2], sys.argv[3]
def git(*a, cwd=".", inp=None):
    return subprocess.run(["git", *a], cwd=cwd, input=inp, capture_output=True, check=True).stdout
# The rules, parsed as filter-repo parses them.
literals, regexes = [], []
for line in open(rules_path, "rb"):
    line = line.rstrip(b"\r\n")
    old, _, new = line.rpartition(b"==>") if b"==>" in line else (line, b"", b"***REMOVED***")
    if old.startswith(b"regex:"): regexes.append((re.compile(old[6:]), new))
    elif old: literals.append((old[8:] if old.startswith(b"literal:") else old, new))
def leftover(data):
    return [l.decode() for l, _ in literals if l in data] + [r.pattern.decode() for r, _ in regexes if r.search(data)]
def scrub(data):
    for l, n in literals: data = data.replace(l, n)
    for r, n in regexes: data = r.sub(n, data)
    return data
problems = []
# Every file and file name in every commit, binary files included (filter-repo leaves those as they were).
objects = git("rev-list", "--objects", "HEAD").decode().splitlines()
names = {}
for line in objects:
    sha, _, path = line.partition(" ")
    if path:
        names.setdefault(sha, path)
        if leftover(path.encode()): problems.append(f"file name {path}")
info = git("cat-file", "--batch-check=%(objectname) %(objecttype)", inp="\n".join(names).encode()).decode().split("\n")
blobs = [l.split()[0] for l in info if l.endswith(" blob")]
data = git("cat-file", "--batch", inp="\n".join(blobs).encode())
i = 0
while i < len(data):
    nl = data.index(b"\n", i); sha, _, size = data[i:nl].decode().split()
    body = data[nl + 1:nl + 1 + int(size)]; i = nl + 1 + int(size) + 1
    for hit in leftover(body): problems.append(f"{names[sha]} ({sha[:8]}) still has {hit}")
# Every commit message and author line.
for rec in git("log", "--format=%H%x00%an <%ae>%x00%cn <%ce>%x00%B%x01").split(b"\x01"):
    if rec.strip():
        sha = rec.strip().split(b"\x00")[0].decode()
        for hit in leftover(rec): problems.append(f"commit {sha[:8]} still has {hit}")
# The newest commit holds main's files, apart from the replacements.
theirs = {p: s for _, _, s, p in (l.split(None, 3) for l in git("ls-tree", "-r", branch, cwd=src).decode().splitlines())}
ours = {p: s for _, _, s, p in (l.split(None, 3) for l in git("ls-tree", "-r", "HEAD").decode().splitlines())}
names_scrubbed = {scrub(p.encode()).decode(): s for p, s in theirs.items()}
if set(names_scrubbed) != set(ours): problems.append(f"files differ from {branch}: {sorted(set(names_scrubbed) ^ set(ours))[:10]}")
changed = sorted(p for p in ours if names_scrubbed.get(p) != ours[p])
for p in changed:
    original = git("cat-file", "-p", names_scrubbed[p], cwd=src)
    if scrub(original) != git("cat-file", "-p", ours[p]):
        problems.append(f"{p} differs from {branch} by more than the replacements")
count = git("rev-list", "--count", "HEAD").decode().strip()
if problems:
    print("NOT CLEAN:", *problems[:40], sep="\n  ")
    sys.exit(1)
print(f"Clean: {count} commits, {len(blobs)} files checked; newest commit {git('rev-parse', '--short', 'HEAD').decode().strip()}.")
shown = ", ".join(changed[:8]) + (f" and {len(changed) - 8} more" if len(changed) > 8 else "")
print(f"Files that differ from {branch}'s newest commit, by the replacements only: {shown or 'none'}")
EOF
echo "Ready to publish from: $dst"
