#!/bin/bash

set -euo pipefail

test_root=$(mktemp -d)
trap 'rm -rf "$test_root"' EXIT

mkdir -p "$test_root/runtime" "$test_root/state"
chmod 700 "$test_root/runtime"
script="$(dirname "$0")/../apply-layout.sh"

run_layout() {
  XDG_RUNTIME_DIR="$test_root/runtime" \
  XDG_STATE_HOME="$test_root/state" \
  EVENT_JOURNAL_LIMIT=3 \
    bash "$script" "$@"
}

run_layout event displays changed "Connected set changed"
run_layout event profile not-exact "Profile preview refused"
run_layout event preview kept "Confirmed display change"
run_layout event preview reverted "Preview reverted"
run_layout event lid rule-applied "Lid rule selected a profile"

events=$(run_layout events)
jq -e 'length == 3
  and all(.[]; (.at | test("^[0-9]{4}-[0-9]{2}-[0-9]{2}T")))
  and .[0].code == "kept" and .[2].code == "rule-applied"' <<<"$events" >/dev/null

# Unexpected types/codes are discarded or neutralized instead of becoming a
# free-form log injection channel.
run_layout event hostile "bad code!" "/home/private"
events=$(run_layout events)
jq -e 'length == 3 and all(.[]; .type != "hostile")' <<<"$events" >/dev/null

# A corrupt journal degrades to an empty list and is replaced on the next
# append rather than breaking state collection.
journal="$test_root/runtime/omarchy-monitor-studio/events.json"
printf '{not json\n' >"$journal"
test "$(run_layout events)" = "[]"
run_layout event displays changed "Recovered"
jq -e 'length == 1 and .[0].code == "changed"' <<<"$(run_layout events)" >/dev/null

echo "event journal tests passed"
