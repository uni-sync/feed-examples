# Push events and tasks to Uni-Sync

[Uni-Sync](https://uni-sync.pro) syncs calendars, contacts and tasks
between phones, tablets and computers over CalDAV and CardDAV. This repo
shows how your own script can bring events or tasks into Uni-Sync: from a
school portal, a club's fixture list, a course booking system, a text file
or another calendar.
They then appear on every device, including those of everyone you share
the calendar with.

> **Auf Deutsch:** Dieses Repo zeigt, wie ein eigenes Skript Termine oder
> Aufgaben per Feed an Uni-Sync schickt. Die Oberfläche von Uni-Sync ist
> deutsch, die Beschriftungen stehen unten im Original. Fragen gern auf
> Deutsch in den [Discussions](https://github.com/orgs/uni-sync/discussions).

Uni-Sync is in early access. To get an account, join the waiting list on
[uni-sync.pro](https://uni-sync.pro) (enter your email and press "Auf die
Warteliste") or ask in the
[Discussions](https://github.com/orgs/uni-sync/discussions). The web app is
in German only; this guide gives each German label with a translation.

## How it fits together

In Uni-Sync you create a **source**: a calendar or task list that only your
script writes to. Your devices show it but cannot change it.

Your script, run for example from cron or a systemd timer, collects the
data wherever it lives, builds an iCalendar file (RFC 5545) and sends it to
Uni-Sync as a **feed**. Your provider login and the URL the script fetches
stay on your machine. Uni-Sync never sees them.

## Create a source

1. Sign in at [app.uni-sync.pro](https://app.uni-sync.pro).
2. Open `Sammlungen` (collections), then `Neu …` (new) and `Extern`
   (external).
3. Pick a name and colour, and under `Inhalt` (content) choose `Termine`
   (events) or `Aufgaben` (tasks).
4. Press `Anlegen` (create). Uni-Sync shows the credentials of the source
   once:

```json
{
  "target": "https://dav.uni-sync.pro/dav/calendars/you@example.org/<calendar id>/",
  "feed": "https://dav.uni-sync.pro/sources/<source id>/feed",
  "username": "<source id>",
  "token": "<token>"
}
```

Save them as a credentials file only you can read (`chmod 600
source.json`). The examples below call it `source.json`. If the token is
lost, open the source under `Sammlungen` and press `Token neu` (new token)
in the section `Zugang für Ihr Programm` (access for your script), then confirm with
`Neu ausstellen` (reissue). The old token stops working at once.

`feed` is the address you send the feed to. `target` is the CalDAV URL of
the source: a CalDAV client such as vdirsyncer can read and write single
objects there with the same credentials. For the feed you do not need it.

You cannot switch a source between events and tasks later. A source for
events accepts only `VEVENT`, a source for tasks only `VTODO`.

## Send a feed

With the script in this repo (needs `bash`, `curl` and `jq`). A dry run
shows what would change and changes nothing:

```sh
./send-feed.sh --dry-run source.json examples/events.ics
# wait a minute: a dry run counts towards the rate limit
./send-feed.sh source.json examples/events.ics
```

Or with `curl` directly. curl reads the token from stdin, so it never shows
up in the process list (`--fail-with-body` needs curl 7.76 or later):

```sh
jq -r '"user = \"\(.username):\(.token)\""' source.json \
  | curl -sS --fail-with-body -K - \
      -H 'Content-Type: text/calendar; charset=utf-8' \
      --data-binary @examples/events.ics \
      "$(jq -r .feed source.json)"
```

The response says what the server did (for a task source, `events` counts
tasks):

```json
{"dryRun":false,"feed":{"events":2,"objects":2,"skippedNoUid":0,"skippedOther":0,"rejected":[]},
 "existing":0,"created":2,"updated":0,"deleted":0,"unchanged":0}
```

## Forward a portal's calendar

Many portals offer an ICS URL to subscribe to. A script for that fetches it
into a file and sends it only if the download worked. It sits next to
`send-feed.sh` and `source.json`:

```sh
#!/usr/bin/env bash
set -uo pipefail
cd "$(dirname "$0")" || exit 1   # cron starts in the home directory
feed=$(mktemp) || exit 1
trap 'rm -f "$feed"' EXIT
curl -sSf --max-time 60 -o "$feed" 'https://portal.example/calendar.ics' || exit 1
./send-feed.sh source.json "$feed"
```

As a crontab entry, every 30 minutes:

```
*/30 * * * * $HOME/feeds/portal.sh
```

Two things to check with a feed you did not build yourself:

- **Do the `UID`s stay the same?** Some portals issue new ones on every
  download. Uni-Sync would then delete and recreate every event on each
  run. Fetch the URL twice and compare the `UID` lines.
- **The calendar name does not come along.** Uni-Sync keeps only
  `VERSION`, `PRODID` and `CALSCALE` from the header. `X-WR-CALNAME` and
  `METHOD` are dropped; you set the name when you create the source.

## What the server does with a feed

Each feed must contain **everything** the source should hold. The server
splits it by `UID` and compares it with what the source already has:

- New `UID`: created. Known `UID` with different content: updated.
  `DTSTAMP` is ignored for the comparison.
- **Anything missing from the feed is deleted.** A valid but empty feed
  empties the source.
- All parts of one `UID` become one object, including a recurring event
  with exceptions (`RECURRENCE-ID`). Each object gets the `VTIMEZONE`s it
  refers to, if the feed contains them. The server does not add missing
  ones.
- Entries without a `UID` count as `skippedNoUid`, entries of the wrong
  kind as `skippedOther`. A feed with nothing but the wrong kind is
  rejected with 422 and changes nothing. `rejected` lists objects over
  1 MB and objects that fail the server's checks, each with a reason. None
  of these are stored.
- Everything happens in one transaction. If anything fails, the previous
  contents stay unchanged.
- `?dry_run=1` shows what would change and changes nothing.

| Status | Meaning | Body |
|---|---|---|
| 200 | accepted | counts as above |
| 401 | wrong credentials, or the token was reissued | `Unauthorized` as text |
| 413 | over 4 MB, more than 10,000 entries or nested deeper than 5 levels | `{"error":"too_large"}` or `{"error":"invalid","message":"…"}` |
| 415 | compressed (`Content-Encoding`), not accepted | `{"error":"content-encoding"}` |
| 422 | empty, not a complete `VCALENDAR`, or only entries of the wrong kind | `{"error":"empty"}`, `{"error":"invalid","message":"…"}` or `{"error":"wrong_kind","message":"…"}` |
| 429 | a feed already arrived this minute | `{"error":"too_many_requests","retryAfter":42}` plus a `Retry-After` header |

The texts in `message` and `rejected` are in German. Scripts should act on
`error` and the status code.

Limits: one feed per minute and source, 4 MB per feed, 1 MB per object (all
parts of one `UID` together), 10,000 entries. A dry run counts towards the
minute. If the server rejects a feed for its content (413, 422), you can
send the corrected one right away.

## Rules for a feed script

- **Build completely, then send.** Write the feed to a file first. In a
  pipe, `curl` sends a half or empty feed when the step before it fails.
- **Send an empty feed only when empty is right.** If the provider returns
  nothing, that is usually a failed download, and an empty feed would
  delete everything. `send-feed.sh` refuses it without `--allow-empty`.
- **Send the right kind.** A source for events takes no tasks and vice
  versa. A feed of only the wrong kind gets 422; in a mixed feed the server
  skips the entries of the wrong kind.
- **Stable `UID`s.** The same event needs the same `UID` on every run.
  Otherwise the server deletes and recreates it each time.
- **At most one run per minute.** On 429 the feed did not arrive; the next
  run delivers it. `send-feed.sh` then exits with 1.

## Feedback and contributions

Questions and ideas are welcome in the
[Discussions](https://github.com/orgs/uni-sync/discussions), bugs in this
repo's issues. Wrote a script for a portal or service others use? A pull
request with an example under `examples/` helps the next person, as long
as it contains no credentials and respects the provider's terms.

## Licence

MIT, see [LICENSE](LICENSE).
