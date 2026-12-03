# Termine und Aufgaben an Uni-Sync schicken

[Uni-Sync](https://uni-sync.pro) gleicht Kalender, Kontakte und Aufgaben
zwischen Handy, Tablet und Rechner ab. Dieses Repo zeigt, wie ein eigenes
Programm Termine oder Aufgaben in Uni-Sync bringt: aus einem Schulportal,
einer Kursbuchung, einer Textdatei oder einem anderen Kalender. Sie
erscheinen dann auf allen Geräten, auch bei allen, denen Sie den Kalender
freigegeben haben.

## Wie es zusammenhängt

In Uni-Sync legen Sie eine **Quelle** an. Das ist ein Kalender oder eine
Aufgabenliste, die nur von außen gefüllt wird. Ihre Geräte zeigen sie an,
können sie aber nicht ändern.

Das Programm, das die Quelle füllt, heißt hier **Abholer**. Es holt die
Daten beim Anbieter, baut daraus eine iCalendar-Datei (RFC 5545) und
schickt sie als **Feed** an Uni-Sync. Der Abholer läuft bei Ihnen, etwa
per Cron oder systemd-Timer. Ihr Login beim Anbieter und die Adresse, von
der der Abholer holt, kennt nur er. Uni-Sync sieht davon nichts.

## Quelle anlegen

1. Bei Uni-Sync anmelden: [app.uni-sync.pro](https://app.uni-sync.pro)
2. „Sammlungen“, dann „Neu …“ und „Quelle“
3. Namen und Farbe wählen, unter „Inhalt“ „Termine“ oder „Aufgaben“
4. „Anlegen“. Uni-Sync zeigt die Zugangsdaten der Quelle einmal an:

```json
{
  "target": "https://dav.uni-sync.pro/dav/calendars/sie@example.org/<ID des Kalenders>/",
  "feed": "https://dav.uni-sync.pro/sources/<ID der Quelle>/feed",
  "username": "<ID der Quelle>",
  "token": "<Token>"
}
```

Speichern Sie das JSON in einer Datei, die nur Sie lesen dürfen
(`chmod 600 quelle.json`). Ist das Token verloren, stellen Sie in Uni-Sync
mit „Token neu“ ein neues aus. Das alte gilt dann sofort nicht mehr.

Ob „Termine“ oder „Aufgaben“ lässt sich später nicht ändern. Eine Quelle
für Termine nimmt nur `VEVENT`, eine für Aufgaben nur `VTODO`.

## Feed schicken

Mit dem Skript aus diesem Repo (braucht `bash`, `curl` und `jq`). Ein
Probelauf zeigt, was sich ändern würde, und ändert nichts:

```sh
./send-feed.sh --dry-run quelle.json examples/termine.ics
# eine Minute warten, auch ein Probelauf zählt für die Grenze
./send-feed.sh quelle.json examples/termine.ics
```

Oder direkt mit `curl`. Das Token geht über stdin, damit es nicht in der
Prozessliste steht (`--fail-with-body` ab curl 7.76):

```sh
jq -r '"user = \"\(.username):\(.token)\""' quelle.json \
  | curl -sS --fail-with-body -K - \
      -H 'Content-Type: text/calendar; charset=utf-8' \
      --data-binary @examples/termine.ics \
      "$(jq -r .feed quelle.json)"
```

Die Antwort nennt, was der Server getan hat:

```json
{"dryRun":false,"feed":{"events":2,"objects":2,"skippedNoUid":0,"skippedOther":0,"rejected":[]},
 "existing":0,"created":2,"updated":0,"deleted":0,"unchanged":0}
```

## Einen Kalender aus einem Portal weiterreichen

Viele Portale bieten eine ICS-Adresse zum Abonnieren an. Ein Abholer dafür
holt sie in eine Datei und schickt sie nur, wenn das Holen geklappt hat.
Das Skript liegt hier neben `send-feed.sh` und `quelle.json`:

```sh
#!/usr/bin/env bash
set -uo pipefail
cd "$(dirname "$0")" || exit 1   # Cron startet im Home-Verzeichnis
feed=$(mktemp) || exit 1
trap 'rm -f "$feed"' EXIT
curl -sSf --max-time 60 -o "$feed" 'https://portal.example/kalender.ics' || exit 1
./send-feed.sh quelle.json "$feed"
```

Als Eintrag in der Crontab, alle 30 Minuten:

```
*/30 * * * * $HOME/abholer/portal.sh
```

Zwei Dinge sollten Sie bei einem fremden Feed prüfen:

- **Bleiben die `UID`s gleich?** Manche Portale vergeben bei jedem Abruf
  neue. Dann löscht Uni-Sync bei jedem Lauf alle Termine und legt sie neu
  an. Rufen Sie die Adresse zweimal ab und vergleichen Sie die `UID`-Zeilen.
- **Der Name des Kalenders kommt nicht mit.** Uni-Sync behält aus dem Kopf
  nur `VERSION`, `PRODID` und `CALSCALE`. `X-WR-CALNAME` und `METHOD`
  fallen weg, den Namen legen Sie beim Anlegen der Quelle fest.

## Was der Server mit einem Feed tut

Jeder Feed ist der **ganze** Stand. Der Server teilt ihn nach `UID` auf und
vergleicht mit dem, was die Quelle schon hat:

- Neue `UID`: angelegt. Bekannte `UID` mit anderem Inhalt: geändert.
  `DTSTAMP` zählt dabei nicht.
- **Was im Feed fehlt, wird gelöscht.** Ein gültiger, aber leerer Feed
  leert die Quelle.
- Alle Teile einer `UID` werden ein Objekt, auch eine Serie mit Ausnahmen
  (`RECURRENCE-ID`). Jedes Objekt bekommt die `VTIMEZONE`, auf die es sich
  bezieht, sofern sie im Feed steht. Der Server ergänzt keine fehlende.
- Einträge ohne `UID` zählen als `skippedNoUid`, Einträge der falschen Art
  als `skippedOther`. Enthält ein Feed nur Einträge der falschen Art,
  lehnt der Server ihn mit 422 ab und ändert nichts. Unter `rejected` stehen Objekte über 1 MB und solche,
  die die Prüfung des Servers nicht bestehen, jeweils mit Grund. Keiner
  davon wird gespeichert.
- Alles geschieht in einer Transaktion. Scheitert etwas, bleibt der letzte
  gute Stand.
- `?dry_run=1` zeigt, was sich ändern würde, und ändert nichts.

| Antwort | Bedeutung | Body |
|---|---|---|
| 200 | angenommen | Zahlen wie oben |
| 401 | Zugangsdaten falsch oder Token neu ausgestellt | `Unauthorized` als Text |
| 413 | größer als 4 MB, mehr als 10.000 Einträge oder tiefer als 5 Ebenen | `{"error":"too_large"}` oder `{"error":"invalid","message":"…"}` |
| 415 | komprimiert (`Content-Encoding`), wird nicht angenommen | `{"error":"content-encoding"}` |
| 422 | leer, kein vollständiger `VCALENDAR` oder nur Einträge der falschen Art | `{"error":"empty"}`, `{"error":"invalid","message":"…"}` oder `{"error":"wrong_kind","message":"…"}` |
| 429 | in dieser Minute kam schon ein Feed | `{"error":"too_many_requests","retryAfter":42}`, dazu der Header `Retry-After` |

Grenzen: ein Feed pro Minute und Quelle, 4 MB je Feed, 1 MB je Objekt
(alle Teile einer `UID` zusammen), 10.000 Einträge. Für die Minute zählt
auch ein Probelauf. Lehnt der Server einen Feed wegen seines Inhalts ab
(413, 422), können Sie den korrigierten sofort schicken.

## Regeln für einen Abholer

- **Erst ganz bauen, dann senden.** Den Feed zuerst in eine Datei
  schreiben. In einer Pipe schickt `curl` auch einen halben oder leeren
  Feed, wenn die Stufe davor scheitert.
- **Leer nur senden, wenn leer stimmt.** Liefert der Anbieter nichts, ist
  das meist ein Fehler beim Abholen, und ein leerer Feed würde alles
  löschen. `send-feed.sh` verweigert ihn ohne `--allow-empty`.
- **Die richtige Art senden.** Eine Quelle für Termine nimmt keine
  Aufgaben an und umgekehrt. Ein Feed nur aus der falschen Art bekommt
  422, Einträge der falschen Art in einem gemischten Feed übergeht der
  Server.
- **Stabile `UID`s.** Derselbe Termin braucht bei jedem Lauf dieselbe
  `UID`. Sonst löscht der Server ihn bei jedem Lauf und legt ihn neu an.
- **Höchstens ein Lauf pro Minute.** Bei 429 ist der Feed nicht
  angekommen; der nächste Lauf liefert ihn. `send-feed.sh` endet dann mit 1.

## Lizenz

MIT, siehe [LICENSE](LICENSE).
