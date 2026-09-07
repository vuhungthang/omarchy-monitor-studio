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
bash "$script" auto-restore "$generation" allow
pending=$(bash "$script" pending)
jq -e '.id | startswith("auto-")' <<< "$pending" >/dev/null
id=$(jq -r .id <<< "$pending")
test -f "$NOTIFY_LOG"
grep -Fx -- '--exec' "$NOTIFY_LOG"
grep -Fx 'restore-undo' "$NOTIFY_LOG"
grep -Fx 'open' "$NOTIFY_LOG"
bash "$script" restore-undo "$id"
bash "$script" auto-restore "$generation" allow
test "$(bash "$script" pending)" = '{}'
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
# A genuinely observed disconnect followed by the trusted set can preview again.
printf '[]' > "$HYPRCTL_MONITORS"; observe
cp "$root/saved-monitors" "$HYPRCTL_MONITORS"; observe
new_id=$(bash "$script" pending | jq -r .id)
test "$new_id" != null
# The stale notification is transaction-specific and cannot undo the new one.
bash "$script" restore-undo "$id"
test "$(bash "$script" pending | jq -r .id)" = "$new_id"
bash "$script" restore-undo "$new_id"
cmp "$store" "$root/saved-store"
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
