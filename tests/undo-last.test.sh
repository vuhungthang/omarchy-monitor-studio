#!/bin/bash

set -euo pipefail

test_root=$(mktemp -d)
trap 'rm -rf "$test_root"' EXIT

mkdir -p "$test_root/bin" "$test_root/runtime" "$test_root/state" "$test_root/sysfs"
chmod 700 "$test_root/runtime"
source "$(dirname "$0")/lib/fake-hyprctl.sh"
install_fake_hyprctl "$test_root/bin"

script="$(dirname "$0")/../apply-layout.sh"
monitors_json='[{"id":0,"name":"DP-1","make":"Test","model":"T1","serial":"SN1","width":1920,"height":1080,"refreshRate":60,"x":0,"y":0,"scale":1,"transform":0,"focused":true,"disabled":false,"mirrorOf":"none","availableModes":["1920x1080@60Hz"]},{"id":1,"name":"eDP-1","make":"Test","model":"T2","serial":"SN2","width":1920,"height":1080,"refreshRate":60,"x":1920,"y":0,"scale":1,"transform":0,"focused":false,"disabled":false,"mirrorOf":"none","availableModes":["1920x1080@60Hz"]}]'
printf '%s' "$monitors_json" >"$test_root/monitors.json"
printf '[]\n' >"$test_root/workspaces.json"
printf '[]\n' >"$test_root/workspacerules.json"

previous='[{"name":"DP-1","x":0,"y":0,"width":1920,"height":1080,"refreshRate":60,"scale":1,"transform":0},{"name":"eDP-1","x":1920,"y":0,"width":1920,"height":1080,"refreshRate":60,"scale":1,"transform":0}]'
proposed='[{"name":"DP-1","x":0,"y":100,"width":1920,"height":1080,"refreshRate":60,"scale":1,"transform":0},{"name":"eDP-1","x":1920,"y":100,"width":1920,"height":1080,"refreshRate":60,"scale":1,"transform":0}]'

run_layout() {
  PATH="$test_root/bin:$PATH" \
  XDG_RUNTIME_DIR="$test_root/runtime" \
  XDG_STATE_HOME="$test_root/state" \
  HYPRCTL_LOG="$test_root/hyprctl.log" \
  HYPRCTL_MONITORS="$test_root/monitors.json" \
  HYPRCTL_WORKSPACES="$test_root/workspaces.json" \
  HYPRCTL_WORKSPACERULES="$test_root/workspacerules.json" \
  MONITOR_SYSFS_ROOT="$test_root/sysfs" \
  LAYOUT_WATCHDOG_DISABLED=1 \
  LAYOUT_SETTLE_ATTEMPTS=3 \
    bash "$script" "$@"
}

# The first Keep records exactly one recovery entry for the previous layout.
run_layout preview undo-source "$proposed" "$previous" '{}'
run_layout keep undo-source
status=$(run_layout undo-status)
jq -e '.available == true and (.label | length > 0)' <<<"$status" >/dev/null
test -f "$test_root/state/omarchy/monitor-studio/undo.json"

# Undo previews the old topology through the normal transaction. Revert leaves
# the recovery entry available, and a second Undo can still be used.
result=$(run_layout undo-last DP-1 1 '{}')
jq -e '.status == "preview" and (.transactionId | startswith("undo-"))' <<<"$result" >/dev/null
undo_id=$(jq -r '.transactionId' <<<"$result")
jq -e --argjson previous "$previous" \
  'map({name: .name, x: .x, y: .y, width, height, refreshRate, scale, transform}) == $previous' \
  "$test_root/runtime/omarchy-monitor-studio/$undo_id/proposed.json" >/dev/null
run_layout revert "$undo_id"
jq -e '.available == true' <<<"$(run_layout undo-status)" >/dev/null
jq -e 'map(select(.name == "DP-1"))[0].y == 100' "$test_root/monitors.json" >/dev/null

# Keeping the Undo consumes the entry and restores the previous geometry.
result=$(run_layout undo-last DP-1 1 '{}')
undo_id=$(jq -r '.transactionId' <<<"$result")
run_layout keep "$undo_id"
jq -e 'map(select(.name == "DP-1"))[0].y == 0' "$test_root/monitors.json" >/dev/null
jq -e '.available == false' <<<"$(run_layout undo-status)" >/dev/null
test ! -e "$test_root/state/omarchy/monitor-studio/undo.json"

# A live topology change outside this history makes the entry stale instead of
# offering an Undo that would overwrite unrelated work.
run_layout preview undo-new "$proposed" "$previous" '{}'
run_layout keep undo-new
printf '%s' "$(jq -c 'map(if .name == "DP-1" then .y = 240 else . end)' "$test_root/monitors.json")" \
  >"$test_root/monitors.json"
