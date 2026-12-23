#!/bin/bash
# The user can always get back, and saved layouts are never lost.
set -euo pipefail
root=$(mktemp -d)
trap 'rm -rf "${root:?}"' EXIT
mkdir -p "$root/bin" "$root/runtime" "$root/state" "$root/config" "$root/sysfs"
chmod 700 "$root/runtime"
source "$(dirname "$0")/lib/fake-hyprctl.sh"
install_fake_hyprctl "$root/bin"
export NOTIFY_LOG="$root/notifications"
printf '%s\n' '#!/bin/bash' 'printf "%s\\n" "$@" >>"$NOTIFY_LOG"' >"$root/bin/omarchy"; chmod +x "$root/bin/omarchy"
export PATH="$root/bin:$PATH" XDG_RUNTIME_DIR="$root/runtime" XDG_STATE_HOME="$root/state" XDG_CONFIG_HOME="$root/config"
export HYPRCTL_LOG="$root/log" HYPRCTL_MONITORS="$root/monitors" MONITOR_SYSFS_ROOT="$root/sysfs" LAYOUT_WATCHDOG_DISABLED=1
script="$(dirname "$0")/../apply-layout.sh"
state="$XDG_STATE_HOME/omarchy/monitor-studio"
run="$XDG_RUNTIME_DIR/omarchy-monitor-studio"
printf '%s' '[{"name":"DP-1","serial":"unique","make":"Test","model":"A","width":1920,"height":1080,"refreshRate":60,"x":0,"y":0,"scale":1,"availableModes":["1920x1080@60Hz"]}]' >"$HYPRCTL_MONITORS"
layout() { printf '[{"name":"DP-1","width":1920,"height":1080,"refreshRate":60,"x":%s,"y":0,"scale":1,"transform":0}]' "$1"; }
live_x() { jq -r '.[0].x' "$HYPRCTL_MONITORS"; }
drift() { jq ".[0].x=$1" "$HYPRCTL_MONITORS" >"$root/tmp"; mv "$root/tmp" "$HYPRCTL_MONITORS"; }
generation() { bash -c 'source "$1/monitor-snapshot-lib.sh"; monitor_snapshot' _ "$(dirname "$script")" | jq -r .hardwareGeneration; }
restore() { bash "$script" auto-restore "$(generation)" allow "" "${1:-}"; }
replug() { cp "$HYPRCTL_MONITORS" "$root/plugged"; printf '[]' >"$HYPRCTL_MONITORS"; restore; cp "$root/plugged" "$HYPRCTL_MONITORS"; }
applied() { jq -r .id "$run/auto-applied.json"; }
keep() { bash "$script" preview "$1" "$(layout "$2")" "$(layout "$(live_x)")" '{}'; bash "$script" keep "$1"; }

keep first 0

# Undo stays undone, even across a config reload, until the monitors change.
drift 100; restore
bash "$script" restore-undo "$(applied)"
test "$(live_x)" = 100
restore rearm
test "$(live_x)" = 100
replug; restore
test "$(live_x)" = 0

# A second reload in a row is recovery: stop putting the layout back.
drift 77; restore rearm
test "$(live_x)" = 0
drift 77; restore rearm
test "$(live_x)" = 77
replug; restore
test "$(live_x)" = 0

# An explicit off switch survives restarts until the user keeps a layout.
bash "$script" restore-off
rm -rf "${run:?}"; drift 55; restore
test "$(live_x)" = 55
keep again 0
drift 55; restore rearm
test "$(live_x)" = 0

# A newer change cancels the older notification Undo.
rm -f "$run/reload-restore"; drift 100; restore rearm
old_id=$(applied)
keep newer 0
bash "$script" restore-undo "$old_id"
test "$(live_x)" = 0

# The countdown waits for a Keep that is running, then reverts if it failed.
bash "$script" preview slow "$(layout 500)" "$(layout 0)" '{}'
drift 0
chmod 500 "$state"
HYPRCTL_EVAL_DELAY=1 bash "$script" keep slow >/dev/null 2>&1 & keeper=$!
sleep 0.5
bash "$script" watchdog slow 0
if wait "$keeper"; then echo 'Keep should have failed' >&2; exit 1; fi
chmod 700 "$state"
test "$(live_x)" = 0
test ! -d "$run/slow"

