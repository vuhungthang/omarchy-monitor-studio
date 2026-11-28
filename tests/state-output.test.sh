#!/bin/bash

set -euo pipefail

test_root=$(mktemp -d)
trap 'rm -rf "$test_root"' EXIT

mkdir -p "$test_root/bin" "$test_root/runtime" "$test_root/state" "$test_root/sysfs"
chmod 700 "$test_root/runtime"

monitors='[{"id":0,"name":"DP-1","make":"Test","model":"T1","serial":"SN1","width":1920,"height":1080,"refreshRate":60,"x":0,"y":0,"scale":1,"transform":0,"vrr":true,"focused":true,"disabled":false,"mirrorOf":"none","availableModes":["1920x1080@60Hz"]}]'
printf '%s\n' "$monitors" >"$test_root/monitors.json"

cat >"$test_root/bin/hyprctl" <<FAKE
#!/bin/bash
if [[ \$1 == monitors ]]; then cat "$test_root/monitors.json"; exit 0; fi
if [[ \$1 == workspaces || \$1 == workspacerules ]]; then printf '[]\n'; exit 0; fi
exit 0
FAKE
cat >"$test_root/bin/omarchy-brightness-display" <<'FAKE'
#!/bin/bash
printf '55\n'
FAKE
cat >"$test_root/bin/omarchy-hyprland-monitor-scaling" <<'FAKE'
#!/bin/bash
printf '1\n'
FAKE
chmod +x "$test_root/bin/"*

out=$(PATH="$test_root/bin:$PATH" \
  XDG_RUNTIME_DIR="$test_root/runtime" \
  XDG_STATE_HOME="$test_root/state" \
  MONITOR_SYSFS_ROOT="$test_root/sysfs" \
  bash "$(dirname "$0")/../state.sh")

test "$(wc -l <<<"$out")" -eq 16
lines=()
while IFS= read -r line; do lines+=("$line"); done <<<"$out"
test "${lines[0]}" = "55"
test "${lines[7]}" = "[]" || jq -e 'type == "array"' <<<"${lines[7]}" >/dev/null
jq -e '.hardwareGeneration and (.topology[0].vrrState == true)
  and (.topology[0].vrr == null)' <<<"${lines[11]}" >/dev/null
jq -e '.profiles == [] and .match.status == "new"' <<<"${lines[12]}" >/dev/null
jq -e 'type == "array"' <<<"${lines[13]}" >/dev/null
jq -e '.available == false' <<<"${lines[14]}" >/dev/null
jq -e '.rules.enabled == false and (.lidState | type == "string")' <<<"${lines[15]}" >/dev/null

echo "state output contract tests passed"
