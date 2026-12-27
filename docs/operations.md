# Running lore

## The database

lore keeps everything in its database: pages, every revision, users,
groups, tokens. Revisions are never rewritten; each carries a checksum that
`lore check` verifies.

PostgreSQL, MySQL 8 and MariaDB work alike, on a database with the
server's defaults (`CREATE DATABASE lore;`). lore compares names exactly
whatever the database's collation: its text columns compare by code point,
so `Foo` and `foo` are two users on MySQL too, whose default collation
ignores case. To move a wiki from one to another, `lore dump` it and
`lore load` it into the other (below).

When lore is updated, its tables may need updating: `lore serve --migrate`
(or `LORE_MIGRATE=1`) does it at start; without it lore refuses to serve
until they are. A database updated by a newer lore is refused by an older
one.

## Backups: dump and load

Back up the database as any other, or with lore's own dump, which does not
depend on the database's version:

```sh
lore dump --out lore-2026-12-17.jsonl
lore load lore-2026-12-17.jsonl          # into an empty database
```

A dump is one JSON object per line: every page and revision, every user
with their password hash, groups, permissions, proposals, token hashes and
the audit. Treat it like the database itself: `lore dump` creates the file
with mode 0600, refuses one that exists, and never writes to the terminal.

`lore load` updates the tables of an empty database, checks the whole file
first (that it is complete, that no revision's text has changed, that a
newer lore did not write it), and then writes it in one transaction, so a
failed load leaves nothing behind. Sessions are not in a dump: everyone
signs in again. A proposal may get a new number.

## Purging and anonymizing

Two admin actions change the history. Each needs a reason and is listed by
`lore audit`, `GET /api/v1/audit` and the **Purges and anonymizations**
page (`/audit`, linked from the groups page) with who did it and when. In
the browser, an admin finds **Purge** beside each older revision in a
page's history, and the anonymize form on that page.

- **Purge** blanks one old revision's text, for a pasted password, spam or
  a removal the law requires: `lore purge Home 12 --reason "a pasted
  password"`. The revision stays in the history, marked purged; it cannot
  be restored. The current revision cannot be purged: save a corrected
  text (or delete the page) first, then purge the old one.
- **Anonymize** removes a user and replaces their name on every revision
  with a placeholder such as `former user 3`, for a data-protection
  request: `lore user remove bob --anonymize --reason "..."`. It works in
  `sso` mode too, and for a user removed earlier without it. Revisions saved
  with one of their API tokens no longer name the token.

Both mark every publish target as behind: `serve --publish` publishes them
again at once, otherwise the next `lore publish` does. A publish target in
git keeps the old text and names in its own history, which lore cannot
rewrite.

## Metrics

With `[metrics] enabled = true` (or `LORE_METRICS_ENABLED=true`), lore
serves Prometheus metrics at `/metrics`:

```toml
[metrics]
enabled = true
```

```yaml
# prometheus.yml
scrape_configs:
  - job_name: lore
    static_configs:
      - targets: ["wiki.example.org:8080"]
```

The endpoint needs no sign-in, also in a private wiki: it holds numbers,
never a page's or a user's name. Block `/metrics` at your proxy if even
those must stay inside.

| Metric | What |
|---|---|
| `lore_pages{state}` | pages: `live`, `deleted`, `redirect` |
| `lore_revisions`, `lore_revisions_purged` | revisions, and of them purged |
| `lore_users`, `lore_groups`, `lore_tokens` | users, groups, API tokens |
| `lore_proposals{state}` | proposals: `draft`, `review` |
| `lore_editing` | edit forms open now |
| `lore_changes_total` | every change ever; `rate(lore_changes_total[1h])` is edits per second |
| `lore_publish_behind_changes{target}` | changes a publish target has not published yet |
| `lore_active_users` | signed-in users with a request in the last 15 minutes |
| `lore_http_requests_total{route}` | requests, by kind: `page`, `edit`, `search`, `api`, ... |
| `lore_http_errors_total{code}` | error pages lore answered |
| `lore_page_views_total`, `lore_searches_total{via}` | pages shown, searches |
| `lore_sign_ins_total{result}` | sign-ins: `ok`, `failed`, `locked` |
| `lore_info{version}`, `lore_start_time_seconds` | the version, when the process started |

The first group is counted in the database, so every lore process gives
the same numbers. The rest (from `lore_active_users` down) are each
process's own since it started; with several processes, Prometheus adds
them up (`sum by (route) (rate(lore_http_requests_total[5m]))`).

## Health

`/healthz` answers `{"status": "ok"}` when lore reaches its database and its
tables are current, `503` otherwise, with no names or content. `lore health`
asks it, and is the Docker image's health check.

## Sessions

Signed-in sessions live in memory, so a restart signs everyone out (a form
being edited keeps its text). `LORE_SESSIONS_PATH` names a file that keeps
them across restarts, created readable by its owner only.

Sessions, sign-in limits and caches belong to one lore process. Several
processes may share one database: each learns of the others' changes within
a few seconds; a reverse proxy must then send each browser to the same
process (sticky sessions).

## Behind a reverse proxy

Set `base_url` to the public address. lore sends its own security headers
(a content security policy that allows no script or style from elsewhere,
no framing, no sniffing). Its cookies are secure, so serve it over HTTPS.

For a development setup over plain HTTP on another host than `localhost`,
`JENNIFER_WEB_INSECURE_COOKIES=1` drops the secure flag; never in
production.

## Logs

lore logs to standard error, one line per event: sign-ins and refused
ones, saves, publishes, and requests refused for a proxy's headers.
Passwords and tokens are never logged.
