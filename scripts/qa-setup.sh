#!/bin/bash
# Builds a fresh, deterministic QA fixture under /tmp/stemma-qa (wiped each run) and writes repos.json for
# `Stemma -repoStore /tmp/stemma-qa/repos.json`. Touches nothing outside /tmp/stemma-qa. Remote = local bare repo.
#
#   stemma-demo  main (~35 commits, 3 tags, stash "!!GitHub_Desktop<main>", uncommitted changes of every kind),
#                  feature/clean (merges clean), feature/conflict (conflicts with main in conflict-a/b.txt),
#                  feature/diverged (ahead 1 / behind 1), feature/rebase (pushed, 2 commits behind main),
#                  feature/pick (single commit to cherry-pick), feature/publish-me (local only, never pushed);
#                  origin/main has 1 extra commit you have not fetched yet (Fetch -> main behind 1).
#   plain-repo     second repo, no remote (non-GitHub).
# Usage: qa-setup.sh [base-dir]   (default /tmp/stemma-qa)
# Optional: QA_GITHUB_SLUG=owner/name marks stemma-demo as a GitHub repo (Issues/PRs tabs read that repo via gh).
set -euo pipefail

ROOT="${1:-/tmp/stemma-qa}"   # fixture base dir (absolute); the UI tests pass a directory inside the test runner's sandbox
case "$ROOT" in /*/stemma-qa*) ;; *) echo "refusing base dir '$ROOT' (must be absolute and end in stemma-qa*)" >&2; exit 2;; esac
rm -rf "$ROOT"
mkdir -p "$ROOT"
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null GIT_TERMINAL_PROMPT=0 GIT_EDITOR=true
export GIT_AUTHOR_NAME="QA Dev" GIT_AUTHOR_EMAIL="qa@example.com" GIT_COMMITTER_NAME="QA Dev" GIT_COMMITTER_EMAIL="qa@example.com"

N=0
commit() {  # commit <message>  (fixed, increasing dates -> same history every run)
  N=$((N + 1))
  local d="@$((1767225600 + N * 3600)) +0000"
  GIT_AUTHOR_DATE="$d" GIT_COMMITTER_DATE="$d" git commit -q -m "$1"
}
lines() { local i; for ((i = 1; i <= $2; i++)); do printf '%s %02d\n' "$1" "$i"; done; }
# 16x16 solid PNGs (embedded: no python needed, so it also runs inside the sandboxed UI-test runner)
PNG_RED="iVBORw0KGgoAAAANSUhEUgAAABAAAAAQCAIAAACQkWg2AAAAFklEQVR4nGO4o6FBEmIY1TCqYfhqAAAyBCwQhvh37QAAAABJRU5ErkJggg=="
PNG_BLUE="iVBORw0KGgoAAAANSUhEUgAAABAAAAAQCAIAAACQkWg2AAAAFklEQVR4nGPQCLhDEmIY1TCqYfhqAAANiFQQvOkcpQAAAABJRU5ErkJggg=="
init_repo() { git init -q -b main "$1"; cd "$1"; git config user.name "QA Dev"; git config user.email qa@example.com; git config commit.gpgsign false; }

git init -q --bare -b main "$ROOT/origin.git"

# ---------- stemma-demo ----------
W="$ROOT/stemma-demo"
init_repo "$W"
git remote add origin "$ROOT/origin.git"

printf '# Stemma demo\n\nA throwaway repo for click-through QA.\n' > README.md; git add -A; commit "Initial commit"
lines "line" 30 > multi.txt; git add -A; commit "Add multi.txt"
printf 'caf\xe9\n' > latin1.txt; git add -A; commit "Add Latin-1 file"
echo "$PNG_RED" | base64 -d > image.png; git add -A; commit "Add image"
echo "to be deleted" > delete-me.txt; echo "to be renamed" > old-name.txt; echo "stash me" > stash-me.txt
git add -A; commit "Add files for delete/rename/stash"
lines "common line" 5 > conflict-a.txt; lines "common line" 5 > conflict-b.txt; git add -A; commit "Add conflict files"
git tag v0.1.0

# side branches (all branch off this commit; none touch files that are dirty in the worktree)
git checkout -q -b feature/rebase main
echo one > rebase1.txt; git add -A; commit "Rebase me 1"
echo two > rebase2.txt; git add -A; commit "Rebase me 2"
git checkout -q -b feature/clean main
echo clean > clean.txt; git add -A; commit "Add clean feature"
git checkout -q -b feature/publish-me main
echo publish > publish.txt; git add -A; commit "Publish me"
git checkout -q -b feature/conflict main
sed -i '' '2s/.*/branch version A/' conflict-a.txt; sed -i '' '2s/.*/branch version B/' conflict-b.txt
git add -A; commit "Conflict: branch edits"
git checkout -q -b feature/diverged main
echo d1 > diverged.txt; git add -A; commit "Diverged 1"

