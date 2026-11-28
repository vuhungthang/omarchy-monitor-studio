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
state_root="$test_root/state/omarchy/monitor-studio"
mkdir -p "$state_root"

run_layout() {
  PATH="$test_root/bin:$PATH" \
  XDG_RUNTIME_DIR="$test_root/runtime" \
  XDG_STATE_HOME="$test_root/state" \
  HYPRCTL_LOG="$test_root/hyprctl.log" \
  HYPRCTL_MONITORS="$test_root/monitors.json" \
  MONITOR_SYSFS_ROOT="$test_root/sysfs" \
  LAYOUT_WATCHDOG_DISABLED=1 \
  LAYOUT_SETTLE_ATTEMPTS=3 \
    bash "$script" "$@"
}

saved_monitors='[{"name":"DP-1","x":0,"y":0,"width":1920,"height":1080,"refreshRate":60,"scale":1,"transform":0},{"name":"eDP-1","x":1920,"y":0,"width":1920,"height":1080,"refreshRate":60,"scale":1,"transform":0}]'
snapshot=$(MONITOR_SYSFS_ROOT="$test_root/sysfs" bash -c \
  'source "'"$(dirname "$0")"'/../monitor-snapshot-lib.sh"; monitor_snapshot "$1"' _ "$monitors_json")
identities=$(node "$(dirname "$0")/../ProfileMatcher.js" identities "$snapshot")

jq -cn --argjson monitors "$saved_monitors" --argjson identities "$identities" '
  {
    schemaVersion: 2,
    activeProfileId: "home",
    profiles: [{
      id: "home",
      name: "Home",
      connectedSet: ["DP-1", "eDP-1"],
      topology: {monitors: $monitors, workspaces: {"1": "DP-1"}, anchor: "DP-1", variants: {}},
      matchPolicy: {identities: $identities},
      createdAt: "2026-01-01T00:00:00Z",
      updatedAt: "2026-01-01T00:00:00Z"
    }]
  }
' >"$state_root/profiles.json"

# Layout-only export deliberately omits physical identity evidence.
exported=$(run_layout export-profile home false)
jq -e '.schemaVersion == 1 and .kind == "monitor-studio-profile-export"
  and .includeIdentity == false and (.profiles | length) == 1
  and (.profiles[0].matchPolicy.identities | not)
  and (.profiles[0].topology.monitors | length) == 2' <<<"$exported" >/dev/null

# Import preserves existing profiles, allocates a fresh ID and de-duplicates
# the name without changing the live compositor.
result=$(printf '%s\n' "$exported" | run_layout import-profiles -)
jq -e '.status == "imported" and .profileCount == 1' <<<"$result" >/dev/null
jq -e '.activeProfileId == "home" and (.profiles | length) == 2
  and (.profiles[1].id | startswith("import-"))
  and .profiles[1].name == "Home (imported)"
  and .profiles[1].matchPolicy.legacyConnectorOnly == true' \
  "$state_root/profiles.json" >/dev/null
test ! -s "$test_root/hyprctl.log" \
  || test "$(grep -c '^eval ' "$test_root/hyprctl.log" || true)" -eq 0

# Mapping adds identity evidence to the imported profile. It never applies the
# layout or changes the active reconnect preference.
imported_id=$(jq -r '.profiles[1].id' "$state_root/profiles.json")
run_layout profile-action map-current "$imported_id"
jq -e --arg id "$imported_id" '
  .activeProfileId == "home"
  and (.profiles[] | select(.id == $id)
    | (.matchPolicy.identities | length) == 2
      and (.matchPolicy.legacyConnectorOnly | not))
' "$state_root/profiles.json" >/dev/null
view=$(run_layout profiles)
jq -e --arg id "$imported_id" \
  '.profiles[] | select(.id == $id) | .previewStatus.status == "exact"
   and .previewStatus.legacyConnectorOnly == false' <<<"$view" >/dev/null

# Identity-including exports round-trip as an exact profile.
identity_export=$(run_layout export-profile home true)
rm -f "$state_root/profiles.json"
result=$(printf '%s\n' "$identity_export" | run_layout import-profiles -)
jq -e '.profileCount == 1' <<<"$result" >/dev/null
view=$(run_layout profiles)
jq -e '.profiles[0].previewStatus.status == "exact"
  and .profiles[0].previewStatus.legacyConnectorOnly == false' <<<"$view" >/dev/null

