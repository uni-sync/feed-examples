#!/usr/bin/env bash
# Sends an iCalendar file as a feed to a source in Uni-Sync.
#
#   send-feed.sh [--dry-run] [--allow-empty] source.json FEED.ics
#
# source.json is the credentials file: the JSON Uni-Sync shows when you
# create the source.
# stdout: the server's response (JSON). stderr: notes and errors.
# Exit status: 0 accepted, 1 not delivered (rejected, 429 or server not
# reachable), 2 wrong usage, 3 missing prerequisite or input.
set -uo pipefail

USAGE="Usage: send-feed.sh [--dry-run] [--allow-empty] source.json FEED.ics"
usage() { echo "$USAGE" >&2; exit 2; }
need() { echo "send-feed: $1" >&2; exit 3; }
fail() { echo "send-feed: $1" >&2; exit 1; }

dry_run=0
allow_empty=0
args=()
for arg in "$@"; do
  case $arg in
    --dry-run) dry_run=1 ;;
    --allow-empty) allow_empty=1 ;;
    -h | --help) echo "$USAGE"; exit 0 ;;
    -*) usage ;;
    *) args+=("$arg") ;;
  esac
done
[[ ${#args[@]} -eq 2 ]] || usage
source_file=${args[0]}
feed_file=${args[1]}

for tool in curl jq; do
  command -v "$tool" >/dev/null 2>&1 || need "$tool is missing, please install it (for example: apt install $tool)"
done
[[ -r $source_file ]] || need "$source_file is not readable"
[[ -r $feed_file ]] || need "$feed_file is not readable"

feed_url=$(jq -er '.feed' "$source_file" 2>/dev/null) || need "$source_file: field \"feed\" is missing"
username=$(jq -er '.username' "$source_file" 2>/dev/null) || need "$source_file: field \"username\" is missing"
jq -e '.token | type == "string" and length > 0' "$source_file" >/dev/null 2>&1 || need "$source_file: field \"token\" is missing"

# The server wants BEGIN:VCALENDAR as the first and END:VCALENDAR as the last
# line; a truncated feed ends without it. A feed without entries would empty
# the source; that only happens with --allow-empty.
[[ $(head -n 1 "$feed_file" | tr -d '\r') == 'BEGIN:VCALENDAR' ]] || need "$feed_file does not start with BEGIN:VCALENDAR"
[[ $(tail -n 1 "$feed_file" | tr -d '\r') == 'END:VCALENDAR' ]] || need "$feed_file does not end with END:VCALENDAR, probably truncated"
if [[ $allow_empty -eq 0 ]] && ! grep -Eq '^BEGIN:(VEVENT|VTODO)' "$feed_file"; then
  need "$feed_file contains no events or tasks. The server would empty the source; if that is right, add --allow-empty"
fi

query=''
[[ $dry_run -eq 1 ]] && query='?dry_run=1'

body=$(mktemp) || fail "mktemp failed"
trap 'rm -f "$body"' EXIT

# The token reaches curl on stdin, not on the command line
status=$(jq -r '"user = \"\(.username):\(.token)\""' "$source_file" \
  | curl -sS -K - -o "$body" -w '%{http_code}' --connect-timeout 10 --max-time 120 \
      -H 'Content-Type: text/calendar; charset=utf-8' \
      --data-binary "@$feed_file" "$feed_url$query") || fail "server not reachable: $feed_url"

case $status in
  200) cat "$body" ;;
  429) fail "429: not delivered to source $username. Try again in $(jq -r '.retryAfter // "?"' "$body" 2>/dev/null) s (dry runs count towards the limit)" ;;
  401) fail "401: credentials do not match. Was the token reissued?" ;;
  *) fail "$status: $(cat "$body")" ;;
esac