stale=$(run_layout undo-status)
jq -e '.available == false and (.reason | test("changed"))' <<<"$stale" >/dev/null
printf '%s' "$monitors_json" >"$test_root/monitors.json"

# Revert and watchdog outcomes are recorded in the bounded runtime journal.
events=$(run_layout events)
jq -e 'type == "array" and any(.[]; .type == "preview" and .code == "kept")
  and any(.[]; .type == "preview" and .code == "reverted")' <<<"$events" >/dev/null
jq -e 'length <= 60' <<<"$events" >/dev/null

# Workspace-only saves are undoable even though the monitor topology is stable.
printf '%s' "$(jq -c 'map(if .y == 100 then .y = 0 else . end)' "$test_root/monitors.json")" \
  >"$test_root/monitors.json"
printf '[{"workspaceString":"9","monitor":"eDP-1"}]\n' >"$test_root/workspacerules.json"
run_layout save-workspaces "$previous" '{"9":"DP-1"}' DP-1
status=$(run_layout undo-status)
jq -e '.available == true' <<<"$status" >/dev/null
result=$(run_layout undo-last DP-1 1 '{"9":"DP-1"}')
undo_id=$(jq -r '.transactionId' <<<"$result")
run_layout keep "$undo_id"
jq -e 'map(select(.workspaceString == "9"))[0].monitor == "eDP-1"' \
  "$test_root/workspacerules.json" >/dev/null
jq -e '.available == false' <<<"$(run_layout undo-status)" >/dev/null

# Undoing a profile switch restores the previous reconnect preference and does
# not rewrite the profile that was briefly active.
snapshot=$(MONITOR_SYSFS_ROOT="$test_root/sysfs" bash -c \
  'source "'"$(dirname "$0")"'/../monitor-snapshot-lib.sh"; monitor_snapshot "$1"' _ "$monitors_json")
identities=$(node "$(dirname "$0")/../ProfileMatcher.js" identities "$snapshot")
alpha='[{"name":"DP-1","x":0,"y":0,"width":1920,"height":1080,"refreshRate":60,"scale":1,"transform":0},{"name":"eDP-1","x":1920,"y":0,"width":1920,"height":1080,"refreshRate":60,"scale":1,"transform":0}]'
beta='[{"name":"DP-1","x":0,"y":100,"width":1920,"height":1080,"refreshRate":60,"scale":1,"transform":0},{"name":"eDP-1","x":1920,"y":100,"width":1920,"height":1080,"refreshRate":60,"scale":1,"transform":0}]'
jq -cn --argjson alpha "$alpha" --argjson beta "$beta" --argjson ids "$identities" '
  {schemaVersion: 2, activeProfileId: "alpha",
   profiles: [
     {id: "alpha", name: "Alpha", connectedSet: ["DP-1", "eDP-1"],
      topology: {monitors: $alpha, workspaces: {}, anchor: "DP-1", variants: {}},
      matchPolicy: {identities: $ids},
      createdAt: "2026-01-01T00:00:00Z", updatedAt: "2026-01-01T00:00:00Z"},
     {id: "beta", name: "Beta", connectedSet: ["DP-1", "eDP-1"],
      topology: {monitors: $beta, workspaces: {}, anchor: "DP-1", variants: {}},
      matchPolicy: {identities: $ids},
      createdAt: "2026-01-01T00:00:00Z", updatedAt: "2026-01-01T00:00:00Z"}
   ]}
' >"$test_root/state/omarchy/monitor-studio/profiles.json"
printf '%s' "$monitors_json" >"$test_root/monitors.json"
result=$(run_layout profile-preview beta DP-1 1 '{}')
run_layout keep "$(jq -r .transactionId <<<"$result")" update-profile beta
jq -e '.activeProfileId == "beta"' "$test_root/state/omarchy/monitor-studio/profiles.json" >/dev/null
undo=$(run_layout undo-last DP-1 1 '{}')
run_layout keep "$(jq -r .transactionId <<<"$undo")"
jq -e '.activeProfileId == "alpha"
  and (.profiles[] | select(.id == "beta") | .topology.monitors[]
    | select(.name == "DP-1") | .y == 100)' \
  "$test_root/state/omarchy/monitor-studio/profiles.json" >/dev/null
jq -e 'map(select(.name == "DP-1"))[0].y == 0' "$test_root/monitors.json" >/dev/null
jq -e '.available == false' <<<"$(run_layout undo-status)" >/dev/null

echo "undo last layout tests passed"
