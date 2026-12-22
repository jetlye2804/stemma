#!/bin/bash
# Throwaway worktree fixture under /tmp/ag-wt (wiped each run) + repos.json for `Stemma -repoStore /tmp/ag-wt/repos.json`.
# Main repo "shop" with worktrees: merged-a, merged-b (merged + clean), merged-dirty, fresh (== main tip), unmerged,
# dirty (unmerged + untracked file), detached, gone (folder deleted -> prunable). Plus a second repo "blog".
set -euo pipefail
ROOT=/tmp/ag-wt
rm -rf "$ROOT"; mkdir -p "$ROOT"
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null GIT_EDITOR=true
export GIT_AUTHOR_NAME="QA" GIT_AUTHOR_EMAIL="qa@example.com" GIT_COMMITTER_NAME="QA" GIT_COMMITTER_EMAIL="qa@example.com"
C() { git commit -q -m "$1"; }
git init -q --bare -b main "$ROOT/origin.git"
git init -q -b main "$ROOT/shop"; cd "$ROOT/shop"
git remote add origin "$ROOT/origin.git"
echo base > a.txt; git add -A; C "Base"; echo more >> a.txt; git commit -qam "More"; git push -q -u origin main
for n in merged-a merged-b merged-dirty; do
  git worktree add -q -b "feat/$n" "$ROOT/wt-$n" main
  (cd "$ROOT/wt-$n"; echo "$n" > "$n.txt"; git add -A; C "Add $n")
  git merge -q --no-ff -m "Merge $n" "feat/$n"
done
echo "wip" > "$ROOT/wt-merged-dirty/wip.txt"
git worktree add -q -b agent/fresh "$ROOT/wt-fresh" main
git worktree add -q -b feat/unmerged "$ROOT/wt-unmerged" main
(cd "$ROOT/wt-unmerged"; echo u > u.txt; git add -A; C "Unmerged work"; echo u2 >> u.txt; git commit -qam "More unmerged")
git worktree add -q -b feat/dirty "$ROOT/wt-dirty" main
(cd "$ROOT/wt-dirty"; echo d > d.txt; git add -A; C "Dirty work"; echo untracked > scratch.txt; echo change >> d.txt)
git worktree add -q --detach "$ROOT/wt-detached" main
git worktree add -q -b feat/gone "$ROOT/wt-gone" main; rm -rf "$ROOT/wt-gone"
git init -q -b main "$ROOT/blog"; (cd "$ROOT/blog"; echo b > b.txt; git add -A; C "Blog")
cat > "$ROOT/repos.json" <<J
[
  {"id":"00000000-0000-0000-0000-0000000000B1","path":"/private$ROOT/shop","name":"shop","githubSlug":"acme/shop","isPrivate":true,"projectType":"node","lastOpened":800000000},
  {"id":"00000000-0000-0000-0000-0000000000B2","path":"/private$ROOT/blog","name":"blog","projectType":"python"},
  {"id":"00000000-0000-0000-0000-0000000000B3","path":"/private$ROOT/wt-merged-a","name":"wt-merged-a","githubSlug":"acme/shop","projectType":"node","worktreeOf":"00000000-0000-0000-0000-0000000000B1"}
]
J
echo "ready: $ROOT"