git checkout -q main
for i in $(seq 1 20); do
  mkdir -p src; echo "feature $i" >> "src/mod-$((i % 4)).txt"; git add -A; commit "Add feature $i"
  if [ "$i" = 8 ]; then git tag -a -m "Second release" v0.2.0; fi
done
sed -i '' '2s/.*/main version A/' conflict-a.txt; sed -i '' '2s/.*/main version B/' conflict-b.txt
git add -A; commit "Main edits conflict files"
git tag v1.0.0
git checkout -q -b feature/pick main   # newest commit overall: top row of Graph, for the cherry-pick walkthrough
echo pick > pick.txt; git add -A; commit "Pick me"
git checkout -q main
# long names (truncation in the sidebar, branch button and popover), one per sync state
LONG_PUSH=feature/a-very-long-branch-name-with-commits-waiting-to-be-pushed-to-origin
LONG_BOTH=feature/a-very-long-branch-name-that-is-both-ahead-of-and-behind-origin
LONG_PULL=feature/a-very-long-branch-name-with-commits-waiting-to-be-pulled-from-origin
git branch "$LONG_PUSH" main; git branch "$LONG_BOTH" main; git branch "$LONG_PULL" main

git push -q -u origin main feature/rebase feature/clean feature/pick feature/conflict feature/diverged "$LONG_PUSH" "$LONG_BOTH" "$LONG_PULL"
git push -q origin --tags

# origin gets commits this clone has not seen: one on main (fetch -> behind 1), one on feature/diverged (diverge)
git clone -q "$ROOT/origin.git" "$ROOT/.tmp-clone"
( cd "$ROOT/.tmp-clone" && git config user.name "Other Dev" && git config user.email other@example.com
  git checkout -q -b feature/diverged origin/feature/diverged && echo remote > remote-only.txt && git add -A && commit "Diverged remote"
  git checkout -q main && echo upstream > upstream.txt && git add -A && commit "Upstream commit on main"
  for b in "$LONG_BOTH" "$LONG_PULL"; do   # 3 and 2 commits to pull
    git checkout -q -b "$b" "origin/$b"
    for i in 1 2; do echo "remote $i" >> long-remote.txt; git add -A; commit "Long branch: remote commit $i"; done
  done
  git checkout -q "$LONG_BOTH" && echo "remote 3" >> long-remote.txt && git add -A && commit "Long branch: remote commit 3"
  git push -q origin main feature/diverged "$LONG_BOTH" "$LONG_PULL" )
rm -rf "$ROOT/.tmp-clone"
# local diverged commit; fetch only the diverged branch so origin/main stays un-fetched
git checkout -q feature/diverged
echo local > local-only.txt; git add -A; commit "Diverged local"
git fetch -q origin feature/diverged
for b in "$LONG_PUSH" "$LONG_BOTH"; do   # 2 commits to push on each
  git checkout -q "$b"
  for i in 1 2; do echo "local $i" >> long-local.txt; git add -A; commit "Long branch: local commit $i"; done
done
git fetch -q origin "$LONG_BOTH" "$LONG_PULL"
git checkout -q main

# stash, GitHub Desktop style (one per branch)
echo "stashed change" >> stash-me.txt
git stash push -q -u -m '!!GitHub_Desktop<main>'

# uncommitted changes: modified, added, deleted, renamed, untracked, multi-hunk, Latin-1, image
echo "an extra line" >> README.md
echo "brand new" > added.txt; git add added.txt
rm delete-me.txt
git mv old-name.txt new-name.txt
echo "not tracked" > untracked.txt; mkdir -p notes; echo "todo" > notes/todo.txt
awk 'NR==5||NR==15||NR==25 { print; print "inserted after " $2; next } { print }' multi.txt > multi.new && mv multi.new multi.txt
printf 'caf\xe9 cr\xe8me\n' > latin1.txt
echo "$PNG_BLUE" | base64 -d > image.png

# ---------- plain-repo (no remote) ----------
P="$ROOT/plain-repo"
init_repo "$P"
echo "plain" > notes.txt; git add -A; commit "Plain 1"
echo "more" >> notes.txt; git add -A; commit "Plain 2"
echo "third" >> notes.txt; git add -A; commit "Plain 3"
echo "dirty" >> notes.txt

# ---------- repos.json (RepoStore format) ----------
SLUG=""; [ -n "${QA_GITHUB_SLUG:-}" ] && SLUG=",\"githubSlug\":\"$QA_GITHUB_SLUG\""
cat > "$ROOT/repos.json" <<EOF
[
  {"id":"00000000-0000-0000-0000-0000000000A1","path":"$W","name":"stemma-demo","projectType":"unknown"$SLUG},
  {"id":"00000000-0000-0000-0000-0000000000A2","path":"$P","name":"plain-repo","projectType":"unknown"}
]
EOF
echo "QA fixture ready: $ROOT ($(git -C "$W" rev-list --count --all) commits in demo)"
