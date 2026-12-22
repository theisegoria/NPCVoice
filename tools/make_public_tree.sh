#!/bin/zsh
# Builds the public repository locally from the committed main: the tree without the model
# weights (users run tools/fetch_models.sh) or internal working notes, as a fresh git repo
# with one commit. Nothing is pushed; review it, then add a remote and push yourself.
# Usage: tools/make_public_tree.sh <out-dir>
set -euo pipefail
cd "$(dirname "$0")/.."
out=${1:?usage: tools/make_public_tree.sh <out-dir>}
[[ ! -e $out ]] || { print -u2 "$out already exists"; exit 1; }
[[ -z $(git status --porcelain) ]] || { print -u2 "commit or stash your changes first"; exit 1; }
[[ -f tools/models.lock ]] || print -u2 "note: no tools/models.lock yet (run tools/package_models.sh before the release)"

mkdir -p "$out"
git archive --format=tar HEAD | tar -x -C "$out"
rm -rf "${out:?}/third_party/models" "$out/docs/LOOP.md" "$out/docs/RESUME.md"
# Compiled Python records the folder it was built in: never export it, even if it was committed.
find "$out" \( -name __pycache__ -o -name '*.py[co]' \) -prune -exec rm -rf {} +
mkdir -p "$out/third_party/models"
print "Model weights go here: run tools/fetch_models.sh (see tools/models.lock)." > "$out/third_party/models/README.md"
print -- "\n# Model weights (tools/fetch_models.sh)\nthird_party/models/*\n!third_party/models/README.md" >> "$out/.gitignore"

# Checks: no Git LFS pointers, no weights, nothing from this machine.
if grep -rIl --exclude-dir=.git '^version https://git-lfs\.github\.com/spec/' "$out" | grep -q .; then print -u2 "LFS pointers left"; exit 1; fi
big=$(find "$out" -type f -size +10M -not -path "*/.git/*")
[[ -z $big ]] || { print -u2 "large files left:\n$big"; exit 1; }
# Home folders, anyone's, in any file: -a searches binary files as text, and symlink targets count.
# The exceptions are upstream's own text in vendored files, matched by file and path exactly
# (spelled with $u because this script is exported and searched too).
u=/Users
upstream_homes=(
  third_party/mlx-swift-lm/Tests/MLXLMTests/ToolTests.swift:$u/alessiopollero
  third_party/mlx-swift/tools/integration-coverage-report.md:$u/dkoski
)
home_re='/(Users|home)/[A-Za-z0-9._-]+'
search() { LC_ALL=C grep -raH "$@" || (( $? == 1 )) || { print -u2 "home folder search failed"; return 1; }; }   # 1: no match
hits=$(cd "$out"; search -oE "$home_re" *(D) && search -oF -- "$HOME" *(D))
for link in "$out"/**/*(ND@); do
  target=$(readlink "$link")
  if [[ $target == *"$HOME"* || $target =~ $home_re ]]; then hits+=$'\n'"${link#$out/}:$target"; fi
done
found=(${(fu)hits}); found=(${found:|upstream_homes})
(( ! ${#found} )) || { print -u2 -l "home folder paths left:" $found; exit 1; }

git -C "$out" init -q -b main
git -C "$out" add -A
git -C "$out" commit -q -m "NPCVoice $(awk -F'"' '/MARKETING_VERSION/ {print $2; exit}' project.yml)"
print "public tree: $out ($(du -sh "$out" | cut -f1), $(git -C "$out" ls-files | wc -l | tr -d ' ') files, 1 commit, no remote)"
