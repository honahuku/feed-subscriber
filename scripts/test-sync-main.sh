#!/bin/bash
#
# origin/mainの安全な自動pullと二重実行しない再デプロイ制御を検証する。
set -euo pipefail

repo_dir="$(git rev-parse --show-toplevel)"
sync_script="$repo_dir/scripts/sync-main.sh"
test_dir="$(mktemp -d)"
trap 'rm -rf -- "$test_dir"' EXIT

origin_dir="$test_dir/origin.git"
upstream_dir="$test_dir/upstream"
local_dir="$test_dir/local"
call_log="$test_dir/redeploy-calls"

git init --bare -b main "$origin_dir" >/dev/null
git clone --quiet "$origin_dir" "$upstream_dir"
git -C "$upstream_dir" config user.name "Test User"
git -C "$upstream_dir" config user.email "test@example.com"
git -C "$upstream_dir" config commit.gpgsign false

mkdir -p "$upstream_dir/scripts"
cp "$sync_script" "$upstream_dir/scripts/sync-main.sh"
cat >"$upstream_dir/scripts/redeploy-after-merge.sh" <<'EOF'
#!/bin/bash
set -euo pipefail
printf 'redeploy\n' >>"$CALL_LOG"
if [[ -n "${FEED_SUBSCRIBER_REDEPLOY_MARKER:-}" ]]; then
  printf 'started\n' >"$FEED_SUBSCRIBER_REDEPLOY_MARKER"
fi
if [[ "${FAKE_REDEPLOY_FAIL:-}" == "yes" ]]; then
  exit 1
fi
if [[ -n "${FEED_SUBSCRIBER_REDEPLOY_MARKER:-}" ]]; then
  printf 'done\n' >"$FEED_SUBSCRIBER_REDEPLOY_MARKER"
fi
EOF
chmod +x "$upstream_dir/scripts/sync-main.sh" "$upstream_dir/scripts/redeploy-after-merge.sh"
printf 'v1\n' >"$upstream_dir/config.yaml"

git -C "$upstream_dir" add scripts/sync-main.sh scripts/redeploy-after-merge.sh config.yaml
git -C "$upstream_dir" commit --quiet -m "initial"
git -C "$upstream_dir" push --quiet -u origin main

git clone --quiet "$origin_dir" "$local_dir"
git -C "$local_dir" config user.name "Test User"
git -C "$local_dir" config user.email "test@example.com"
git -C "$local_dir" config commit.gpgsign false

push_upstream_change() {
  local value="$1"
  printf '%s\n' "$value" >"$upstream_dir/config.yaml"
  git -C "$upstream_dir" add config.yaml
  git -C "$upstream_dir" commit --quiet -m "update $value"
  git -C "$upstream_dir" push --quiet origin main
}

count_calls() {
  if [[ ! -f "$call_log" ]]; then
    printf '0\n'
    return
  fi
  wc -l <"$call_log" | tr -d ' '
}

run_sync() {
  : >"$call_log"
  CALL_LOG="$call_log" \
    FAKE_REDEPLOY_FAIL="${1:-}" \
    "$local_dir/scripts/sync-main.sh"
}

# 1. 差分がないときは再デプロイしない
run_sync
if [[ "$(count_calls)" != "0" ]]; then
  echo "expected 0 redeploy calls when already up to date" >&2
  exit 1
fi

# 2. main以外のブランチではpullも再デプロイもしない
push_upstream_change v2
git -C "$local_dir" switch --quiet -c feature
run_sync
if [[ "$(count_calls)" != "0" ]]; then
  echo "expected 0 redeploy calls on feature branch" >&2
  exit 1
fi
git -C "$local_dir" switch --quiet main

# 3. trackedファイルに未コミット変更があるときはpullも再デプロイもしない
printf 'dirty\n' >"$local_dir/config.yaml"
run_sync
if [[ "$(count_calls)" != "0" ]]; then
  echo "expected 0 redeploy calls with uncommitted tracked changes" >&2
  exit 1
fi
if [[ "$(cat -- "$local_dir/config.yaml")" != "dirty" ]]; then
  echo "uncommitted tracked changes were unexpectedly modified" >&2
  exit 1
fi
git -C "$local_dir" checkout -- config.yaml

# 4. post-merge hook未導入時はfast-forward後にredeployを1回だけ呼ぶ
run_sync
if [[ "$(cat -- "$local_dir/config.yaml")" != "v2" ]]; then
  echo "expected config.yaml to update to v2" >&2
  exit 1
fi
if [[ "$(count_calls)" != "1" ]]; then
  echo "expected 1 redeploy call without post-merge hook, got $(count_calls)" >&2
  exit 1
fi

# 5. post-merge hook導入時はhook経由で1回だけ実行し二重実行しない
cat >"$local_dir/.git/hooks/post-merge" <<'EOF'
#!/bin/bash
set -euo pipefail
exec "$(git rev-parse --show-toplevel)/scripts/redeploy-after-merge.sh"
EOF
chmod +x "$local_dir/.git/hooks/post-merge"

push_upstream_change v3
run_sync
if [[ "$(cat -- "$local_dir/config.yaml")" != "v3" ]]; then
  echo "expected config.yaml to update to v3" >&2
  exit 1
fi
if [[ "$(count_calls)" != "1" ]]; then
  echo "expected 1 redeploy call with post-merge hook, got $(count_calls)" >&2
  exit 1
fi

# 6. post-merge hook内でredeployが失敗した場合は再実行せず非0終了する
push_upstream_change v4
if run_sync yes; then
  echo "expected non-zero exit when redeploy fails inside post-merge hook" >&2
  exit 1
fi
if [[ "$(count_calls)" != "1" ]]; then
  echo "expected 1 redeploy call on post-merge failure, got $(count_calls)" >&2
  exit 1
fi
rm -f -- "$local_dir/.git/hooks/post-merge"

# 7. ローカルmainが先行しているときはスキップし、分岐しているときはエラーで終了する
printf 'local-only\n' >"$local_dir/config.yaml"
git -C "$local_dir" add config.yaml
git -C "$local_dir" commit --quiet -m "local commit"
run_sync
if [[ "$(count_calls)" != "0" ]]; then
  echo "expected 0 redeploy calls when local main is ahead" >&2
  exit 1
fi

push_upstream_change v5
if run_sync; then
  echo "expected non-zero exit when local main has diverged" >&2
  exit 1
fi
if [[ "$(cat -- "$local_dir/config.yaml")" != "local-only" ]]; then
  echo "local diverged commit was unexpectedly overwritten" >&2
  exit 1
fi
