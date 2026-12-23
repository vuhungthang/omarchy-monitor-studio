#!/bin/bash
# Keep must save what is on screen, and must say so when it cannot.
set -euo pipefail
root=$(mktemp -d)
trap 'chmod -R u+w "${root:?}"; rm -rf "${root:?}"' EXIT
mkdir -p "$root/bin" "$root/runtime" "$root/state" "$root/config" "$root/sysfs"
chmod 700 "$root/runtime"
source "$(dirname "$0")/lib/fake-hyprctl.sh"
install_fake_hyprctl "$root/bin"
export PATH="$root/bin:$PATH" XDG_RUNTIME_DIR="$root/runtime" XDG_STATE_HOME="$root/state" XDG_CONFIG_HOME="$root/config"
export HYPRCTL_LOG="$root/log" HYPRCTL_MONITORS="$root/monitors" MONITOR_SYSFS_ROOT="$root/sysfs" LAYOUT_WATCHDOG_DISABLED=1
script="$(dirname "$0")/../apply-layout.sh"
state="$XDG_STATE_HOME/omarchy/monitor-studio"
printf '%s' '[{"name":"DP-1","serial":"unique","make":"Test","model":"A","width":1920,"height":1080,"refreshRate":60,"x":0,"y":0,"scale":1,"availableModes":["1920x1080@60Hz"]}]' >"$HYPRCTL_MONITORS"
cp "$HYPRCTL_MONITORS" "$root/old-monitors"
old='[{"name":"DP-1","width":1920,"height":1080,"refreshRate":60,"x":0,"y":0,"scale":1,"transform":0}]'
new='[{"name":"DP-1","width":1920,"height":1080,"refreshRate":60,"x":200,"y":0,"scale":1,"transform":0}]'
saved_x() { jq -r '.profiles[0].topology.monitors[0].x' "$state/profiles.json"; }

# The layout fell back during the countdown and the compositor is slow: Keep
# waits and saves the new position, not the old one.
bash "$script" preview slow "$new" "$old" '{}'
cp "$root/old-monitors" "$HYPRCTL_MONITORS"
HYPRCTL_DEFER_APPLY_POLLS=5 bash "$script" keep slow
test "$(saved_x)" = 200

# The layout cannot be re-applied: Keep fails and saves nothing.
cp "$root/old-monitors" "$HYPRCTL_MONITORS"
bash "$script" preview stuck "$new" "$old" '{}'
cp "$root/old-monitors" "$HYPRCTL_MONITORS"
cp "$state/profiles.json" "$root/before"
if HYPRCTL_IGNORE_EVAL=1 bash "$script" keep stuck 2>"$root/err"; then
  echo 'Keep reported success for a layout that never applied' >&2; exit 1
fi
grep -F 'nothing was saved' "$root/err"
cmp "$state/profiles.json" "$root/before"
bash "$script" revert stuck

# The profile file cannot be written: Keep fails and stays revertible.
bash "$script" preview readonly "$new" "$old" '{}'
chmod 500 "$state"
if bash "$script" keep readonly 2>"$root/err"; then
  echo 'Keep reported success although nothing was written' >&2; exit 1
fi
chmod 700 "$state"
grep -F 'Could not save' "$root/err"
cmp "$state/profiles.json" "$root/before"
test "$(bash "$script" pending | jq -r .id)" = readonly
bash "$script" revert readonly

# Keep after the countdown ended says so.
if bash "$script" keep readonly 2>"$root/err"; then exit 1; fi
grep -F 'Time ran out' "$root/err"

echo 'keep stability tests passed'
