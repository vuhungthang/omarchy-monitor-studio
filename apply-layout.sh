#!/bin/bash

set -euo pipefail

runtime_base="${XDG_RUNTIME_DIR:-/tmp}"
runtime_root="$runtime_base/omarchy-monitor-studio"
state_root="${XDG_STATE_HOME:-$HOME/.local/state}/omarchy/monitor-studio"
layout_file="$state_root/layout.json"
undo_file="$state_root/undo.json"
script_path=$(readlink -f "$0")
script_dir=$(cd "$(dirname "$0")" && pwd)
source "$script_dir/monitor-snapshot-lib.sh"
source "$script_dir/profile-store-lib.sh"
source "$script_dir/event-journal-lib.sh"
source "$script_dir/lid-rules-lib.sh"

validate_id() {
  [[ ${1:-} =~ ^[A-Za-z0-9._-]+$ ]]
}

prepare_runtime_root() {
  local mode

  umask 077
  if [[ ! -d $runtime_base || -L $runtime_base ]]; then
    echo "Runtime base is not a trusted directory" >&2
    return 1
  fi

  # XDG_RUNTIME_DIR is specified as a private, user-owned directory. Enforce
  # that contract because it is the parent trust boundary for restore locks
  # and preview transactions. /tmp is the deliberate compatibility fallback;
  # its child is validated independently below.
  if [[ -n ${XDG_RUNTIME_DIR:-} ]]; then
    [[ -O $runtime_base ]] || {
      echo "Runtime base is not owned by the current user" >&2
      return 1
    }
    mode=$(stat -c '%a' -- "$runtime_base") || return 1
    (( (8#$mode & 077) == 0 )) || {
      echo "Runtime base is accessible by other users" >&2
      return 1
    }
  fi

  if [[ -L $runtime_root ]]; then
    echo "Runtime directory must not be a symbolic link" >&2
    return 1
  elif [[ -e $runtime_root ]]; then
    [[ -d $runtime_root && -O $runtime_root ]] || {
      echo "Runtime directory is not owned by the current user" >&2
      return 1
    }
  else
    mkdir -m 700 -- "$runtime_root" || return 1
  fi

  chmod 700 -- "$runtime_root"
}

validate_payload() {
  jq -e '
    . as $payload |
    type == "array" and length > 0 and
    any(.[]; .enabled != false) and
    all(.[ ];
      (.name | type == "string" and test("^[A-Za-z0-9._:-]+$")) and
      ((.enabled // true) | type == "boolean") and
      ((.mirrorOf // "") | type == "string" and test("^[A-Za-z0-9._:-]*$")) and
      (if .enabled == false then true else
        (.x | type == "number" and floor == . and . >= -100000 and . <= 100000) and
        (.y | type == "number" and floor == . and . >= -100000 and . <= 100000) and
        (.width | type == "number" and floor == . and . > 0 and . <= 32768) and
        (.height | type == "number" and floor == . and . > 0 and . <= 32768) and
        (.refreshRate | type == "number" and . > 0 and . <= 1000) and
        (.scale | type == "number" and . >= 0.5 and . <= 4) and
        ((.transform // 0) | type == "number" and floor == . and . >= 0 and . <= 7) and
        (((.vrr // null) == null) or
          ((.vrr | type == "number") and (.vrr | floor == .)
            and (.vrr >= -1 and .vrr <= 3)))
      end)
    ) and
    all($payload[];
      ((.mirrorOf // "") == "") or
      (. as $target | any($payload[];
        .name != $target.name and .name == $target.mirrorOf and .enabled != false)))
  ' >/dev/null <<<"$1"
}

validate_workspace_payload() {
  jq -e '
    type == "object" and
    all(to_entries[];
      (.key | test("^([1-9]|10)$")) and
      (.value | type == "string" and test("^[A-Za-z0-9._:-]+$"))
    )
  ' >/dev/null <<<"$1"
}

apply_payload() {
  local payload="$1"
  local lua_code="" mirror_code=""
  local statement name x y width height refresh scale transform mirror vrr error

  while IFS= read -r name; do
    statement="hl.monitor({ output = \"$name\", disabled = true })"
    [[ -z $lua_code ]] || lua_code+="; "
    lua_code+="$statement"
  done < <(jq -r '.[] | select(.enabled == false) | .name' <<<"$payload")

  while IFS=$'\t' read -r name x y width height refresh scale transform mirror vrr; do
    # Bash IFS collapses consecutive tab delimiters, so empty middle fields are
    # encoded as "-" by the producer below and normalized here.
    [[ $mirror == - ]] && mirror=""
    [[ $vrr == - ]] && vrr=""
    statement="hl.monitor({ output = \"$name\", disabled = false, mode = \"${width}x${height}@${refresh}\", position = \"${x}x${y}\", scale = ${scale}, transform = ${transform}"
    # Runtime monitor updates are patch-like: omitting mirror preserves an
    # existing relationship. Always send the empty value when unmirroring.
    statement+=", mirror = \"${mirror:-}\""
    # VRR is optional and only sent when a profile or staged change explicitly
    # carries it. Older profiles therefore keep the compositor's current policy.
    [[ -z ${vrr:-} ]] || statement+=", vrr = ${vrr}"
    statement+=" })"
    if [[ -n ${mirror:-} ]]; then
      [[ -z $mirror_code ]] || mirror_code+="; "
      mirror_code+="$statement"
    else
      [[ -z $lua_code ]] || lua_code+="; "
      lua_code+="$statement"
    fi
  done < <(jq -r '.[] | select(.enabled != false)
                   | [.name, .x, .y, .width, .height, .refreshRate, .scale,
                      (.transform // 0),
                      (if (.mirrorOf // "") == "" then "-" else .mirrorOf end),
                      (if (.vrr // "") == "" then "-" else (.vrr | tostring) end)]
                   | @tsv' <<<"$payload")

  local applied_steps=0
  # Hyprland must enumerate a mirror source before resolving followers to it.
  # Apply ordinary/source outputs first, then mirrored outputs in a second
  # compositor transaction. Non-mirrored layouts retain their single eval.
  # Return status 9 when a later step fails after an earlier step already
  # mutated live outputs, so callers can roll back the partial change.
  for lua_code in "$lua_code" "$mirror_code"; do
    [[ -n $lua_code ]] || continue
    if ! error=$(hyprctl eval "$lua_code" 2>&1 >/dev/null); then
      jq -cn --arg detail "$error" \
        '[{code: "compositor-rejected", output: "", detail: $detail}]' >&2
      if (( applied_steps > 0 )); then
        return 9
      fi
      return 1
    fi
    applied_steps=$((applied_steps + 1))
  done
}

apply_workspace_payload() {
  local workspaces="$1"
  local lua_code=""
  local statement workspace monitor is_default
  declare -A default_written=()

  while IFS=$'\t' read -r workspace monitor; do
    [[ -n $workspace && -n $monitor ]] || continue
    is_default=false
    if [[ -z ${default_written[$monitor]:-} ]]; then
      is_default=true
      default_written[$monitor]=1
    fi
    statement="hl.workspace_rule({ workspace = \"$workspace\", monitor = \"$monitor\", default = $is_default, persistent = true })"
    [[ -z $lua_code ]] || lua_code+="; "
    lua_code+="$statement"
  done < <(jq -r 'to_entries | sort_by(.key | tonumber) | .[] | [.key, .value] | @tsv' <<<"$workspaces")

  [[ -z $lua_code ]] || hyprctl eval "$lua_code" >/dev/null
}

current_connected_names() {
  monitor_snapshot | jq -c '[.topology[].name] | sort'
}

# Best-effort live workspace ownership used to build Undo snapshots. Rules are
# authoritative; active workspaces fill in the rest. Missing compositor data is
# treated as an empty map rather than blocking the display transaction.
current_active_profile_id() {
  if profile_store_load; then
    jq -r '.activeProfileId // ""' <"$(profile_store_file)"
  fi
}

capture_workspace_payload() {
  local rules workspaces
  rules=$(hyprctl workspacerules -j 2>/dev/null || printf '[]')
  workspaces=$(hyprctl workspaces -j 2>/dev/null || printf '[]')
  jq -cn --argjson rules "$rules" --argjson workspaces "$workspaces" '
    def validMonitor($value):
      ($value | type == "string" and test("^[A-Za-z0-9._:-]+$"));
    def assignments($items; $field):
      [($items // [])[] | . as $item
        | (if $field == "rule" then ($item.workspaceString // $item.workspace)
           else $item.name end) as $workspace
        | ($item.monitor // "") as $monitor
        | select(($workspace | type) == "string"
            and ($workspace | test("^([1-9]|10)$")) and validMonitor($monitor))
        | {key: $workspace, value: $monitor}];
    ((assignments($workspaces; "workspace") | from_entries)
      + (assignments($rules; "rule") | from_entries))
  '
}

# Validate a proposed payload against a fresh snapshot. Prints a reasons
# array; returns non-zero when any reason is fatal for the proposal.
validate_proposal() {
  local payload="$1" snapshot="$2" reasons
  reasons=$(jq -cn --argjson payload "$payload" --argjson snapshot "$snapshot" '
    def modes($m): [($m.modes // [])[] | match("^(?<w>[0-9]+)x(?<h>[0-9]+)@(?<r>[0-9]+(\\.[0-9]+)?)Hz?$")
      | {width: (.captures[0].string | tonumber), height: (.captures[1].string | tonumber),
         refreshRate: (.captures[2].string | tonumber)}];
    ($snapshot.topology | map({key: .name, value: .}) | from_entries) as $by_name
    | [$payload[] | . as $p | $by_name[$p.name] as $conn
        | if $conn == null then
            {code: "missing-output", output: $p.name,
             detail: "output is not currently present"}
          elif ($p.enabled != false) then
            (modes($conn) | map(select(.width == $p.width and .height == $p.height
              and ((.refreshRate - $p.refreshRate) | fabs) <= 0.05))) as $match
            | if ($match | length) == 0 then
                {code: "mode-unavailable", output: $p.name,
                 detail: "\($p.width)x\($p.height)@\($p.refreshRate) is not advertised by this output"}
              else empty end
          else empty end]
  ')
  [[ $(jq 'length' <<<"$reasons") -eq 0 ]] && return 0 || {
    printf '%s\n' "$reasons" >&2
    return 1
  }
}

# Compare a proposal with the actual re-enumerated topology. Prints a JSON
# object {payload: confirmed-payload, reasons: [...]} on stdout.
reconcile_actual() {
  local payload="$1" snapshot="$2" previous="${3:-[]}"
  jq -cn --argjson payload "$payload" --argjson snapshot "$snapshot" \
    --argjson previous "$previous" '
    ($snapshot.topology | map({key: .name, value: .}) | from_entries) as $by_name
    | ($previous | map({key: .name, value: .}) | from_entries) as $by_previous
    | [$payload[] | . as $p
        | if ($p.enabled == false) then
            {record: (($by_previous[$p.name] // {}) + $p + {enabled: false}), reasons: []}
          else ($by_name[$p.name] // null) as $a
          | if $a == null then
              {record: null, reasons: [{code: "output-lost", output: $p.name,
                detail: "output disappeared after applying"}]}
            elif ($a.enabled == false) then
              {record: null, reasons: [{code: "output-disabled", output: $p.name,
                detail: "compositor disabled the output after applying"}]}
            else
              (($a.mode // "") | match("^(?<w>[0-9]+)x(?<h>[0-9]+)@(?<r>[0-9]+(\\.[0-9]+)?)$")) as $mode
              | {width: ($mode.captures[0].string | tonumber),
                 height: ($mode.captures[1].string | tonumber),
                 refreshRate: ($mode.captures[2].string | tonumber)} as $mode
              | ($a.mirrorOf // "") as $mirror
              | ($p + {x: ($a.x // $p.x), y: ($a.y // $p.y),
                  width: $mode.width, height: $mode.height,
                  refreshRate: $mode.refreshRate, scale: ($a.scale // $p.scale),
                  transform: ($a.transform // $p.transform)}) as $record
              | (if $mirror != ($p.mirrorOf // "")
                 then $record + {mirrorOf: (if $mirror == "" then null else $mirror end)}
                 else $record end) as $record
              | (if ($p.vrr // null) == null then $record
                 else $record + {vrr: $p.vrr} end) as $record
              | {
                  record: $record,
                  reasons: (
                    [$record
                      | if .width != $p.width or .height != $p.height
                          or ((.refreshRate - $p.refreshRate) | fabs) > 0.05
                        then {code: "mode-adjusted", output: $p.name,
                          detail: "applied \($record.width)x\($record.height)@\($record.refreshRate) instead of \($p.width)x\($p.height)@\($p.refreshRate)"} else empty end,
                        if .x != $p.x or .y != $p.y
                        then {code: "position-adjusted", output: $p.name,
                          detail: "placed at \($record.x),\($record.y) instead of \($p.x),\($p.y)"} else empty end,
                        if ((.scale - $p.scale) | fabs) > 0.005
                        then {code: "scale-adjusted", output: $p.name,
                          detail: "scale \($record.scale) instead of \($p.scale)"} else empty end,
                        if $mirror != ($p.mirrorOf // "")
                        then {code: "mirror-adjusted", output: $p.name,
                          detail: "mirroring \($mirror)"} else empty end])
                }
            end
        end]
    | {payload: [.[].record | select(. != null)],
       reasons: [.[].reasons[]]}
  '
}

# Return success when a persisted monitor payload already describes the live
# compositor topology. Restore can then refresh workspace ownership without
# forcing another DRM modeset for every per-screen bar widget instance.
topology_matches_snapshot() {
  local payload="$1" snapshot="$2"
  jq -en --argjson payload "$payload" --argjson snapshot "$snapshot" '
    def parsed_mode($value):
      $value
      | capture("^(?<width>[0-9]+)x(?<height>[0-9]+)@(?<refresh>[0-9]+(\\.[0-9]+)?)$")
      | {width: (.width | tonumber), height: (.height | tonumber),
         refreshRate: (.refresh | tonumber)};
    def topology_record_matches($saved; $actual):
      if $actual == null then false
      elif $saved.enabled == false then $actual.enabled == false
      elif $actual.enabled != true then false
      else parsed_mode($actual.mode // "") as $mode
        | $mode.width == $saved.width
        and $mode.height == $saved.height
        and (($mode.refreshRate - $saved.refreshRate) | fabs) <= 0.05
        and $actual.x == $saved.x
        and $actual.y == $saved.y
        and ((($actual.scale // 1) - $saved.scale) | fabs) <= 0.005
        and ($actual.transform // 0) == ($saved.transform // 0)
        and ($actual.mirrorOf // "") == ($saved.mirrorOf // "")
        # Hyprland reports the current VRR state as a boolean, not the
        # per-output policy. Match on/off; an inherited (-1) policy is always
        # considered matched because its effective value is global.
        and (if ($saved.vrr // null) == null or ($saved.vrr // null) == -1 then true
             elif $saved.vrr == 0 then ($actual.vrr == 0 or $actual.vrrState == false)
             else (($actual.vrr // 0) >= 1 or $actual.vrrState == true) end)
      end;
    ($snapshot.topology | map({key: .name, value: .}) | from_entries) as $live
    | ([$payload[].name] | sort) == ([$snapshot.topology[].name] | sort)
    and ([$payload[] | . as $saved
      | topology_record_matches($saved; $live[$saved.name])] | all)
  ' >/dev/null
}

# Mirror relationships are special: Hyprland can accept a monitor rule before
# its source is resolvable and then report the follower as unmirrored. Never
# present that partial result as a successful preview.
mirror_topology_matches_snapshot() {
  local payload="$1" snapshot="$2"
  jq -en --argjson payload "$payload" --argjson snapshot "$snapshot" '
    ($snapshot.topology | map({key: .name, value: .}) | from_entries) as $live
    | all($payload[];
        if .enabled == false then true
        else (($live[.name].mirrorOf // "") == (.mirrorOf // "")) end)
  ' >/dev/null
}

# Lua monitor rules are scheduled and applied on a later compositor render
# pass. `hyprctl eval` returning success therefore does not mean a mirror was
# already created or removed. Wait for the observable relationship before a
# transaction is accepted or its restore guard is released.
wait_for_mirror_topology() {
  local payload="$1" snapshot="" attempt
  local attempts="${LAYOUT_SETTLE_ATTEMPTS:-40}"
  [[ $attempts =~ ^[1-9][0-9]*$ && $attempts -le 100 ]] || attempts=40

  for ((attempt = 0; attempt < attempts; attempt++)); do
    if snapshot=$(monitor_snapshot 2>/dev/null) \
        && mirror_topology_matches_snapshot "$payload" "$snapshot"; then
      printf '%s\n' "$snapshot"
      return 0
    fi
    (( attempt + 1 == attempts )) || sleep 0.05
  done

  [[ -z $snapshot ]] || printf '%s\n' "$snapshot"
  return 1
}

# Monitor rules take effect on a later render pass, so poll for the whole layout.
wait_for_topology() {
  local payload="$1" snapshot attempt
  local attempts="${LAYOUT_SETTLE_ATTEMPTS:-40}"
  [[ $attempts =~ ^[1-9][0-9]*$ && $attempts -le 100 ]] || attempts=40

  for ((attempt = 0; attempt < attempts; attempt++)); do
    if snapshot=$(monitor_snapshot 2>/dev/null) \
        && topology_matches_snapshot "$payload" "$snapshot"; then
      return 0
    fi
    (( attempt + 1 == attempts )) || sleep 0.05
  done
  return 1
}

apply_payload_settled() {
  local payload="$1"
  apply_payload "$payload" || return 1
  wait_for_mirror_topology "$payload" >/dev/null
}

# Build the safest available form of a transaction's before-topology after a
# hardware change. Settings are restored only when the same connector still
# advertises the prior mode. New, moved, or mode-changed outputs retain their
# freshly enumerated compositor state. If those choices would disable every
# output, the current usable topology wins.
recovery_payload_for_snapshot() {
  local previous="$1" snapshot="$2"
  jq -cn --argjson previous "$previous" --argjson snapshot "$snapshot" '
    def parsedMode($mode):
      ($mode | match("^(?<w>[0-9]+)x(?<h>[0-9]+)@(?<r>[0-9]+(\\.[0-9]+)?)Hz?$")) as $m
      | {width: ($m.captures[0].string | tonumber),
         height: ($m.captures[1].string | tonumber),
         refreshRate: ($m.captures[2].string | tonumber)};
    def actual($entry):
      if $entry.enabled == false or $entry.mode == null then
        {name: $entry.name, enabled: false}
      else (parsedMode($entry.mode)) as $mode
        | {name: $entry.name, x: ($entry.x // 0), y: ($entry.y // 0),
           width: $mode.width, height: $mode.height,
           refreshRate: $mode.refreshRate, scale: ($entry.scale // 1),
           transform: ($entry.transform // 0), mirrorOf: ($entry.mirrorOf // null)}
        + (if ($entry.vrr // null) == null then {} else {vrr: $entry.vrr} end)
      end;
    def supports($prior; $entry):
      [($entry.modes // [])[] | parsedMode(.)
        | select(.width == $prior.width and .height == $prior.height
          and ((.refreshRate - $prior.refreshRate) | fabs) <= 0.05)] | length > 0;

    ($previous | map({key: .name, value: .}) | from_entries) as $before
    | ($snapshot.topology | map(actual(.))) as $actual
    | ($snapshot.topology | map(. as $live | ($before[$live.name] // null) as $prior
        | if $prior == null then actual($live)
          elif $prior.enabled == false then {name: $live.name, enabled: false}
          elif supports($prior; $live) then $prior
          else actual($live) end)) as $recovery
    | if any($recovery[]; .enabled != false) then $recovery else $actual end
  '
}

persist_state() {
  local payload="$1"
  local workspaces="${2:-}"
  local choice="${3:-auto}" source_profile_id="${4:-}"
  local anchor="${5:-}"
  local variant="${6:-}"
  local snapshot names identities store status profile_id profile_name now
  [[ -n $workspaces ]] || workspaces='{}'
  [[ $choice =~ ^(auto|update-profile|fork-profile)$ ]] || return 2
  [[ -z $anchor || $anchor =~ ^[A-Za-z0-9._:-]+$ ]] || return 2
  [[ -z $variant || $variant =~ ^(internal|external|extend|duplicate)$ ]] || return 2
  if [[ $choice != auto ]]; then
    validate_id "$source_profile_id" || return 2
  fi

  snapshot=$(monitor_snapshot) || return 1
  names=$(jq -c '[.topology[].name] | sort' <<<"$snapshot")
  identities=$(profile_store_identities "$snapshot") || return 1

  if profile_store_load; then
    store=$(<"$(profile_store_file)")
  else
    store=$(profile_store_empty)
  fi
  now=$(profile_store_iso_now)

  if [[ $choice != auto ]] && ! jq -e --arg id "$source_profile_id" \
      'any(.profiles[]; .id == $id)' <<<"$store" >/dev/null; then
    echo "Selected source profile does not exist" >&2
    return 2
  fi

  # A plain Keep must not overwrite, and so confirm, an imported profile.
  status=$(profile_store_status "$(profile_store_confirmed "$store")" "$snapshot") || return 1
  if [[ $choice == update-profile ]]; then
    profile_id=$source_profile_id
  elif [[ $choice == fork-profile ]]; then
    profile_id=""
    profile_name=$(jq -r --arg id "$source_profile_id" \
      '.profiles[] | select(.id == $id) | .name + " (moved)"' <<<"$store")
  else
    profile_id=$(jq -r 'select(.status == "exact") | .profileId' <<<"$status")
  fi
  if [[ -n $profile_id ]]; then
    store=$(jq -c --arg id "$profile_id" --argjson monitors "$payload" \
      --argjson workspaces "$workspaces" --argjson names "$names" \
      --argjson identities "$identities" --arg anchor "$anchor" \
      --arg variant "$variant" --arg now "$now" \
      '(.profiles | map(if .id == $id then . as $profile
         | . + {connectedSet: $names,
                   topology: {monitors: $monitors, workspaces: $workspaces, anchor: $anchor,
                     variants: (if $variant == "" then ($profile.topology.variants // {})
                       else ($profile.topology.variants // {}) + {($variant): {
                         monitors: $monitors, workspaces: $workspaces, anchor: $anchor}}
                       end)},
                   matchPolicy: {identities: $identities},
                   needsConfirmation: false,
                   updatedAt: $now} else . end))
        as $profiles
        | . + {profiles: $profiles, activeProfileId: $id}' <<<"$store")
  else
    profile_id="layout-$(date +%s%N)"
    [[ -n ${profile_name:-} ]] || profile_name="Current displays"
    store=$(jq -c --arg id "$profile_id" --argjson monitors "$payload" \
      --argjson workspaces "$workspaces" --argjson names "$names" \
      --argjson identities "$identities" --arg name "$profile_name" --arg anchor "$anchor" \
      --arg variant "$variant" --arg now "$now" \
      '. + {profiles: (.profiles + [{
        id: $id,
        name: $name,
        connectedSet: $names,
        topology: { monitors: $monitors, workspaces: $workspaces, anchor: $anchor,
          variants: (if $variant == "" then {} else {($variant): {
            monitors: $monitors, workspaces: $workspaces, anchor: $anchor}} end) },
        matchPolicy: {identities: $identities},
        createdAt: $now,
        updatedAt: $now
      }]), activeProfileId: $id}' <<<"$store")
  fi

  profile_store_save "$store" || return 1
  rm -f "$runtime_root/auto-applied.json"
  # The v1 backup has now been superseded by a confirmed v2 profile.
  rm -f "$layout_file"
}

# --- Single-entry Undo --------------------------------------------------------

write_undo_entry() {
  local previous="$1" previous_ws="$2" confirmed="$3" confirmed_ws="$4"
  local anchor="${5:-}" previous_active="${6:-}"
  local snapshot names identities now stage

  [[ -n $previous_ws ]] || previous_ws='{}'
  [[ -n $confirmed_ws ]] || confirmed_ws='{}'
  # A no-op Keep must not erase an older useful Undo entry.
  if jq -en --argjson a "$previous" --argjson b "$confirmed" \
      --argjson aw "$previous_ws" --argjson bw "$confirmed_ws" \
      '$a == $b and $aw == $bw' >/dev/null; then
    return 0
  fi

  snapshot=$(monitor_snapshot) || return 1
  names=$(jq -c '[.topology[].name] | sort' <<<"$snapshot")
  identities=$(profile_store_identities "$snapshot") || return 1
  now=$(profile_store_iso_now)

  umask 077
  mkdir -p "$state_root"
  stage=$(mktemp "$state_root/.undo.XXXXXX") || return 1
  if jq -cn --argjson previous "$previous" --argjson previousWs "$previous_ws" \
      --argjson confirmed "$confirmed" --argjson confirmedWs "$confirmed_ws" \
      --arg anchor "$anchor" --arg previousActive "$previous_active" \
      --argjson names "$names" \
      --argjson identities "$identities" --arg now "$now" '
      {
        schemaVersion: 1,
        capturedAt: $now,
        connectedSet: $names,
        identities: $identities,
        anchor: $anchor,
        previousActiveProfileId: $previousActive,
        previousTopology: $previous,
        previousWorkspaces: $previousWs,
        confirmedTopology: $confirmed,
        confirmedWorkspaces: $confirmedWs
      }
    ' >"$stage"; then
    mv "$stage" "$undo_file"
  else
    rm -f "$stage"
    return 1
  fi
}

undo_status() {
  local entry snapshot names current current_ws
  if [[ ! -r $undo_file ]]; then
    printf '%s\n' '{"available":false,"reason":"No confirmed layout is available to undo."}'
    return 0
  fi
  if ! jq -e '
    .schemaVersion == 1 and
    (.connectedSet | type == "array") and
    (.previousTopology | type == "array" and length > 0) and
    (.confirmedTopology | type == "array" and length > 0) and
    (.previousWorkspaces | type == "object") and
    (.confirmedWorkspaces | type == "object")
  ' "$undo_file" >/dev/null 2>&1; then
    printf '%s\n' '{"available":false,"reason":"Saved Undo entry is unreadable."}'
    return 0
  fi
  entry=$(<"$undo_file")
  snapshot=$(monitor_snapshot) || {
    printf '%s\n' '{"available":false,"reason":"Could not inspect the connected displays."}'
    return 0
  }
  names=$(jq -c '[.topology[].name] | sort' <<<"$snapshot")
  if [[ $(jq -c '.connectedSet | sort' <<<"$entry") != "$names" ]]; then
    printf '%s\n' '{"available":false,"reason":"The connected display set changed since this layout was confirmed."}'
    return 0
  fi
  current=$(snapshot_payload "$snapshot") || {
    printf '%s\n' '{"available":false,"reason":"Could not read the current display layout."}'
    return 0
  }
  current_ws=$(capture_workspace_payload 2>/dev/null || printf '{}')

  jq -cn --argjson entry "$entry" --argjson current "$current" \
    --argjson currentWs "$current_ws" '
    def withoutVrr: map(del(.vrr));
    (($current | withoutVrr) == ($entry.confirmedTopology | withoutVrr)
      and $currentWs == $entry.confirmedWorkspaces) as $confirmedActive
    | (($current | withoutVrr) == ($entry.previousTopology | withoutVrr)
      and $currentWs == $entry.previousWorkspaces) as $alreadyUndone
    | if $confirmedActive then
        {available: true, reason: "",
         label: "Restore the layout from before this change.",
         capturedAt: $entry.capturedAt}
      elif $alreadyUndone then
        {available: false, reason: "This layout has already been undone."}
      else
        {available: false,
         reason: "The display layout changed since this change was saved."}
      end
  '
}

# Preview the previous layout through the normal confirmation transaction. The
# entry is consumed only when that preview is Kept.
undo_last_layout() {
  local origin_screen="${1:-}" origin_workspace="${2:-0}"
  local current_workspaces="${3:-}" entry available snapshot previous id store="" undo_monitors

  [[ -z $origin_screen || $origin_screen =~ ^[A-Za-z0-9._:-]+$ ]] || return 2
  [[ $origin_workspace =~ ^[0-9]+$ ]] || return 2
  [[ -z $current_workspaces ]] || validate_workspace_payload "$current_workspaces" || return 2

  available=$(undo_status) || return 1
  if [[ $(jq -r '.available' <<<"$available") != true ]]; then
    jq -r '.reason' <<<"$available" >&2
    return 7
  fi
  entry=$(<"$undo_file")
  snapshot=$(monitor_snapshot) || return 2
  previous=$(snapshot_payload "$snapshot") || return 2
  undo_monitors=$(jq -c '.previousTopology' <<<"$entry")
  if profile_store_load; then
    store=$(<"$(profile_store_file)")
    previous=$(enrich_vrr_from_active_profile "$previous" "$store") || return 2
    undo_monitors=$(enrich_vrr_missing_from_active_profile "$undo_monitors" "$store") || return 2
  fi

  validate_payload "$undo_monitors" \
    && validate_workspace_payload "$(jq -c '.previousWorkspaces // {}' <<<"$entry")" || {
    echo "The saved Undo layout is no longer valid" >&2
    return 2
  }

  id="undo-$(date +%s%N)"
  event_journal_append restore undo-preview "Undo preview started"
  preview_layout "$id" "$undo_monitors" "$previous" \
    "$(jq -c '.previousWorkspaces // {}' <<<"$entry")" topology \
    "$(jq -r '.anchor // ""' <<<"$entry")" "" "$origin_screen" "$origin_workspace" || return
  printf '%s\n' '1' >"$runtime_root/$id/undo-entry"
  printf '{"status":"preview","transactionId":"%s"}\n' "$id"
}

apply_profile_topology() {
  local profile="$1" snapshot="${2:-}"
  local monitors workspaces
  monitors=$(jq -c '.topology.monitors' <<<"$profile")
  workspaces=$(jq -c '.topology.workspaces // {}' <<<"$profile")
  validate_payload "$monitors" && validate_workspace_payload "$workspaces" || {
    echo "Invalid saved display profile" >&2
    return 2
  }
  if [[ -z $snapshot ]] || ! topology_matches_snapshot "$monitors" "$snapshot"; then
    apply_payload_settled "$monitors"
  fi
  apply_workspace_payload "$workspaces"
}

# Hyprland does not report the per-output VRR policy. When the active profile
# records one, use it as the best available readback for the before-state so
# Revert, timeout and automatic recovery can restore the confirmed policy.
enrich_vrr_from_active_profile() {
  local previous="$1" store="$2"
  [[ -n $store ]] || {
    printf '%s\n' "$previous"
    return 0
  }
  jq -c --argjson previous "$previous" --argjson store "$store" '
    ([$store.profiles[] | select(.id == $store.activeProfileId)][0]
      .topology.monitors // []) as $monitors
    | ($monitors | map(select((.vrr // null) != null)
        | {key: .name, value: .vrr}) | from_entries) as $policies
    | $previous | map(if $policies[.name] != null
        then . + {vrr: $policies[.name]} else . end)
  ' <<<"$previous"
}

# A saved profile that predates VRR must not reset the current policy. Fill
# only missing policy fields from the best available active-profile readback.
enrich_vrr_missing_from_active_profile() {
  local proposed="$1" store="$2"
  [[ -n $store ]] || {
    printf '%s\n' "$proposed"
    return 0
  }
  jq -c --argjson proposed "$proposed" --argjson store "$store" '
    ([$store.profiles[] | select(.id == $store.activeProfileId)][0]
      .topology.monitors // []) as $monitors
    | ($monitors | map(select((.vrr // null) != null)
        | {key: .name, value: .vrr}) | from_entries) as $policies
    | $proposed | map(if (.vrr // null) == null and $policies[.name] != null
        then . + {vrr: $policies[.name]} else . end)
  ' <<<"$proposed"
}

# Turn a normalized snapshot into the payload shape used for previews and
# persisted profiles, preserving disabled outputs.
snapshot_payload() {
  jq -c '[.topology[] | if .enabled == false then {name, enabled:false} else
    . as $t | (.mode | capture("^(?<w>[0-9]+)x(?<h>[0-9]+)@(?<r>[0-9.]+)$")) as $m
    | {name:$t.name,x:$t.x,y:$t.y,width:($m.w|tonumber),height:($m.h|tonumber),refreshRate:($m.r|tonumber),scale:$t.scale,transform:$t.transform}
      + (if $t.mirrorOf then {mirrorOf:$t.mirrorOf} else {} end)
      + (if ($t.vrr // null) == null then {} else {vrr:$t.vrr} end) end]' <<<"$1"
}

# Automatic restoration is a preview, never an implicit Keep. The runtime
# generation fence survives per-screen widget recreation and Undo/watchdog.
# Observing a different connected set re-arms it, even when that set is unknown
# or editing/busy prevents restoration. Skipped generations are not retried.
# Automatic restore must never fight the user. A pause lasts until the connected
# monitors change; the off switch lasts until a layout is kept.
pause_auto_restore() {
  [[ -z $1 ]] || printf '%s\n' "$1" >"$runtime_root/restore-paused"
}

restore_off_file() {
  printf '%s/restore-off\n' "$state_root"
}

auto_restore_layout() {
  local expected="$1" permission="$2" lid="${3:-}" rearm="${4:-}"
  local snapshot generation fence status store profile monitors previous id
  local names rules chosen filtered reason
  snapshot=$(monitor_snapshot) || return 2
  generation=$(jq -r .hardwareGeneration <<<"$snapshot")
  [[ $generation == "$expected" ]] || return 0
  if [[ -f $runtime_root/restore-paused && $(<"$runtime_root/restore-paused") != "$generation" ]]; then
    rm -f "$runtime_root/restore-paused" "$runtime_root/reload-restore"
  fi
  fence=$generation
  [[ -z $lid ]] || fence="$generation:$lid"
  # A config reload drops runtime monitor rules, so it re-arms the same generation.
  [[ $rearm == rearm || ! -f $runtime_root/auto-generation || $(<"$runtime_root/auto-generation") != "$fence" ]] || return 0
  printf '%s\n' "$fence" >"$runtime_root/auto-generation"
  [[ $permission == allow ]] || return 0
  [[ ! -e $(restore_off_file) && ! -f $runtime_root/restore-paused ]] || return 0
  has_active_transaction && return 0
  profile_store_load || return 0
  store=$(profile_store_confirmed "$(<"$(profile_store_file)")") || return 2

  chosen=""
  if [[ -n $lid ]]; then
    names=$(jq -c '[.topology[].name] | sort' <<<"$snapshot")
    if lid_rules_load; then
      rules=$(<"$(lid_rules_file)")
      if [[ $(jq -r '.enabled' <<<"$rules") == true ]]; then
        chosen=$(lid_rule_profile_id "$rules" "$names" "$lid")
        if [[ -z $chosen ]]; then
          event_journal_append lid no-profile "Lid rule has no usable profile for the current state"
          return 0
        fi
        filtered=$(jq -c --arg id "$chosen" '
          {schemaVersion, activeProfileId: $id,
           profiles: [.profiles[] | select(.id == $id)]}
        ' <<<"$store")
        status=$(profile_store_status "$filtered" "$snapshot") || return 2
        reason=$(jq -r '.status' <<<"$status")
        if [[ $(jq -r '.legacyConnectorOnly' <<<"$status") == true || $reason != exact ]]; then
          event_journal_append lid not-exact "Lid rule profile is not an exact display match"
          return 0
        fi
        profile=$(jq -c --arg id "$chosen" '.profiles[] | select(.id == $id)' <<<"$store")
        monitors=$(jq -c .topology.monitors <<<"$profile")
        if [[ $lid == closed ]] && ! lid_profile_output_is_usable "$monitors"; then
          event_journal_append lid no-external "Closed-lid rule has no enabled external output"
          return 0
        fi
        event_journal_append lid rule-applied "Lid rule selected a saved profile"
      fi
    fi
  fi

  if [[ -z $chosen ]]; then
    status=$(profile_store_status "$store" "$snapshot") || return 2
    jq -e '.status == "exact" and .legacyConnectorOnly == false and (.matches | length > 0) and all(.matches[]; .status == "exact")' <<<"$status" >/dev/null || return 0
    chosen=$(jq -r .profileId <<<"$status")
    profile=$(jq -c --arg id "$chosen" '.profiles[] | select(.id == $id)' <<<"$store")
    monitors=$(jq -c .topology.monitors <<<"$profile")
  fi

  monitors=$(enrich_vrr_missing_from_active_profile "$monitors" "$store") || return 2
  topology_matches_snapshot "$monitors" "$snapshot" && return 0
  validate_proposal "$monitors" "$snapshot" || return 0
  previous=$(snapshot_payload "$snapshot") || return 2
  previous=$(enrich_vrr_from_active_profile "$previous" "$store") || return 2
  # Two reload restores in a row mean someone is reloading to get out of this
  # layout, which the documentation tells them to do.
  if [[ $rearm == rearm ]]; then
    local last_at="" last_generation="" now
    now=$(date +%s)
    [[ ! -f $runtime_root/reload-restore ]] || read -r last_at last_generation <"$runtime_root/reload-restore"
    if [[ $last_generation == "$generation" ]] \
        && (( now - last_at < ${RESTORE_RELOAD_WINDOW:-60} )); then
      pause_auto_restore "$generation"
      event_journal_append restore paused "Automatic restore paused after repeated reloads"
      omarchy notification send -u normal -t 15000 "Display restore paused" \
        "It resumes when you keep a layout or reconnect a display." >/dev/null 2>&1 || true
      return 0
    fi
    printf '%s %s\n' "$now" "$generation" >"$runtime_root/reload-restore"
  fi
  id="auto-$(date +%s%N)"
  preview_layout "$id" "$monitors" "$previous" "$(jq -c '.topology.workspaces // {}' <<<"$profile")" topology "$(jq -r '.topology.anchor // ""' <<<"$profile")" "" "" 0 "$generation" || return
  if finish_auto_restore "$id" "$chosen"; then
    event_journal_append restore auto-applied "Saved profile restored"
    omarchy notification send -u normal -t 15000 "Display profile restored — Undo" \
      "Click to go back to the previous arrangement." \
      --exec bash "$script_path" restore-undo "$id" >/dev/null 2>&1 || true
    return 0
  fi
  # The screens did not end up as saved: leave the 15-second preview running.
  event_journal_append restore auto-preview "Automatic profile restore previewed"
  # Installed omarchy-notification-send supports ONE persisted argv click
  # action, not action buttons. Use two explicit, independently actionable
  # entries. Neither dismissing nor opening a notification confirms anything.
  omarchy notification send -u normal -t 15000 "Display profile restored — Undo" \
    "Click to undo this preview. It rolls back automatically unless you Keep." \
    --exec bash "$script_path" restore-undo "$id" >/dev/null 2>&1 || true
  omarchy notification send -u normal -t 15000 "Display profile restored — Open" \
    "Open Monitor Studio to review and Keep. The 15-second safety timer is still running." \
    --exec omarchy shell omarchy.monitor open >/dev/null 2>&1 || true
}

# Confirm an automatic restore of an exact, trusted profile without a countdown.
# The saved profile is never rewritten here. Fails, leaving the preview and its
# watchdog in place, unless the live screens match the saved layout.
finish_auto_restore() {
  local id="$1" chosen="$2" dir="$runtime_root/$1"
  local proposed previous workspaces previous_workspaces anchor base_active confirmed
  proposed=$(<"$dir/proposed.json")
  previous=$(<"$dir/previous.json")
  workspaces=$(<"$dir/workspaces.json")
  previous_workspaces=$(<"$dir/previous-workspaces.json")
  base_active=$(<"$dir/base-active-profile")
  anchor=$(<"$dir/anchor.json")
  wait_for_topology "$proposed" || return 1
  claim_transaction "$dir" || return 1
  unsaved_workspaces=$workspaces
  unsaved_previous=$previous_workspaces
  unsaved_layout=$proposed
  if ! apply_workspace_payload "$workspaces" || ! profile_store_select "$chosen"; then
    release_claim
    unsaved_workspaces=""
    return 1
  fi
  unsaved_workspaces=""
  jq -cn --arg id "$id" --argjson proposed "$proposed" --argjson previous "$previous" \
    --argjson previousWorkspaces "$previous_workspaces" --arg baseActive "$base_active" \
    '{id: $id, proposed: $proposed, previous: $previous,
      previousWorkspaces: $previousWorkspaces, baseActive: $baseActive}' \
    >"$runtime_root/auto-applied.json"
  confirmed=$(capture_workspace_payload 2>/dev/null || printf '{}')
  write_undo_entry "$previous" "$previous_workspaces" \
    "$proposed" "$confirmed" "$anchor" "$base_active" || true
  cleanup_transaction "$dir"
}

# Undo from the notification of an already applied restore. Does nothing if a
# newer restore, a pending preview or a later change has replaced it.
undo_auto_restore() {
  local record="$runtime_root/auto-applied.json" snapshot base_active
  [[ -f $record && $(jq -r .id "$record") == "$1" ]] || return 0
  has_active_transaction && return 0
  snapshot=$(monitor_snapshot) || return 1
  topology_matches_snapshot "$(jq -c .proposed "$record")" "$snapshot" || return 0
  apply_payload_settled "$(jq -c .previous "$record")" || return 1
  apply_workspace_payload "$(jq -c .previousWorkspaces "$record")" || true
  pause_auto_restore "$(monitor_snapshot | jq -r .hardwareGeneration)"
  base_active=$(jq -r .baseActive "$record")
  [[ -z $base_active ]] || profile_store_select "$base_active" || true
  rm -f "$record"
  event_journal_append restore undone "Automatic profile restore undone"
}

# Explicitly preview a saved profile through the same 15-second transaction as
# an edited layout. Only an exact, strongly identified connected set qualifies;
# moved, weak, ambiguous, connector-only and unknown sets stay out.
# Prints {"status":"preview","transactionId":...} or {"status":"noop"}.
profile_preview_layout() {
  local id="$1" origin_screen="${2:-}" origin_workspace="${3:-0}"
  local current_workspaces="${4:-}" store profile snapshot filtered status
  local monitors workspaces anchor previous transaction_id reason vrr_change

  [[ -z $origin_screen || $origin_screen =~ ^[A-Za-z0-9._:-]+$ ]] || return 2
  [[ $origin_workspace =~ ^[0-9]+$ ]] || return 2
  [[ -z $current_workspaces ]] || validate_workspace_payload "$current_workspaces" || return 2

  if [[ ! -e $(profile_store_file) ]]; then
    event_journal_append profile no-profiles "Profile preview refused: no saved profiles"
    echo "No saved display profiles yet" >&2
    return 3
  fi
  profile_store_load || {
    event_journal_append profile unreadable "Profile preview refused: store unreadable"
    echo "Saved display profile store is unreadable; nothing was applied" >&2
    return 3
  }
  store=$(<"$(profile_store_file)")
  profile=$(profile_store_has_id "$store" "$id" \
    && jq -c --arg id "$id" '.profiles[] | select(.id == $id)' <<<"$store") \
    || profile=""
  if [[ -z $profile ]]; then
    echo "Selected display profile does not exist" >&2
    return 2
  fi
  snapshot=$(monitor_snapshot) || return 2
  filtered=$(jq -c --arg id "$id" '
    {schemaVersion, activeProfileId: $id,
     profiles: [.profiles[] | select(.id == $id)]}
  ' <<<"$store")
  status=$(profile_store_status "$filtered" "$snapshot") || return 1
  if [[ $(jq -r '.legacyConnectorOnly' <<<"$status") == true ]]; then
    event_journal_append profile legacy "Profile preview refused: identity evidence missing"
    echo "This profile predates display identity tracking. Save it again from the current displays before previewing." >&2
    return 7
  fi
  reason=$(jq -r '.status' <<<"$status")
  if [[ $reason != exact ]]; then
    event_journal_append profile "not-exact" "Profile preview refused: ${reason} display match"
    echo "This profile is a ${reason} match, not an exact match for the connected displays. Preview requires an exact, strongly identified display set." >&2
    return 7
  fi

  monitors=$(jq -c '.topology.monitors' <<<"$profile")
  monitors=$(enrich_vrr_missing_from_active_profile "$monitors" "$store") || return 2
  workspaces=$(jq -c '.topology.workspaces // {}' <<<"$profile")
  anchor=$(jq -r '.topology.anchor // ""' <<<"$profile")
  validate_payload "$monitors" && validate_workspace_payload "$workspaces" || {
    echo "Invalid saved display profile" >&2
    return 2
  }

  vrr_change=$(jq -cn --argjson requested "$monitors" --argjson store "$store" '
    ([$store.profiles[] | select(.id == $store.activeProfileId)][0]
      .topology.monitors // []) as $active
    | ($active | map(select((.vrr // null) != null)
        | {key: .name, value: .vrr}) | from_entries) as $policies
    | any($requested[];
        ($policies[.name] // null) != null and (.vrr // null) != null
        and $policies[.name] != .vrr)
  ')
  if topology_matches_snapshot "$monitors" "$snapshot" \
      && [[ $vrr_change != true ]] \
      && [[ -z $current_workspaces || $workspaces == '{}' \
            || $(jq -en --argjson a "$workspaces" --argjson b "$current_workspaces" \
                 '$a == $b') == true ]]; then
    profile_store_select "$id" || return 1
    event_journal_append profile no-op "Saved profile already matched the live layout"
    printf '%s\n' '{"status":"noop"}'
    return 0
  fi

  validate_proposal "$monitors" "$snapshot" || {
    event_journal_append profile unavailable "Profile preview refused: mode unavailable"
    echo "This profile uses a mode or output that is not available right now" >&2
    return 7
  }
  previous=$(snapshot_payload "$snapshot") || return 2
  previous=$(enrich_vrr_from_active_profile "$previous" "$store") || return 2
  event_journal_append profile exact "Profile preview started for an exact display match"
  transaction_id="profile-$(date +%s%N)"
  preview_layout "$transaction_id" "$monitors" "$previous" "$workspaces" \
    topology "$anchor" "" "$origin_screen" "$origin_workspace" || return
  printf '%s\n' "$id" >"$runtime_root/$transaction_id/profile-id"
  printf '{"status":"preview","transactionId":"%s"}\n' "$transaction_id"
}

restore_layout() {
  local snapshot names store status profile_id profile
  has_active_transaction && return 0

  snapshot=$(monitor_snapshot) || return 2
  names=$(jq -c '[.topology[].name] | sort' <<<"$snapshot")

  if [[ -e $(profile_store_file) ]]; then
    profile_store_load || {
      echo "Saved display profile store is unreadable; not applied" >&2
      return 3
    }
    store=$(profile_store_confirmed "$(<"$(profile_store_file)")") || return 3
    status=$(profile_store_status "$store" "$snapshot") || return 3
    profile_id=$(jq -r '.profileId' <<<"$status")
    if [[ $(jq -r '.status' <<<"$status") != exact || -z $profile_id ]]; then
      echo "Saved profile match is $(jq -r '.status' <<<"$status"); confirmation required; not applied" >&2
      return 3
    fi
    profile=$(jq -c --arg id "$profile_id" '.profiles[] | select(.id == $id)' <<<"$store")
    apply_profile_topology "$profile" "$snapshot"
    return
  fi

  if [[ -r $layout_file ]]; then
    if ! store=$(profile_store_import_v1 "$(<"$layout_file")" "$names"); then
      echo "Legacy layout does not match the current displays; not applied" >&2
      return 3
    fi
    profile_store_save "$store"
    profile=$(jq -c '.profiles[0]' <<<"$store")
    apply_profile_topology "$profile" "$snapshot"
    return
  fi
}

# Omarchy renders one bar widget per screen. Their Component.onCompleted hooks
# can all request restore together, so serialize snapshot/check/apply as one
# transaction. Later callers observe the first caller's applied topology and
# take the idempotent path above.
restore_layout_locked() {
  (
    flock -x 9
    restore_layout
  ) 9>"$runtime_root/restore.lock"
}

cleanup_transaction() {
  local transaction_dir="$1"
  rm -f "$transaction_dir/proposed.json" "$transaction_dir/previous.json" \
    "$transaction_dir/workspaces.json" "$transaction_dir/previous-workspaces.json" \
    "$transaction_dir/base-active-profile" "$transaction_dir/expires-at" \
    "$transaction_dir/scope" "$transaction_dir/version" "$transaction_dir/anchor.json" \
    "$transaction_dir/variant.json" "$transaction_dir/origin-screen" \
    "$transaction_dir/origin-workspace" "$transaction_dir/profile-id" \
    "$transaction_dir/undo-entry" \
    "$transaction_dir/base-hardware-generation" "$transaction_dir/base-snapshot-generation"
  rmdir "$transaction_dir/claim" 2>/dev/null || true
  rmdir "$transaction_dir" 2>/dev/null || true
}

cleanup_expired_transactions() {
  local transaction_dir expires_at now
  now=$(date +%s)
  for transaction_dir in "$runtime_root"/*; do
    [[ -f $transaction_dir/expires-at ]] || continue
    expires_at=$(<"$transaction_dir/expires-at")
    [[ $expires_at =~ ^[0-9]+$ ]] || continue
    (( expires_at <= now )) && cleanup_transaction "$transaction_dir"
  done
}

transaction_is_active() {
  local transaction_dir="$1"
  [[ -d $transaction_dir \
    && $(cat "$transaction_dir/version" 2>/dev/null) == 2 \
    && -f $transaction_dir/proposed.json \
    && -f $transaction_dir/previous.json \
    && -f $transaction_dir/workspaces.json \
    && -f $transaction_dir/anchor.json \
    && -f $transaction_dir/base-hardware-generation \
    && -f $transaction_dir/base-snapshot-generation \
    && -f $transaction_dir/expires-at \
    && -f $transaction_dir/scope ]]
}

transaction_is_pending() {
  local transaction_dir="$1"
  [[ ! -e $transaction_dir/claim ]] && transaction_is_active "$transaction_dir"
}

has_active_transaction() {
  local transaction_dir expires_at now
  now=$(date +%s)
  for transaction_dir in "$runtime_root"/*; do
    transaction_is_active "$transaction_dir" || continue
    expires_at=$(<"$transaction_dir/expires-at")
    [[ $expires_at =~ ^[0-9]+$ ]] || continue
    (( expires_at > now )) && return 0
  done
  return 1
}

has_pending_transaction() {
  local transaction_dir
  for transaction_dir in "$runtime_root"/*; do
    transaction_is_pending "$transaction_dir" && return 0
  done
  return 1
}

pending_transaction() {
  local transaction_dir transaction_id expires_at scope origin_workspace now remaining
  local profile_id
  local best_id="" best_scope="" best_origin_screen="" best_origin_workspace=0 best_expiry=0
  local best_profile_id=""

  now=$(date +%s)
  for transaction_dir in "$runtime_root"/*; do
    transaction_is_pending "$transaction_dir" || continue
    transaction_id=${transaction_dir##*/}
    validate_id "$transaction_id" || continue
    expires_at=$(<"$transaction_dir/expires-at")
    scope=$(<"$transaction_dir/scope")
    [[ $expires_at =~ ^[0-9]+$ && $scope =~ ^(layout|settings|topology)$ ]] || continue
    (( expires_at > now && expires_at > best_expiry )) || continue
    best_id=$transaction_id
    best_scope=$scope
    best_origin_screen=$(cat "$transaction_dir/origin-screen" 2>/dev/null || true)
    origin_workspace=$(cat "$transaction_dir/origin-workspace" 2>/dev/null || printf '0')
    [[ $origin_workspace =~ ^[0-9]+$ ]] || origin_workspace=0
    best_origin_workspace=$origin_workspace
    profile_id=$(cat "$transaction_dir/profile-id" 2>/dev/null || true)
    validate_id "$profile_id" || profile_id=""
    best_profile_id=$profile_id
    best_expiry=$expires_at
  done

  if [[ -z $best_id ]]; then
    printf '{}\n'
    return
  fi

  remaining=$((best_expiry - now))
  jq -cn --arg id "$best_id" --arg scope "$best_scope" \
    --arg originScreen "$best_origin_screen" --arg profileId "$best_profile_id" \
    --argjson originWorkspace "$best_origin_workspace" \
    --argjson remainingSeconds "$remaining" \
    '{id: $id, scope: $scope, remainingSeconds: $remainingSeconds,
      originScreen: $originScreen, originWorkspace: $originWorkspace,
      profileId: $profileId}'
}

claim_transaction() {
  mkdir "$1/claim" 2>/dev/null || return 1
  # Any exit, including a failed command under set -e, must give the claim back,
  # or neither Revert nor the countdown can touch the transaction again.
  held_claim="$1/claim"
  trap release_claim EXIT
}

# Set unsaved_workspaces before applying workspace rules that are not saved yet.
release_claim() {
  if [[ -n ${unsaved_workspaces:-} ]]; then
    restore_workspaces "$unsaved_workspaces" "$unsaved_previous" "$unsaved_layout" || true
  fi
  rmdir "$held_claim" 2>/dev/null || true
}

restore_workspaces() {
  local applied="$1" previous="$2" layout="$3"
  # A rule cannot be removed at runtime, so reload when the change added one.
  if ! jq -ne --argjson a "$applied" --argjson p "$previous" \
      '($a | keys) - ($p | keys) == []' >/dev/null; then
    hyprctl reload >/dev/null
    apply_payload_settled "$layout" || true
  fi
  apply_workspace_payload "$previous"
}

preview_layout() {
  local transaction_id="$1"
  local proposed="$2"
  local previous="$3"
  local workspaces="$4"
  local scope="${5:-layout}"
  local anchor="${6:-}"
  local variant="${7:-}"
  local origin_screen="${8:-}"
  local origin_workspace="${9:-0}"
  local expected_generation="${10:-}"
  local duration="${LAYOUT_CONFIRM_SECONDS:-15}"
  local transaction_dir="$runtime_root/$transaction_id"
  local snapshot previous_workspaces base_active

  [[ $scope =~ ^(layout|settings|topology)$ && $duration =~ ^[0-9]+$ ]] || return 2
  [[ -z $anchor || $anchor =~ ^[A-Za-z0-9._:-]+$ ]] || return 2
  [[ -z $variant || $variant =~ ^(internal|external|extend|duplicate)$ ]] || return 2
  [[ -z $origin_screen || $origin_screen =~ ^[A-Za-z0-9._:-]+$ ]] || return 2
  [[ $origin_workspace =~ ^[0-9]+$ ]] || return 2
  validate_payload "$proposed" && validate_payload "$previous" \
    && validate_workspace_payload "$workspaces" || {
    echo "Invalid display layout" >&2
    return 2
  }

  cleanup_expired_transactions
  if has_pending_transaction; then
    echo "A display confirmation is already pending" >&2
    return 3
  fi
  if ! mkdir "$transaction_dir" 2>/dev/null; then
    echo "A display confirmation is already pending" >&2
    return 3
  fi
  # Expand the path now: by the time a RETURN trap fires, this function's
  # locals are already gone and "$transaction_dir" would be unbound.
  trap 'cleanup_transaction '"${transaction_dir@Q}"'' RETURN
  snapshot=$(monitor_snapshot) || return 2
  if [[ -n $expected_generation && $(jq -r .hardwareGeneration <<<"$snapshot") != "$expected_generation" ]]; then
    echo "Displays changed before automatic restore; preview not applied" >&2
    return 7
  fi
  if ! validate_proposal "$proposed" "$snapshot"; then
    echo "Proposed display layout is not applicable to the current outputs" >&2
    return 7
  fi
  previous_workspaces=$(capture_workspace_payload 2>/dev/null || printf '{}')
  base_active=$(current_active_profile_id 2>/dev/null || true)
  printf '%s\n' "$proposed" >"$transaction_dir/proposed.json"
  printf '%s\n' "$previous" >"$transaction_dir/previous.json"
  printf '%s\n' "$workspaces" >"$transaction_dir/workspaces.json"
  printf '%s\n' "$previous_workspaces" >"$transaction_dir/previous-workspaces.json"
  printf '%s\n' "$base_active" >"$transaction_dir/base-active-profile"
  printf '%s\n' '2' >"$transaction_dir/version"
  printf '%s\n' "$anchor" >"$transaction_dir/anchor.json"
  printf '%s\n' "$variant" >"$transaction_dir/variant.json"
  printf '%s' "$snapshot" | jq -r .hardwareGeneration >"$transaction_dir/base-hardware-generation"
  printf '%s' "$snapshot" | jq -r .snapshotGeneration >"$transaction_dir/base-snapshot-generation"
  printf '%s\n' "$(( $(date +%s) + duration ))" >"$transaction_dir/expires-at"
  printf '%s\n' "$scope" >"$transaction_dir/scope"
  printf '%s\n' "$origin_screen" >"$transaction_dir/origin-screen"
  printf '%s\n' "$origin_workspace" >"$transaction_dir/origin-workspace"
  local apply_status=0 live_snapshot=""
  apply_payload "$proposed" || apply_status=$?
  if (( apply_status != 0 )); then
    event_journal_append preview failed "Preview apply was rejected"
    # A two-step mirror apply can fail on the second compositor call after the
    # first call already mutated live outputs (status 9), and a multi-statement
    # eval can also leave partial changes. Restore the previous topology before
    # deleting the transaction so a rejected preview never leaves dirty state.
    if (( apply_status == 9 )) \
        || ! live_snapshot=$(monitor_snapshot 2>/dev/null) \
        || ! topology_matches_snapshot "$previous" "$live_snapshot"; then
      apply_payload_settled "$previous" >/dev/null 2>&1 \
        || hyprctl reload >/dev/null 2>&1 || true
    fi
    cleanup_transaction "$transaction_dir"
    trap - RETURN
    return 1
  fi
  local applied_snapshot
  if ! applied_snapshot=$(wait_for_mirror_topology "$proposed"); then
    echo "Compositor did not resolve the requested mirror topology; preview reverted" >&2
    event_journal_append preview failed "Mirror topology was not resolved"
    apply_payload_settled "$previous" >/dev/null 2>&1 \
      || hyprctl reload >/dev/null 2>&1 || true
    cleanup_transaction "$transaction_dir"
    trap - RETURN
    return 8
  fi
  trap - RETURN

  if [[ ${LAYOUT_WATCHDOG_DISABLED:-0} != 1 ]]; then
    setsid -f bash "$script_path" watchdog "$transaction_id" "$duration" \
      >/dev/null 2>&1 9>&-
  fi
}

keep_layout() {
  local transaction_dir="$runtime_root/$1"
  local profile_choice="${2:-auto}" source_profile_id="${3:-}"
  if [[ ! -d $transaction_dir ]]; then
    echo "Time ran out before Keep; the previous layout was restored" >&2
    return 6
  fi
  if [[ ! -f $transaction_dir/version ]]; then
    echo "Legacy display confirmation cannot be kept; it remains recoverable by reload" >&2
    return 6
  fi
  [[ -f $transaction_dir/proposed.json && -f $transaction_dir/previous.json ]] || return 4
  claim_transaction "$transaction_dir" || return 5

  local proposed previous workspaces previous_workspaces anchor variant base_hardware snapshot confirmed
  local confirmed_payload confirmed_workspaces base_active previous_active
  proposed=$(<"$transaction_dir/proposed.json")
  previous=$(<"$transaction_dir/previous.json")
  workspaces=$(<"$transaction_dir/workspaces.json")
  previous_workspaces=$(cat "$transaction_dir/previous-workspaces.json" 2>/dev/null || printf '{}')
  base_active=$(cat "$transaction_dir/base-active-profile" 2>/dev/null || true)
  anchor=$(<"$transaction_dir/anchor.json")
  variant=$(cat "$transaction_dir/variant.json" 2>/dev/null || true)
  base_hardware=$(<"$transaction_dir/base-hardware-generation")

  snapshot=$(monitor_snapshot)
  if [[ $(jq -r .hardwareGeneration <<<"$snapshot") != "$base_hardware" ]]; then
    echo "Displays changed during confirmation; Keep rejected" >&2
    rmdir "$transaction_dir/claim" 2>/dev/null || true
    return 7
  fi

  # Preview already applied this topology. Persist it without bouncing through
  # the fallback config, which would cause a second DRM modeset and recreate
  # screen-backed shell widgets. If the compositor drifted during confirmation,
  # repair it with the same runtime transaction instead of a full reload.
  if ! topology_matches_snapshot "$proposed" "$snapshot"; then
    if ! apply_payload_settled "$proposed"; then
      rmdir "$transaction_dir/claim" 2>/dev/null || true
      return 1
    fi
    # Still the old layout after waiting means the change never took. Any other
    # difference is a compositor adjustment, reconciled below.
    # VRR is left out: hardware may refuse it while the layout itself applies.
    if ! wait_for_topology "$(jq -c 'map(del(.vrr))' <<<"$proposed")" \
        && topology_matches_snapshot "$(jq -c 'map(del(.vrr))' <<<"$previous")" "$(monitor_snapshot)"; then
      echo "The screens did not switch to this layout; nothing was saved" >&2
      rmdir "$transaction_dir/claim" 2>/dev/null || true
      return 1
    fi
  fi
  unsaved_workspaces=$workspaces
  unsaved_previous=$previous_workspaces
  unsaved_layout=$proposed
  if ! apply_workspace_payload "$workspaces"; then
    return 1
  fi

  # Keeping an Undo restores the reconnect preference recorded with the entry.
  # Do this before persistence so the profile that was active briefly is left
  # untouched instead of being rewritten with the previous layout.
  undo_entry_present=false
  previous_active=""
  if [[ -f $transaction_dir/undo-entry ]]; then
    undo_entry_present=true
    previous_active=$(jq -r '.previousActiveProfileId // ""' "$undo_file" 2>/dev/null || true)
    if validate_id "$previous_active" && profile_store_load \
        && profile_store_has_id "$(<"$(profile_store_file)")" "$previous_active"; then
      profile_choice="update-profile"
      source_profile_id="$previous_active"
    fi
  fi

  # Keep persists only the confirmed, re-enumerated result.
  snapshot=$(monitor_snapshot)
  confirmed=$(reconcile_actual "$proposed" "$snapshot" "$previous")
  if [[ $(jq '.reasons | length' <<<"$confirmed") -gt 0 ]]; then
    jq -c '.reasons' <<<"$confirmed" >&2
  fi
  confirmed_payload=$(jq -c .payload <<<"$confirmed")
  if ! persist_state "$confirmed_payload" "$workspaces" \
      "$profile_choice" "$source_profile_id" "$anchor" "$variant"; then
    echo "Could not save the display profile; nothing was saved" >&2
    return 1
  fi
  unsaved_workspaces=""

  # A Kept Undo preview consumes the entry. Every other Keep records one new
  # recovery entry from the state that existed before this confirmation.
  if [[ $undo_entry_present == true ]]; then
    rm -f "$undo_file"
  else
    confirmed_workspaces=$(capture_workspace_payload 2>/dev/null || printf '{}')
    write_undo_entry "$previous" "$previous_workspaces" \
      "$confirmed_payload" "$confirmed_workspaces" "$anchor" "$base_active" || true
  fi
  rm -f "$runtime_root/restore-paused" "$runtime_root/reload-restore" "$(restore_off_file)"
  event_journal_append preview kept "Confirmed ${variant:-layout} display change"
  cleanup_transaction "$transaction_dir"
}

save_workspace_layout() {
  local monitors="$1"
  local workspaces="$2"
  local anchor="${3:-}"
  local previous_topology previous_workspaces confirmed_workspaces previous_active
  validate_payload "$monitors" && validate_workspace_payload "$workspaces" || {
    echo "Invalid workspace layout" >&2
    return 2
  }
  previous_topology=$(snapshot_payload "$(monitor_snapshot)") || return 1
  previous_workspaces=$(capture_workspace_payload 2>/dev/null || printf '{}')
  previous_active=$(current_active_profile_id 2>/dev/null || true)
  persist_state "$monitors" "$workspaces" auto "" "$anchor"
  hyprctl reload >/dev/null
  apply_payload_settled "$monitors"
  apply_workspace_payload "$workspaces"
  confirmed_workspaces=$(capture_workspace_payload 2>/dev/null || printf '{}')
  write_undo_entry "$previous_topology" "$previous_workspaces" \
    "$monitors" "$confirmed_workspaces" "$anchor" "$previous_active" || true
  event_journal_append preview kept "Saved workspace assignments"
}

revert_layout() {
  local transaction_dir="$runtime_root/$1"
  local reason="${2:-reverted}" scope=""
  [[ -f $transaction_dir/proposed.json && -f $transaction_dir/previous.json ]] || return 0
  claim_transaction "$transaction_dir" || return 0

  # Legacy transactions (no version file) still recover their previous live
  # geometry; they simply cannot be kept.
  local previous
  previous=$(<"$transaction_dir/previous.json")
  scope=$(cat "$transaction_dir/scope" 2>/dev/null || true)
  if ! apply_payload_settled "$previous"; then
    rmdir "$transaction_dir/claim" 2>/dev/null || true
    return 1
  fi
  # Undone or unconfirmed automatic restores must not come back on a reload.
  [[ $1 != auto-* ]] \
    || pause_auto_restore "$(cat "$transaction_dir/base-hardware-generation" 2>/dev/null || true)"
  event_journal_append preview "$reason" "Preview ${reason} for ${scope:-layout}"
  cleanup_transaction "$transaction_dir"
}

revert_pending_layout() {
  local transaction_dir expires_at best_dir="" best_expiry=0
  for transaction_dir in "$runtime_root"/*; do
    transaction_is_pending "$transaction_dir" || continue
    expires_at=$(<"$transaction_dir/expires-at")
    [[ $expires_at =~ ^[0-9]+$ ]] || continue
    if (( expires_at > best_expiry )); then
      best_dir=$transaction_dir
      best_expiry=$expires_at
    fi
  done
  [[ -n $best_dir ]] || return 0
  revert_layout "${best_dir##*/}"
}

cancel_stale_transaction() {
  local transaction_dir="$runtime_root/$1"
  transaction_is_pending "$transaction_dir" || return 4
  claim_transaction "$transaction_dir" || return 5

  local base_hardware snapshot current_hardware previous recovery
  base_hardware=$(<"$transaction_dir/base-hardware-generation")
  snapshot=$(monitor_snapshot) || {
    rmdir "$transaction_dir/claim" 2>/dev/null || true
    return 1
  }
  current_hardware=$(jq -r .hardwareGeneration <<<"$snapshot")
  if [[ $current_hardware == "$base_hardware" ]]; then
    rmdir "$transaction_dir/claim" 2>/dev/null || true
    echo "Displays are unchanged; confirmation remains pending" >&2
    return 7
  fi

  previous=$(<"$transaction_dir/previous.json")
  recovery=$(recovery_payload_for_snapshot "$previous" "$snapshot")
  if ! validate_payload "$recovery" || ! validate_proposal "$recovery" "$snapshot" \
      || ! apply_payload "$recovery"; then
    rmdir "$transaction_dir/claim" 2>/dev/null || true
    echo "Displays changed and safe preview recovery failed; confirmation remains recoverable" >&2
    return 1
  fi

  event_journal_append preview cancelled "Preview cancelled after a display change"
  cleanup_transaction "$transaction_dir"
  echo "Displays changed during confirmation; preview canceled" >&2
}

map_profile_to_current() {
  local id="$1" snapshot names store saved_names
  validate_id "$id" || return 2
  snapshot=$(monitor_snapshot) || return 2
  names=$(jq -c '[.topology[].name] | sort' <<<"$snapshot")
  profile_store_load || return 1
  store=$(<"$(profile_store_file)")
  profile_store_has_id "$store" "$id" || return 2
  saved_names=$(jq -c --arg id "$id" \
    '.profiles[] | select(.id == $id) | (.connectedSet // []) | sort' <<<"$store")
  if [[ $saved_names != "$names" ]]; then
    echo "This profile was saved for a different connector set and cannot be mapped to the current displays." >&2
    return 7
  fi
  profile_store_map_current "$id" "$snapshot" "$names" || return
  event_journal_append profile mapped "Profile identity mapped to the current displays"
}

# Hard ceiling for untrusted profile-import payloads (256 KiB).
IMPORT_MAX_BYTES=262144

import_profiles_from_file() {
  local payload_file="$1"
  local size previous_count=0 imported_store imported_count

  size=$(wc -c <"$payload_file")
  if (( size > IMPORT_MAX_BYTES )); then
    echo "Import payload is too large (maximum 256 KiB); nothing was saved" >&2
    return 2
  fi
  if (( size == 0 )) || ! grep -q '[^[:space:]]' "$payload_file"; then
    echo "The clipboard does not contain profile JSON." >&2
    return 2
  fi

  if profile_store_load; then
    previous_count=$(jq -r '.profiles | length' <"$(profile_store_file)")
  fi
  imported_store=$(profile_store_import_profiles_file "$payload_file") || {
    echo "Import file is invalid; nothing was saved" >&2
    return 2
  }
  profile_store_save "$imported_store"
  imported_count=$(( $(jq -r '.profiles | length' <<<"$imported_store") - previous_count ))
  event_journal_append profile imported "Imported saved display profiles"
  jq -cn --argjson imported "$imported_count" \
    '{status: "imported", profileCount: $imported}'
}

import_profiles_clipboard() {
  local timeout_seconds="${IMPORT_CLIPBOARD_TIMEOUT:-3}"
  local tmp_file paste_rc=0 size=0
  [[ $timeout_seconds =~ ^[1-9][0-9]*$ && $timeout_seconds -le 10 ]] || timeout_seconds=3

  tmp_file=$(mktemp "$runtime_root/.import-clipboard.XXXXXX") || return 1
  trap 'rm -f '"${tmp_file@Q}"'' RETURN

  # Enforce both an overall wall-clock deadline and a hard byte cap before any
  # untrusted clipboard data is parsed or returned to the long-lived shell.
  set +e
  timeout --kill-after=1 "${timeout_seconds}s" \
    wl-paste --no-newline 2>/dev/null \
    | head -c "$((IMPORT_MAX_BYTES + 1))" >"$tmp_file"
  paste_rc=${PIPESTATUS[0]}
  set -e

  size=$(wc -c <"$tmp_file")
  if (( size > IMPORT_MAX_BYTES )); then
    echo "Clipboard content is too large to import (maximum 256 KiB); nothing was saved" >&2
    return 2
  fi
  if (( paste_rc == 124 || paste_rc == 137 )); then
    echo "Clipboard read timed out; nothing was saved" >&2
    return 2
  fi
  if (( paste_rc != 0 )); then
    echo "Clipboard read failed. Check wl-paste." >&2
    return 2
  fi

  import_profiles_from_file "$tmp_file"
}

import_profiles_command() {
  local source_arg="$1" tmp_file
  tmp_file=$(mktemp "$runtime_root/.import-payload.XXXXXX") || return 1
  trap 'rm -f '"${tmp_file@Q}"'' RETURN

  if [[ $source_arg == - ]]; then
    head -c "$((IMPORT_MAX_BYTES + 1))" >"$tmp_file"
  else
    if (( $(LC_ALL=C; printf '%s' "${#source_arg}") > IMPORT_MAX_BYTES )); then
      echo "Import payload is too large (maximum 256 KiB); nothing was saved" >&2
      return 2
    fi
    printf '%s' "$source_arg" >"$tmp_file"
  fi
  import_profiles_from_file "$tmp_file"
}

command=${1:-}

case "$command" in
  preview|keep|revert|revert-pending|cancel-stale|watchdog|restore|restore-off|restore-on|auto-restore|restore-undo|pending|profile-preview|undo-last|undo-status|event|events|lid-rules-set|import-profiles|import-profiles-clipboard|save-workspaces|profile-action)
    prepare_runtime_root
    ;;
esac

case "$command" in
  preview)
    (( $# >= 5 && $# <= 10 )) || exit 2
    transaction_id=${2:-}
    validate_id "$transaction_id" || exit 2
    ( flock -x 9
      preview_layout "$transaction_id" "$3" "$4" "$5" "${6:-layout}" "${7:-}" "${8:-}" "${9:-}" "${10:-0}"
    ) 9>"$runtime_root/restore.lock"
    ;;
  keep)
    (( $# == 2 || $# == 4 )) || exit 2
    transaction_id=${2:-}
    validate_id "$transaction_id" || exit 2
    [[ $# == 2 || $3 =~ ^(update-profile|fork-profile)$ ]] || exit 2
    [[ $# == 2 ]] || validate_id "$4" || exit 2
    keep_layout "$transaction_id" "${3:-auto}" "${4:-}"
    ;;
  revert)
    (( $# == 2 )) || exit 2
    transaction_id=${2:-}
    validate_id "$transaction_id" || exit 2
    revert_layout "$transaction_id"
    ;;
  revert-pending)
    (( $# == 1 )) || exit 2
    revert_pending_layout
    ;;
  cancel-stale)
    (( $# == 2 )) || exit 2
    transaction_id=${2:-}
    validate_id "$transaction_id" || exit 2
    cancel_stale_transaction "$transaction_id"
    ;;
  watchdog)
    (( $# == 3 )) || exit 2
    transaction_id=${2:-}
    validate_id "$transaction_id" || exit 2
    [[ $3 =~ ^[0-9]+$ ]] || exit 2
    sleep "$3"
    # A running Keep owns the claim; wait to see whether it succeeds.
    for ((attempt = 0; attempt < 300; attempt++)); do
      [[ -d $runtime_root/$transaction_id/claim ]] || break
      sleep 0.1
    done
    revert_layout "$transaction_id" "timed-out"
    ;;
  restore-off)
    (( $# == 1 )) || exit 2
    mkdir -p "$state_root"
    : >"$(restore_off_file)"
    echo "Automatic display restore is off until you keep a layout or run restore-on"
    ;;
  restore-on)
    (( $# == 1 )) || exit 2
    rm -f "$(restore_off_file)" "$runtime_root/restore-paused" "$runtime_root/reload-restore"
    echo "Automatic display restore is on"
    ;;
  restore-undo)
    (( $# == 2 )) && [[ $2 =~ ^auto-[0-9]+$ ]] || exit 2
    # History survives notification expiry. A stale Undo must not touch a
    # later manual transaction or reload after this preview was kept/reverted.
    if [[ -f $runtime_root/$2/proposed.json ]]; then
      revert_layout "$2" "undone"
    else
      ( flock -x 9; undo_auto_restore "$2" ) 9>"$runtime_root/restore.lock"
    fi
    ;;
  auto-restore)
    (( $# >= 3 && $# <= 5 )) || exit 2
    [[ -z ${5:-} || ${5:-} == rearm ]] || exit 2
    [[ $2 =~ ^[a-f0-9]{64}$ && $3 =~ ^(allow|block)$ ]] || exit 2
    [[ -z ${4:-} || ${4:-} =~ ^(open|closed|unknown)$ ]] || exit 2
    ( flock -x 9; auto_restore_layout "$2" "$3" "${4:-}" "${5:-}" ) 9>"$runtime_root/restore.lock"
    ;;
  undo-last)
    (( $# >= 1 && $# <= 4 )) || exit 2
    ( flock -x 9
      undo_last_layout "${2:-}" "${3:-0}" "${4:-}"
    ) 9>"$runtime_root/restore.lock"
    ;;
  undo-status)
    (( $# == 1 )) || exit 2
    undo_status
    ;;
  event)
    (( $# >= 3 && $# <= 4 )) || exit 2
    [[ $2 =~ ^(displays|profile|preview|restore|lid)$ ]] || exit 0
    event_journal_append "$2" "$3" "${4:-}"
    ;;
  events)
    (( $# == 1 )) || exit 2
    event_journal_read
    ;;
  restore)
    (( $# == 1 )) || exit 2
    restore_layout_locked
    ;;
  pending)
    (( $# == 1 )) || exit 2
    pending_transaction
    ;;
  profile-preview)
    (( $# >= 2 && $# <= 5 )) || exit 2
    profile_id=${2:-}
    validate_id "$profile_id" || exit 2
    ( flock -x 9
      profile_preview_layout "$profile_id" "${3:-}" "${4:-0}" "${5:-}"
    ) 9>"$runtime_root/restore.lock"
    ;;
  profile-status)
    (( $# == 1 )) || exit 2
    snapshot=$(monitor_snapshot) || exit 2
    if profile_store_load; then
      profile_store_status "$(<"$(profile_store_file)")" "$snapshot"
    else
      printf '%s\n' '{"status":"new","profileId":"","legacyConnectorOnly":false,"matches":[],"unmatchedSavedNames":[]}'
    fi
    ;;
  profiles)
    (( $# == 1 )) || exit 2
    snapshot=$(monitor_snapshot) || exit 2
    if profile_store_load; then
      store=$(<"$(profile_store_file)")
      view=$(profile_store_view "$store" "$snapshot") || exit 2
      jq -cn --argjson view "$view" \
        --argjson match "$(profile_store_status "$store" "$snapshot")" \
        '$view + {match: $match}'
    else
      printf '%s\n' '{"activeProfileId":"","activeAnchor":"","activeVariants":{},"profiles":[],"match":{"status":"new","profileId":"","matches":[]}}'
    fi
    ;;
  profile-action)
    (( $# >= 3 )) || exit 2
    action=${2:-}
    profile_id=${3:-}
    validate_id "$profile_id" || exit 2
    case "$action" in
      rename) (( $# == 4 )) || exit 2; profile_store_rename "$profile_id" "$4" ;;
      duplicate) (( $# == 4 )) || exit 2; profile_store_duplicate "$profile_id" "$4" >/dev/null ;;
      select) (( $# == 3 )) || exit 2; profile_store_select "$profile_id" ;;
      delete) (( $# == 4 )) && [[ ${4:-} == confirmed ]] || exit 2; profile_store_delete "$profile_id" confirmed ;;
      map-current) (( $# == 3 )) || exit 2; map_profile_to_current "$profile_id" ;;
      *) exit 2 ;;
    esac
    ;;
  export-profile)
    (( $# == 2 || $# == 3 )) || exit 2
    profile_store_export "$2" "${3:-false}"
    ;;
  import-profiles)
    (( $# == 2 )) || exit 2
    import_profiles_command "$2"
    ;;
  import-profiles-clipboard)
    (( $# == 1 )) || exit 2
    import_profiles_clipboard
    ;;
  lid-rules)
    (( $# == 1 )) || exit 2
    if lid_rules_load; then
      rules=$(<"$(lid_rules_file)")
    else
      rules=$(lid_rules_empty)
    fi
    jq -cn --argjson rules "$rules" --arg lidState "$(lid_state)" \
      '{rules: $rules, lidState: $lidState}'
    ;;
  lid-rules-set)
    (( $# == 3 )) || exit 2
    open_id=${2:-}
    closed_id=${3:-}
    validate_id "$open_id" && validate_id "$closed_id" || exit 2
    profile_store_load || {
      echo "No saved display profiles are available for lid rules" >&2
      exit 2
    }
    store=$(<"$(profile_store_file)")
    profile_store_has_id "$store" "$open_id" \
      && profile_store_has_id "$store" "$closed_id" || {
      echo "Lid rule references an unknown display profile" >&2
      exit 2
    }
    snapshot=$(monitor_snapshot) || exit 2
    names=$(jq -c '[.topology[].name] | sort' <<<"$snapshot")
    lid_rules_save "$(jq -cn --argjson names "$names" \
      --arg openId "$open_id" --arg closedId "$closed_id" '
      {schemaVersion: 1, enabled: true, connectedSet: $names,
       openProfileId: $openId, closedProfileId: $closedId}
    ')"
    event_journal_append lid rule-saved "Lid rule enabled for the current display set"
    ;;
  lid-rules-disable)
    (( $# == 1 )) || exit 2
    lid_rules_save "$(lid_rules_empty)"
    event_journal_append lid rule-disabled "Lid rule disabled"
    ;;
  lid-state)
    (( $# == 1 )) || exit 2
    lid_state
    ;;
  save-workspaces)
    (( $# == 3 || $# == 4 )) || exit 2
    save_workspace_layout "$2" "$3" "${4:-}"
    ;;
  *)
    echo "Usage: apply-layout.sh preview ID PROPOSED_JSON PREVIOUS_JSON WORKSPACES_JSON [SCOPE] [ANCHOR] [PRESET] [ORIGIN_SCREEN] [ORIGIN_WORKSPACE] | keep ID [update-profile|fork-profile PROFILE_ID] | revert ID | revert-pending | cancel-stale ID | auto-restore GENERATION allow|block [LID_STATE] [rearm] | restore-undo AUTO_ID | restore | restore-off | restore-on | pending | profiles | profile-preview ID [ORIGIN_SCREEN] [ORIGIN_WORKSPACE] [CURRENT_WORKSPACES_JSON] | profile-action ACTION ID [VALUE] | save-workspaces MONITORS_JSON WORKSPACES_JSON [ANCHOR] | undo-last [ORIGIN_SCREEN] [ORIGIN_WORKSPACE] [CURRENT_WORKSPACES_JSON] | undo-status | event TYPE CODE [DETAIL] | events | export-profile ID [true|false] | import-profiles JSON|- | import-profiles-clipboard | lid-rules | lid-rules-set OPEN_ID CLOSED_ID | lid-rules-disable | lid-state" >&2
    exit 2
    ;;
esac
