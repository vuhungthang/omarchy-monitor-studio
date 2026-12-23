#!/bin/bash
set -euo pipefail
root=$(mktemp -d)
trap 'rm -rf "$root"' EXIT
mkdir -p "$root/bin" "$root/runtime" "$root/state" "$root/config" "$root/sysfs"
chmod 700 "$root/runtime"
source "$(dirname "$0")/lib/fake-hyprctl.sh"
install_fake_hyprctl "$root/bin"
# Capture the real Omarchy API argv without contacting the desktop bus.
printf '%s\n' '#!/bin/bash' 'printf "%s\\n" "$@" >> "$NOTIFY_LOG"' > "$root/bin/omarchy"
chmod +x "$root/bin/omarchy"
export NOTIFY_LOG="$root/notifications"
export PATH="$root/bin:$PATH" XDG_RUNTIME_DIR="$root/runtime" XDG_STATE_HOME="$root/state" XDG_CONFIG_HOME="$root/config"
export HYPRCTL_LOG="$root/log" HYPRCTL_MONITORS="$root/monitors" MONITOR_SYSFS_ROOT="$root/sysfs" LAYOUT_WATCHDOG_DISABLED=1
script="$(dirname "$0")/../apply-layout.sh"
printf '%s' '[{"name":"DP-1","serial":"unique","make":"Test","model":"A","width":1920,"height":1080,"refreshRate":60,"x":0,"y":0,"scale":1,"availableModes":["1920x1080@60Hz"]}]' > "$HYPRCTL_MONITORS"
proposal='[{"name":"DP-1","width":1920,"height":1080,"refreshRate":60,"x":0,"y":0,"scale":1,"transform":0}]'
bash "$script" preview seed "$proposal" "$proposal" '{}'
bash "$script" keep seed
jq '.[0].x=100' "$HYPRCTL_MONITORS" > "$root/tmp"; mv "$root/tmp" "$HYPRCTL_MONITORS"
generation=$(bash -c 'source "$1/monitor-snapshot-lib.sh"; monitor_snapshot' _ "$(dirname "$script")" | jq -r .hardwareGeneration)
store="$XDG_STATE_HOME/omarchy/monitor-studio/profiles.json"
cp "$store" "$root/kept-store"
cp "$HYPRCTL_MONITORS" "$root/drifted-monitors"
live_x() { jq -r '.[0].x' "$HYPRCTL_MONITORS"; }
applied_id() { jq -r .id "$XDG_RUNTIME_DIR/omarchy-monitor-studio/auto-applied.json"; }

# A trusted exact profile is applied without a countdown and can be undone.
bash "$script" auto-restore "$generation" allow
test "$(bash "$script" pending)" = '{}'
test "$(live_x)" = 0
cmp <(jq -S .profiles "$store") <(jq -S .profiles "$root/kept-store")
id=$(applied_id)
[[ $id == auto-* ]]
grep -Fx -- '--exec' "$NOTIFY_LOG"
grep -Fx 'restore-undo' "$NOTIFY_LOG"
grep -Fx "$id" "$NOTIFY_LOG"
# Same generation is not applied again, unless a config reload re-arms it.
cp "$root/drifted-monitors" "$HYPRCTL_MONITORS"
bash "$script" auto-restore "$generation" allow
test "$(live_x)" = 100
bash "$script" auto-restore "$generation" allow "" rearm
test "$(live_x)" = 0
# The older notification cannot undo the newer restore.
old_id=$id
id=$(applied_id)
test "$id" != "$old_id"
bash "$script" restore-undo "$old_id"
bash "$script" restore-on
test "$(live_x)" = 0
bash "$script" restore-undo "$id"
bash "$script" restore-on
test "$(live_x)" = 100
test ! -e "$XDG_RUNTIME_DIR/omarchy-monitor-studio/auto-applied.json"

# A compositor that applies the rules a few polls late still counts.
HYPRCTL_DEFER_APPLY_POLLS=5 bash "$script" auto-restore "$generation" allow "" rearm
test "$(bash "$script" pending)" = '{}'
test "$(live_x)" = 0
bash "$script" restore-undo "$(applied_id)"
bash "$script" restore-on
test "$(live_x)" = 100

