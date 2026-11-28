#!/bin/bash

script_dir=$(cd "$(dirname "$0")" && pwd)
source "$script_dir/monitor-state-lib.sh"
source "$script_dir/monitor-snapshot-lib.sh"
source "$script_dir/profile-store-lib.sh"
state_root="${XDG_STATE_HOME:-$HOME/.local/state}/omarchy/monitor-studio"

monitors_json=$(hyprctl monitors all -j 2>/dev/null) || monitors_json='[]'
if ! jq -e 'type == "array"' <<<"$monitors_json" >/dev/null 2>&1; then
  monitors_json='[]'
fi
monitors_json=$(normalize_monitor_mirror_sources "$monitors_json") || monitors_json='[]'
focused_monitor=$(printf '%s\n' "$monitors_json" | jq -r '[.[] | select(.focused == true)][0].name // ""')
preferred_resolutions='{}'

while IFS= read -r monitor_name; do
  preferred_resolution=$(preferred_resolution_for "$monitor_name")
  [[ -n $preferred_resolution ]] || continue
  preferred_resolutions=$(jq -c --arg name "$monitor_name" --arg resolution "$preferred_resolution" \
    '. + {($name): $resolution}' <<<"$preferred_resolutions")
done < <(jq -r '.[].name' <<<"$monitors_json")

{ omarchy-brightness-display --monitor "$focused_monitor" 2>/dev/null; echo; } | head -n 1

printf '%s\n' "$monitors_json" | jq -r '
  def internal: test("^(eDP|LVDS|DSI)-");
  ([.[] | select(.name | internal)][0].name // ""),
  ([.[] | select((.name | internal) | not)][0].name // ""),
  ([.[] | select((.name | internal) and .disabled != true)][0].name // ""),
  ([.[] | select(.mirrorOf != "none") | if (.name | internal) then .mirrorOf else .name end][0] // "")
'

printf '%s\n' "$focused_monitor"
monitor_scaling=$(omarchy-hyprland-monitor-scaling 2>/dev/null || true)
printf '%s\n' "$monitor_scaling"

printf '%s\n' "$monitors_json" | jq -c --argjson preferred "$preferred_resolutions" '
  def transport:
    if test("^(eDP|LVDS|DSI)-") then "internal"
    elif test("^DP-") then "displayport"
    elif test("^HDMI-") then "hdmi"
    elif test("^VGA-") then "vga"
    else "unknown" end;
  [.[] | {
    name,
    transport:(.name | transport),
    enabled:(.disabled != true),
    focused:(.focused == true),
    width,
    height,
    refreshRate,
    scale,
    transform:(.transform // 0),
    mirrorOf:(if (.mirrorOf // "none") == "none" then null else .mirrorOf end),
    vrr:(if (.vrr | type) == "number" then .vrr else null end),
    vrrState:(if (.vrr | type) == "boolean" then .vrr else null end),
    vrrSupported:((.vrr | type) == "number" or (.vrr | type) == "boolean"),
    x,
    y,
    description,
    make,
    model,
    serial,
    physicalWidth,
    physicalHeight,
    availableModes,
    recommendedResolution: ($preferred[.name] // "")
  }]
'

hyprctl workspaces -j 2>/dev/null | jq -c '.' || printf '%s\n' '[]'
hyprctl workspacerules -j 2>/dev/null | jq -c '.' || printf '%s\n' '[]'
bash "$script_dir/apply-layout.sh" pending 2>/dev/null || printf '%s\n' '{}'
snapshot=$(monitor_snapshot "$monitors_json" 2>/dev/null) || snapshot='{}'
printf '%s\n' "$snapshot"
if profile_store_load && status=$(profile_store_status "$(<"$(profile_store_file)")" "$snapshot" 2>/dev/null); then
  profile_store_view "$(<"$(profile_store_file)")" "$snapshot" \
    | jq -c --argjson match "$status" '. + {match: $match}'
else
  printf '%s\n' '{"activeProfileId":"","activeAnchor":"","activeVariants":{},"profiles":[],"match":{"status":"new","profileId":"","matches":[]}}'
fi
bash "$script_dir/apply-layout.sh" events 2>/dev/null || printf '[]\n'
bash "$script_dir/apply-layout.sh" undo-status 2>/dev/null \
  || printf '%s\n' '{"available":false,"reason":"Could not inspect Undo history."}'
bash "$script_dir/apply-layout.sh" lid-rules 2>/dev/null \
  || printf '%s\n' '{"rules":{"schemaVersion":1,"enabled":false,"connectedSet":[],"openProfileId":"","closedProfileId":""},"lidState":"unknown"}'
