#!/bin/bash

# Bounded, private runtime journal of display events and transaction outcomes.
# Callers pass short, already-sanitized codes; display names, identities,
# profile names and paths never belong in the detail field.

event_journal_limit() {
  local limit="${EVENT_JOURNAL_LIMIT:-60}"
  [[ $limit =~ ^[1-9][0-9]*$ && $limit -le 200 ]] || limit=60
  printf '%s\n' "$limit"
}

event_journal_file() {
  printf '%s/events.json\n' "$runtime_root"
}

event_journal_read() {
  local file
  file=$(event_journal_file)
  if [[ ! -r $file ]]; then
    printf '[]\n'
    return 0
  fi
  jq -c 'if type == "array" then .[0:'"$(event_journal_limit)"'] else [] end' \
    "$file" 2>/dev/null || printf '[]\n'
}

event_journal_append() {
  local type="${1:-}" code="${2:-}" detail="${3:-}"
  local file stage now entry existing limit

  case "$type" in
    displays|profile|preview|restore|lid) ;;
    *) return 0 ;;
  esac
  [[ $code =~ ^[A-Za-z0-9._-]+$ ]] || code="event"
  detail=$(printf '%s' "$detail" | tr '\n\r\t' '   ' | cut -c1-160)
  limit=$(event_journal_limit)
  file=$(event_journal_file)
  now=$(date -u +%Y-%m-%dT%H:%M:%SZ)

  (
    flock -x 9
    existing=$(event_journal_read)
    entry=$(jq -cn --arg at "$now" --arg type "$type" --arg code "$code" \
      --arg detail "$detail" \
      '{at: $at, type: $type, code: $code, detail: $detail}')
    stage=$(mktemp "$runtime_root/.events.XXXXXX") || exit 1
    jq -c --argjson entry "$entry" --argjson limit "$limit" \
      '.[-($limit - 1):] + [$entry]' <<<"$existing" >"$stage" \
      && mv "$stage" "$file"
  ) 9>"$runtime_root/events.lock"
}

event_journal_case() {
  local command="${1:-}" file
  file=$(event_journal_file)
  case "$command" in
    read) event_journal_read ;;
    clear)
      rm -f "$file"
      ;;
    *)
      echo "Usage: event-journal-lib.sh read|clear" >&2
      return 2
      ;;
  esac
}
