#!/bin/bash
#
# mainへのmerge後、登録済みサービスを再ビルドして再起動する。
set -euo pipefail

repo_dir="$(git rev-parse --show-toplevel)"
cd -- "$repo_dir"
expected_unit="$repo_dir/systemd/feed-subscriber.service"
marker="${FEED_SUBSCRIBER_REDEPLOY_MARKER:-}"

mark_state() {
  if [[ -n "$marker" ]]; then
    printf '%s\n' "$1" >"$marker"
  fi
}

if [[ "$(git branch --show-current)" != "main" ]]; then
  mark_state "done"
  exit 0
fi

unit_path="/etc/systemd/system/feed-subscriber.service"
if [[ "$(readlink -f "$unit_path")" != "$expected_unit" ]]; then
  mark_state "done"
  exit 0
fi

mark_state "started"

run_as_root=(sudo)
if [[ "$EUID" -eq 0 ]]; then
  run_as_root=()
fi

binary="$(mktemp)"
trap 'rm -f -- "$binary"' EXIT

go build -o "$binary" ./cmd/feed-subscriber
"${run_as_root[@]}" install -Dm755 "$binary" /usr/local/bin/feed-subscriber
"${run_as_root[@]}" systemctl daemon-reload
"${run_as_root[@]}" systemctl restart feed-subscriber.service
"${run_as_root[@]}" systemctl is-active --quiet feed-subscriber.service

mark_state "done"
