#!/bin/bash

set -euo pipefail

test_root=$(mktemp -d)
trap 'rm -rf "$test_root"' EXIT

mkdir -p "$test_root/bin" "$test_root/config/hypr" "$test_root/runtime" \
  "$test_root/state" "$test_root/empty-sysfs"
chmod 700 "$test_root/runtime"
source "$(dirname "$0")/lib/fake-hyprctl.sh"
source "$(dirname "$0")/../monitor-snapshot-lib.sh"
install_fake_hyprctl "$test_root/bin"

monitors_json='[{"id":0,"name":"DP-1","make":"Test","model":"T1","serial":"SN1","width":1920,"height":1080,"refreshRate":59.95,"x":0,"y":0,"scale":1,"transform":0,"focused":true,"disabled":false,"mirrorOf":"none","availableModes":["1920x1080@59.95Hz","2560x1440@59.95Hz"]},{"id":1,"name":"eDP-1","make":"Test","model":"T2","serial":"SN2","width":2880,"height":1800,"refreshRate":60,"x":1920,"y":0,"scale":2,"transform":0,"focused":false,"disabled":false,"mirrorOf":"none","availableModes":["2880x1800@60.00Hz"]}]'

script="$(dirname "$0")/../apply-layout.sh"
state_root="$test_root/state/omarchy/monitor-studio"
mkdir -p "$state_root"

saved_monitors='[{"name":"DP-1","x":0,"y":120,"width":1920,"height":1080,"refreshRate":59.95,"scale":1,"transform":0},{"name":"eDP-1","x":1080,"y":0,"width":2880,"height":1800,"refreshRate":60,"scale":2,"transform":0}]'
saved_workspaces='{"1":"DP-1","4":"eDP-1"}'
saved_anchor="DP-1"
snapshot=$(MONITOR_SYSFS_ROOT="$test_root/empty-sysfs" monitor_snapshot "$monitors_json")
identities=$(node "$(dirname "$0")/../ProfileMatcher.js" identities "$snapshot")

jq -cn --argjson monitors "$saved_monitors" --argjson workspaces "$saved_workspaces" \
  --argjson identities "$identities" --arg anchor "$saved_anchor" '
  {
    schemaVersion: 2,
    activeProfileId: "other",
    profiles: [{
      id: "work",
      name: "Work",
      connectedSet: ["DP-1", "eDP-1"],
      topology: {monitors: $monitors, workspaces: $workspaces, anchor: $anchor, variants: {}},
      matchPolicy: {identities: $identities},
      createdAt: "2026-01-01T00:00:00Z",
      updatedAt: "2026-01-01T00:00:00Z"
    }]
  }
' >"$state_root/profiles.json"

run_layout() {
  PATH="$test_root/bin:$PATH" \
  XDG_CONFIG_HOME="$test_root/config" \
  XDG_RUNTIME_DIR="$test_root/runtime" \
  XDG_STATE_HOME="$test_root/state" \
  HYPRCTL_LOG="$test_root/hyprctl.log" \
  HYPRCTL_MONITORS="$test_root/monitors.json" \
  MONITOR_SYSFS_ROOT="$test_root/empty-sysfs" \
  LAYOUT_WATCHDOG_DISABLED=1 \
  LAYOUT_SETTLE_ATTEMPTS=4 \
    bash "$script" "$@"
}

printf '%s' "$monitors_json" >"$test_root/monitors.json"
runtime="$test_root/runtime/omarchy-monitor-studio"

# The panel payload carries each profile's own compatibility result and saved
# topology so it can build the change summary without another backend call.
view=$(run_layout profiles)
jq -e '.profiles[] | select(.id == "work")
  | .previewStatus.status == "exact"
    and .previewStatus.legacyConnectorOnly == false
    and (.topology.monitors | length) == 2' <<<"$view" >/dev/null

# A saved profile previews through the normal transaction and records which
# profile the Keep action should update.
result=$(run_layout profile-preview work DP-1 1 '{}')
jq -e '.status == "preview" and (.transactionId | startswith("profile-"))' <<<"$result" >/dev/null
transaction_id=$(jq -r '.transactionId' <<<"$result")
test -f "$runtime/$transaction_id/proposed.json"
test "$(cat "$runtime/$transaction_id/profile-id")" = work
jq -e '.scope == "topology" and .originScreen == "DP-1" and .originWorkspace == 1
  and .profileId == "work"' <<<"$(run_layout pending)" >/dev/null
grep -F -- 'position = "0x120"' "$test_root/hyprctl.log" >/dev/null

# Keep updates the selected profile instead of guessing from the live set.
run_layout keep "$transaction_id" update-profile work
jq -e '.activeProfileId == "work"
  and (.profiles[] | select(.id == "work")
    | .topology.monitors[] | select(.name == "DP-1")
    | .y == 120)' "$state_root/profiles.json" >/dev/null

# The transaction is gone; previewing the same layout again is a no-op and
# records the preference without mutating the compositor.
eval_count=$(grep -c '^eval ' "$test_root/hyprctl.log")
noop=$(run_layout profile-preview work DP-1 1 "$saved_workspaces")
jq -e '.status == "noop"' <<<"$noop" >/dev/null
test "$(grep -c '^eval ' "$test_root/hyprctl.log")" = "$eval_count"
jq -e '.activeProfileId == "work"' "$state_root/profiles.json" >/dev/null

# A profile for a different connected set is refused.
jq -c '.profiles[0].connectedSet = ["DP-1"] | .profiles[0].matchPolicy.identities |= [.[] | select(.name == "DP-1")]' \
  "$state_root/profiles.json" >"$test_root/other.json"
mv "$test_root/other.json" "$state_root/profiles.json"
if run_layout profile-preview work DP-1 1 "$saved_workspaces"; then
  echo "profile preview accepted a non-exact connected set" >&2
  exit 1
fi

# Connector-only legacy profiles need fresh identity evidence before preview.
jq -c '.profiles[0].connectedSet = ["DP-1", "eDP-1"] | .profiles[0].matchPolicy = {}' \
  "$state_root/profiles.json" >"$test_root/legacy.json"
mv "$test_root/legacy.json" "$state_root/profiles.json"
set +e
legacy_error=$(run_layout profile-preview work DP-1 1 "$saved_workspaces" 2>&1)
legacy_status=$?
set -e
test "$legacy_status" -ne 0
grep -F "predates display identity tracking" <<<"$legacy_error" >/dev/null

echo "profile preview tests passed"
