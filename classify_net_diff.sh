#!/usr/bin/env bash

# Compares the net change of two pull request versions: the diff from each
# version's merge base to its head. Prints "unchanged" when both diffs are
# identical and "changed" otherwise.
#
# Unlike `git range-diff`, this sees through merge commits, so a branch that
# merges its base (or is restacked after a squash-merged parent) keeps its
# approvals when the code it proposes is the same.

set -euo pipefail

repo_dir=${1:?repository directory is required}
previous_merge_base=${2:?previous merge base is required}
previous_head=${3:?previous head is required}
current_merge_base=${4:?current merge base is required}
current_head=${5:?current head is required}

# --verbatim keeps whitespace significant; line numbers and blob IDs are still
# ignored, so the same change against a moved base compares equal. --binary
# includes binary contents, and external diff and textconv drivers are disabled
# so repository attributes cannot alter the comparison.
net_patch_id() {
  local output
  output=$(
    git -C "$repo_dir" diff \
      --no-color \
      --no-ext-diff \
      --no-textconv \
      --binary \
      --full-index \
      "$1" "$2" |
      git -C "$repo_dir" patch-id --verbatim
  ) || return 1
  printf '%s\n' "${output%% *}"
}

previous_id=$(net_patch_id "$previous_merge_base" "$previous_head")
current_id=$(net_patch_id "$current_merge_base" "$current_head")

if [[ "$previous_id" == "$current_id" ]]; then
  echo "unchanged"
else
  echo "changed"
fi
