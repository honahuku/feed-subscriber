#!/bin/bash
#
# origin/mainを安全にfast-forwardで取り込み、更新があればサービスへ反映する。
set -euo pipefail

script_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
repo_dir="$(git -C "$script_dir/.." rev-parse --show-toplevel)"
cd -- "$repo_dir"

if [[ "$(git branch --show-current)" != "main" ]]; then
  echo "skip: current branch is not main" >&2
  exit 0
fi

git_dir="$(git rev-parse --git-dir)"
for state_path in \
  "$git_dir/MERGE_HEAD" \
  "$git_dir/REBASE_HEAD" \
  "$git_dir/CHERRY_PICK_HEAD" \
  "$git_dir/REVERT_HEAD" \
  "$git_dir/rebase-merge" \
  "$git_dir/rebase-apply"; do
  if [[ -e "$state_path" ]]; then
    echo "skip: git operation is in progress" >&2
    exit 0
  fi
done

if [[ -n "$(git status --porcelain --untracked-files=no)" ]]; then
  echo "skip: tracked files have uncommitted changes" >&2
  exit 0
fi

GIT_TERMINAL_PROMPT=0 git fetch --quiet origin main

local_head="$(git rev-parse HEAD)"
remote_head="$(git rev-parse origin/main)"

if [[ "$local_head" == "$remote_head" ]]; then
  exit 0
fi

if git merge-base --is-ancestor "$remote_head" "$local_head"; then
  echo "skip: local main is ahead of origin/main" >&2
  exit 0
fi

if ! git merge-base --is-ancestor "$local_head" "$remote_head"; then
  echo "error: local main has diverged from origin/main" >&2
  exit 1
fi

marker="$(mktemp)"
trap 'rm -f -- "$marker"' EXIT

# post-merge hookがredeploy-after-merge.shを実行したか判定し、
# 二重実行を防ぎつつhook未導入環境やhook内失敗を取りこぼさない。
FEED_SUBSCRIBER_REDEPLOY_MARKER="$marker" \
  git merge --ff-only --quiet origin/main

marker_state="$(cat -- "$marker")"
case "$marker_state" in
  done)
    exit 0
    ;;
  started)
    echo "error: redeploy failed during post-merge hook" >&2
    exit 1
    ;;
  "")
    "$repo_dir/scripts/redeploy-after-merge.sh"
    ;;
  *)
    echo "error: unexpected redeploy marker state: $marker_state" >&2
    exit 1
    ;;
esac
