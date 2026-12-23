#!/bin/bash

set -euo pipefail

test_root=$(mktemp -d)
trap 'rm -rf "$test_root"' EXIT

mkdir -p "$test_root/bin" "$test_root/runtime" "$test_root/state" "$test_root/sysfs"
chmod 700 "$test_root/runtime"
source "$(dirname "$0")/lib/fake-hyprctl.sh"
install_fake_hyprctl "$test_root/bin"

script="$(dirname "$0")/../apply-layout.sh"
monitors_json='[{"id":0,"name":"DP-1","make":"Test","model":"T1","serial":"SN1","width":1920,"height":1080,"refreshRate":60,"x":0,"y":0,"scale":1,"transform":0,"vrr":0,"focused":true,"disabled":false,"mirrorOf":"none","availableModes":["1920x1080@60Hz"]},{"id":1,"name":"eDP-1","make":"Test","model":"T2","serial":"SN2","width":1920,"height":1080,"refreshRate":60,"x":1920,"y":0,"scale":1,"transform":0,"vrr":0,"focused":false,"disabled":false,"mirrorOf":"none","availableModes":["1920x1080@60Hz"]}]'
printf '%s' "$monitors_json" >"$test_root/monitors.json"
state_root="$test_root/state/omarchy/monitor-studio"
mkdir -p "$state_root"
printf 'closed\n' >"$test_root/lid"

run_layout() {
  PATH="$test_root/bin:$PATH" \
  XDG_RUNTIME_DIR="$test_root/runtime" \
  XDG_STATE_HOME="$test_root/state" \
  HYPRCTL_LOG="$test_root/hyprctl.log" \
  HYPRCTL_MONITORS="$test_root/monitors.json" \
  MONITOR_SYSFS_ROOT="$test_root/sysfs" \
  LID_STATE_FILE="$test_root/lid" \
  LAYOUT_WATCHDOG_DISABLED=1 \
  LAYOUT_SETTLE_ATTEMPTS=3 \
    bash "$script" "$@"
}

snapshot=$(MONITOR_SYSFS_ROOT="$test_root/sysfs" bash -c \
  'source "'"$(dirname "$0")"'/../monitor-snapshot-lib.sh"; monitor_snapshot "$1"' _ "$monitors_json")
identities=$(node "$(dirname "$0")/../ProfileMatcher.js" identities "$snapshot")
generation=$(jq -r .hardwareGeneration <<<"$snapshot")

desk='[{"name":"DP-1","x":0,"y":0,"width":1920,"height":1080,"refreshRate":60,"scale":1,"transform":0},{"name":"eDP-1","x":1920,"y":0,"width":1920,"height":1080,"refreshRate":60,"scale":1,"transform":0}]'
clamshell='[{"name":"DP-1","x":0,"y":0,"width":1920,"height":1080,"refreshRate":60,"scale":1,"transform":0},{"name":"eDP-1","enabled":false,"x":1920,"y":0,"width":1920,"height":1080,"refreshRate":60,"scale":1,"transform":0}]'

jq -cn --argjson desk "$desk" --argjson clamshell "$clamshell" \
  --argjson identities "$identities" '
  {
    schemaVersion: 2,
    activeProfileId: "desk",
    profiles: [
      {id: "desk", name: "Desk", connectedSet: ["DP-1", "eDP-1"],
       topology: {monitors: $desk, workspaces: {}, anchor: "DP-1", variants: {}},
       matchPolicy: {identities: $identities},
       createdAt: "2026-01-01T00:00:00Z", updatedAt: "2026-01-01T00:00:00Z"},
      {id: "clamshell", name: "Clamshell", connectedSet: ["DP-1", "eDP-1"],
       topology: {monitors: $clamshell, workspaces: {}, anchor: "DP-1", variants: {}},
       matchPolicy: {identities: $identities},
       createdAt: "2026-01-01T00:00:00Z", updatedAt: "2026-01-01T00:00:00Z"}
    ]
  }
' >"$state_root/profiles.json"

# Lid rules are bound to the connected set that existed when they were saved.
run_layout lid-rules-set desk clamshell
jq -e '.enabled == true and .openProfileId == "desk"
  and .closedProfileId == "clamshell"
  and (.connectedSet == ["DP-1", "eDP-1"])' "$state_root/lid-rules.json" >/dev/null
lid_view=$(run_layout lid-rules)
jq -e '.lidState == "closed" and .rules.enabled == true' <<<"$lid_view" >/dev/null

# A closed-lid event chooses the clamshell profile even though another profile
# is active. An exact match applies directly and can be undone.
: >"$test_root/hyprctl.log"
run_layout auto-restore "$generation" allow closed
grep -F -- 'eval hl.monitor({ output = "eDP-1", disabled = true })' "$test_root/hyprctl.log" >/dev/null
pending=$(run_layout pending)
test "$pending" = '{}'
applied="$test_root/runtime/omarchy-monitor-studio/auto-applied.json"
jq -e '.id | startswith("auto-")' "$applied" >/dev/null
jq -e '.activeProfileId == "clamshell"' "$state_root/profiles.json" >/dev/null
jq -e 'map(select(.name == "eDP-1"))[0].disabled == true' "$test_root/monitors.json" >/dev/null

