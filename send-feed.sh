#!/usr/bin/env bash
# Schickt eine iCalendar-Datei als Feed an eine Quelle in Uni-Sync.
#
#   send-feed.sh [--dry-run] [--allow-empty] ZUGANGSDATEN.json FEED.ics
#
# ZUGANGSDATEN.json ist das JSON, das Uni-Sync beim Anlegen der Quelle zeigt.
# stdout: Antwort des Servers (JSON). stderr: Hinweise und Fehler.
# Rückgabe: 0 angenommen, 1 nicht geliefert (abgelehnt, 429 oder Server nicht
# erreichbar), 2 Aufruf falsch, 3 Voraussetzung oder Eingabe fehlt.
set -uo pipefail

usage() { echo "Aufruf: send-feed.sh [--dry-run] [--allow-empty] ZUGANGSDATEN.json FEED.ics" >&2; exit 2; }
need() { echo "send-feed: $1" >&2; exit 3; }
fail() { echo "send-feed: $1" >&2; exit 1; }

dry_run=0
allow_empty=0
args=()
for arg in "$@"; do
  case $arg in
    --dry-run) dry_run=1 ;;
    --allow-empty) allow_empty=1 ;;
    -h | --help) usage ;;
    -*) usage ;;
    *) args+=("$arg") ;;
  esac
done
[[ ${#args[@]} -eq 2 ]] || usage
source_file=${args[0]}
feed_file=${args[1]}

for tool in curl jq; do
  command -v "$tool" >/dev/null 2>&1 || need "$tool fehlt, bitte installieren (etwa: apt install $tool)"
done
[[ -r $source_file ]] || need "$source_file ist nicht lesbar"
[[ -r $feed_file ]] || need "$feed_file ist nicht lesbar"

# shellcheck disable=SC1111 # deutsche Anführungszeichen sind Text der Meldung
feed_url=$(jq -er '.feed' "$source_file" 2>/dev/null) || need "$source_file: Feld \"feed\" fehlt. Zugangsdaten bei Uni-Sync mit „Token neu“ neu ausstellen."
username=$(jq -er '.username' "$source_file" 2>/dev/null) || need "$source_file: Feld \"username\" fehlt"
jq -e '.token | type == "string" and length > 0' "$source_file" >/dev/null 2>&1 || need "$source_file: Feld \"token\" fehlt"

# Der Server verlangt BEGIN:VCALENDAR als erste und END:VCALENDAR als letzte
# Zeile; ein abgeschnittener Feed endet ohne. Ein Feed ohne Einträge würde
# die Quelle leeren; das passiert nur mit --allow-empty.
[[ $(head -n 1 "$feed_file" | tr -d '\r') == 'BEGIN:VCALENDAR' ]] || need "$feed_file beginnt nicht mit BEGIN:VCALENDAR"
[[ $(tail -n 1 "$feed_file" | tr -d '\r') == 'END:VCALENDAR' ]] || need "$feed_file endet nicht mit END:VCALENDAR, wohl abgeschnitten"
if [[ $allow_empty -eq 0 ]] && ! grep -Eq '^BEGIN:(VEVENT|VTODO)' "$feed_file"; then
  need "$feed_file enthält keinen Termin und keine Aufgabe. Der Server würde die Quelle leeren; wenn das stimmt: --allow-empty"
fi

query=''
[[ $dry_run -eq 1 ]] && query='?dry_run=1'

body=$(mktemp) || fail "mktemp gescheitert"
trap 'rm -f "$body"' EXIT

# Das Token geht über stdin an curl, nicht über die Befehlszeile
status=$(jq -r '"user = \"\(.username):\(.token)\""' "$source_file" \
  | curl -sS -K - -o "$body" -w '%{http_code}' --connect-timeout 10 --max-time 120 \
      -H 'Content-Type: text/calendar; charset=utf-8' \
      --data-binary "@$feed_file" "$feed_url$query") || fail "Server nicht erreichbar: $feed_url"

case $status in
  200) cat "$body" ;;
  429) fail "429: nicht geliefert. Quelle $username nimmt erst in $(jq -r '.retryAfter // "?"' "$body" 2>/dev/null) s wieder einen Feed an; auch ein Probelauf zählt" ;;
  401) fail "401: Zugangsdaten passen nicht. Wurde das Token neu ausgestellt?" ;;
  *) fail "$status: $(cat "$body")" ;;
esac
