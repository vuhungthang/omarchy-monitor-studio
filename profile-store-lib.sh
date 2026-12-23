#!/bin/bash

# Versioned profile store (schema v2). See docs/security-and-operations.md for
# the persistence contract. State root is inherited from the caller
# ($state_root); nothing here runs hyprctl. A stale or uncertain profile is
# never applied automatically: restoration requires an exact connected-set
# match, decided by the caller using a fresh snapshot.

profile_store_file() {
  printf '%s\n' "$state_root/profiles.json"
}

profile_store_empty() {
  printf '%s\n' '{"schemaVersion":2,"activeProfileId":"","profiles":[]}'
}

profile_store_matcher() {
  printf '%s/ProfileMatcher.js\n' "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
}

profile_store_identities() {
  node "$(profile_store_matcher)" identities "$1"
}

profile_store_status() {
  node "$(profile_store_matcher)" profile-status "$1" "$2"
}

profile_store_statuses() {
  node "$(profile_store_matcher)" profile-statuses "$1" "$2"
}

# Shape used by the panel: every profile carries its own compatibility result
# and saved topology so a preview summary can be built without another call.
profile_store_view() {
  local store="$1" snapshot="$2" statuses
  statuses=$(profile_store_statuses "$store" "$snapshot") || return 1
  jq -cn --argjson store "$store" --argjson statuses "$statuses" '
    ([$store.profiles[] | select(.id == $store.activeProfileId)][0]) as $active
    | {
        activeProfileId: $store.activeProfileId,
        activeAnchor: (($active.topology.anchor) // ""),
        activeVariants: (($active.topology.variants) // {}),
        profiles: [
          $store.profiles[] as $profile
          | ([$statuses[] | select(.id == $profile.id)][0]
             // {status: "new", profileId: $profile.id, legacyConnectorOnly: false,
                 matches: [], unmatchedSavedNames: []}) as $status
          | {
              id: $profile.id,
              name: $profile.name,
              connectedSet: $profile.connectedSet,
              topology: ($profile.topology // {}),
              previewStatus: {
                status: ($status.status // "new"),
                profileId: ($status.profileId // $profile.id),
                legacyConnectorOnly: ($status.legacyConnectorOnly == true),
                matches: ($status.matches // []),
                unmatchedSavedNames: ($status.unmatchedSavedNames // [])
              }
            }
        ]
      }
  '
}

profile_store_load() {
  local file
  file=$(profile_store_file)
  [[ -r $file ]] || return 1
  profile_store_valid "$file" && return 0
  # Never let a damaged file be silently replaced by an empty one.
  local damaged
  damaged="$file.damaged-$(date +%s%N)"
  mv "$file" "$damaged" || return 1
  local outcome="set aside" status=1
  if [[ -r $file.bak ]] && profile_store_valid "$file.bak" && cp "$file.bak" "$file"; then
    outcome="replaced with the last good copy" status=0
  fi
  # A notification, because the read that notices this may discard its output.
  omarchy notification send -u critical "Saved display profiles were damaged" \
    "They were $outcome. The damaged file is ${damaged##*/}." >/dev/null 2>&1 || true
  echo "Saved profiles were damaged and $outcome (kept as ${damaged##*/})" >&2
  return "$status"
}

profile_store_valid() {
  jq -e '
    .schemaVersion == 2 and
    (.activeProfileId | type == "string") and
    (.profiles | type == "array") and
    all(.profiles[];
      (.id | type == "string" and test("^[A-Za-z0-9._-]+$")) and
      (.name | type == "string" and length > 0 and length <= 64) and
      (.connectedSet | type == "array"
        and all(.[]; type == "string" and test("^[A-Za-z0-9._-]+$"))) and
      (.topology | type == "object") and
      (((.topology.anchor // "") | type == "string") and
        ((.topology.anchor // "") | test("^[A-Za-z0-9._:-]*$"))) and
      (((.topology.variants // {}) | type == "object") and
        all((.topology.variants // {}) | to_entries[];
          (.key | test("^(internal|external|extend|duplicate)$")) and
          (.value | type == "object") and
          (.value.monitors | type == "array") and
          ((.value.anchor // "") | type == "string" and test("^[A-Za-z0-9._:-]*$")))) and
      ((.matchPolicy // {}) | type == "object") and
      (((.matchPolicy // {}).identities // []) | type == "array") and
      (.createdAt | type == "string") and
      (.updatedAt | type == "string"))
  ' "$1" >/dev/null 2>&1
}

profile_store_save() {
  local store="$1"
  local stage
  umask 077
  # Callers test this status, which turns set -e off, so check every step.
  mkdir -p "$state_root" || return 1
  stage=$(mktemp "$state_root/.profiles.XXXXXX") || return 1
  if ! printf '%s\n' "$store" >"$stage"; then
    rm -f "$stage"
    return 1
  fi
  local file
  file=$(profile_store_file)
  if [[ -r $file ]] && profile_store_valid "$file"; then
    cp "$file" "$file.bak" 2>/dev/null || true
  fi
  if ! mv "$stage" "$file"; then
    rm -f "$stage"
    return 1
  fi
}

profile_store_connected_names() {
  jq -c 'if (.monitors? | type) == "array"
         then [.monitors[].name | select(. != null)]
         elif (.topology? | type) == "array"
         then [.topology[].name | select(. != null)]
         else null end' <<<"$1" | jq -c 'if type == "array" then sort else . end'
}

profile_store_exact_profile_index() {
  # $1 store, $2 sorted names array JSON -> index of first exact match or -1
  jq -r --argjson names "$2" '
    [.profiles[] | (.connectedSet | sort)]
      | to_entries
      | map(select(.value == $names))
      | (.[0].key // -1)
  ' <<<"$1"
}

profile_store_active_profile() {
  jq -r --arg active "$2" '
    [.profiles[] | select(.id == $active)][0] // empty
  ' <<<"$1"
}

profile_store_iso_now() {
  date -u +%Y-%m-%dT%H:%M:%SZ
}

profile_store_valid_name() {
  jq -en --arg name "$1" '$name | (length > 0 and length <= 64 and
    (test("[\u0000-\u001F\u007F]") | not))' >/dev/null
}

profile_store_has_id() {
  jq -e --arg id "$2" 'any(.profiles[]; .id == $id)' <<<"$1" >/dev/null
}

profile_store_rename() {
  local id="$1" name="$2" store now
  [[ $id =~ ^[A-Za-z0-9._-]+$ ]] && profile_store_valid_name "$name" || return 2
  profile_store_load || return 1
  store=$(<"$(profile_store_file)")
  profile_store_has_id "$store" "$id" || return 2
  now=$(profile_store_iso_now)
  store=$(jq -c --arg id "$id" --arg name "$name" --arg now "$now" '
    .profiles |= map(if .id == $id then . + {name: $name, updatedAt: $now} else . end)
  ' <<<"$store")
  profile_store_save "$store"
}

# Imported profiles stay out of automatic restore until previewed and kept.
# The id test covers imports made before needsConfirmation was recorded.
_profile_store_unconfirmed='def unconfirmed:
  if has("needsConfirmation") then .needsConfirmation == true
  else (.id | startswith("import-")) end;'

profile_store_confirmed() {
  jq -c "$_profile_store_unconfirmed"' .profiles |= map(select(unconfirmed | not))' <<<"$1"
}

profile_store_select() {
  local id="$1" store
  [[ $id =~ ^[A-Za-z0-9._-]+$ ]] || return 2
  profile_store_load || return 1
  store=$(<"$(profile_store_file)")
  profile_store_has_id "$store" "$id" || return 2
  profile_store_save "$(jq -c --arg id "$id" '.activeProfileId = $id' <<<"$store")"
}

profile_store_duplicate() {
  local source_id="$1" name="$2" store new_id now
  [[ $source_id =~ ^[A-Za-z0-9._-]+$ ]] && profile_store_valid_name "$name" || return 2
  profile_store_load || return 1
  store=$(<"$(profile_store_file)")
  profile_store_has_id "$store" "$source_id" || return 2
  new_id="profile-$(date +%s%N)"
  now=$(profile_store_iso_now)
  store=$(jq -c --arg source "$source_id" --arg id "$new_id" --arg name "$name" --arg now "$now" "$_profile_store_unconfirmed"'
    ([.profiles[] | select(.id == $source)][0]
      | . + {id: $id, name: $name, createdAt: $now, updatedAt: $now,
             needsConfirmation: unconfirmed}) as $copy
    | .profiles += [$copy] | .activeProfileId = $id
  ' <<<"$store")
  profile_store_save "$store"
  printf '%s\n' "$new_id"
}

profile_store_delete() {
  local id="$1" confirmation="${2:-}" store
  [[ $confirmation == confirmed && $id =~ ^[A-Za-z0-9._-]+$ ]] || return 2
  profile_store_load || return 1
  store=$(<"$(profile_store_file)")
  profile_store_has_id "$store" "$id" || return 2
  store=$(jq -c --arg id "$id" '
    .profiles |= map(select(.id != $id))
    | if .activeProfileId == $id then .activeProfileId = (.profiles[0].id // "") else . end
  ' <<<"$store")
  profile_store_save "$store"
}

# Import a v1 layout as a legacy profile only when its monitor set exactly
# matches the current connected set. Prints the new store, or returns 1 without
# printing when the import is not safe to perform.
profile_store_import_v1() {
  local v1_json="$1"
  local names="$2"
  local now monitors workspaces v1_names

  v1_names=$(profile_store_connected_names "$v1_json")
  [[ -n $v1_names && $v1_names != null ]] || return 1
  [[ $v1_names == "$names" ]] || return 1
  monitors=$(jq -c '.monitors' <<<"$v1_json") || return 1
  workspaces=$(jq -c '.workspaces // {}' <<<"$v1_json") || return 1
  now=$(profile_store_iso_now)

  jq -cn --argjson monitors "$monitors" --argjson workspaces "$workspaces" \
    --argjson names "$names" --arg now "$now" \
    '{
      schemaVersion: 2,
      activeProfileId: "imported",
      profiles: [{
        id: "imported",
        name: "Migrated layout",
        connectedSet: $names,
        topology: { monitors: $monitors, workspaces: $workspaces },
        matchPolicy: {legacyConnectorOnly: true},
        createdAt: $now,
        updatedAt: $now
      }]
    }'
}

# --- Portable profile transfer -------------------------------------------------

# Print a versioned export envelope. Identity evidence is opt-in because it
# describes physical monitors and should only be included in backups intended
# for the same hardware.
profile_store_export() {
  local id="$1" include_identity="${2:-false}" store now
  [[ $id =~ ^[A-Za-z0-9._-]+$ ]] || return 2
  [[ $include_identity == true || $include_identity == false ]] || return 2
  profile_store_load || return 1
  store=$(<"$(profile_store_file)")
  profile_store_has_id "$store" "$id" || return 2
  now=$(profile_store_iso_now)

  jq -c --arg id "$id" --arg now "$now" --argjson identity "$include_identity" '
    .profiles[] | select(.id == $id) as $profile
    | {
        schemaVersion: 1,
        kind: "monitor-studio-profile-export",
        exportedAt: $now,
        includeIdentity: $identity,
        profiles: [{
          name: $profile.name,
          connectedSet: ($profile.connectedSet // []),
          topology: ($profile.topology // {}),
          matchPolicy: (if $identity
            then ($profile.matchPolicy // {})
            else {legacyConnectorOnly: true} end)
        }]
      }
  ' <<<"$store"
}

# Validate a complete import envelope before anything is written.
_profile_store_import_valid_filter='
  def valid_monitor:
    (.name | type == "string" and test("^[A-Za-z0-9._:-]+$")) and
    ((.enabled // true) | type == "boolean") and
    (if .enabled == false then true else
      (.x | type == "number") and (.y | type == "number") and
      (.width | type == "number" and . > 0 and . <= 32768) and
      (.height | type == "number" and . > 0 and . <= 32768) and
      (.refreshRate | type == "number" and . > 0 and . <= 1000) and
      (.scale | type == "number" and . >= 0.5 and . <= 4) and
      ((.transform // 0) | type == "number" and floor == . and . >= 0 and . <= 7) and
      (((.vrr // 0) | type == "number") and ((.vrr // 0) | floor == .)
        and ((.vrr // 0) >= -1 and (.vrr // 0) <= 3))
    end);
  type == "object" and
  .schemaVersion == 1 and
  .kind == "monitor-studio-profile-export" and
  ((.includeIdentity // false) | type == "boolean") and
  (.profiles | type == "array" and length > 0 and length <= 50) and
  all(.profiles[];
    (.name | type == "string" and length > 0 and length <= 64
      and (test("[\u0000-\u001F\u007F]") | not)) and
    (.connectedSet | type == "array"
      and all(.[]; type == "string" and test("^[A-Za-z0-9._-]+$"))) and
    (.topology | type == "object") and
    (.topology.monitors | type == "array" and length > 0
      and all(.[]; valid_monitor)) and
    (((.topology.workspaces // {}) | type == "object")
      and all((.topology.workspaces // {}) | to_entries[];
        (.key | test("^([1-9]|10)$")) and
        (.value | type == "string" and test("^[A-Za-z0-9._:-]+$")))) and
    (((.topology.anchor // "") | type == "string")
      and ((.topology.anchor // "") | test("^[A-Za-z0-9._:-]*$"))) and
    (((.topology.variants // {}) | type == "object")
      and all((.topology.variants // {}) | to_entries[];
        (.key | test("^(internal|external|extend|duplicate)$")) and
        (.value | type == "object") and
        (.value.monitors | type == "array" and length > 0
          and all(.[]; valid_monitor)))) and
    (((.matchPolicy // {}) | type == "object"))
  )
'

profile_store_import_valid() {
  jq -se "length == 1 and (.[0] | $_profile_store_import_valid_filter)" \
    >/dev/null 2>&1 <<<"$1"
}

profile_store_import_valid_file() {
  local file="$1"
  [[ -r $file ]] || return 2
  jq -se "length == 1 and (.[0] | $_profile_store_import_valid_filter)" \
    "$file" >/dev/null 2>&1
}

# Merge an import envelope file into the existing store. Prints the new store.
profile_store_import_profiles_file() {
  local file="$1" store now base
  profile_store_import_valid_file "$file" || return 2
  if [[ -e $(profile_store_file) ]]; then
    profile_store_load || return 1
    store=$(<"$(profile_store_file)")
  else
    store=$(profile_store_empty)
  fi
  now=$(profile_store_iso_now)
  base=$(date +%s%N)

  jq -c --arg now "$now" --arg base "$base" --slurpfile import_docs "$file" '
    ($import_docs[0]) as $import
    | def unique_name($used; $name; $n):
        ($name + (if $n == 0 then ""
          else " (imported" + (if $n == 1 then "" else " " + ($n | tostring) end) + ")"
          end)) as $candidate
        | if ($used | index($candidate)) == null
          then $candidate else unique_name($used; $name; $n + 1) end;
    (.profiles | map(.name)) as $used0
    | reduce range(0; ($import.profiles | length)) as $index (
        {store: ., used: $used0, imported: 0};
        $import.profiles[$index] as $profile
        | (.used | unique_name(.; $profile.name; 0)) as $name
        | {
            id: ("import-" + $base + "-" + ($index | tostring)),
            name: $name,
            connectedSet: ($profile.connectedSet // []),
            topology: ($profile.topology // {}),
            matchPolicy: (if (($profile.matchPolicy // {}).identities | type) == "array"
              then {identities: $profile.matchPolicy.identities}
              else {legacyConnectorOnly: true} end),
            needsConfirmation: true,
            createdAt: $now,
            updatedAt: $now
          } as $record
        | {store: (.store | .profiles += [$record]),
           used: (.used + [$name]),
           imported: (.imported + 1)}
      )
    | .store
  ' <<<"$store"
}

# Merge an import envelope string into the existing store. Prints the new store.
profile_store_import_profiles() {
  local envelope="$1" tmp_file
  tmp_file=$(mktemp) || return 1
  trap 'rm -f '"${tmp_file@Q}"'' RETURN
  printf '%s' "$envelope" >"$tmp_file"
  profile_store_import_profiles_file "$tmp_file"
}

# Attach the current display identities to an imported profile without touching
# the live compositor. Requires the same connector set so saved coordinates and
# workspace targets still refer to real outputs.
profile_store_map_current() {
  local id="$1" snapshot="$2" names="$3" store identities now mapped
  [[ $id =~ ^[A-Za-z0-9._-]+$ ]] || return 2
  profile_store_load || return 1
  store=$(<"$(profile_store_file)")
  profile_store_has_id "$store" "$id" || return 2
  identities=$(profile_store_identities "$snapshot") || return 1
  now=$(profile_store_iso_now)

  mapped=$(jq -c --arg id "$id" --argjson names "$names" \
    --argjson identities "$identities" --arg now "$now" '
    .profiles |= map(if .id == $id then
      . + {
        connectedSet: $names,
        matchPolicy: {identities: $identities},
        updatedAt: $now
      }
      else . end)
  ' <<<"$store") || return 1
  profile_store_save "$mapped"
}
