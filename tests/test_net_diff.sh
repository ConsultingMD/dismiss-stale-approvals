#!/usr/bin/env bash

set -euo pipefail

repo_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
# shellcheck source=tests/lib/assertions.sh
source "$repo_root/tests/lib/assertions.sh"

work_dir=$(mktemp -d "${TMPDIR:-/tmp}/dismiss-stale-approvals-net-diff-tests.XXXXXX")
trap 'rm -rf "$work_dir"' EXIT
repo="$work_dir/repo"

export GIT_AUTHOR_NAME=test GIT_AUTHOR_EMAIL=test@example.com
export GIT_COMMITTER_NAME=test GIT_COMMITTER_EMAIL=test@example.com
export GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null

g() {
  git -C "$repo" "$@"
}

commit_file() {
  local path=$1
  local contents=$2
  local message=$3
  printf '%s' "$contents" > "$repo/$path"
  g add "$path"
  g commit -q -m "$message"
}

# Classifies the current HEAD against the approved version, the way action.yml
# computes each version's range from the base and head SHAs.
classify_against_approved() {
  local base=$1
  local previous_merge_base current_merge_base
  previous_merge_base=$(g merge-base "$approved_base" "$approved_head")
  current_merge_base=$(g merge-base "$base" HEAD)
  "$repo_root/classify_net_diff.sh" \
    "$repo" \
    "$previous_merge_base" \
    "$approved_head" \
    "$current_merge_base" \
    "$(g rev-parse HEAD)"
}

# A three-level stack: main <- parent <- child.
git init -q -b main "$repo"
commit_file shared.txt $'one\ntwo\nthree\n' "Initial commit"
g switch -q -c parent
commit_file parent.txt $'parent\n' "Parent change"
g switch -q -c child
commit_file child.txt $'child\n' "Child change"
printf 'binary\0one' > "$repo/data.bin"
g add data.bin
g commit -q -m "Child binary"

approved_base=$(g rev-parse parent)
approved_head=$(g rev-parse child)

assert_equals \
  "unchanged" \
  "$(classify_against_approved parent)" \
  "the approved version should equal itself"

# The parent is squash-merged into main alongside unrelated work, then the
# child merges main. The child's net change is the same.
g switch -q main
commit_file unrelated.txt $'unrelated\n' "Unrelated main change"
g merge -q --squash parent >/dev/null 2>&1
g commit -q -m "Parent change (squashed)"
g switch -q child
g merge -q --no-edit main

assert_equals \
  "unchanged" \
  "$(classify_against_approved main)" \
  "merging a base that squash-merged the parent should be unchanged"
assert_equals \
  "unchanged" \
  "$("$repo_root/classify_pr_change.sh" /dev/null true true unchanged)" \
  "an unchanged net diff should keep approvals despite merge commits"
assert_equals \
  "changed" \
  "$("$repo_root/classify_pr_change.sh" /dev/null true true changed)" \
  "a changed net diff should still fail closed for merge commits"

merged_child=$(g rev-parse HEAD)

# A merge whose resolution edits the pull request's code.
g reset -q --hard "$approved_head"
g merge -q --no-commit main >/dev/null 2>&1
printf 'child edited during merge\n' > "$repo/child.txt"
g add child.txt
g commit -q --no-edit
assert_equals \
  "changed" \
  "$(classify_against_approved main)" \
  "code edited inside a merge commit should be changed"

# A rebase onto the updated main with the same net change.
g reset -q --hard "$approved_head"
g rebase -q --onto main parent
assert_equals \
  "unchanged" \
  "$(classify_against_approved main)" \
  "rebasing the same change onto a newer base should be unchanged"

# Changes that git patch-id would ignore without --verbatim or --binary.
g reset -q --hard "$merged_child"
commit_file child.txt $'child \n' "Whitespace-only change"
assert_equals \
  "changed" \
  "$(classify_against_approved main)" \
  "whitespace-only changes should be changed"

g reset -q --hard "$merged_child"
chmod +x "$repo/child.txt"
g add child.txt
g commit -q -m "Mode-only change"
assert_equals \
  "changed" \
  "$(classify_against_approved main)" \
  "file mode changes should be changed"

g reset -q --hard "$merged_child"
printf 'binary\0two' > "$repo/data.bin"
g add data.bin
g commit -q -m "Binary change"
assert_equals \
  "changed" \
  "$(classify_against_approved main)" \
  "binary content changes should be changed"

g reset -q --hard "$merged_child"
g mv child.txt renamed.txt
g commit -q -m "Rename"
assert_equals \
  "changed" \
  "$(classify_against_approved main)" \
  "renames should be changed"

if "$repo_root/classify_net_diff.sh" "$repo" "$approved_base" "$approved_head" \
  0000000000000000000000000000000000000000 HEAD >/dev/null 2>&1; then
  fail "an unknown commit should fail closed"
fi

if "$repo_root/classify_pr_change.sh" /dev/null false false maybe >/dev/null 2>&1; then
  fail "an invalid net diff classification should fail closed"
fi

echo "Net diff tests passed."
