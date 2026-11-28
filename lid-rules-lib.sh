#!/bin/bash

# Optional lid-aware dock rules. A rule is bound to the trusted connected set
# that existed when it was saved, so the same profiles are never applied to a
# different dock or display group.

lid_rules_file() {
  printf '%s/lid-rules.json\n' "$state_root"
}

lid_rules_empty() {
  printf '%s\n' '{"schemaVersion":1,"enabled":false,"connectedSet":[],"openProfileId":"","closedProfileId":""}'
}

lid_rules_load() {
  local file
  file=$(lid_rules_file)
  [[ -r $file ]] || return 1
  jq -e '
    .schemaVersion == 1 and
    (.enabled | type == "boolean") and
    (.connectedSet | type == "array"
      and all(.[]; type == "string" and test("^[A-Za-z0-9._-]+$"))) and
    ((.openProfileId // "") | type == "string" and test("^[A-Za-z0-9._-]*$")) and
    ((.closedProfileId // "") | type == "string" and test("^[A-Za-z0-9._-]*$"))
  ' "$file" >/dev/null
}

lid_rules_save() {
  local rules="$1" stage
  umask 077
  mkdir -p "$state_root"
  stage=$(mktemp "$state_root/.lid-rules.XXXXXX")
  printf '%s\n' "$rules" >"$stage"
  mv "$stage" "$(lid_rules_file)"
}

# Lid state is deliberately conservative: anything unreadable or unrecognized
# is "unknown" and disables automatic lid-driven switching for that event.
lid_state() {
  local value path state

  value="${LID_STATE:-}"
  if [[ $value == open || $value == closed ]]; then
    printf '%s\n' "$value"
    return 0
  fi

  if [[ -n ${LID_STATE_FILE:-} && -r ${LID_STATE_FILE:-} ]]; then
    value=$(head -c 128 "$LID_STATE_FILE" 2>/dev/null || true)
    value=$(printf '%s' "$value" | tr '[:upper:]' '[:lower:]' | tr -d '\n')
    if [[ $value =~ (^|[^a-z])closed([^a-z]|$) ]]; then
      printf 'closed\n'
      return 0
    elif [[ $value =~ (^|[^a-z])open([^a-z]|$) ]]; then
      printf 'open\n'
      return 0
    fi
  fi

  for path in /proc/acpi/button/lid/*/state /sys/class/power_supply/*/lid; do
    [[ -r $path ]] || continue
    state=$(head -c 128 "$path" 2>/dev/null || true)
    state=$(printf '%s' "$state" | tr '[:upper:]' '[:lower:]' | tr -d '\n')
    if [[ $state =~ closed ]]; then
      printf 'closed\n'
      return 0
    elif [[ $state =~ open ]]; then
      printf 'open\n'
      return 0
    fi
  done

  printf 'unknown\n'
}

lid_profile_output_is_usable() {
  # A closed-lid layout must keep at least one external output enabled.
  local monitors="$1"
  jq -e 'any(.[]; .enabled != false
    and ((.name // "") | test("^(eDP|LVDS|DSI)-") | not))' <<<"$monitors" >/dev/null
}

# Print the profile ID a rule wants for the current lid state, or nothing.
lid_rule_profile_id() {
  local rules="$1" names="$2" state="$3"
  [[ $(jq -r '.enabled' <<<"$rules") == true ]] || return 0
  [[ $(jq -c '.connectedSet | sort' <<<"$rules") == "$(jq -c 'sort' <<<"$names")" ]] || return 0

  case "$state" in
    open) jq -r '.openProfileId // ""' <<<"$rules" ;;
    closed) jq -r '.closedProfileId // ""' <<<"$rules" ;;
    *) printf '\n' ;;
  esac
}