# The lid-specific generation fence applies a rule only once per lid state.
run_layout restore-undo "$(jq -r .id "$applied")"
eval_count=$(grep -c '^eval hl.monitor' "$test_root/hyprctl.log")
run_layout auto-restore "$generation" allow closed
test "$(grep -c '^eval hl.monitor' "$test_root/hyprctl.log")" -eq "$eval_count"

# A closed-lid rule with no enabled external output is refused.
rm -f "$test_root/runtime/omarchy-monitor-studio/auto-generation"
jq -c '.profiles |= map(.topology.monitors = [{"name":"eDP-1","x":0,"y":0,"width":1920,"height":1080,"refreshRate":60,"scale":1,"transform":0}])' \
  "$state_root/profiles.json" >"$test_root/closed-internal.json"
mv "$test_root/closed-internal.json" "$state_root/profiles.json"
: >"$test_root/hyprctl.log"
run_layout auto-restore "$generation" allow closed
! grep -F -- 'eval hl.monitor' "$test_root/hyprctl.log"

# VRR is optional per display. It is validated, applied, and restored by the
# same preview/revert transaction as other per-output settings.
vrr_previous='[{"name":"DP-1","x":0,"y":0,"width":1920,"height":1080,"refreshRate":60,"scale":1,"transform":0,"vrr":0},{"name":"eDP-1","x":1920,"y":0,"width":1920,"height":1080,"refreshRate":60,"scale":1,"transform":0}]'
vrr_proposed='[{"name":"DP-1","x":0,"y":0,"width":1920,"height":1080,"refreshRate":60,"scale":1,"transform":0,"vrr":2},{"name":"eDP-1","x":1920,"y":0,"width":1920,"height":1080,"refreshRate":60,"scale":1,"transform":0}]'
printf '%s' "$monitors_json" >"$test_root/monitors.json"
: >"$test_root/hyprctl.log"
run_layout preview vrr-preview "$vrr_proposed" "$vrr_previous" '{}'
grep -F 'vrr = 2' "$test_root/hyprctl.log" >/dev/null
run_layout revert vrr-preview
grep -F 'vrr = 0' "$test_root/hyprctl.log" >/dev/null

if run_layout preview vrr-invalid \
  '[{"name":"DP-1","x":0,"y":0,"width":1920,"height":1080,"refreshRate":60,"scale":1,"transform":0,"vrr":9}]' \
  "$vrr_previous" '{}' 2>/dev/null; then
  echo "invalid VRR value was accepted" >&2
  exit 1
fi

# A profile whose only difference is the VRR policy is not treated as a no-op,
# and Undo carries the prior policy back through Revert.
desk_vrr0='[{"name":"DP-1","x":0,"y":0,"width":1920,"height":1080,"refreshRate":60,"scale":1,"transform":0,"vrr":0},{"name":"eDP-1","x":1920,"y":0,"width":1920,"height":1080,"refreshRate":60,"scale":1,"transform":0}]'
desk_vrr2='[{"name":"DP-1","x":0,"y":0,"width":1920,"height":1080,"refreshRate":60,"scale":1,"transform":0,"vrr":2},{"name":"eDP-1","x":1920,"y":0,"width":1920,"height":1080,"refreshRate":60,"scale":1,"transform":0}]'
jq -cn --argjson a "$desk_vrr0" --argjson b "$desk_vrr2" --argjson ids "$identities" '
  {schemaVersion: 2, activeProfileId: "desk",
   profiles: [
     {id: "desk", name: "Desk", connectedSet: ["DP-1", "eDP-1"],
      topology: {monitors: $a, workspaces: {}, anchor: "DP-1", variants: {}},
      matchPolicy: {identities: $ids},
      createdAt: "2026-01-01T00:00:00Z", updatedAt: "2026-01-01T00:00:00Z"},
     {id: "vrr", name: "VRR", connectedSet: ["DP-1", "eDP-1"],
      topology: {monitors: $b, workspaces: {}, anchor: "DP-1", variants: {}},
      matchPolicy: {identities: $ids},
      createdAt: "2026-01-01T00:00:00Z", updatedAt: "2026-01-01T00:00:00Z"}
   ]}
' >"$state_root/profiles.json"
printf '%s' "$monitors_json" >"$test_root/monitors.json"
: >"$test_root/hyprctl.log"
result=$(run_layout profile-preview vrr DP-1 1 '{}')
jq -e '.status == "preview"' <<<"$result" >/dev/null
grep -F 'vrr = 2' "$test_root/hyprctl.log" >/dev/null
run_layout keep "$(jq -r .transactionId <<<"$result")" update-profile vrr
jq -e '.activeProfileId == "vrr"
  and (.profiles[] | select(.id == "vrr") | .topology.monitors[]
    | select(.name == "DP-1") | .vrr == 2)' "$state_root/profiles.json" >/dev/null
jq -e '.available == true' <<<"$(run_layout undo-status)" >/dev/null
undo=$(run_layout undo-last DP-1 1 '{}')
jq -e '.status == "preview"' <<<"$undo" >/dev/null
: >"$test_root/hyprctl.log"
run_layout revert "$(jq -r .transactionId <<<"$undo")"
grep -F 'vrr = 2' "$test_root/hyprctl.log" >/dev/null

echo "lid and VRR tests passed"