# A damaged profile file is preserved and the last good copy comes back.
keep second 0
count=$(jq '.profiles|length' "$state/profiles.json")
echo '{broken' >"$state/profiles.json"
keep repaired 0
grep -F 'damaged' "$NOTIFY_LOG"
grep -qx '{broken' "$state"/profiles.json.damaged-*
test "$(jq '.profiles|length' "$state/profiles.json")" -ge "$count"

# A monitor read that fails during Keep must not leave the transaction locked.
drift 0
bash "$script" preview unreadable "$(layout 500)" "$(layout 0)" '{}'
cp "$HYPRCTL_MONITORS" "$root/saved-monitors"; echo broken >"$HYPRCTL_MONITORS"
if bash "$script" keep unreadable; then echo 'Keep should have failed' >&2; exit 1; fi
cp "$root/saved-monitors" "$HYPRCTL_MONITORS"
bash "$script" revert unreadable
test "$(live_x)" = 0
test ! -d "$run/unreadable"

# A Keep that cannot save must put the workspace assignments back too.
export HYPRCTL_WORKSPACERULES="$root/rules"
printf '[{"workspaceString":"1","monitor":"DP-1"}]' >"$HYPRCTL_WORKSPACERULES"
rules() { jq -c 'map(.workspaceString) | sort' "$HYPRCTL_WORKSPACERULES"; }
bash "$script" preview unsaved "$(layout 500)" "$(layout 0)" '{"3":"DP-1"}'
chmod 500 "$state"
if bash "$script" keep unsaved; then echo 'Keep should have failed' >&2; exit 1; fi
chmod 700 "$state"
test "$(rules)" = '["1"]'
test "$(live_x)" = 500
bash "$script" revert unsaved
test "$(live_x)" = 0

# An imported profile is never applied until it has been previewed and kept.
unset HYPRCTL_WORKSPACERULES
drift 0
bash "$script" preview mine "$(layout 0)" "$(layout 0)" '{}'; bash "$script" keep mine
envelope=$(bash "$script" export-profile "$(jq -r .activeProfileId "$state/profiles.json")" true \
  | jq -c '.profiles[0].topology.monitors[0].x = 300 | .profiles[0].topology.variants = {}')
rm -f "$state"/profiles.json* "$state/undo.json"; rm -rf "${run:?}"
bash "$script" import-profiles "$envelope" >/dev/null
imported=$(jq -r '.profiles[0].id' "$state/profiles.json")
bash "$script" profile-action select "$imported"
not_applied() {
  drift 0; replug; restore; test "$(live_x)" = 0
  restore rearm; test "$(live_x)" = 0
  bash "$script" restore >/dev/null 2>&1 || true; test "$(live_x)" = 0
}
not_applied
# Keeping a different layout does not confirm, or overwrite, the import.
keep other 0
test "$(jq --arg i "$imported" '.profiles[]|select(.id==$i).topology.monitors[0].x' "$state/profiles.json")" = 300
# A duplicate, or an import from an older version, is not trusted either.
rm -rf "${run:?}"
jq --arg i "$imported" '.profiles |= map(select(.id == $i) | del(.needsConfirmation))' \
  "$state/profiles.json" >"$root/tmp"; cp "$root/tmp" "$state/profiles.json"
not_applied
bash "$script" profile-action duplicate "$imported" Copy >/dev/null
not_applied
# Preview and Keep makes it trusted.
bash "$script" preview confirm "$(layout 300)" "$(layout 0)" '{}'
bash "$script" keep confirm update-profile "$imported"
jq --arg i "$imported" '.profiles |= map(select(.id == $i))' "$state/profiles.json" >"$root/tmp"; cp "$root/tmp" "$state/profiles.json"
rm -rf "${run:?}"; drift 0; restore
test "$(live_x)" = 300

echo 'recovery tests passed'