# A malformed or truncated file is rejected as a whole and leaves the store
# untouched.
before=$(sha256sum "$state_root/profiles.json" | awk '{print $1}')
if printf '%s\n' '{"schemaVersion":1,"kind":"monitor-studio-profile-export","profiles":[{"name":"broken"}]}' \
    | run_layout import-profiles - 2>/dev/null; then
  echo "invalid import was accepted" >&2
  exit 1
fi
test "$before" = "$(sha256sum "$state_root/profiles.json" | awk '{print $1}')"

# Mapping refuses a profile saved for a different connector set.
jq -c '.profiles[0].connectedSet = ["DP-1"]' "$state_root/profiles.json" >"$test_root/mismatch.json"
mv "$test_root/mismatch.json" "$state_root/profiles.json"
if run_layout profile-action map-current "$(jq -r '.profiles[0].id' "$state_root/profiles.json")" \
    2>"$test_root/mismatch.err"; then
  echo "profile was mapped across a different connector set" >&2
  exit 1
fi
grep -F "different connector set" "$test_root/mismatch.err" >/dev/null

# Clipboard import enforces both a hard size ceiling and an overall deadline so
# an untrusted or stalled clipboard provider cannot hang or exhaust memory.
cat >"$test_root/bin/wl-paste" <<'FAKE'
#!/bin/bash
case "${FAKE_WL_PASTE_MODE:-}" in
  valid)
    cat "$FAKE_WL_PASTE_FILE"
    ;;
  oversized)
    # Stream past the 256 KiB limit to verify head-based truncation + rejection.
    head -c 300000 /dev/zero | tr '\0' 'a'
    ;;
  hang)
    sleep 30
    ;;
  *)
    echo "Nothing is copied" >&2
    exit 1
    ;;
esac
FAKE
chmod +x "$test_root/bin/wl-paste"

# Valid multi-line pretty JSON from clipboard imports cleanly.
jq '.' <<<"$exported" >"$test_root/clipboard.json"
result=$(FAKE_WL_PASTE_MODE=valid FAKE_WL_PASTE_FILE="$test_root/clipboard.json" \
  run_layout import-profiles-clipboard)
jq -e '.status == "imported" and .profileCount == 1' <<<"$result" >/dev/null

# Oversized clipboard content is rejected without modifying the profile store.
before=$(sha256sum "$state_root/profiles.json" | awk '{print $1}')
if FAKE_WL_PASTE_MODE=oversized run_layout import-profiles-clipboard \
    2>"$test_root/oversized.err"; then
  echo "oversized clipboard import was accepted" >&2
  exit 1
fi
grep -Fi "too large" "$test_root/oversized.err" >/dev/null
test "$before" = "$(sha256sum "$state_root/profiles.json" | awk '{print $1}')"

# Oversized stdin to import-profiles - is also rejected cleanly.
if head -c 300000 /dev/zero | tr '\0' 'a' | run_layout import-profiles - \
    2>"$test_root/oversized-stdin.err"; then
  echo "oversized stdin import was accepted" >&2
  exit 1
fi
grep -Fi "too large" "$test_root/oversized-stdin.err" >/dev/null
test "$before" = "$(sha256sum "$state_root/profiles.json" | awk '{print $1}')"

# A stalled clipboard provider times out promptly and leaves the store untouched.
start_ts=$(date +%s)
if FAKE_WL_PASTE_MODE=hang IMPORT_CLIPBOARD_TIMEOUT=1 \
    run_layout import-profiles-clipboard 2>"$test_root/timeout.err"; then
  echo "hung clipboard import was accepted" >&2
  exit 1
fi
elapsed=$(( $(date +%s) - start_ts ))
grep -Fi "timed out" "$test_root/timeout.err" >/dev/null
test "$elapsed" -le 5
test "$before" = "$(sha256sum "$state_root/profiles.json" | awk '{print $1}')"

echo "profile transfer tests passed"