# If the screens do not end up as saved, keep the 15-second preview instead.
: > "$NOTIFY_LOG"
HYPRCTL_IGNORE_EVAL=1 bash "$script" auto-restore "$generation" allow "" rearm
id=$(bash "$script" pending | jq -r .id)
[[ $id == auto-* ]]
test ! -e "$XDG_RUNTIME_DIR/omarchy-monitor-studio/auto-applied.json"
grep -Fx 'open' "$NOTIFY_LOG"
bash "$script" restore-undo "$id"
bash "$script" restore-on
test "$(bash "$script" pending)" = '{}'
cp "$root/saved-monitors-baseline" "$HYPRCTL_MONITORS" 2>/dev/null || cp "$root/drifted-monitors" "$HYPRCTL_MONITORS"

# Unknown observations re-arm a later reconnect; a blocked generation is
# consumed, not retried when editing ends. Store bytes stay unchanged.
store="$XDG_STATE_HOME/omarchy/monitor-studio/profiles.json"
cp "$store" "$root/saved-store"
cp "$HYPRCTL_MONITORS" "$root/saved-monitors"
observe() {
  local gen
  gen=$(bash -c 'source "$1/monitor-snapshot-lib.sh"; monitor_snapshot' _ "$(dirname "$script")" | jq -r .hardwareGeneration)
  bash "$script" auto-restore "$gen" "${1:-allow}"
}
for mutation in '.[0].serial="other"' '.[0].serial=""' '.[0].name="DP-2"'; do
  jq "$mutation" "$root/saved-monitors" > "$HYPRCTL_MONITORS"
  observe
  test "$(bash "$script" pending)" = '{}'
done
cp "$root/saved-monitors" "$HYPRCTL_MONITORS"
observe block
observe allow
test "$(bash "$script" pending)" = '{}'
# A genuinely observed disconnect followed by the trusted set restores again.
printf '[]' > "$HYPRCTL_MONITORS"; observe
cp "$root/saved-monitors" "$HYPRCTL_MONITORS"; observe
test "$(live_x)" = 0
test "$(bash "$script" pending)" = '{}'
new_id=$(applied_id)
# A later manual change makes the notification Undo a no-op.
jq '.[0].x=300' "$HYPRCTL_MONITORS" > "$root/tmp"; mv "$root/tmp" "$HYPRCTL_MONITORS"
bash "$script" restore-undo "$new_id"
test "$(live_x)" = 300
cmp <(jq -S .profiles "$store") <(jq -S .profiles "$root/saved-store")
# Legacy connector-only exact matches are not trusted for auto restore.
printf '[]' > "$HYPRCTL_MONITORS"; observe
jq '.profiles[0].matchPolicy.identities=[]' "$root/saved-store" > "$store"
cp "$root/saved-monitors" "$HYPRCTL_MONITORS"; observe
test "$(bash "$script" pending)" = '{}'
cp "$root/saved-store" "$store"

# Identity can change after matching but before preview's fresh snapshot.
# Inject that race at the fake compositor boundary; no settings may be applied.
printf '[]' > "$HYPRCTL_MONITORS"; observe
cp "$root/saved-monitors" "$HYPRCTL_MONITORS"
mv "$root/bin/hyprctl" "$root/bin/hyprctl-real"
printf '%s\n' '#!/bin/bash' \
  'if [[ $1 == monitors ]]; then' \
  '  n=$(<"$RACE_COUNT"); n=$((n+1)); printf "%s" "$n" > "$RACE_COUNT"' \
  '  if [[ $n == 2 ]]; then jq '\''.[0].serial="replacement"'\'' "$HYPRCTL_MONITORS" > "$HYPRCTL_MONITORS.tmp"; mv "$HYPRCTL_MONITORS.tmp" "$HYPRCTL_MONITORS"; fi' \
  'fi' \
  'exec "$(dirname "$0")/hyprctl-real" "$@"' > "$root/bin/hyprctl"
chmod +x "$root/bin/hyprctl"
export RACE_COUNT="$root/race-count"
printf 0 > "$RACE_COUNT"
cp "$HYPRCTL_LOG" "$root/before-race-log"
if bash "$script" auto-restore "$generation" allow; then
  echo 'identity race was not rejected' >&2; exit 1
fi
cmp "$HYPRCTL_LOG" "$root/before-race-log"
test "$(bash "$script" pending)" = '{}'
mv "$root/bin/hyprctl-real" "$root/bin/hyprctl"
cp "$root/saved-monitors" "$HYPRCTL_MONITORS"

# Manual preview and automatic restore share the snapshot/apply lock.
set +e
( flock -x 9
  timeout 5 bash "$script" preview locked "$proposal" "$proposal" '{}'
) 9>"$XDG_RUNTIME_DIR/omarchy-monitor-studio/restore.lock"
lock_result=$?
set -e
test "$lock_result" = 124

echo 'auto restore tests passed'
