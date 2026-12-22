# Sourced by the packaging scripts, from the repository root: the license files every release
# artifact must carry, and checks that fail when a finished artifact lacks one or has an old copy.
# The callers set -euo pipefail.
legal_files=(LICENSE NOTICE THIRD_PARTY_NOTICES.md)

copy_legal() { cp "${legal_files[@]}" "$1/"; }   # <folder>

check_legal_dir() {   # <folder> [name for messages]
  local f
  for f in "${legal_files[@]}"; do
    cmp -s "$f" "$1/$f" || { print -u2 "${2:-$1}: $f is missing or differs from the repository's"; return 1; }
  done
}

check_legal_zip() {   # <zip> [folder inside it]
  local f
  for f in "${legal_files[@]}"; do
    unzip -p "$1" "${2:+$2/}$f" 2>/dev/null | cmp -s "$f" - ||
      { print -u2 "$1: ${2:+$2/}$f is missing or differs from the repository's"; return 1; }
  done
}

check_legal_dmg() {   # <dmg> <folder inside it>...
  local mount folder failed=0
  mount=$(mktemp -d)
  hdiutil attach -quiet -readonly -nobrowse -noautoopen -mountpoint "$mount" "$1" || return 1
  for folder in "${@:2}"; do check_legal_dir "$mount/$folder" "$1: $folder" || failed=1; done
  hdiutil detach -quiet "$mount" || hdiutil detach -quiet -force "$mount"
  rmdir "$mount"
  return $failed
}
